import Foundation
import TestKit

@testable import InspireCore

// MARK: - 以图搜图（v0.3.1 S4.1）：假 session，不下载真模型

struct SemanticIndexTests {
    /// 假视觉塔：校验喂进去的就是 224² NCHW（预处理接线错会在这里暴露），
    /// 输出按给定形状返回，维度由被测代码从形状读取。
    private struct FakeVisionSession: OnnxShapedInferring {
        let values: [Float]
        let outputShape: [Int]

        func runShaped(input: [Float], shape: [Int], outputName: String?) throws
            -> (values: [Float], shape: [Int])
        {
            guard shape == [1, 3, 224, 224], input.count == 3 * 224 * 224 else {
                throw VisionEmbedderError.unexpectedOutputShape(
                    "input \(shape) with \(input.count) floats")
            }
            return (values, outputShape)
        }
    }

    private final class ProgressBox: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [SemanticIndexProgress] = []

        var all: [SemanticIndexProgress] {
            lock.lock()
            defer { lock.unlock() }
            return items
        }

        var last: SemanticIndexProgress? {
            lock.lock()
            defer { lock.unlock() }
            return items.last
        }

        func append(_ progress: SemanticIndexProgress) {
            lock.lock()
            items.append(progress)
            lock.unlock()
        }
    }

    // MARK: fixtures

    private func makeLibrary() throws -> (LibraryStore, IndexStore, URL) {
        let dir = try TestSupport.tempDir()
        let store = try LibraryStore.create(at: dir.appendingPathComponent("Semantic.library"))
        let index = try IndexStore(
            path: store.rootURL.appendingPathComponent("inspire/index.sqlite"))
        return (store, index, dir)
    }

    private func makeEmbedder(
        dir: URL, values: [Float], outputShape: [Int], isModelFileWritten: Bool = true
    ) throws -> VisionEmbedder {
        let modelURL = dir.appendingPathComponent("vision_model.onnx")
        if isModelFileWritten {
            try Data("fake-vision-tower".utf8).write(to: modelURL)
        }
        return VisionEmbedder(
            modelURL: modelURL,
            sessionProvider: { _ in FakeVisionSession(values: values, outputShape: outputShape) })
    }

    /// 建一个已登记素材（metadata.json + 索引行）；`withOriginal` 时补一张可解码的原图。
    private func addItem(
        _ store: LibraryStore, _ index: IndexStore, id: String, withOriginal: Bool = true
    ) throws {
        let name = "\(id).png"
        let meta = ItemMetadata(
            id: id, name: name, size: 64, btime: 0, mtime: 0, ext: "png")
        let inspire = InspireMeta(sha256: "sha-\(id)")
        try store.addItem(meta, ext: inspire)
        try index.upsert(meta: meta, inspire: inspire)
        if withOriginal {
            try TestSupport.makePNG(
                at: store.itemDirURL(id: id).appendingPathComponent(name),
                width: 16, height: 16, r: 120, g: 40, b: 200)
        }
    }

    // MARK: embed

    /// [3, 4] → [0.6, 0.8]：维度来自输出形状 [1, 2]，且输入按 224² NCHW 喂入。
    func testEmbedNormalizesVectorToUnitLength() throws {
        let dir = try TestSupport.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let image = try TestSupport.makePNG(
            at: dir.appendingPathComponent("probe.png"), width: 40, height: 24,
            r: 10, g: 200, b: 30)
        let embedder = try makeEmbedder(dir: dir, values: [3, 4], outputShape: [1, 2])

        let vector = try embedder.embed(imageURL: image)

        expectEqual(vector.count, 2, "dim must come from output shape")
        expectLessThan(abs(vector[0] - 0.6), 1e-6, "3/5 must normalize to 0.6")
        expectLessThan(abs(vector[1] - 0.8), 1e-6, "4/5 must normalize to 0.8")
    }

    /// 模型文件不在 → ModelBundleError.notInstalled（不落到 sessionProvider 里）。
    func testEmbedThrowsNotInstalledWithoutModelFile() throws {
        let dir = try TestSupport.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let embedder = try makeEmbedder(
            dir: dir, values: [1, 0], outputShape: [1, 2], isModelFileWritten: false)

        expectThrows(
            try embedder.embed(imageURL: dir.appendingPathComponent("missing.png"))
        ) { error in
            guard case ModelBundleError.notInstalled(let id, _) = error else {
                return fail("expected notInstalled, got \(error)")
            }
            expectEqual(id, VisionEmbedder.defaultModelID)
        }
    }

    // MARK: embeddings 表

    func testUpsertEmbeddingReadsBackSameVector() throws {
        let (_, index, dir) = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: dir) }

        try index.upsertEmbedding(id: "A", vector: [0.6, -0.8, 1e-8])
        expectEqual(try index.embedding(id: "A"), [0.6, -0.8, 1e-8], "blob roundtrip")
        expectEqual(try index.allEmbeddings().count, 1)

        try index.upsertEmbedding(id: "A", vector: [1, 0])
        expectEqual(try index.embedding(id: "A"), [1, 0], "same id overwrites")
        expectEqual(try index.embedding(id: "missing"), nil)
        index.close()
    }

    func testMissingEmbeddingIDsSkipsIndexedAndDedupes() throws {
        let (_, index, dir) = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: dir) }
        try index.upsertEmbedding(id: "B", vector: [1, 0])

        let missing = try index.missingEmbeddingIDs(
            candidateIDs: ["A", "B", "A", "C", "B"])

        expectEqual(missing, ["A", "C"], "keeps candidate order, drops indexed and dupes")
        expectEqual(try index.missingEmbeddingIDs(candidateIDs: []), [], "empty input")
        index.close()
    }

    // MARK: indexMissing

    func testIndexMissingWritesOnlyMissingVectors() async throws {
        let (store, index, dir) = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: dir) }
        try addItem(store, index, id: "A")
        try addItem(store, index, id: "B")
        try index.upsertEmbedding(id: "B", vector: [1, 0])
        let embedder = try makeEmbedder(dir: dir, values: [4, 3], outputShape: [1, 2])
        let progress = ProgressBox()

        let written = try await SemanticIndex.indexMissing(
            ids: ["A", "B"], store: store, index: index, embedder: embedder,
            onProgress: { progress.append($0) })

        expectEqual(written, 1, "only the unindexed item is computed")
        let vector = try unwrap(try index.embedding(id: "A"), "A must be indexed")
        expectLessThan(abs(vector[0] - 0.8), 1e-6)
        expectLessThan(abs(vector[1] - 0.6), 1e-6)
        expectEqual(try index.embedding(id: "B"), [1, 0], "existing vector untouched")
        expectEqual(
            progress.last, SemanticIndexProgress(totalCount: 1, doneCount: 1),
            "progress reports one done item")
        let rerun = try await SemanticIndex.indexMissing(
            ids: ["A", "B"], store: store, index: index, embedder: embedder)
        expectEqual(rerun, 0, "second run has nothing missing")
        index.close()
    }

    /// 单张失败（原件缺失）只计数，不中断整批、不抛给调用方。
    func testIndexMissingCountsItemFailureWithoutAbortingBatch() async throws {
        let (store, index, dir) = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: dir) }
        try addItem(store, index, id: "broken", withOriginal: false)
        try addItem(store, index, id: "good")
        let embedder = try makeEmbedder(dir: dir, values: [1, 0], outputShape: [1, 2])
        let progress = ProgressBox()

        let written = try await SemanticIndex.indexMissing(
            ids: ["broken", "good"], store: store, index: index, embedder: embedder,
            onProgress: { progress.append($0) })

        expectEqual(written, 1, "the good item still gets indexed")
        expectEqual(progress.last?.failedCount, 1, "broken original is counted as failed")
        expectNotNil(try index.embedding(id: "good"))
        expectEqual(try index.embedding(id: "broken"), nil)
        index.close()
    }

    // MARK: similar

    private func indexQueryFixture() throws -> (LibraryStore, IndexStore, URL) {
        let (store, index, dir) = try makeLibrary()
        try addItem(store, index, id: "A", withOriginal: false)
        try addItem(store, index, id: "B", withOriginal: false)
        try addItem(store, index, id: "C", withOriginal: false)
        try addItem(store, index, id: "D", withOriginal: false)
        try index.upsertEmbedding(id: "A", vector: [1, 0])
        try index.upsertEmbedding(id: "B", vector: [0.8, 0.6])
        try index.upsertEmbedding(id: "C", vector: [0.6, 0.8])
        try index.upsertEmbedding(id: "D", vector: [0, 1])
        return (store, index, dir)
    }

    func testSimilarExcludesSelfAndSortsByScoreDescending() throws {
        let (store, index, dir) = try indexQueryFixture()
        defer { try? FileManager.default.removeItem(at: dir) }

        let matches = try SemanticIndex.similar(to: "A", store: store, index: index)

        expectEqual(matches.map { $0.id }, ["B", "C", "D"], "cosine descending, self excluded")
        expectLessThan(abs(matches[0].score - 0.8), 1e-6, "dot product is cosine")
        index.close()
    }

    func testSimilarAppliesThreshold() throws {
        let (store, index, dir) = try indexQueryFixture()
        defer { try? FileManager.default.removeItem(at: dir) }

        let matches = try SemanticIndex.similar(
            to: "A", store: store, index: index, threshold: 0.7)

        expectEqual(matches.map { $0.id }, ["B"], "only neighbours above 0.7")
        index.close()
    }

    /// 维度不符（换过模型）的向量不进结果，且状态里明确给出跳过条数。
    func testSimilarSkipsMismatchedDimensionVectors() throws {
        let (store, index, dir) = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: dir) }
        try addItem(store, index, id: "A", withOriginal: false)
        try addItem(store, index, id: "stale", withOriginal: false)
        try index.upsertEmbedding(id: "A", vector: [1, 0])
        try index.upsertEmbedding(id: "stale", vector: [1, 0, 0])

        let result = try SemanticIndex.similarity(to: "A", store: store, index: index)

        expectEqual(result.matches, [], "3-dim vector must not be compared with 2-dim target")
        expectEqual(result.status, .noMatch(staleDimension: 1), "skipped count is explicit")
        index.close()
    }

    /// 目标素材没向量：状态 `.notIndexed`，`similar` 抛错（都不静默返回空）。
    func testSimilarReportsNotIndexedTarget() throws {
        let (store, index, dir) = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: dir) }
        try addItem(store, index, id: "A", withOriginal: false)

        let result = try SemanticIndex.similarity(to: "A", store: store, index: index)
        expectEqual(result.status, .notIndexed, "unindexed target is reported, not hidden")
        expectThrows(try SemanticIndex.similar(to: "A", store: store, index: index)) { error in
            guard case SemanticIndexError.notIndexed(let id) = error else {
                return fail("expected notIndexed, got \(error)")
            }
            expectEqual(id, "A")
        }
        index.close()
    }

    /// 模型换代：模型指纹变化后旧向量必须重算（维度/语义都不可比）。
    func testIndexMissingRecomputesWhenModelFingerprintChanges() async throws {
        let (store, index, dir) = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: dir) }
        try addItem(store, index, id: "A")
        try addItem(store, index, id: "B")

        // 第一代模型（2 维）：建索引并记录指纹
        let old = try makeEmbedder(dir: dir, values: [3, 4], outputShape: [1, 2])
        _ = try await SemanticIndex.indexMissing(
            ids: ["A", "B"], store: store, index: index, embedder: old)
        let firstDims = try index.embeddingDimensions()
        expectEqual(firstDims["A"], 2)

        // 换模型：不同体积的模型文件 + 3 维输出
        let newModelURL = dir.appendingPathComponent("vision_model_v2.onnx")
        try Data("fake-vision-tower-v2-longer".utf8).write(to: newModelURL)
        let new = VisionEmbedder(
            modelURL: newModelURL,
            sessionProvider: { _ in
                FakeVisionSession(values: [1, 0, 0], outputShape: [1, 3])
            })
        let written = try await SemanticIndex.indexMissing(
            ids: ["A", "B"], store: store, index: index, embedder: new)

        expectEqual(written, 2, "换模型后两条都要重算")
        let dims = try index.embeddingDimensions()
        expectEqual(dims["A"], 3)
        expectEqual(dims["B"], 3)
        // 同模型再跑一次不应重复计算
        let again = try await SemanticIndex.indexMissing(
            ids: ["A", "B"], store: store, index: index, embedder: new)
        expectEqual(again, 0)
        index.close()
    }
}
