import Foundation
import TestKit

@testable import InspireCore

// MARK: - 测试替身

/// 固定抛错的后端（notInstalled / runtimeUnavailable 回落语义）。
private final class ErrorBackend: AIVisionBackend, @unchecked Sendable {
    let backendID: String
    private let error: Error
    private let lock = NSLock()
    private var _callCount = 0

    var callCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _callCount
    }

    init(backendID: String, error: Error) {
        self.backendID = backendID
        self.error = error
    }

    private func bumpCallCount() {
        lock.lock()
        _callCount += 1
        lock.unlock()
    }

    func analyze(imageURL: URL) async throws -> AIAnalysis {
        bumpCallCount()
        throw error
    }
}

// MARK: - CompositeBackendTests（S2.4）

struct CompositeBackendTests {
    private func analysis(
        backend: String,
        objects: [String] = [],
        style: [String]? = nil,
        holiday: AIHoliday? = nil,
        fonts: [String] = []
    ) -> AIAnalysis {
        AIAnalysis(
            backend: backend, status: .done,
            objects: objects.map { AIObject(label: $0, confidence: 0.9) },
            style: style.map { AIStyle(labels: $0) },
            holiday: holiday,
            fonts: fonts.map { AIFont(name: $0, confidence: 0.8) })
    }

    private func makeImage() throws -> URL {
        let dir = try TestSupport.tempDir()
        return try TestSupport.makePNG(
            at: dir.appendingPathComponent("img.png"),
            width: 8, height: 8, r: 200, g: 100, b: 50)
    }

    func testMergePrefersPrimaryDimensionsAndFillsMissingFromFallback() async throws {
        let image = try makeImage()
        let primary = MockBackend(script: [
            .analysis(analysis(
                backend: "local-tagger", objects: ["cat"],
                style: ["anime"]))
        ])
        let fallback = MockBackend(defaultAnalysis: analysis(
            backend: "mimo-v2.6-flash", objects: ["dog"],
            style: ["photo"],
            holiday: AIHoliday(isHoliday: true, name: "Christmas", evidence: ["tree"]),
            fonts: ["Helvetica"]))
        let composite = CompositeBackend(primary: primary, fallback: fallback)

        let merged = try await composite.analyze(imageURL: image)

        expectEqual(merged.backend, "composite")
        // primary 维度优先。
        expectEqual(merged.objects.map(\.label), ["cat"])
        expectEqual(merged.style?.labels, ["anime"])
        // 缺失维度取 fallback。
        expectEqual(merged.holiday?.name, "Christmas")
        expectEqual(merged.fonts.map(\.name), ["Helvetica"])
        expectEqual(fallback.callCount, 1)
        expectEqual(primary.callCount, 1)
    }

    func testPrimaryCompleteSkipsFallback() async throws {
        let image = try makeImage()
        let primary = MockBackend(script: [
            .analysis(analysis(
                backend: "local-tagger", objects: ["cat"],
                style: ["anime"],
                holiday: AIHoliday(isHoliday: false),
                fonts: ["PingFang"]))
        ])
        let fallback = MockBackend(defaultAnalysis: analysis(
            backend: "mimo-v2.6-flash", objects: ["dog"]))
        let composite = CompositeBackend(primary: primary, fallback: fallback)

        let merged = try await composite.analyze(imageURL: image)

        expectEqual(merged.backend, "composite")
        expectEqual(merged.objects.map(\.label), ["cat"])
        expectEqual(merged.holiday?.isHoliday, false)
        expectEqual(fallback.callCount, 0, "complete primary must not call fallback")
    }

    func testPrimaryNilBehavesAsPureFallback() async throws {
        let image = try makeImage()
        let fallback = MockBackend(defaultAnalysis: analysis(
            backend: "mimo-v2.6-flash", objects: ["dog"]))
        let composite = CompositeBackend(primary: nil, fallback: fallback)

        let result = try await composite.analyze(imageURL: image)

        // 纯 fallback：结果与字段原样（backend 不改写）。
        expectEqual(result.backend, "mimo-v2.6-flash")
        expectEqual(result.objects.map(\.label), ["dog"])
        expectEqual(fallback.callCount, 1)
    }

