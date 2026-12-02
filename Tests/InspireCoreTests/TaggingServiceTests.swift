import Foundation
import TestKit

@testable import InspireCore

struct TaggingServiceTests {
    private struct Env {
        let store: LibraryStore
        let index: IndexStore
        let organize: OrganizeService
        let root: URL

        func makeService(backend: (any AIVisionBackend)?) -> TaggingService {
            TaggingService(
                store: store, index: index, organize: organize, backend: backend,
                retryLimit: 2, maxBackoffSeconds: 0.001,
                sleep: { _ in })
        }

        func addItem(id: String) throws {
            let meta = ItemMetadata(
                id: id, name: id, size: 1, btime: 1, mtime: 1, ext: "png")
            try store.addItem(meta, ext: InspireMeta(sha256: "hash-\(id)"))
            try index.upsert(meta: meta, inspire: InspireMeta(sha256: "hash-\(id)"))
            let dir = store.itemDirURL(id: id)
            try Data("fake-image".utf8).write(to: dir.appendingPathComponent("\(id).png"))
        }
    }

    private func makeEnv() throws -> Env {
        let root = try TestSupport.tempDir()
        let store = try LibraryStore.create(at: root.appendingPathComponent("lib.library"))
        let index = try IndexStore(path: root.appendingPathComponent("index.sqlite"))
        let organize = OrganizeService(store: store, index: index)
        return Env(store: store, index: index, organize: organize, root: root)
    }

    func testSerialBatchMarksDoneAndReportsProgress() async throws {
        let env = try makeEnv()
        try env.addItem(id: "ID00000000001")
        try env.addItem(id: "ID00000000002")
        let backend = MockBackend()
        let service = env.makeService(backend: backend)

        final class Snapshots: @unchecked Sendable {
            private let lock = NSLock()
            private var _items: [TaggingProgress] = []
            var items: [TaggingProgress] {
                lock.lock()
                defer { lock.unlock() }
                return _items
            }
            func append(_ p: TaggingProgress) {
                lock.lock()
                defer { lock.unlock() }
                _items.append(p)
            }
        }
        let box = Snapshots()
        let progress = try await service.enqueue(
            ids: ["ID00000000001", "ID00000000002"])
        { snapshot in box.append(snapshot) }

        expectEqual(progress.totalCount, 2)
        expectEqual(progress.doneCount, 2)
        expectEqual(progress.failedCount, 0)
        expectEqual(box.items.last?.doneCount, 2)
        let calls = backend.callCount
        expectEqual(calls, 2)
        expectEqual(
            try env.store.readInspireMeta(id: "ID00000000001").ai?.status, .done)
        expectEqual(
            try env.store.readInspireMeta(id: "ID00000000002").ai?.status, .done)
    }

    func testMidwayFailureRetriesTwiceThenFails() async throws {
        let env = try makeEnv()
        try env.addItem(id: "ID00000000001")
        try env.addItem(id: "ID00000000002")
        let backend = MockBackend(script: [
            .failure("boom-1"),
            .failure("boom-2"),
            .analysis(AIAnalysis(
                backend: "mock", objects: [AIObject(label: "猫", confidence: 0.8)])),
            .failure("always"),
            .failure("always"),
            .failure("always"),
        ])
        let service = env.makeService(backend: backend)

        let progress = try await service.enqueue(
            ids: ["ID00000000001", "ID00000000002"])

        expectEqual(progress.doneCount, 1, "first item eventually succeeds")
        expectEqual(progress.failedCount, 1, "second item exhausts retries")
        let calls = backend.callCount
        expectEqual(calls, 6, "3 attempts × 2 items")
        expectEqual(
            try env.store.readInspireMeta(id: "ID00000000001").ai?.status, .done)
        let failedAI = try env.store.readInspireMeta(id: "ID00000000002").ai
        expectEqual(failedAI?.status, .failed)
        expectNotNil(failedAI?.error)
    }

