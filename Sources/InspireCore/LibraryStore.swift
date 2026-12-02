import Foundation

public enum LibraryError: Error, Equatable, CustomStringConvertible {
    case notADirectory(String)
    case volumeOffline(String)
    case itemNotFound(String)
    case itemExists(String)
    case corrupt(String)
    case badQuery(String)

    public var description: String {
        switch self {
        case .notADirectory(let p): "Not a directory: \(p)"
        case .volumeOffline(let p):
            "存储卷离线或未挂载: \(p)（请连接移动硬盘/磁盘后重试）"
        case .itemNotFound(let id): "Item not found: \(id)"
        case .itemExists(let id): "Item already exists: \(id)"
        case .corrupt(let what): "Corrupt data: \(what)"
        case .badQuery(let q): "Bad query: \(q)"
        }
    }
}

/// 库存储：`*.library` 文件夹包（通用素材库目录格式的超集）。
/// 事实源 = 文件系统上的 JSON；索引只是可重建缓存。
/// `@unchecked Sendable`：写路径由 StoreWriteGate 串行化，读路径的句柄只在单一调用域内
/// 顺序使用（如视觉索引任务单线程逐张处理）。跨线程并发读写仍由调用方负责。
public final class LibraryStore: @unchecked Sendable {
    public let rootURL: URL
    public let imagesURL: URL

    private static let metaFileName = "metadata.json"
    private static let itemDirSuffix = ".info"

    public init(rootURL: URL) {
        self.rootURL = rootURL
        self.imagesURL = rootURL.appendingPathComponent("images", isDirectory: true)
    }

    // MARK: - 打开/创建

    public static func create(at url: URL) throws -> LibraryStore {
        let fm = FileManager.default
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        let images = url.appendingPathComponent("images", isDirectory: true)
        try fm.createDirectory(at: images, withIntermediateDirectories: true)
        let store = LibraryStore(rootURL: url)
        if !fm.fileExists(atPath: store.rootURL.appendingPathComponent(metaFileName).path) {
            try store.writeLibraryMetadata(LibraryMetadata())
        }
        return store
    }

