import Foundation

/// 一组感知重复素材（spec v0.1.5 S2.2）。`ids` 按 btime 升序，`maxDistance` 是
/// 组内被判定为重复的候选对里的最大汉明距离（传递聚合后仍以边为准：
/// A-B=5、B-C=5 时 A-C 可能更远，但 6 才是这一组「敢说是同一张图」的证据强度）。
public struct DuplicateGroup: Equatable, Sendable {
    public var ids: [String]
    public var maxDistance: Int

    public init(ids: [String], maxDistance: Int) {
        self.ids = ids
        self.maxDistance = maxDistance
    }
}

/// 无法参与扫描的素材（不静默：调用方据此告知用户「这几张没算进去」）。
public struct DuplicateScanSkip: Equatable, Sendable {
    public var id: String
    public var name: String
    public var reason: String

    public init(id: String, name: String, reason: String) {
        self.id = id
        self.name = name
        self.reason = reason
    }
}

public struct DuplicateScanReport: Equatable, Sendable {
    public var groups: [DuplicateGroup]
    public var skipped: [DuplicateScanSkip]
    /// 参与扫描的素材数（非删除项），`total - skipped.count` 即真正算出哈希的条数。
    public var total: Int

    public init(groups: [DuplicateGroup], skipped: [DuplicateScanSkip], total: Int) {
        self.groups = groups
        self.skipped = skipped
        self.total = total
    }

    public var hashedCount: Int { total - skipped.count }
}

public enum DuplicateScanError: Error, Equatable, CustomStringConvertible {
    case cancelled
    case undecodable(id: String, details: [String])

    public var description: String {
        switch self {
        case .cancelled:
            "duplicate scan cancelled"
        case .undecodable(let id, let details):
            "cannot hash item \(id): \(details.joined(separator: "; "))"
        }
    }
}

/// 重复素材扫描：感知哈希 → LSH 候选对 → 并集聚合。
///
/// 复杂度：哈希 O(n)，建桶 O(12n)，候选对验证按桶内两两比较，正常图库的桶只是
/// 少数真重复（外加同色纯色图这类退化桶），不做全库两两比较；
/// 严禁 `n²`（5 万张 = 12.5 亿对）。
public enum DuplicateScanner {
    /// 汉明距离上限默认 6/64：能容忍轻微压缩/不同尺寸，又不会把同题材不同图并组。
    /// 默认汉明距离阈值。实测 6 会把「同一模板做的不同海报」判成重复（结构高度相同），
    /// 而删除按钮是真删，故收紧到 4；调用方可显式传入更宽/更严的值。
    public static let defaultThreshold = 4

    /// 64 bit 拆 4 段 16-bit 主桶（spec 口径）。
    private static let bandCount16 = 4
    /// 再叠 8 段 8-bit 子桶：阈值 ≤7 时鸽巢原理保证真对至少共享一个干净字节，
    /// 只用 4×16 会漏掉「两段各差 2 bit」这类真对（6 bit 分到 3 段就没有整段相同）。
    private static let bandCount8 = 8
    /// 单桶超过这个量说明哈希退化（大量纯色图同哈希）；只落日志，候选不丢。
    private static let degenerateBucketSize = 2048

    /// spec 签名：返回分组，跳过项落日志。
    public static func scan(
        items: [ItemMetadata], store: LibraryStore, threshold: Int = defaultThreshold
    ) throws -> [DuplicateGroup] {
        let report = try scanDetailed(items: items, store: store, threshold: threshold)
        logSkipped(report.skipped)
        return report.groups
    }

    /// 带诊断与进度/取消的版本（UI 用）：跳过项随报告返回，进度按已扫/总数回调，
    /// 回调在调用线程上（后台）触发，UI 侧自行跳主线程。
    public static func scanDetailed(
        items: [ItemMetadata], store: LibraryStore, threshold: Int = defaultThreshold,
        cancelToken: OperationCancelToken? = nil,
        progress: (@Sendable (Int, Int) -> Void)? = nil
    ) throws -> DuplicateScanReport {
        // 按 id 排序：结果不随输入顺序变化（并集根、组内 tie-break 都以 id 为准）。
        let candidates = items.filter { !$0.isDeleted }.sorted { $0.id < $1.id }
        let total = candidates.count
        var entries: [Entry] = []
        var skipped: [DuplicateScanSkip] = []
        progress?(0, total)
        for (offset, item) in candidates.enumerated() {
            if cancelToken?.isCancelled == true { throw DuplicateScanError.cancelled }
            do {
                entries.append(
                    Entry(id: item.id, hash: try hash(for: item, store: store), btime: item.btime))
            } catch {
                skipped.append(
                    DuplicateScanSkip(id: item.id, name: item.name, reason: "\(error)"))
            }
            progress?(offset + 1, total)
        }
        return DuplicateScanReport(
            groups: cluster(entries: entries, threshold: threshold), skipped: skipped, total: total)
    }

    // MARK: - 哈希来源

    private static func hash(for item: ItemMetadata, store: LibraryStore) throws -> UInt64 {
        let candidates = try decodeCandidates(item: item, store: store)
        var failures: [String] = []
        for url in candidates {
            do {
                return try PerceptualHash.dHash(fileURL: url)
            } catch {
                failures.append("\(url.lastPathComponent): \(error)")
            }
        }
        throw DuplicateScanError.undecodable(
            id: item.id, details: failures.isEmpty ? ["no thumbnail nor original"] : failures)
    }