    func testResumeSkipsDoneAfterRestart() async throws {
        let env = try makeEnv()
        try env.addItem(id: "ID00000000001")
        try env.addItem(id: "ID00000000002")

        let backend1 = MockBackend()
        let service1 = env.makeService(backend: backend1)
        _ = try await service1.enqueue(ids: ["ID00000000001"])
        expectEqual(
            try env.store.readInspireMeta(id: "ID00000000001").ai?.status, .done)
        expect(
            try env.store.readInspireMeta(id: "ID00000000002").ai == nil,
            "second item untouched")

        let candidates = try env.makeService(backend: MockBackend()).resumeCandidates()
        expectEqual(candidates, ["ID00000000002"], "only non-done ids resume")

        let backend2 = MockBackend()
        let service2 = env.makeService(backend: backend2)
        let progress = try await service2.enqueue(ids: candidates)
        expectEqual(progress.doneCount, 1)
        let calls = backend2.callCount
        expectEqual(calls, 1, "done item not re-analyzed")
        expectEqual(
            try env.store.readInspireMeta(id: "ID00000000002").ai?.status, .done)
    }

    func testForceRerunReanalyzesDoneItems() async throws {
        let env = try makeEnv()
        try env.addItem(id: "ID00000000001")
        let backend = MockBackend()
        let service = env.makeService(backend: backend)

        _ = try await service.enqueue(ids: ["ID00000000001"])
        var calls = backend.callCount
        expectEqual(calls, 1)

        let skipProgress = try await service.enqueue(ids: ["ID00000000001"])
        calls = backend.callCount
        expectEqual(calls, 1)
        expectEqual(skipProgress.doneCount, 0)
        expectEqual(skipProgress.skippedCount, 1)

        let forceProgress = try await service.rerun(force: true, ids: ["ID00000000001"])
        calls = backend.callCount
        expectEqual(calls, 2)
        expectEqual(forceProgress.doneCount, 1)
    }

    func testNoBackendMarksSkipped() async throws {
        let env = try makeEnv()
        try env.addItem(id: "ID00000000001")
        let service = env.makeService(backend: nil)

        let progress = try await service.enqueue(ids: ["ID00000000001"])
        expectEqual(progress.skippedCount, 1)
        expectEqual(progress.doneCount, 0)
        expectEqual(
            try env.store.readInspireMeta(id: "ID00000000001").ai?.status, .skipped)
        expectEqual(
            try env.store.readInspireMeta(id: "ID00000000001").ai?.error, "no-backend")
    }

    func testPersistMirrorsTagsOnSuccess() async throws {
        let env = try makeEnv()
        try env.addItem(id: "ID00000000001")
        let backend = MockBackend(
            defaultAnalysis: AIAnalysis(
                backend: "mock",
                objects: [AIObject(label: "灯笼", confidence: 0.9)],
                style: AIStyle(labels: ["国潮"], mood: nil),
                holiday: AIHoliday(isHoliday: true, name: "春节", evidence: []),
                fonts: [AIFont(name: "思源宋体", confidence: 0.5, note: "相似推荐")]))
        let service = env.makeService(backend: backend)

        _ = try await service.enqueue(ids: ["ID00000000001"])

        let tags = try env.store.readItemMetadata(id: "ID00000000001").tags
        expect(tags.contains("灯笼") && tags.contains("国潮") && tags.contains("春节"),
               "tags mirrored after success")
        expectFalse(tags.contains("思源宋体"), "fonts excluded from tags")
        expect(
            try env.index.idsByTags(["灯笼"]).contains("ID00000000001"),
            "index updated")
    }

    func testUnknownIDThrowsItemNotFound() async throws {
        let env = try makeEnv()
        let service = env.makeService(backend: MockBackend())
        do {
            _ = try await service.enqueue(ids: ["NOPE000000000"])
            fail("expected itemNotFound")
        } catch {
            expectEqual(error as? TaggingError, .itemNotFound("NOPE000000000"))
        }
    }