    func testPrimaryNotInstalledFallsBackToAPI() async throws {
        let image = try makeImage()
        let primary = ErrorBackend(
            backendID: "local-tagger",
            error: ModelBundleError.notInstalled(id: "local-tagger", path: "/models/x.onnx"))
        let fallback = MockBackend(defaultAnalysis: analysis(
            backend: "mimo-v2.6-flash", objects: ["dog"]))
        let composite = CompositeBackend(primary: primary, fallback: fallback)

        let result = try await composite.analyze(imageURL: image)

        expectEqual(result.backend, "composite")
        expectEqual(result.objects.map(\.label), ["dog"])
        expectEqual(primary.callCount, 1)
        expectEqual(fallback.callCount, 1)
    }

    func testPrimaryRuntimeUnavailableFallsBackToAPI() async throws {
        let image = try makeImage()
        let primary = ErrorBackend(
            backendID: "local-tagger",
            error: OnnxRuntimeError.runtimeUnavailable("INSPIRE_ONNX_DISABLED"))
        let fallback = MockBackend(defaultAnalysis: analysis(
            backend: "mimo-v2.6-flash", objects: ["dog"]))
        let composite = CompositeBackend(primary: primary, fallback: fallback)

        let result = try await composite.analyze(imageURL: image)

        expectEqual(result.backend, "composite")
        expectEqual(result.objects.map(\.label), ["dog"])
        expectEqual(fallback.callCount, 1)
    }

    func testNoBackendsThrowsNoBackend() async throws {
        let image = try makeImage()
        let composite = CompositeBackend(primary: nil, fallback: nil)
        do {
            _ = try await composite.analyze(imageURL: image)
            fail("expected noBackend")
        } catch TaggingError.noBackend {
            // expected
        } catch {
            fail("wrong error: \(error)")
        }
    }

    // MARK: LocalTaggerBackend

    func testLocalTaggerMissingModelThrowsNotInstalled() async throws {
        let image = try makeImage()
        let missing = URL(fileURLWithPath: "/nonexistent/model.onnx")
        let tagger = LocalTaggerBackend(modelURL: missing, labels: ["cat", "dog"])
        do {
            _ = try await tagger.analyze(imageURL: image)
            fail("expected notInstalled")
        } catch let ModelBundleError.notInstalled(id, path) {
            expectEqual(id, LocalTaggerBackend.defaultModelID)
            expectEqual(path, missing.path)
        } catch {
            fail("wrong error: \(error)")
        }
    }

    // MARK: LocalTaggerBackend 工厂（模型 id / 标签解析 / 安装态）

    func testParseSelectedTagsSkipsHeaderAndKeepsNames() {
        let csv = """
            tag_id,name,category,count
            9999999,general,9,1589178
            1533772,uzuki_sayaka,4,607
            """
        expectEqual(
            LocalTaggerBackend.parseSelectedTags(csv),
            ["general", "uzuki_sayaka"])
        expectEqual(LocalTaggerBackend.parseSelectedTags(""), [])
    }

    func testInstalledBackendNilWhenManifestLacksTaggerEntry() {
        let root = URL(fileURLWithPath: "/tmp/inspire-no-tagger-\(UUID().uuidString)")
        let manager = ModelBundleManager(installRoot: root)
        _ = try? manager.loadManifest(from: Data("""
            {"models":[{"id":"pp-ocrv6-det-small","repo":"a/b","revision":"r",
            "license":"Apache-2.0","task":"ocr-det",
            "files":[{"path":"m.onnx","sha256":"\(String(repeating: "a", count: 64))","size":1}]}]}
            """.utf8))
        expect(
            LocalTaggerBackend.installedBackend(manager: manager) == nil,
            "no tagger entry → no backend")
    }