    /// 缩略图优先（小、且已在盘上）；缩略图缺失/损坏时回退原件。
    private static func decodeCandidates(item: ItemMetadata, store: LibraryStore) throws -> [URL] {
        let original = try store.originalFileURL(id: item.id)
        let thumbnail = try store.thumbnailFileURL(id: item.id)
        if FileManager.default.fileExists(atPath: thumbnail.path) {
            return [thumbnail, original]
        }
        return [original]
    }

    private static func logSkipped(_ skipped: [DuplicateScanSkip]) {
        for skip in skipped.prefix(20) {
            NSLog("duplicate scan: skip \(skip.id) (\(skip.name)): \(skip.reason)")
        }
        if skipped.count > 20 {
            NSLog("duplicate scan: \(skipped.count - 20) more item(s) skipped as undecodable")
        }
    }

    // MARK: - LSH + 并集

    private struct Entry {
        var id: String
        var hash: UInt64
        var btime: Int64
    }

    private static func cluster(entries: [Entry], threshold: Int) -> [DuplicateGroup] {
        guard entries.count >= 2 else { return [] }
        let limit = min(max(threshold, 0), 64)
        var buckets: [UInt64: [Int]] = [:]
        for (index, entry) in entries.enumerated() {
            for band in 0..<bandCount16 {
                let value = (entry.hash >> UInt64(16 * band)) & 0xFFFF
                buckets[bucketKey(kind: 0, band: band, value: value), default: []].append(index)
            }
            for band in 0..<bandCount8 {
                let value = (entry.hash >> UInt64(8 * band)) & 0xFF
                buckets[bucketKey(kind: 1, band: band, value: value), default: []].append(index)
            }
        }

        var set = DisjointSet(count: entries.count)
        var seen = Set<UInt64>()
        var edges: [(low: Int, high: Int, distance: Int)] = []
        var degenerateBuckets = 0
        for members in buckets.values where members.count > 1 {
            if members.count > degenerateBucketSize { degenerateBuckets += 1 }
            for i in 0..<(members.count - 1) {
                let left = members[i]
                for j in (i + 1)..<members.count {
                    let low = min(left, members[j])
                    let high = max(left, members[j])
                    // 同一对会同时落在多个桶里；用打包 key 去重，避免重复算距离。
                    guard seen.insert((UInt64(low) << 32) | UInt64(high)).inserted else { continue }
                    let distance = PerceptualHash.hamming(entries[low].hash, entries[high].hash)
                    guard distance <= limit else { continue }
                    set.union(low, high)
                    edges.append((low, high, distance))
                }
            }
        }
        if degenerateBuckets > 0 {
            NSLog(
                "duplicate scan: \(degenerateBuckets) degenerate bucket(s) > "
                    + "\(degenerateBucketSize) items; results still exact, scan slowed down")
        }

        var membersByRoot: [Int: [Int]] = [:]
        for index in 0..<entries.count {
            membersByRoot[set.find(index), default: []].append(index)
        }
        var maxDistanceByRoot: [Int: Int] = [:]
        for edge in edges {
            let root = set.find(edge.low)
            maxDistanceByRoot[root] = max(maxDistanceByRoot[root] ?? 0, edge.distance)
        }

        var decorated: [(group: DuplicateGroup, minBtime: Int64)] = []
        for (root, members) in membersByRoot where members.count >= 2 {
            let ordered = members.sorted { lhs, rhs in
                let l = entries[lhs]
                let r = entries[rhs]
                if l.btime != r.btime { return l.btime < r.btime }
                return l.id < r.id
            }
            decorated.append(
                (
                    DuplicateGroup(
                        ids: ordered.map { entries[$0].id },
                        maxDistance: maxDistanceByRoot[root] ?? 0),
                    entries[ordered[0]].btime
                ))
        }
        // 组内数量降序；同数量按最早 btime、再按首 id，保证输出稳定可测。
        decorated.sort { lhs, rhs in
            if lhs.group.ids.count != rhs.group.ids.count {
                return lhs.group.ids.count > rhs.group.ids.count
            }
            if lhs.minBtime != rhs.minBtime { return lhs.minBtime < rhs.minBtime }
            return (lhs.group.ids.first ?? "") < (rhs.group.ids.first ?? "")
        }
        return decorated.map(\.group)
    }

    private static func bucketKey(kind: UInt64, band: Int, value: UInt64) -> UInt64 {
        (kind << 60) | (UInt64(band) << 52) | value
    }

    /// 并集聚合：根永远取较小下标（输入已按 id 排序 ⇒ 根稳定），不做路径压缩压缩
    /// 只为少一份可变状态，最大深度受桶结构限制在常数级。
    private struct DisjointSet {
        private var parent: [Int]

        init(count: Int) {
            parent = Array(0..<count)
        }

        func find(_ item: Int) -> Int {
            var root = item
            while parent[root] != root { root = parent[root] }
            return root
        }

        mutating func union(_ a: Int, _ b: Int) {
            let left = find(a)
            let right = find(b)
            guard left != right else { return }
            parent[max(left, right)] = min(left, right)
        }
    }
}