    // MARK: M2 生产退避默认

    func testInitDefaultMaxBackoffIsProduction30s() async throws {
        let env = try makeEnv()
        let service = TaggingService(
            store: env.store, index: env.index, organize: env.organize, backend: nil)
        expectEqual(service.maxBackoffSeconds, 30)
        expectEqual(
            TaggingService.productionMaxBackoffSeconds, 30,
            "test-only 0.01s default must not leak into production")
    }

    func testBackoffDelayGrowsExponentiallyCappedAtMax() {
        expectEqual(TaggingService.backoffDelay(attempt: 1, maxSeconds: 30), 1)
        expectEqual(TaggingService.backoffDelay(attempt: 2, maxSeconds: 30), 2)
        expectEqual(TaggingService.backoffDelay(attempt: 3, maxSeconds: 30), 4)
        expectEqual(
            TaggingService.backoffDelay(attempt: 10, maxSeconds: 30), 30,
            "exponential growth capped at max")
    }

    // MARK: M1 无 key / notConfigured → skipped(no-backend) 零重试

    func testNotConfiguredBackendMarksSkippedWithoutRetry() async throws {
        let env = try makeEnv()
        try env.addItem(id: "ID00000000001")
        try env.addItem(id: "ID00000000002")
        let backend = MockBackend(script: [
            .notConfigured, .notConfigured, .notConfigured, .notConfigured,
        ])
        let service = env.makeService(backend: backend)

        let progress = try await service.enqueue(
            ids: ["ID00000000001", "ID00000000002"])

        expectEqual(progress.skippedCount, 2, "both items skipped")
        expectEqual(progress.failedCount, 0)
        expectEqual(progress.doneCount, 0)
        let calls = backend.callCount
        expectEqual(calls, 2, "zero retry: one call per item")
        for id in ["ID00000000001", "ID00000000002"] {
            let ai = try env.store.readInspireMeta(id: id).ai
            expectEqual(ai?.status, .skipped)
            expectEqual(ai?.error, "no-backend")
        }
    }

    // MARK: M6 并发 enqueue 串行化

    func testConcurrentEnqueuesDoNotInterleave() async throws {
        let env = try makeEnv()
        let ids = [
            "ID0000000000A", "ID0000000000B",
            "ID0000000000C", "ID0000000000D",
        ]
        for id in ids { try env.addItem(id: id) }
        // 慢后端：每次 analyze 睡 40ms，放大并发交错窗口。
        let backend = MockBackend(delaySeconds: 0.04)
        let service = env.makeService(backend: backend)

        async let first = service.enqueue(ids: ["ID0000000000A", "ID0000000000B"])
        async let second = service.enqueue(ids: ["ID0000000000C", "ID0000000000D"])
        _ = try await first
        _ = try await second

        let paths = backend.analyzedPaths
        expectEqual(paths.count, 4, "all four analyzed")
        // 批内连续：要么 AB 先 CD 后，要么 CD 先 AB 后；交错 = 未串行化。
        func batchOf(_ path: String) -> Int? {
            if path.hasSuffix("ID0000000000A.png") || path.hasSuffix("ID0000000000B.png") {
                return 0
            }
            if path.hasSuffix("ID0000000000C.png") || path.hasSuffix("ID0000000000D.png") {
                return 1
            }
            return nil
        }
        let batches = paths.compactMap(batchOf)
        expectEqual(batches.count, 4, "all paths map to known batches")
        let contiguous =
            batches == [0, 0, 1, 1] || batches == [1, 1, 0, 0]
        expect(contiguous, "batches must not interleave, got \(batches)")
    }

    // MARK: m2 无 backend 分支 id 校验与有 backend 一致

