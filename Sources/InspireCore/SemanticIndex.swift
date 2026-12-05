import Foundation

// MARK: - 语义检索（v0.3.1 S4.1 以图搜图）

public enum SemanticIndexError: Error, Equatable, CustomStringConvertible {
    /// 目标素材尚无向量：先跑 `SemanticIndex.indexMissing`。
    case notIndexed(id: String)
    case invalidLimit(Int)

    public var description: String {
        switch self {
        case .notIndexed(let id): "No embedding for \(id); run indexMissing first"
        case .invalidLimit(let limit): "limit must be > 0, got \(limit)"
        }
    }
}

/// 相似查询状态：`matches` 为空时调用方靠它区分「还没索引」与「索引里没有可比项」，
/// 而不是把空数组当成功。
public enum SemanticSearchStatus: Equatable, Sendable {
    case ok
    case notIndexed
    /// 没有达到阈值的同维邻居；`staleDimension` = 维度不符（换过模型）被跳过的向量数，
    /// 非 0 说明旧向量需重算。
    case noMatch(staleDimension: Int)
}

public struct SemanticMatch: Equatable, Sendable {
    public var id: String
    public var score: Double

    public init(id: String, score: Double) {
        self.id = id
        self.score = score
    }
}

public struct SimilarityResult: Equatable, Sendable {
    public var status: SemanticSearchStatus
    public var matches: [SemanticMatch]

    public init(status: SemanticSearchStatus, matches: [SemanticMatch]) {
        self.status = status
        self.matches = matches
    }
}

public struct SemanticIndexProgress: Equatable, Sendable {
    public var totalCount: Int
    public var doneCount: Int
    public var failedCount: Int

    public init(totalCount: Int, doneCount: Int = 0, failedCount: Int = 0) {
        self.totalCount = totalCount
        self.doneCount = doneCount
        self.failedCount = failedCount
    }
}

/// 以图搜图的编排层：补算向量（`indexMissing`）与余弦近邻（`similar`）。
/// 全部向量只是索引缓存，删掉 `index.sqlite` 重跑即可恢复。
public enum SemanticIndex {
    public typealias ProgressHandler = @Sendable (SemanticIndexProgress) -> Void

    /// 为缺向量的素材补算 embedding 并落库，返回本次写库条数。
    /// `limit` 限流（nil = 全部缺向量素材）；每个素材前检查 `Task.isCancelled`。
    /// 单张失败（原件缺失/解码失败/模型未装）计入 failedCount 并落日志，批次继续；
    /// 写库失败仍向上抛（索引损坏不该被当「某张图失败」）。
    @discardableResult
    public static func indexMissing(
        ids: [String], store: LibraryStore, index: IndexStore, embedder: VisionEmbedder,
        limit: Int? = nil, onProgress: ProgressHandler? = nil
    ) async throws -> Int {
        if let limit, limit < 0 { throw SemanticIndexError.invalidLimit(limit) }
        let missing = try index.missingEmbeddingIDs(candidateIDs: ids)
        var targets = missing
        // 模型换代：向量由旧模型产出时维度/语义都不可比，必须全量重算。
        // 判据是模型文件指纹（大小），不靠探针——探针会白白重算一张已索引的图，
        // 还会破坏「已索引即跳过」的语义。
        let fingerprint = Self.modelFingerprint(embedder.modelURL)
        let recorded = try index.metaValue(forKey: Self.fingerprintKey)
        // 只在「记录过指纹且与当前模型不同」时重算：新库没有历史向量可言，
        // 首次跑完记录指纹，之后就靠它判断换代。
        if let fingerprint, let recorded, recorded != fingerprint {
            let stale = try index.embeddingDimensions().keys.filter { id in
                ids.contains(id)
            }
            targets = (missing + stale).uniqued()
        }
        targets = limit.map { Array(targets.prefix($0)) } ?? targets
        guard !targets.isEmpty else { return 0 }

        var progress = SemanticIndexProgress(totalCount: targets.count)
        onProgress?(progress)
        var indexed = 0
        for id in targets {
            try Task.checkCancellation()
            if let vector = embedOne(id: id, store: store, embedder: embedder) {
                try index.upsertEmbedding(id: id, vector: vector)
                indexed += 1
                progress.doneCount += 1
            } else {
                progress.failedCount += 1
            }
            onProgress?(progress)
        }
        if let fingerprint {
            try index.setMetaValue(fingerprint, forKey: Self.fingerprintKey)
        }
        return indexed
    }

