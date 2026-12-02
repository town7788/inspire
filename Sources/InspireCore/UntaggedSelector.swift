import Foundation

/// 未打标选择（v0.1.3 S2/S3）：判定 + 排序，纯内存计算，不碰磁盘。
///
/// 口径：`failed`/`skipped` 也算未打标——它们代表「这次没得到可用标签」
/// （无后端、模型未装、结果全空），把它当已完成会让这些素材永远补不上。
/// 只有 `done` 才跳过。
public enum UntaggedSelector {
    /// 需要补打的状态：pending/running 未完成，failed/skipped 未得到可用结果。
    private static let redoStatuses: Set<AIStatus> = [.pending, .running, .failed, .skipped]

    /// 未打标 ids，按 btime 升序（老图先补），btime 相同按 id 兜底保证稳定。
    public static func untaggedIDs(
        items: [ItemMetadata], inspire: [String: InspireMeta]
    ) -> [String] {
        items
            .filter { !$0.isDeleted && needsRetag(inspire[$0.id]) }
            .sorted { lhs, rhs in
                if lhs.btime != rhs.btime { return lhs.btime < rhs.btime }
                return lhs.id < rhs.id
            }
            .map(\.id)
    }

    /// inspire 缺失或 ai 为 nil（从未打标）同样算未打标。
    public static func needsRetag(_ meta: InspireMeta?) -> Bool {
        guard let ai = meta?.ai else { return true }
        return redoStatuses.contains(ai.status)
    }
}