    func testUnknownIDThrowsItemNotFoundWithoutBackend() async throws {
        let env = try makeEnv()
        let service = env.makeService(backend: nil)
        do {
            _ = try await service.enqueue(ids: ["NOPE000000000"])
            fail("expected itemNotFound")
        } catch {
            expectEqual(error as? TaggingError, .itemNotFound("NOPE000000000"))
        }
    }

    // MARK: M3 残余 m4 — 库关闭取消 in-flight 打标

    func testCancelAllStopsBatchBeforeNextItem() async throws {
        let env = try makeEnv()
        try env.addItem(id: "ID00000000001")
        try env.addItem(id: "ID00000000002")
        try env.addItem(id: "ID00000000003")
        let backend = MockBackend()
        let service = env.makeService(backend: backend)

        // 第 1 项完成后的进度回调里取消（模拟 closeLibrary）：
        // 第 2 项开始前的边界检查必须生效，剩余项不再分析、不写状态。
        let progress = try await service.enqueue(
            ids: ["ID00000000001", "ID00000000002", "ID00000000003"])
        { snapshot in
            if snapshot.doneCount >= 1 { service.cancelAll() }
        }

        expectEqual(progress.totalCount, 3)
        expectEqual(progress.doneCount, 1, "only first item processed after cancel")
        expectEqual(backend.callCount, 1, "backend not called for remaining items")
        expectEqual(
            try env.store.readInspireMeta(id: "ID00000000002").ai, nil,
            "cancelled item untouched")
        expectEqual(
            try env.store.readInspireMeta(id: "ID00000000003").ai, nil,
            "cancelled item untouched")
    }

    /// M4 C2：analyze 跨 await 期间 cancelAll → persist 写库前的复查生效，
    /// 结果不落 done（只留 running 状态），进度不计 done。
    func testCancelDuringAnalyzeSkipsPersistWrite() async throws {
        let env = try makeEnv()
        try env.addItem(id: "ID00000000001")
        let backend = MockBackend(delaySeconds: 0.3)
        let service = env.makeService(backend: backend)

        let task = Task {
            try await service.enqueue(ids: ["ID00000000001"], force: true)
        }
        // 等 analyze 已开始（running 已写、persist 尚未写）再取消。
        var polls = 0
        while backend.callCount == 0 && polls < 100 {
            try await Task.sleep(nanoseconds: 20_000_000)
            polls += 1
        }
        expectEqual(backend.callCount, 1, "analyze must have started")
        service.cancelAll()
        let progress = try await task.value

        expectEqual(progress.doneCount, 0, "persist skipped after cancel")
        expectEqual(progress.failedCount, 0)
        let ai = try env.store.readInspireMeta(id: "ID00000000001").ai
        expectEqual(
            ai?.status, .running,
            "only the pre-analyze running status written; persist never happened")
    }

    // MARK: M4.5 S2.1 — 四维全空 → skipped（有内容才 persist+done）

    func testEmptyAnalysisMarksSkippedWithoutPersistingContent() async throws {
        let env = try makeEnv()
        try env.addItem(id: "ID00000000001")
        let backend = MockBackend(script: [
            .analysis(AIAnalysis(backend: "mock", status: .done)),
        ])
        let service = env.makeService(backend: backend)

        let progress = try await service.enqueue(ids: ["ID00000000001"])

        expectEqual(progress.doneCount, 0, "empty result is not done")
        expectEqual(progress.skippedCount, 1)
        expectEqual(progress.failedCount, 0)
        let ai = try env.store.readInspireMeta(id: "ID00000000001").ai
        expectEqual(ai?.status, .skipped)
        expectEqual(ai?.error, "empty-result")
        expectEqual(
            try env.store.readItemMetadata(id: "ID00000000001").tags.isEmpty, true,
            "no tags mirrored from empty analysis")
    }