    func testInstalledBackendBuildsWhenVerifyOK() throws {
        let root = try TestSupport.tempDir()
        let modelBytes = Data("fake-onnx".utf8)
        let tagsBytes = Data("tag_id,name,category,count\n1,cat,0,10\n".utf8)
        let entry = ModelBundleEntry(
            id: LocalTaggerBackend.defaultModelID, repo: "SmilingWolf/x",
            revision: "rev",
            files: [
                ModelFileEntry(
                    path: "model.onnx", sha256: Integrity.sha256(of: modelBytes),
                    size: modelBytes.count),
                ModelFileEntry(
                    path: "selected_tags.csv", sha256: Integrity.sha256(of: tagsBytes),
                    size: tagsBytes.count),
            ],
            license: "Apache-2.0", task: "tagging")
        let manager = ModelBundleManager(installRoot: root)
        _ = try manager.loadManifest(
            from: try JSONEncoder().encode(ModelManifest(models: [entry])))
        let dir = manager.installationDirectory(for: entry.id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try modelBytes.write(to: dir.appendingPathComponent("model.onnx"))
        try tagsBytes.write(to: dir.appendingPathComponent("selected_tags.csv"))

        let backend = try unwrap(
            LocalTaggerBackend.installedBackend(manager: manager), "backend built")
        expectEqual(backend.modelID, LocalTaggerBackend.defaultModelID)
        expectEqual(backend.backendID, LocalTaggerBackend.defaultModelID)
        expectEqual(backend.labels, ["cat"])
        expectEqual(backend.inputSize, 448)
        // 标签文件被篡改 → verify 失败 → 不构造后端。
        try Data("tampered".utf8).write(
            to: dir.appendingPathComponent("selected_tags.csv"))
        expect(
            LocalTaggerBackend.installedBackend(manager: manager) == nil,
            "tampered tags → verify fails → no backend")
    }

    // M3b 残余④：verify 通过但标签不可解析 → labelsCorrupt，必须与 notInstalled 区分。
    func testInspectInstalledDistinguishesLabelsCorruptFromNotInstalled() throws {
        let root = try TestSupport.tempDir()
        let modelBytes = Data("fake-onnx".utf8)
        // 哈希与清单一致（verify ok）但内容解析不出标签 → labelsCorrupt。
        let garbageLabels = Data("no-numeric-rows\njust-text\n".utf8)
        let entry = ModelBundleEntry(
            id: LocalTaggerBackend.defaultModelID, repo: "SmilingWolf/x",
            revision: "rev",
            files: [
                ModelFileEntry(
                    path: "model.onnx", sha256: Integrity.sha256(of: modelBytes),
                    size: modelBytes.count),
                ModelFileEntry(
                    path: "selected_tags.csv", sha256: Integrity.sha256(of: garbageLabels),
                    size: garbageLabels.count),
            ],
            license: "Apache-2.0", task: "tagging")
        let manager = ModelBundleManager(installRoot: root)
        _ = try manager.loadManifest(
            from: try JSONEncoder().encode(ModelManifest(models: [entry])))
        let dir = manager.installationDirectory(for: entry.id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try modelBytes.write(to: dir.appendingPathComponent("model.onnx"))
        try garbageLabels.write(to: dir.appendingPathComponent("selected_tags.csv"))

        switch LocalTaggerBackend.inspectInstalled(manager: manager) {
        case .labelsCorrupt(let detail):
            expectFalse(detail.isEmpty)
        case .ready:
            fail("expected labelsCorrupt, got ready")
        case .notInstalled:
            fail("expected labelsCorrupt, got notInstalled")
        }
        // 旧 API 语义不变：非 ready 一律 nil（回落 API）。
        expect(LocalTaggerBackend.installedBackend(manager: manager) == nil)

        // 模型文件缺失 → verify 失败 → notInstalled（另一态，非 labelsCorrupt）。
        try FileManager.default.removeItem(at: dir.appendingPathComponent("model.onnx"))
        switch LocalTaggerBackend.inspectInstalled(manager: manager) {
        case .notInstalled:
            break
        case .ready:
            fail("expected notInstalled, got ready")
        case .labelsCorrupt:
            fail("expected notInstalled, got labelsCorrupt")
        }
    }

    // MARK: 输入布局接线（JAX 系 NHWC）

    private final class ShapeRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var _shapes: [[Int]] = []
        var shapes: [[Int]] {
            lock.lock()
            defer { lock.unlock() }
            return _shapes
        }
        func record(_ shape: [Int]) {
            lock.lock()
            _shapes.append(shape)
            lock.unlock()
        }
    }

    private struct FakeSession: OnnxInferring {
        let recorder: ShapeRecorder
        let outputCount: Int
        func run(input: [Float], shape: [Int]) throws -> [Float] {
            recorder.record(shape)
            return [Float](repeating: 0.2, count: outputCount)
        }
    }

    func testLocalTaggerNhwcFeedsJAXLayout() async throws {
        let dir = try TestSupport.tempDir()
        let modelURL = dir.appendingPathComponent("model.onnx")
        try Data("fake".utf8).write(to: modelURL)
        let image = try makeImage()
        let recorder = ShapeRecorder()
        let tagger = LocalTaggerBackend(
            modelURL: modelURL, labels: ["cat", "dog"], inputSize: 8, layout: .nhwc,
            sessionProvider: { _ in
                FakeSession(recorder: recorder, outputCount: 2)
            })

        let analysis = try await tagger.analyze(imageURL: image)

        expectEqual(recorder.shapes, [[1, 8, 8, 3]], "NHWC shape for JAX export")
        expectEqual(analysis.backend, LocalTaggerBackend.defaultModelID)
        expectEqual(analysis.status, .done)
        expect(!analysis.objects.isEmpty, "labels scored")
    }

    func testLocalTaggerDefaultLayoutStaysNCHW() async throws {
        let dir = try TestSupport.tempDir()
        let modelURL = dir.appendingPathComponent("model.onnx")
        try Data("fake".utf8).write(to: modelURL)
        let image = try makeImage()
        let recorder = ShapeRecorder()
        let tagger = LocalTaggerBackend(
            modelURL: modelURL, labels: ["cat"], inputSize: 8,
            sessionProvider: { _ in FakeSession(recorder: recorder, outputCount: 1) })

        _ = try await tagger.analyze(imageURL: image)

        expectEqual(recorder.shapes, [[1, 3, 8, 8]], "default stays NCHW")
    }

    // MARK: TaggingService 语义回落

    private struct Env {
        let store: LibraryStore
        let index: IndexStore
        let organize: OrganizeService

        func makeService(backend: (any AIVisionBackend)?) -> TaggingService {
            TaggingService(
                store: store, index: index, organize: organize, backend: backend,
                retryLimit: 2, maxBackoffSeconds: 0.001,
                sleep: { _ in })
        }

        func addItem(id: String, image: URL) throws {
            let meta = ItemMetadata(
                id: id, name: id, size: 1, btime: 1, mtime: 1, ext: "png")
            try store.addItem(meta, ext: InspireMeta(sha256: "hash-\(id)"))
            try index.upsert(meta: meta, inspire: InspireMeta(sha256: "hash-\(id)"))
            let dir = store.itemDirURL(id: id)
            try FileManager.default.copyItem(
                at: image, to: dir.appendingPathComponent("\(id).png"))
        }
    }

    private func makeEnv() throws -> Env {
        let root = try TestSupport.tempDir()
        let store = try LibraryStore.create(at: root.appendingPathComponent("lib.library"))
        let index = try IndexStore(path: root.appendingPathComponent("index.sqlite"))
        return Env(
            store: store, index: index,
            organize: OrganizeService(store: store, index: index))
    }

    func testTaggingServiceSkipsWhenLocalModelNotInstalled() async throws {
        let env = try makeEnv()
        let image = try makeImage()
        try env.addItem(id: "ID00000000001", image: image)
        let tagger = LocalTaggerBackend(
            modelURL: URL(fileURLWithPath: "/nonexistent/model.onnx"),
            labels: ["cat"])
        let service = env.makeService(backend: tagger)

        let progress = try await service.enqueue(ids: ["ID00000000001"])

        expectEqual(progress.doneCount, 0)
        expectEqual(progress.failedCount, 0, "notInstalled must not fail")
        expectEqual(progress.skippedCount, 1, "offline/no-model semantic is skipped")
        let ai = try env.store.readInspireMeta(id: "ID00000000001").ai
        expectEqual(ai?.status, .skipped)
        expectEqual(ai?.error, "local-model-not-installed")
    }

    func testTaggingServiceCompositeWithMissingModelFallsBackToMock() async throws {
        let env = try makeEnv()
        let image = try makeImage()
        try env.addItem(id: "ID00000000001", image: image)
        let tagger = LocalTaggerBackend(
            modelURL: URL(fileURLWithPath: "/nonexistent/model.onnx"),
            labels: ["cat"])
        let fallback = MockBackend(defaultAnalysis: AIAnalysis(
            backend: "mimo-v2.6-flash", status: .done,
            objects: [AIObject(label: "dog", confidence: 0.9)]))
        let composite = CompositeBackend(primary: tagger, fallback: fallback)
        let service = env.makeService(backend: composite)

        let progress = try await service.enqueue(ids: ["ID00000000001"])

        expectEqual(progress.doneCount, 1)
        expectEqual(progress.failedCount, 0)
        expectEqual(fallback.callCount, 1)
        let ai = try env.store.readInspireMeta(id: "ID00000000001").ai
        expectEqual(ai?.status, .done)
        expectEqual(ai?.backend, "composite")
        expectEqual(ai?.objects.map(\.label), ["dog"])
    }

    // MARK: S2.1 无 key：fallback notConfigured 吞错，本地 objects 不丢

    func testFallbackNotConfiguredSwallowedKeepsPrimaryObjects() async throws {
        let image = try makeImage()
        let primary = MockBackend(script: [
            .analysis(analysis(backend: "local-tagger", objects: ["cat"]))
        ])
        let fallback = MockBackend(script: [.notConfigured])
        let composite = CompositeBackend(primary: primary, fallback: fallback)

        let result = try await composite.analyze(imageURL: image)

        expectEqual(result.objects.map(\.label), ["cat"], "primary objects kept")
        expectEqual(result.backend, "composite")
        expectEqual(fallback.callCount, 1, "fallback attempted once")
    }

    /// 端到端无 key 语义：本地 primary 有 objects + fallback 抛 notConfigured
    /// → 整体 done、objects 落库、tags 镜像。
    func testNoKeyCompositeTagsDoneWithMirroredTags() async throws {
        let env = try makeEnv()
        let image = try makeImage()
        try env.addItem(id: "ID00000000001", image: image)
        let primary = MockBackend(script: [
            .analysis(analysis(backend: "local-tagger", objects: ["灯笼"]))
        ])
        let fallback = MockBackend(script: [.notConfigured, .notConfigured])
        let composite = CompositeBackend(primary: primary, fallback: fallback)
        let service = env.makeService(backend: composite)

        let progress = try await service.enqueue(ids: ["ID00000000001"])

        expectEqual(progress.doneCount, 1, "no-key must not skip local results")
        expectEqual(progress.skippedCount, 0)
        expectEqual(progress.failedCount, 0)
        let ai = try env.store.readInspireMeta(id: "ID00000000001").ai
        expectEqual(ai?.status, .done)
        expectEqual(ai?.objects.map(\.label), ["灯笼"])
        let tags = try env.store.readItemMetadata(id: "ID00000000001").tags
        expect(tags.contains("灯笼"), "tags mirror objects")
    }
}