    public static func open(_ url: URL) throws -> LibraryStore {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir),
            isDir.boolValue
        else {
            // 卷离线（移动硬盘未接）→ 明确报错，不与普通路径错误混淆（S2.2）。
            if LibraryVolume.isVolumeOffline(path: url.path) {
                throw LibraryError.volumeOffline(url.path)
            }
            throw LibraryError.notADirectory(url.path)
        }
        let store = LibraryStore(rootURL: url)
        try FileManager.default.createDirectory(
            at: store.imagesURL, withIntermediateDirectories: true)
        return store
    }

    // MARK: - 库级 metadata

    public func readLibraryMetadata() throws -> LibraryMetadata {
        let data = try Data(contentsOf: rootURL.appendingPathComponent(Self.metaFileName))
        return try JSONDecoder().decode(LibraryMetadata.self, from: data)
    }

    public func writeLibraryMetadata(_ meta: LibraryMetadata) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(meta)
        try data.write(to: rootURL.appendingPathComponent(Self.metaFileName), options: .atomic)
    }

    /// 库级 folders 数组 → 记录列表（事实源读取，整理/搜索共用）。
    public func readFolderRecords() throws -> [FolderRecord] {
        try FolderRecord.parseList(readLibraryMetadata().folders)
    }

    // MARK: - 素材

    public func itemDirURL(id: String) -> URL {
        imagesURL.appendingPathComponent(id + Self.itemDirSuffix, isDirectory: true)
    }

    public func itemExists(id: String) -> Bool {
        // 以 metadata.json 为准：导入管线会先建目录拷原件，目录本身不代表素材已登记。
        FileManager.default.fileExists(
            atPath: itemDirURL(id: id).appendingPathComponent(Self.metaFileName).path)
    }

    public func addItem(_ meta: ItemMetadata, ext: InspireMeta) throws {
        guard !itemExists(id: meta.id) else { throw LibraryError.itemExists(meta.id) }
        try FileManager.default.createDirectory(
            at: itemDirURL(id: meta.id), withIntermediateDirectories: true)
        try writeItemMetadata(meta)
        try writeInspireMeta(ext, id: meta.id)
    }

    public func readItemMetadata(id: String) throws -> ItemMetadata {
        let url = itemDirURL(id: id).appendingPathComponent(Self.metaFileName)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw LibraryError.itemNotFound(id)
        }
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(ItemMetadata.self, from: data)
    }

    public func writeItemMetadata(_ meta: ItemMetadata) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(meta)
        try data.write(
            to: itemDirURL(id: meta.id).appendingPathComponent(Self.metaFileName),
            options: .atomic)
    }

    public func readInspireMeta(id: String) throws -> InspireMeta {
        let url = itemDirURL(id: id).appendingPathComponent("inspire.json")
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw LibraryError.itemNotFound(id)
        }
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(InspireMeta.self, from: data)
    }

    public func writeInspireMeta(_ ext: InspireMeta, id: String) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(ext)
        try data.write(
            to: itemDirURL(id: id).appendingPathComponent("inspire.json"), options: .atomic)
    }

    /// 列出全部素材 ID（含回收站）。按 ID 排序保证确定性。
    public func listItemIDs() throws -> [String] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: imagesURL.path) else { return [] }
        let names = try fm.contentsOfDirectory(atPath: imagesURL.path)
        return names
            .filter { $0.hasSuffix(Self.itemDirSuffix) }
            .map { String($0.dropLast(Self.itemDirSuffix.count)) }
            .sorted()
    }

    public func listItems(includeDeleted: Bool = true) throws -> [ItemMetadata] {
        var items: [ItemMetadata] = []
        for id in try listItemIDs() {
            let meta = try readItemMetadata(id: id)
            if includeDeleted || !meta.isDeleted {
                items.append(meta)
            }
        }
        return items
    }

    /// 事实源查重：扫库内各 `inspire.json` 匹配哈希（索引只是缓存，不可依赖）。
    /// 单条 decode 失败跳过并计入 warnings，不阻断全库扫描。
    public func findItemID(bySHA256 sha256: String, warnings: inout [String]) throws -> String? {
        for id in try listItemIDs() {
            let url = itemDirURL(id: id).appendingPathComponent("inspire.json")
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            do {
                let meta = try JSONDecoder().decode(
                    InspireMeta.self, from: try Data(contentsOf: url))
                if meta.sha256 == sha256 { return id }
            } catch {
                warnings.append("skip corrupt inspire.json in \(id): \(error)")
            }
        }
        return nil
    }

    public func findItemID(bySHA256 sha256: String) throws -> String? {
        var warnings: [String] = []
        return try findItemID(bySHA256: sha256, warnings: &warnings)
    }

    /// info 目录内非原件的派生/元数据文件（原件判定的唯一口径）。
    public static func isAuxiliaryFile(_ name: String) -> Bool {
        name == metaFileName || name == "inspire.json" || name.hasSuffix("_thumbnail.png")
            // 导出 XMP sidecar 与原件同目录同名，它不是原件（否则 originalFileURL 会认错）。
            || name.lowercased().hasSuffix(".xmp")
    }

    /// 源文件名与库内派生文件冲突的保留名（导入时须改写落盘）。
    public static func isReservedOriginalName(_ name: String) -> Bool {
        if name == metaFileName || name == "inspire.json" { return true }
        let ns = name as NSString
        let ext = ns.pathExtension
        return !ext.isEmpty && ns.deletingPathExtension.hasSuffix("_thumbnail")
    }

    /// 保留名改写目标：`<stem>-original.<ext>`（真名进 inspire.json.source）。
    public static func reservedOriginalName(_ name: String) -> String {
        let ns = name as NSString
        return "\(ns.deletingPathExtension)-original.\(ns.pathExtension)"
    }

    /// 原文件 URL（info 目录内第一个非元数据/非缩略图文件）。
    public func originalFileURL(id: String) throws -> URL {
        let dir = itemDirURL(id: id)
        let fm = FileManager.default
        guard fm.fileExists(atPath: dir.path) else { throw LibraryError.itemNotFound(id) }
        let names = try fm.contentsOfDirectory(atPath: dir.path)
        guard let file = names.first(where: { !Self.isAuxiliaryFile($0) }) else {
            throw LibraryError.corrupt("no original file in \(id)")
        }
        return dir.appendingPathComponent(file)
    }

    /// 缩略图路径遵循通用素材库目录约定：`<原名>_thumbnail.png`。
    public func thumbnailFileURL(id: String) throws -> URL {
        let original = try originalFileURL(id: id)
        let base = original.deletingPathExtension().lastPathComponent
        return original.deletingLastPathComponent()
            .appendingPathComponent("\(base)_thumbnail.png")
    }

    /// 软删除 / 恢复（回收站）。
    public func setDeleted(id: String, _ deleted: Bool) throws {
        var meta = try readItemMetadata(id: id)
        meta.isDeleted = deleted
        meta.modificationTime = Date.nowMs
        try writeItemMetadata(meta)
    }
}

// MARK: - ID 生成

/// 跨任务边界传递 `LibraryStore` 的 Sendable 包装：库对象是文件系统门面、
/// 无共享可变内存状态（与 ImportCoordinator/TaggingService 的 @unchecked 同理由），
/// 仅供后台闭包持有引用，不掩盖任何可变共享状态。
public struct LibraryStoreRef: @unchecked Sendable {
    public let store: LibraryStore

    public init(_ store: LibraryStore) {
        self.store = store
    }
}

public enum ItemID {
    private static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")

    /// 短 ID：时间序 Base32 前缀（可排序）+ 随机后缀，共 13 位大写字母数字。
    public static func generate(now: Date = Date()) -> String {
        var value = UInt64(now.timeIntervalSince1970 * 1000)
        var timeChars: [Character] = []
        for _ in 0..<8 {
            timeChars.append(alphabet[Int(value % 32)])
            value /= 32
        }
        var id = String(timeChars.reversed())
        for _ in 0..<5 {
            id.append(alphabet[Int.random(in: 0..<32)])
        }
        return id
    }
}
