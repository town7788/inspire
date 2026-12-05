import Foundation

/// 侧栏计数：智能视图与文件夹行右侧的数量。
///
/// 口径是**全库**，与当前筛选/搜索结果无关（spec S1.1）——否则筛选一变，
/// 侧栏数字跟着跳，用户就没法用数字判断「这个文件夹到底有多少东西」。
/// 删除项只计入回收站：它在其余视图里本来就不出现，计入只会自相矛盾。
public enum SidebarCounts {
    public static let allKey = "all"
    public static let uncategorizedKey = "uncategorized"
    public static let untaggedKey = "untagged"
    public static let trashKey = "trash"
    /// 智能视图「最近使用」的上限（mtime 降序取前 N）。
    public static let recentKey = "recent"
    public static let recentLimit = 200

    /// 一次遍历求出全部计数：智能视图按 key 取，文件夹按 `FolderRecord.id` 取。
    public static func compute(items: [ItemMetadata], folders: [FolderRecord]) -> [String: Int] {
        var counts: [String: Int] = [
            allKey: 0, uncategorizedKey: 0, untaggedKey: 0, trashKey: 0, recentKey: 0,
        ]
        var direct: [String: Int] = [:]
        var live = 0
        for item in items {
            if item.isDeleted {
                counts[trashKey, default: 0] += 1
                continue
            }
            live += 1
            if item.folders.isEmpty {
                counts[uncategorizedKey, default: 0] += 1
            }
            if item.tags.isEmpty {
                counts[untaggedKey, default: 0] += 1
            }
            for folderID in item.folders {
                direct[folderID, default: 0] += 1
            }
        }
        counts[allKey] = live
        // 视图最多列 recentLimit 条，数字必须与视图能显示的上限一致。
        counts[recentKey] = min(live, recentLimit)

        var totals: [String: Int] = [:]
        var visiting: Set<String> = []
        var childrenByID: [String: [String]] = [:]
        for folder in folders {
            childrenByID[folder.id] = folder.children
        }
        // 环守卫：坏库（A⊂B⊂A）递归会直接爆栈，宁可少算也不崩。
        func subtreeTotal(_ id: String) -> Int {
            if let cached = totals[id] { return cached }
            guard visiting.insert(id).inserted else { return 0 }
            var total = direct[id] ?? 0
            for child in childrenByID[id] ?? [] where child != id {
                total += subtreeTotal(child)
            }
            visiting.remove(id)
            totals[id] = total
            return total
        }
        for folder in folders {
            counts[folder.id] = subtreeTotal(folder.id)
        }
        return counts
    }

    /// 标签计数：未删除素材上的标签使用次数，按次数降序、同次数按名称升序。
    /// 侧栏「标签」分区与点击筛选共用这一口径，避免两处各算一套。
    public static func tagCounts(items: [ItemMetadata]) -> [(tag: String, count: Int)] {
        var counts: [String: Int] = [:]
        for item in items where !item.isDeleted {
            for tag in item.tags where !tag.isEmpty {
                counts[tag, default: 0] += 1
            }
        }
        return counts
            .map { (tag: $0.key, count: $0.value) }
            .sorted { lhs, rhs in
                if lhs.count != rhs.count { return lhs.count > rhs.count }
                return lhs.tag.localizedStandardCompare(rhs.tag) == .orderedAscending
            }
    }

    /// 「最近使用」视图的数据源：未删除，mtime 降序，取前 limit。
    public static func recentItems(_ items: [ItemMetadata], limit: Int = recentLimit)
        -> [ItemMetadata]
    {
        items.lazy
            .filter { !$0.isDeleted }
            .sorted {
                if $0.mtime != $1.mtime { return $0.mtime > $1.mtime }
                return $0.id < $1.id
            }
            .prefix(limit)
            .map { $0 }
    }
}
