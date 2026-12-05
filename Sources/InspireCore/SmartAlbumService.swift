import Foundation

public enum SmartAlbumError: Error, Equatable, CustomStringConvertible {
    case invalidName
    case duplicateName(String)
    case albumNotFound(String)
    case corrupt(String)

    public var description: String {
        switch self {
        case .invalidName: "智能相册名不能为空"
        case .duplicateName(let name): "智能相册已存在: \(name)"
        case .albumNotFound(let id): "智能相册不存在: \(id)"
        case .corrupt(let what): "智能相册文件损坏（未改动）: \(what)"
        }
    }
}

/// 智能相册：名字 + 一组筛选条件，本身不存素材列表（素材靠筛选实时算）。
public struct SmartAlbum: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var filter: ItemFilter

    public init(id: String, name: String, filter: ItemFilter) {
        self.id = id
        self.name = name
        self.filter = filter
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, filter
    }

    /// 旧存档缺 filter 时落空筛选，不让整份文件解码失败。
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        filter = try c.decodeIfPresent(ItemFilter.self, forKey: .filter) ?? ItemFilter()
    }
}

/// 库级智能相册文件（`inspire/smartAlbums.json`）：
/// `{ "schema": 1, "albums": [ { "id": "A…", "name": "横图", "filter": {…} } ] }`
struct SmartAlbumFile: Codable, Equatable, Sendable {
    var schema: Int
    var albums: [SmartAlbum]

    init(schema: Int, albums: [SmartAlbum]) {
        self.schema = schema
        self.albums = albums
    }

    private enum CodingKeys: String, CodingKey {
        case schema, albums
    }

    /// v0.3.0 之前的库没有该文件；将来删字段同理，缺 `albums` 按空数组读，不报损坏。
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schema = try c.decodeIfPresent(Int.self, forKey: .schema) ?? SmartAlbumService.schemaVersion
        albums = try c.decodeIfPresent([SmartAlbum].self, forKey: .albums) ?? []
    }
}

/// 智能相册存储：读写库根下 `inspire/smartAlbums.json`，原子写；文件损坏即抛错，绝不清空
/// （清空等于把用户已调好的筛选条件静默抹掉，且无法恢复）。
public final class SmartAlbumService {
    public static let schemaVersion = 1

    public let store: LibraryStore
    public let fileURL: URL

    private static let idPrefix: Character = "A"

    public init(store: LibraryStore) {
        self.store = store
        self.fileURL = store.rootURL.appendingPathComponent(
            "inspire/smartAlbums.json", isDirectory: false)
    }

    public func list() throws -> [SmartAlbum] {
        try load().albums
    }

    /// 新建：同名不覆盖（同名相册的「筛选到底哪一个」无解），由调用方先改名或删除。
    public func save(name: String, filter: ItemFilter) throws -> SmartAlbum {
        let trimmed = try Self.albumName(name)
        var file = try load()
        guard !file.albums.contains(where: { $0.name == trimmed }) else {
            throw SmartAlbumError.duplicateName(trimmed)
        }
        let album = SmartAlbum(
            id: LibraryID.make(prefix: Self.idPrefix, excluding: Set(file.albums.map(\.id))),
            name: trimmed, filter: filter)
        file.albums.append(album)
        try save(file)
        return album
    }

    public func rename(id: String, name: String) throws {
        let trimmed = try Self.albumName(name)
        var file = try load()
        guard let index = file.albums.firstIndex(where: { $0.id == id }) else {
            throw SmartAlbumError.albumNotFound(id)
        }
        guard !file.albums.contains(where: { $0.id != id && $0.name == trimmed }) else {
            throw SmartAlbumError.duplicateName(trimmed)
        }
        file.albums[index].name = trimmed
        try save(file)
    }

    public func delete(id: String) throws {
        var file = try load()
        let before = file.albums.count
        file.albums.removeAll { $0.id == id }
        guard file.albums.count != before else { throw SmartAlbumError.albumNotFound(id) }
        try save(file)
    }

    /// 上移/下移一位（顺序即侧栏顺序）。已在边界返回 false，不写盘。
    public func move(id: String, by offset: Int) throws -> Bool {
        var file = try load()
        guard let index = file.albums.firstIndex(where: { $0.id == id }) else {
            throw SmartAlbumError.albumNotFound(id)
        }
        let target = index + offset
        guard file.albums.indices.contains(target), target != index else { return false }
        let album = file.albums.remove(at: index)
        file.albums.insert(album, at: target)
        try save(file)
        return true
    }

    public func album(id: String) throws -> SmartAlbum {
        guard let album = try load().albums.first(where: { $0.id == id }) else {
            throw SmartAlbumError.albumNotFound(id)
        }
        return album
    }

    // MARK: - 内部

    private func load() throws -> SmartAlbumFile {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return SmartAlbumFile(schema: Self.schemaVersion, albums: [])
        }
        let data = try Data(contentsOf: fileURL)
        guard !data.isEmpty else { throw SmartAlbumError.corrupt("空文件 \(fileURL.path)") }
        do {
            return try JSONDecoder().decode(SmartAlbumFile.self, from: data)
        } catch {
            // 转成显式错误上抛：调用方必须看到「文件坏了」，而不是拿到空相册列表。
            throw SmartAlbumError.corrupt("\(fileURL.path): \(error)")
        }
    }

    private func save(_ file: SmartAlbumFile) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(file)
        try data.write(to: fileURL, options: .atomic)
    }

    private static func albumName(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw SmartAlbumError.invalidName }
        return trimmed
    }
}
