import Foundation
import TestKit

@testable import InspireCore

/// M3：导入 × 打标写段互斥（StoreWriteGate）。
struct StoreWriteGateTests {
    private struct Env {
        let store: LibraryStore
        let index: IndexStore
        let organize: OrganizeService
        let root: URL

        func makeCoordinator(writeGate: StoreWriteGate) -> ImportCoordinator {
            ImportCoordinator(
                importer: Importer(store: store, index: index),
                organize: organize,
                writeGate: writeGate)
        }

        func makeTagging(
            backend: (any AIVisionBackend)?, writeGate: StoreWriteGate
        ) -> TaggingService {
            TaggingService(
                store: store, index: index, organize: organize, backend: backend,
                retryLimit: 1, maxBackoffSeconds: 0.001, sleep: { _ in },
                writeGate: writeGate)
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

    private func png(_ env: Env, _ name: String, r: UInt8, g: UInt8, b: UInt8) throws
        -> URL
    {
        let url = env.root.appendingPathComponent(name)
        try TestSupport.makePNG(at: url, r: r, g: g, b: b)
        return url
    }

    /// 写段深度探针：enter/exit 记录并发重叠（depth > 1 = 交错）。
    private final class Probe: @unchecked Sendable {
        private let lock = NSLock()
        private var depth = 0
        private var maxDepth = 0
        private var enters = 0

        func enter() {
            lock.lock()
            depth += 1
            enters += 1
            if depth > maxDepth { maxDepth = depth }
            lock.unlock()
        }

        func exit() {
            lock.lock()
            depth -= 1
            lock.unlock()
        }

        var entersCount: Int {
            lock.lock()
            defer { lock.unlock() }
            return enters
        }

        var maxDepthSeen: Int {
            lock.lock()
            defer { lock.unlock() }
            return maxDepth
        }
    }

    private final class ReportBox: @unchecked Sendable {
        private let lock = NSLock()
        private var _report: ImportBatchReport?

        var report: ImportBatchReport? {
            lock.lock()
            defer { lock.unlock() }
            return _report
        }

        func set(_ r: ImportBatchReport) {
            lock.lock()
            defer { lock.unlock() }
            _report = r
        }
    }

    // MARK: 可重入

    func testNestedWithLockOnSameGateDoesNotDeadlock() {
        let gate = StoreWriteGate()
        let value = gate.withLock { gate.withLock { 42 } }
        expectEqual(value, 42, "recursive acquire must not deadlock")
    }

    // MARK: closeLibrary 排空语义（M4 C2）

    /// close 序列（drain → index.close）在持 gate 的写段结束前阻塞；释放后才真正关索引。
    func testCloseDrainBlocksUntilWriteGateReleased() throws {
        let env = try makeEnv()
        let gate = StoreWriteGate()
        // IndexStore 非 Sendable：经 Sendable 载体进后台闭包，复刻 closeLibrary 序列。
        final class Closer: @unchecked Sendable {
            let gate: StoreWriteGate
            let index: IndexStore
            init(gate: StoreWriteGate, index: IndexStore) {
                self.gate = gate
                self.index = index
            }
            func close() {
                gate.drain()
                index.close()
            }
        }
        final class Flag: @unchecked Sendable {
            private let lock = NSLock()
            private var v = false
            var value: Bool {
                lock.lock()
                defer { lock.unlock() }
                return v
            }
            func set() {
                lock.lock()
                v = true
                lock.unlock()
            }
        }
        let closer = Closer(gate: gate, index: env.index)
        let closed = Flag()
        let held = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let done = DispatchSemaphore(value: 0)

        DispatchQueue.global(qos: .userInitiated).async {
            gate.withLock {
                held.signal()
                if release.wait(timeout: .now() + 10) == .timedOut {
                    fail("write section never released within 10s")
                }
            }
        }
        switch held.wait(timeout: .now() + 5) {
        case .success: break
        case .timedOut: fail("write section never acquired the gate")
        }
        DispatchQueue.global(qos: .userInitiated).async {
            closer.close()
            closed.set()
            done.signal()
        }

        Thread.sleep(forTimeInterval: 0.2)
        expectFalse(closed.value, "close must block on drain while write section holds gate")
        expectEqual(try env.index.count(), 0, "index still open while gate held")

        release.signal()
        switch done.wait(timeout: .now() + 5) {
        case .success: break
        case .timedOut: fail("close did not proceed after gate release")
        }
        expect(closed.value, "close completes after gate release")
        // count() 对已关句柄静默返回 0，用会显式抛错的查询验证句柄确实关掉。
        expectThrows(
            try env.index.allItems(), "closed index rejects queries")
    }

    // MARK: 导入入口持锁

    func testImportRunBlocksWhileWriteGateHeld() throws {
        let env = try makeEnv()
        let gate = StoreWriteGate()
        let source = try png(env, "block.png", r: 1, g: 2, b: 3)
        let coordinator = env.makeCoordinator(writeGate: gate)
        let started = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        let box = ReportBox()

        DispatchQueue.global(qos: .userInitiated).async {
            started.signal()
            box.set(coordinator.run(sources: [source], category: nil))
            finished.signal()
        }

        gate.withLock {
            switch started.wait(timeout: .now() + 5) {
            case .success: break
            case .timedOut: fail("import background block never started")
            }
            Thread.sleep(forTimeInterval: 0.2)
            let blocked: Bool
            switch finished.wait(timeout: .now()) {
            case .timedOut: blocked = true
            case .success: blocked = false
            }
            expect(blocked, "import write section must block while gate held")
        }
        switch finished.wait(timeout: .now() + 10) {
        case .success: break
        case .timedOut: fail("import did not finish after gate release")
        }
        expectEqual(try unwrap(box.report).imported.count, 1)
    }

    // MARK: 打标入口持锁

    func testTaggingWriteBlocksWhileWriteGateHeld() async throws {
        let env = try makeEnv()
        try env.addItem(id: "ID00000000001")
        let gate = StoreWriteGate()
        let backend = MockBackend()
        let service = env.makeTagging(backend: backend, writeGate: gate)

        let task = Task {
            try await service.enqueue(ids: ["ID00000000001"], force: true)
        }
        gate.withLock {
            Thread.sleep(forTimeInterval: 0.3)
            // 写段首步是 writeStatus(.running)；被门挡住则 analyze 尚未发生。
            expectEqual(
                backend.callCount, 0,
                "tagging must block at writeStatus before analyze while gate held")
        }
        let progress = try await task.value
        expectEqual(progress.doneCount, 1)
        expectEqual(backend.callCount, 1)
        expectEqual(
            try env.store.readInspireMeta(id: "ID00000000001").ai?.status, .done)
    }

    // MARK: 并发导入 + 打标：写段不交错

    func testConcurrentImportAndTaggingWriteSectionsNeverInterleave() async throws {
        let env = try makeEnv()
        // 预导入素材走 shared 门，探针只覆盖下面的并发阶段。
        let pre = try png(env, "pre.png", r: 5, g: 6, b: 7)
        let preReport = env.makeCoordinator(writeGate: .shared)
            .run(sources: [pre], category: nil)
        let preID = try unwrap(preReport.imported.first)
        let folder = try env.organize.createFolder(name: "目标夹")

        let sources: [URL] = try (0..<12).map { i in
            try png(env, "batch\(i).png", r: UInt8(10 + i), g: 20, b: 30)
        }

        let probe = Probe()
        let gate = StoreWriteGate(
            probeEnter: { probe.enter() },
            probeExit: { probe.exit() })
        let coordinator = env.makeCoordinator(writeGate: gate)
        let backend = MockBackend(delaySeconds: 0.05)
        let tagging = env.makeTagging(backend: backend, writeGate: gate)

        let box = ReportBox()
        DispatchQueue.global(qos: .userInitiated).async {
            box.set(
                coordinator.run(
                    sources: sources,
                    category: ImportCategory(folderIDs: [folder.id], tags: ["t"])))
        }
        let progress = try await tagging.enqueue(ids: [preID], force: true)
        // async 上下文禁 DispatchSemaphore.wait：轮询等待导入完成（防死锁）。
        var polls = 0
        while box.report == nil && polls < 600 {
            try await Task.sleep(nanoseconds: 100_000_000)
            polls += 1
        }
        expect(box.report != nil, "import must finish (no deadlock)")

        expectEqual(progress.doneCount, 1, "tagging completes")
        let report = try unwrap(box.report)
        expectEqual(report.imported.count, 12, "import completes")
        expectEqual(report.appliedCategory?.folderIDs, [folder.id])
        expect(
            probe.entersCount >= 2,
            "both entries must acquire the gate, enters=\(probe.entersCount)")
        expectLessThanOrEqual(
            probe.maxDepthSeen, 1,
            "import/tagging write sections must never overlap")
    }
}
