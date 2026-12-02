import Foundation

public enum TagGroupError: Error, Equatable, CustomStringConvertible {
    case invalidName
    case invalidTag
    case duplicateName(String)
    case groupNotFound(String)
    case cycle(tag: String, parent: String)
    case corrupt(String)

    public var description: String {
        switch self {
        case .invalidName: "标签组名不能为空"
        case .invalidTag: "标签不能为空"
        case .duplicateName(let name): "标签组已存在: \(name)"
        case .groupNotFound(let id): "标签组不存在: \(id)"
        case .cycle(let tag, let parent): "标签层级不能成环：\(tag) → \(parent)"
        case .corrupt(let what): "标签组文件损坏（未改动）: \(what)"
        }
    }
}

/// 标签层级快照（`tags.json` 的 `hierarchy`）：只记「子标签 → 直接父标签」，
/// 多层由链条自然表达。做成值类型是为了让筛选路径一次读盘、后续纯内存展开。
public struct TagHierarchy: Equatable, Sendable {
    /// 子标签 → 直接父标签；不在表里 = 根标签。
    public private(set) var parents: [String: String]

    public init(parents: [String: String] = [:]) {
        self.parents = parents
    }

    public var isEmpty: Bool { parents.isEmpty }

    public func parent(of tag: String) -> String? { parents[tag] }

    /// 全部后代（不含自身），按名称升序。层级被外部改成环也只会截断，不会死循环。
    public func descendants(of tag: String) -> [String] {
        var children: [String: [String]] = [:]
        for (child, parent) in parents {
            children[parent, default: []].append(child)
        }
        var seen: Set<String> = [tag]
        var found: [String] = []
        var queue = [tag]
        while let current = queue.popLast() {
            for child in children[current] ?? [] where seen.insert(child).inserted {
                found.append(child)
                queue.append(child)
            }
        }
        return found.sorted()
    }

    /// 自身 + 全部后代：自身在最前，后代按名称升序。
    public func expand(_ tag: String) -> [String] {
        [tag] + descendants(of: tag)
    }

    /// 从直接父到最远祖先；遇环即止（脏数据不抛错，只给出可信前缀）。
    public func ancestors(of tag: String) -> [String] {
        var found: [String] = []
        var seen: Set<String> = [tag]
        var cursor = parents[tag]
        while let current = cursor, seen.insert(current).inserted {
            found.append(current)
            cursor = parents[current]
        }
        return found
    }

    public func depth(of tag: String) -> Int { ancestors(of: tag).count }
}

/// 标签组：只做归类，组内标签是否真的被素材使用与组无关（允许空组、允许同名标签进多个组）。
public struct TagGroup: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var tags: [String]

    public init(id: String, name: String, tags: [String] = []) {
        self.id = id
        self.name = name
        self.tags = tags
    }
}

/// 库级标签组文件（`inspire/tags.json`）：
/// `{ "schema": 1, "groups": [ { "id": "G…", "name": "风格", "tags": ["蒸汽波"] } ],
///    "hierarchy": { "蒸汽波": "复古" } }`
/// `hierarchy` 是后加字段：旧文件没它 → 解码为空表，行为与升级前一致。
struct TagGroupFile: Codable, Equatable, Sendable {
    var schema: Int
    var groups: [TagGroup]
    var hierarchy: [String: String]

    init(
        schema: Int = TagGroupService.schemaVersion, groups: [TagGroup] = [],
        hierarchy: [String: String] = [:]
    ) {
        self.schema = schema
        self.groups = groups
        self.hierarchy = hierarchy
    }

    private enum CodingKeys: String, CodingKey {
        case schema
        case groups
        case hierarchy
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schema = try container.decodeIfPresent(Int.self, forKey: .schema)
            ?? TagGroupService.schemaVersion
        groups = try container.decodeIfPresent([TagGroup].self, forKey: .groups) ?? []
        hierarchy = try container.decodeIfPresent([String: String].self, forKey: .hierarchy) ?? [:]
    }
}

/// 标签组存储：读写库根下 `inspire/tags.json`，原子写；文件损坏即抛错，绝不清空
/// （清空等于把用户已整理好的组静默抹掉，且无法恢复）。
public final class TagGroupService {
    public static let schemaVersion = 1

    public let store: LibraryStore
    public let fileURL: URL

    private static let idPrefix: Character = "G"

    public init(store: LibraryStore) {
        self.store = store
        self.fileURL = store.rootURL.appendingPathComponent("inspire/tags.json", isDirectory: false)
    }

    // MARK: - 组

    public func listGroups() throws -> [TagGroup] {
        try load().groups
    }

    public func createGroup(name: String) throws -> TagGroup {
        let trimmed = try Self.groupName(name)
        var file = try load()
        guard !file.groups.contains(where: { $0.name == trimmed }) else {
            throw TagGroupError.duplicateName(trimmed)
        }
        let group = TagGroup(
            id: LibraryID.make(prefix: Self.idPrefix, excluding: Set(file.groups.map(\.id))),
            name: trimmed)
        file.groups.append(group)
        try save(file)
        return group
    }

    public func renameGroup(id: String, name: String) throws {
        let trimmed = try Self.groupName(name)
        var file = try load()
        guard let index = file.groups.firstIndex(where: { $0.id == id }) else {
            throw TagGroupError.groupNotFound(id)
        }
        guard !file.groups.contains(where: { $0.id != id && $0.name == trimmed }) else {
            throw TagGroupError.duplicateName(trimmed)
        }
        file.groups[index].name = trimmed
        try save(file)
    }