    /// 模型指纹：文件大小即可——换模型/换量化版本必然变，且不用读 370MB。
    static func modelFingerprint(_ url: URL) -> String? {
        guard
            let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
            let size = attrs[.size] as? Int64, size > 0
        else { return nil }
        return String(size)
    }

    static let fingerprintKey = "embedding.modelFingerprint"

    /// 与 `id` 最相似的素材（余弦降序，排除自身，只比同维向量）。
    /// 目标无向量抛 `notIndexed`；没有可比项时返回空数组（原因见 `similarity`）。
    public static func similar(
        to id: String, store: LibraryStore, index: IndexStore,
        limit: Int = 20, threshold: Double = 0
    ) throws -> [(id: String, score: Double)] {
        let result = try similarity(
            to: id, store: store, index: index, limit: limit, threshold: threshold)
        if case .notIndexed = result.status {
            throw SemanticIndexError.notIndexed(id: id)
        }
        return result.matches.map { (id: $0.id, score: $0.score) }
    }

    /// 相似查询 + 明确状态（不静默吞掉「没索引」「没可比项」）。
    public static func similarity(
        to id: String, store: LibraryStore, index: IndexStore,
        limit: Int = 20, threshold: Double = 0
    ) throws -> SimilarityResult {
        guard limit > 0 else { throw SemanticIndexError.invalidLimit(limit) }
        guard store.itemExists(id: id) else { throw LibraryError.itemNotFound(id) }
        guard let target = try index.embedding(id: id) else {
            return SimilarityResult(status: .notIndexed, matches: [])
        }
        let activeIDs = try index.activeIDs()
        var staleDimension = 0
        var scored: [SemanticMatch] = []
        for row in try index.allEmbeddings() where row.id != id {
            // 软删素材的向量可能还在索引里（rebuild 不清 embeddings）。
            guard activeIDs.contains(row.id) else { continue }
            guard row.vector.count == target.count else {
                staleDimension += 1
                continue
            }
            let score = dot(target, row.vector)
            guard score >= threshold else { continue }
            scored.append(SemanticMatch(id: row.id, score: score))
        }
        scored.sort { $0.score == $1.score ? $0.id < $1.id : $0.score > $1.score }
        let matches = Array(scored.prefix(limit))
        return SimilarityResult(
            status: matches.isEmpty
                ? .noMatch(staleDimension: staleDimension) : .ok,
            matches: matches)
    }

    /// 单张向量：失败只落日志并返回 nil（批次继续），由调用方计入 failedCount。
    private static func embedOne(
        id: String, store: LibraryStore, embedder: VisionEmbedder
    ) -> [Float]? {
        do {
            let url = try store.originalFileURL(id: id)
            return try embedder.embed(imageURL: url)
        } catch {
            NSLog("semantic: embedding failed for \(id): \(error)")
            return nil
        }
    }

    /// 已归一化向量：点积即余弦。
    private static func dot(_ lhs: [Float], _ rhs: [Float]) -> Double {
        var sum = 0.0
        for i in 0..<lhs.count {
            sum += Double(lhs[i]) * Double(rhs[i])
        }
        return sum
    }
}

extension Array where Element: Hashable {
    /// 保序去重：同一 id 可能同时来自「缺项」与「陈旧」两份清单。
    fileprivate func uniqued() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}
