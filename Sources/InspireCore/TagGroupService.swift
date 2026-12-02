import Foundation

public enum TagGroupError: Error, Equatable, CustomStringConvertible {
    case invalidName
    case invalidTag
    case duplicateName(String)
    case groupNotFound(String)
    case corrupt(String)

    public var description: String {
        switch self {
        case .invalidName: "标签组名不能为空"
        case .invalidTag: "标签不能为空"
        case .duplicateName(let name): "标签组已存在: \(name)"
        case .groupNotFound(let id): "标签组不存在: \(id)"
        case .corrupt(let what): "标签组文件损坏（未改动）: \(what)"
        }
    }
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
/// `{ "schema": 1, "groups": [ { "id": "G…", "name": "风格", "tags": ["蒸汽波"] } ] }`
struct TagGroupFile: Codable, Equatable, Sendable {
    var schema: Int
    var groups: [TagGroup]
}

/// 标签组存储：读写库根下 `inspire/tags.json`，原子写；文件损坏即抛错，绝不清空
/// （清空等于把用户已整理好的组静默抹掉，且无法恢复）。
public final class TagGroupService {
    public static let schemaVersion = 1

    public let store: LibraryStore
    public let fileURL: URL

    private static let idPrefix: Character = "G"
    private static let idLength = 8
    private static let idAlphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")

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
        let group = TagGroup(id: Self.makeID(excluding: Set(file.groups.map(\.id))), name: trimmed)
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

    private static func makeID(excluding existing: Set<String>) -> String {
        while true {
            var chars: [Character] = [idPrefix]
            while chars.count < idLength {
                chars.append(idAlphabet[Int.random(in: 0..<idAlphabet.count)])
            }
            let candidate = String(chars)
            if !existing.contains(candidate) { return candidate }
        }
    }
}
