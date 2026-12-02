import Foundation

public struct PluginRecord: Codable, Equatable, Sendable {
    public var manifest: PluginManifest
    public var enabled: Bool
    public var installedAt: Int64
    public var directory: String
    /// 安装来源直链；nil = 本地文件安装（无更新源）。可选字段解码用 decodeIfPresent，
    /// 旧 registry.json 缺这一项照常解。
    public var sourceURL: String?

    public init(
        manifest: PluginManifest, enabled: Bool = true, installedAt: Int64, directory: String,
        sourceURL: String? = nil
    ) {
        self.manifest = manifest
        self.enabled = enabled
        self.installedAt = installedAt
        self.directory = directory
        self.sourceURL = sourceURL
    }
}

public enum PluginStoreError: Error, Equatable, CustomStringConvertible {
    case packageNotFound(String)
    case unsupportedPackage(String)
    case unzipFailed(String)
    case manifest(PluginManifestError)
    case pathEscape(String)
    case invalidID(String)
    case alreadyInstalled(String)
    case notInstalled(String)
    case io(String)

    public var description: String {
        switch self {
        case .packageNotFound(let path): "Plugin package not found: \(path)"
        case .unsupportedPackage(let path): "Unsupported plugin package: \(path)"
        case .unzipFailed(let what): "Plugin unzip failed: \(what)"
        case .manifest(let error): "\(error)"
        case .pathEscape(let path): "Plugin package path escapes install root: \(path)"
        case .invalidID(let id): "Invalid plugin id: \(id)"
        case .alreadyInstalled(let id): "Plugin already installed: \(id)"
        case .notInstalled(let id): "Plugin not installed: \(id)"
        case .io(let what): "Plugin store I/O failed: \(what)"
        }
    }
}

/// registry.json 落地结构（spec 2.2）。
private struct PluginRegistry: Codable {
    var schema: Int
    var plugins: [PluginRecord]

    static let empty = PluginRegistry(schema: 1, plugins: [])
}

public final class PluginStore {
    public static let defaultRoot: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(
            "Library/Application Support/Inspire/plugins", isDirectory: true)

    private static let registryFileName = "registry.json"
    private static let manifestFileName = "manifest.json"
    private static let allowedExtensions: Set<String> = ["inspireplugin", "zip"]

    public let root: URL

    public init(root: URL = PluginStore.defaultRoot) {
        self.root = root
    }

    public func list() throws -> [PluginRecord] {
        let registry = try readRegistry()
        logOrphanDirectories(registered: registry.plugins.map { $0.manifest.id })
        return registry.plugins
    }

    // MARK: - 安装（spec 2.1 七步）

    public func install(
        package: URL, replace: Bool = true, sourceURL: String? = nil
    ) throws -> PluginRecord {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: package.path, isDirectory: &isDirectory), !isDirectory.boolValue
        else { throw PluginStoreError.packageNotFound(package.path) }
        let packageExtension = package.pathExtension.lowercased()
        guard Self.allowedExtensions.contains(packageExtension) else {
            throw PluginStoreError.unsupportedPackage(package.path)
        }

        let unpackRoot = fm.temporaryDirectory.appendingPathComponent(
            "inspire-plugin-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: unpackRoot, withIntermediateDirectories: true)
        } catch {
            throw PluginStoreError.io("create \(unpackRoot.path): \(error)")
        }
        defer { Self.removeTree(unpackRoot) }

        do {
            try LibraryPackImporter.unzip(package, to: unpackRoot)
        } catch {
            throw PluginStoreError.unzipFailed("\(error)")
        }

        let packageRoot = try Self.locatePackageRoot(in: unpackRoot)
        try Self.rejectSymlinksAndEscapes(at: packageRoot)
        let manifest = try Self.readManifest(
            in: packageRoot, packageExtension: packageExtension)
        guard
            let entry = LibraryPackImporter.resolve(file: manifest.entry, under: packageRoot)
        else {
            throw PluginStoreError.pathEscape("\(manifest.id): entry \(manifest.entry)")
        }
        guard fm.fileExists(atPath: entry.path) else {
            throw PluginStoreError.manifest(.invalid("entry not found: \(manifest.entry)"))
        }

        var registry = try readRegistry()
        let existingIndex = registry.plugins.firstIndex { $0.manifest.id == manifest.id }
        let finalDir = root.appendingPathComponent(manifest.id, isDirectory: true)
        let isInstalled = existingIndex != nil || fm.fileExists(atPath: finalDir.path)
        if isInstalled && !replace {
            throw PluginStoreError.alreadyInstalled(manifest.id)
        }