    public func deleteGroup(id: String) throws {
        var file = try load()
        let before = file.groups.count
        file.groups.removeAll { $0.id == id }
        guard file.groups.count != before else { throw TagGroupError.groupNotFound(id) }
        try save(file)
    }

    // MARK: - 组内标签

    /// 返回是否实际新增（已在组内 → false，不写盘）。
    @discardableResult
    public func addTag(groupID: String, tag: String) throws -> Bool {
        let trimmed = try Self.tagName(tag)
        var file = try load()
        guard let index = file.groups.firstIndex(where: { $0.id == groupID }) else {
            throw TagGroupError.groupNotFound(groupID)
        }
        guard !file.groups[index].tags.contains(trimmed) else { return false }
        file.groups[index].tags.append(trimmed)
        try save(file)
        return true
    }

    /// 返回是否实际移除（不在组内 → false，不写盘）。
    @discardableResult
    public func removeTag(groupID: String, tag: String) throws -> Bool {
        let trimmed = try Self.tagName(tag)
        var file = try load()
        guard let index = file.groups.firstIndex(where: { $0.id == groupID }) else {
            throw TagGroupError.groupNotFound(groupID)
        }
        let before = file.groups[index].tags.count
        file.groups[index].tags.removeAll { $0 == trimmed }
        guard file.groups[index].tags.count != before else { return false }
        try save(file)
        return true
    }

    // MARK: - 层级

    public func hierarchy() throws -> TagHierarchy {
        TagHierarchy(parents: try load().hierarchy)
    }

    /// 设父。会成环（含自身作父）时抛 `TagGroupError.cycle` 且不落盘。
    public func setParent(tag: String, parent: String) throws {
        let child = try Self.tagName(tag)
        let newParent = try Self.tagName(parent)
        var file = try load()
        guard !Self.makesCycle(child: child, parent: newParent, parents: file.hierarchy) else {
            throw TagGroupError.cycle(tag: child, parent: newParent)
        }
        guard file.hierarchy[child] != newParent else { return }
        file.hierarchy[child] = newParent
        try save(file)
    }

    /// 返回是否实际清掉了父（本来就是根 → false，不写盘）。
    @discardableResult
    public func clearParent(tag: String) throws -> Bool {
        let child = try Self.tagName(tag)
        var file = try load()
        guard file.hierarchy.removeValue(forKey: child) != nil else { return false }
        try save(file)
        return true
    }

    public func parent(of tag: String) throws -> String? {
        try hierarchy().parent(of: try Self.tagName(tag))
    }

    public func descendants(of tag: String) throws -> [String] {
        try hierarchy().descendants(of: try Self.tagName(tag))
    }

    public func ancestors(of tag: String) throws -> [String] {
        try hierarchy().ancestors(of: try Self.tagName(tag))
    }

    /// 自身 + 全部后代；`includeChildren: false` 时原样返回自身（筛选关后代时用）。
    public func expand(_ tag: String, includeChildren: Bool = true) throws -> [String] {
        let name = try Self.tagName(tag)
        guard includeChildren else { return [name] }
        return try hierarchy().expand(name)
    }

    /// 删除标签前把它的子标签上提一级（改挂到被删标签的父上；被删标签是根则子标签变根），
    /// 并清掉它自己的父映射。返回被上提的子标签（升序）。
    @discardableResult
    public func removeFromHierarchy(tag: String) throws -> [String] {
        let name = try Self.tagName(tag)
        var file = try load()
        let grandparent = file.hierarchy[name]
        let children = file.hierarchy.filter { $0.value == name }.map(\.key).sorted()
        let hadSelf = file.hierarchy.removeValue(forKey: name) != nil
        guard hadSelf || !children.isEmpty else { return [] }
        for child in children {
            if let grandparent {
                file.hierarchy[child] = grandparent
            } else {
                file.hierarchy.removeValue(forKey: child)
            }
        }
        try save(file)
        return children
    }

    /// 给筛选路径用的展开闭包：读盘失败（文件损坏）时记日志并降级为「不展开后代」，
    /// 不能让一次标签筛选把整个内容区拖黑。
    public func makeExpander() -> (String) -> [String] {
        let snapshot: TagHierarchy
        do {
            snapshot = try hierarchy()
        } catch {
            NSLog("TagGroup 层级读取失败，筛选降级为不展开后代: \(error)")
            return { [$0] }
        }
        return { snapshot.expand($0) }
    }

    // MARK: - 内部

    private func load() throws -> TagGroupFile {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return TagGroupFile(schema: Self.schemaVersion, groups: [])
        }
        let data = try Data(contentsOf: fileURL)
        guard !data.isEmpty else { throw TagGroupError.corrupt("空文件 \(fileURL.path)") }
        do {
            return try JSONDecoder().decode(TagGroupFile.self, from: data)
        } catch {
            // 转成显式错误上抛：调用方必须看到「文件坏了」，而不是拿到空组列表。
            throw TagGroupError.corrupt("\(fileURL.path): \(error)")
        }
    }

    private func save(_ file: TagGroupFile) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(file)
        try data.write(to: fileURL, options: .atomic)
    }

    /// 从新父往上走：撞到子标签即环；撞到已有数据里的环也一并拒（不接手脏数据）。
    private static func makesCycle(
        child: String, parent: String, parents: [String: String]
    ) -> Bool {
        var seen: Set<String> = []
        var cursor: String? = parent
        while let current = cursor {
            if current == child { return true }
            guard seen.insert(current).inserted else { return true }
            cursor = parents[current]
        }
        return false
    }

    private static func groupName(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw TagGroupError.invalidName }
        return trimmed
    }

    private static func tagName(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw TagGroupError.invalidTag }
        return trimmed
    }
}
