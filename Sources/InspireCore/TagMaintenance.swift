import Foundation

public enum TagMaintenanceError: Error, Equatable, CustomStringConvertible {
    case invalidTag

    public var description: String {
        switch self {
        case .invalidTag: "标签不能为空"
        }
    }
}

/// 标签使用次数（`usage()` 的行）。
public struct TagUsage: Equatable, Sendable {
    public var tag: String
    public var count: Int

    public init(tag: String, count: Int) {
        self.tag = tag
        self.count = count
    }
}

/// 全库标签维护：改名/合并/删除/使用次数统计。
/// 素材写入只经 `OrganizeService`（metadata.json + 索引一并更新），整段写持
/// `StoreWriteGate`，与导入/打标的写段互斥。
public final class TagMaintenance {
    private let store: LibraryStore
    private let index: IndexStore
    private let organize: OrganizeService
    private let search: SearchService

    public init(
        store: LibraryStore, index: IndexStore, organize: OrganizeService, search: SearchService
    ) {
        self.store = store
        self.index = index
        self.organize = organize
        self.search = search
    }

    /// 全库把 `old` 替换成 `new`，返回受影响素材数（含回收站素材）。
    /// `old == new` 为 no-op；重复执行第二次返回 0。
    public func rename(old: String, to new: String) throws -> Int {
        let from = try Self.tagName(old)
        let to = try Self.tagName(new)
        guard from != to else { return 0 }
        let ids = try ids(tagged: from)
        guard !ids.isEmpty else { return 0 }
        return try StoreWriteGate.shared.withLock {
            var affected = 0
            for id in ids {
                let tags = try store.readItemMetadata(id: id).tags
                guard tags.contains(from) else { continue }
                let replaced = Self.replacing(in: tags, from: from, into: to)
                guard replaced != tags else { continue }
                try organize.setTags(id: id, tags: replaced)
                affected += 1
            }
            return affected
        }
    }

    /// 把 `source` 合并进 `target`：去掉来源标签、目标缺失则补上（去重），返回受影响素材数。
    public func merge(from source: String, into target: String) throws -> Int {
        let from = try Self.tagName(source)
        let into = try Self.tagName(target)
        guard from != into else { return 0 }
        let ids = try ids(tagged: from)
        guard !ids.isEmpty else { return 0 }
        return try StoreWriteGate.shared.withLock {
            var affected = 0
            for id in ids {
                let tags = try store.readItemMetadata(id: id).tags
                guard tags.contains(from) else { continue }
                let merged = Self.replacing(in: tags, from: from, into: into)
                guard merged != tags else { continue }
                try organize.setTags(id: id, tags: merged)
                affected += 1
            }
            return affected
        }
    }

    /// 全库删除标签（含回收站），返回受影响素材数。
    public func delete(tag: String) throws -> Int {
        let target = try Self.tagName(tag)
        let ids = try ids(tagged: target)
        guard !ids.isEmpty else { return 0 }
        return try StoreWriteGate.shared.withLock {
            var affected = 0
            for id in ids {
                guard try store.readItemMetadata(id: id).tags.contains(target) else { continue }
                try organize.removeTags([target], from: [id])
                affected += 1
            }
            return affected
        }
    }

    /// 每个标签的使用次数，count 降序、同数按标签名升序；回收站素材不计入。
    public func usage() throws -> [TagUsage] {
        // IndexedItem 不带 tag 列：活跃集取一次，再逐标签查命中集求交——合计仍是一次
        // item_tags 扫描量级，避免每标签重跑一次 allItems()。
        let active = try index.activeIDs()
        var rows: [TagUsage] = []
        for tag in try index.allTags() {
            let count = try index.idsByTags([tag]).intersection(active).count
            guard count > 0 else { continue }
            rows.append(TagUsage(tag: tag, count: count))
        }
        rows.sort { $0.count == $1.count ? $0.tag < $1.tag : $0.count > $1.count }
        return rows
    }

    // MARK: - 内部

    private func ids(tagged tag: String) throws -> [String] {
        // 改名/合并/删除都是「只动这个标签」：宿主的搜索带上层级展开后也必须排除后代，
        // 否则删父标签会顺手把子标签从素材上抹掉。
        try search.filter(
            ItemFilter(tagsAll: [tag], includeTagDescendants: false, includeDeleted: true))
    }

    /// 就地改名并去重（改名后可能与已有新标签撞名），保持首次出现顺序。
    private static func replacing(in tags: [String], from: String, into: String) -> [String] {
        var out: [String] = []
        out.reserveCapacity(tags.count)
        for tag in tags {
            let normalized = tag == from ? into : tag
            guard !out.contains(normalized) else { continue }
            out.append(normalized)
        }
        return out
    }

    private static func tagName(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw TagMaintenanceError.invalidTag }
        return trimmed
    }
}