        let backup = try commit(packageRoot, to: finalDir)
        // 本地文件重装不带 sourceURL 时保留原更新源：否则用本地包更新一次 URL 装过的
        // 插件，更新检查就永久失效了。
        let keptSourceURL = sourceURL ?? existingIndex.flatMap { registry.plugins[$0].sourceURL }
        let record = PluginRecord(
            manifest: manifest,
            enabled: existingIndex.map { registry.plugins[$0].enabled } ?? true,
            installedAt: Int64(Date().timeIntervalSince1970 * 1000),
            directory: finalDir.path,
            sourceURL: keptSourceURL)
        if let existingIndex {
            registry.plugins[existingIndex] = record
        } else {
            registry.plugins.append(record)
        }
        registry.plugins.sort { $0.manifest.id < $1.manifest.id }
        do {
            try writeRegistry(registry)
        } catch {
            // registry 是唯一事实源：登记失败必须退回安装前的目录状态，
            // 否则会出现「记录是旧的、目录是新的」这种半装现场。
            Self.rollback(finalDir: finalDir, backup: backup)
            throw error
        }
        Self.removeTree(backup)
        return record
    }

    // MARK: - 状态变更

    public func setEnabled(id: String, enabled: Bool) throws {
        guard PluginManifest.isValidID(id) else { throw PluginStoreError.invalidID(id) }
        var registry = try readRegistry()
        guard let index = registry.plugins.firstIndex(where: { $0.manifest.id == id }) else {
            throw PluginStoreError.notInstalled(id)
        }
        registry.plugins[index].enabled = enabled
        try writeRegistry(registry)
    }

    public func uninstall(id: String) throws {
        guard PluginManifest.isValidID(id) else { throw PluginStoreError.invalidID(id) }
        var registry = try readRegistry()
        guard let index = registry.plugins.firstIndex(where: { $0.manifest.id == id }) else {
            throw PluginStoreError.notInstalled(id)
        }
        registry.plugins.remove(at: index)
        try writeRegistry(registry)
        // 登记先落盘：目录删不掉只会留一个孤儿目录（下次 list 记日志），不会留幽灵记录。
        Self.removeTree(root.appendingPathComponent(id, isDirectory: true))
    }

    // MARK: - 路径

    public func entryURL(for record: PluginRecord) throws -> URL {
        let dir = URL(fileURLWithPath: record.directory, isDirectory: true)
        guard let entry = LibraryPackImporter.resolve(file: record.manifest.entry, under: dir) else {
            throw PluginStoreError.pathEscape(
                "\(record.manifest.id): entry \(record.manifest.entry)")
        }
        guard FileManager.default.fileExists(atPath: entry.path) else {
            throw PluginStoreError.io("entry missing: \(entry.path)")
        }
        return entry
    }

    public func iconURL(for record: PluginRecord) -> URL? {
        guard let icon = record.manifest.icon, !icon.isEmpty else { return nil }
        let dir = URL(fileURLWithPath: record.directory, isDirectory: true)
        guard let url = LibraryPackImporter.resolve(file: icon, under: dir),
            FileManager.default.fileExists(atPath: url.path)
        else { return nil }
        return url
    }

    // MARK: - 解包布局

    /// 包根 = 含 manifest.json 的目录；最多下钻一层（第三方包常见 `<name>/manifest.json`）。
    private static func locatePackageRoot(in unpackRoot: URL) throws -> URL {
        let fm = FileManager.default
        if fm.fileExists(atPath: unpackRoot.appendingPathComponent(manifestFileName).path) {
            return unpackRoot
        }
        let names: [String]
        do {
            names = try fm.contentsOfDirectory(atPath: unpackRoot.path)
        } catch {
            throw PluginStoreError.io("list \(unpackRoot.path): \(error)")
        }
        var candidates: [URL] = []
        for name in names.sorted() where !name.hasPrefix(".") && name != "__MACOSX" {
            let sub = unpackRoot.appendingPathComponent(name, isDirectory: true)
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: sub.path, isDirectory: &isDirectory), isDirectory.boolValue,
                !LibraryPackImporter.isSymbolicLink(sub),
                fm.fileExists(atPath: sub.appendingPathComponent(manifestFileName).path)
            else { continue }
            candidates.append(sub)
        }
        guard candidates.count == 1, let only = candidates.first else {
            throw PluginStoreError.manifest(.notFound(unpackRoot.path))
        }
        return only
    }

    private static func rejectSymlinksAndEscapes(at packageRoot: URL) throws {
        guard
            let enumerator = FileManager.default.enumerator(
                at: packageRoot, includingPropertiesForKeys: nil)
        else { throw PluginStoreError.io("cannot enumerate \(packageRoot.path)") }
        for case let url as URL in enumerator {
            // 包内 symlink 整包拒绝（不解引用、不跳过）：zip 条目可链接到包外读穿。
            if LibraryPackImporter.isSymbolicLink(url) {
                enumerator.skipDescendants()
                throw PluginStoreError.pathEscape(url.path)
            }
            guard LibraryMigrationImporter.isInside(url, of: packageRoot) else {
                throw PluginStoreError.pathEscape(url.path)
            }
        }
    }

    private static func readManifest(
        in packageRoot: URL, packageExtension: String
    ) throws -> PluginManifest {
        let url = packageRoot.appendingPathComponent(manifestFileName)
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw PluginStoreError.manifest(.unreadable("\(url.path): \(error)"))
        }
        let source = detectSource(packageExtension: packageExtension, data: data)
        do {
            return try PluginManifestParser.parse(data: data, source: source)
        } catch let error as PluginManifestError {
            throw PluginStoreError.manifest(error)
        } catch {
            throw PluginStoreError.manifest(.unreadable("\(error)"))
        }
    }

    /// spec 1.2：缺 `schema`/`entry`/`type` 视为第三方包（其 manifest 只有 id/main/logo…）。
    private static func detectSource(
        packageExtension: String, data: Data
    ) -> PluginManifest.Source {
        if packageExtension == "inspireplugin" { return .inspire }
        guard let fields = jsonObject(data) else { return .inspire }
        let genericKeys = ["schema", "entry", "type"]
        return genericKeys.contains { fields[$0] != nil } ? .inspire : .thirdParty
    }

    private static func jsonObject(_ data: Data) -> [String: Any]? {
        do {
            return try JSONSerialization.jsonObject(with: data) as? [String: Any]
        } catch {
            // 非法 JSON 由 parse 统一报 unreadable；这里只负责挑字段风格。
            return nil
        }
    }

    // MARK: - 目录提交

    /// staging 复制 → 旧目录 rename 成 backup → staging rename 成安装目录。
    /// 返回 backup：登记成功后由调用方删除，登记失败时用它回滚。
    private func commit(_ packageRoot: URL, to finalDir: URL) throws -> URL? {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
        } catch {
            throw PluginStoreError.io("create \(root.path): \(error)")
        }
        let id = finalDir.lastPathComponent
        let staging = root.appendingPathComponent(
            "\(id).staging-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.copyItem(at: packageRoot, to: staging)
        } catch {
            Self.removeTree(staging)
            throw PluginStoreError.io("stage \(id): \(error)")
        }

        var backup: URL?
        do {
            if fm.fileExists(atPath: finalDir.path) {
                let previous = root.appendingPathComponent(
                    "\(id).backup-\(UUID().uuidString)", isDirectory: true)
                try fm.moveItem(at: finalDir, to: previous)
                backup = previous
            }
            try fm.moveItem(at: staging, to: finalDir)
        } catch {
            Self.rollback(finalDir: finalDir, backup: backup)
            Self.removeTree(staging)
            throw PluginStoreError.io("commit \(id): \(error)")
        }
        return backup
    }

    /// 删掉半成品安装位，把备份 rename 回安装位（rename 原子，不会留半棵树）。
    private static func rollback(finalDir: URL, backup: URL?) {
        removeTree(finalDir)
        guard let backup else { return }
        do {
            try FileManager.default.moveItem(at: backup, to: finalDir)
        } catch {
            NSLog("plugin rollback failed, old install kept at %@: %@", backup.path, "\(error)")
        }
    }

    private static func removeTree(_ url: URL?) {
        guard let url else { return }
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return }
        do {
            try fm.removeItem(at: url)
        } catch {
            NSLog("plugin store cleanup failed for %@: %@", url.path, "\(error)")
        }
    }

    // MARK: - registry

    private var registryURL: URL {
        root.appendingPathComponent(Self.registryFileName)
    }

    private func readRegistry() throws -> PluginRegistry {
        let url = registryURL
        guard FileManager.default.fileExists(atPath: url.path) else { return .empty }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw PluginStoreError.io("read \(url.path): \(error)")
        }
        do {
            return try JSONDecoder().decode(PluginRegistry.self, from: data)
        } catch {
            // 损坏不静默清空：清空等于把用户已装插件从列表里抹掉。
            throw PluginStoreError.io("decode \(url.path): \(error)")
        }
    }

    private func writeRegistry(_ registry: PluginRegistry) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            let data = try encoder.encode(registry)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try data.write(to: registryURL, options: .atomic)
        } catch {
            throw PluginStoreError.io("write \(registryURL.path): \(error)")
        }
    }

    private func logOrphanDirectories(registered: [String]) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path) else { return }
        let names: [String]
        do {
            names = try fm.contentsOfDirectory(atPath: root.path)
        } catch {
            NSLog("plugin store: cannot list %@: %@", root.path, "\(error)")
            return
        }
        let known = Set(registered)
        for name in names.sorted() where !name.hasPrefix(".") && !name.contains(".staging-")
            && !name.contains(".backup-")
        {
            var isDirectory: ObjCBool = false
            guard
                fm.fileExists(
                    atPath: root.appendingPathComponent(name).path, isDirectory: &isDirectory),
                isDirectory.boolValue
            else { continue }
            if !known.contains(name) {
                NSLog("plugin store: unregistered plugin directory ignored: %@", name)
            }
        }
    }
}