    func testPartialContentPersistsDoneWithTags() async throws {
        let env = try makeEnv()
        try env.addItem(id: "ID00000000001")
        // 只有 holiday 维度、objects/style/fonts 全空：任一非空即 done。
        let backend = MockBackend(script: [
            .analysis(AIAnalysis(
                backend: "mock", status: .done,
                holiday: AIHoliday(isHoliday: true, name: "春节", evidence: []))),
        ])
        let service = env.makeService(backend: backend)

        let progress = try await service.enqueue(ids: ["ID00000000001"])

        expectEqual(progress.doneCount, 1)
        expectEqual(
            try env.store.readInspireMeta(id: "ID00000000001").ai?.status, .done)
        let tags = try env.store.readItemMetadata(id: "ID00000000001").tags
        expect(tags.contains("春节"), "holiday name mirrored")
    }

    // MARK: M4.5 S2.5 — 本地并发 2 + 首图预热

    /// 本地 primary 批量并发 2：4 项 × 0.15s，串行需 ≥0.6s，并发 2 峰值应达 2。
    func testLocalBatchConcurrencyTwoOverlapsAnalyzes() async throws {
        let env = try makeEnv()
        for i in 1...4 { try env.addItem(id: "ID0000000000\(i)") }
        let backend = MockBackend(delaySeconds: 0.15, batchConcurrency: 2)
        let service = env.makeService(backend: backend)

        let progress = try await service.enqueue(
            ids: ["ID00000000001", "ID00000000002", "ID00000000003", "ID00000000004"])

        expectEqual(progress.doneCount, 4)
        let peak = backend.maxConcurrentAnalyzes
        expect(peak >= 2, "local batch must overlap, peak=\(peak)")
        expect(peak <= 2, "concurrency capped at 2, peak=\(peak)")
        expectEqual(backend.warmupCount, 1, "session warmed once before first image")
    }

    /// API 模式（batchConcurrency=1）保持串行：峰值并发必须为 1。
    func testApiModeBatchStaysSerial() async throws {
        let env = try makeEnv()
        for i in 1...3 { try env.addItem(id: "ID0000000000\(i)") }
        let backend = MockBackend(delaySeconds: 0.05, batchConcurrency: 1)
        let service = env.makeService(backend: backend)

        let progress = try await service.enqueue(
            ids: ["ID00000000001", "ID00000000002", "ID00000000003"])

        expectEqual(progress.doneCount, 3)
        expectEqual(
            backend.maxConcurrentAnalyzes, 1, "API mode must stay serial")
        expectEqual(backend.warmupCount, 1)
    }

    /// LocalTaggerBackend 合同：并发度 2；warmup 建 session 且 analyze 复用。
    func testLocalTaggerWarmupBuildsSessionOnce() async throws {
        let dir = try TestSupport.tempDir("warmup")
        defer { try? FileManager.default.removeItem(at: dir) }
        let modelURL = dir.appendingPathComponent("model.onnx")
        try Data("fake".utf8).write(to: modelURL)
        let image = try TestSupport.makePNG(
            at: dir.appendingPathComponent("probe.png"),
            width: 8, height: 8, r: 10, g: 20, b: 30)
        let counter = WarmupCounter()
        let tagger = LocalTaggerBackend(
            modelURL: modelURL, labels: ["cat"], inputSize: 8,
            sessionProvider: { _ in
                counter.increment()
                return WarmupSession()
            })

        expectEqual(tagger.batchConcurrency, 4, "local ONNX batch width")
        await tagger.warmup()
        _ = try await tagger.analyze(imageURL: image)
        expectEqual(counter.count, 1, "warmup builds; analyze reuses cached session")
    }
}

private final class WarmupCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var _count = 0
    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return _count
    }
    func increment() {
        lock.lock()
        _count += 1
        lock.unlock()
    }
}

private struct WarmupSession: OnnxInferring {
    func run(input: [Float], shape: [Int]) throws -> [Float] {
        [0.9]
    }
}
