import Foundation

/// 素材包（ZIP）导入：解包临时目录 → 识别布局 → 复用迁移内核/普通导入。
/// ZIP 解析交给 `/usr/bin/unzip`（禁自写解析器）；临时目录用完即删。
public struct LibraryPackImporter {
    public var idProvider: () -> String

    public init(idProvider: @escaping () -> String = { ItemID.generate() }) {
        self.idProvider = idProvider
    }

    /// 双形态：① `images/<ID>.info/` 布局 → 迁移内核；② 扁平素材 + `metadata.json`
    /// 清单 → 按清单映射 tags/folders；识别不了 → 普通批量导入 + warning。
    /// 非素材文件（README*/LICENSE*/metadata.json）跳过并记 warning。
    public func importPack(
        _ pack: URL,
        to target: URL,
        progress: ((Int, Int) -> Void)? = nil
    ) throws -> MigrationReport {
        let fm = FileManager.default
        guard fm.fileExists(atPath: pack.path) else {
            throw MigrationError.unzipFailed("pack not found: \(pack.path)")
        }
        let temp = fm.temporaryDirectory
            .appendingPathComponent("inspire-pack-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }

        try Self.unzip(pack, to: temp)
        let label = pack.deletingPathExtension().lastPathComponent

        if let libraryRoot = Self.findLibraryRoot(in: temp) {
            return try LibraryMigrationImporter(idProvider: idProvider).migrate(
                sourceLibrary: libraryRoot, to: target, sourceLabel: label,
                progress: progress)
        }
        if let (manifestRoot, manifest) = Self.findManifest(in: temp) {
            return try importManifest(
                manifest, root: manifestRoot, to: target, label: label,
                progress: progress)
        }
        return try degrade(from: temp, to: target, label: label, progress: progress)
    }

    // MARK: - 解包

    static func unzip(_ pack: URL, to destination: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-o", "-q", pack.path, "-d", destination.path]
        let stderr = Pipe()
        process.standardError = stderr
        do {
            try process.run()
        } catch {
            throw MigrationError.unzipFailed("\(error)")
        }
        let errData = stderr.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        // 0 = 成功；1 = 警告（多余字节等）但文件已解出，放行。
        guard process.terminationStatus == 0 || process.terminationStatus == 1 else {
            let message = String(data: errData, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw MigrationError.unzipFailed(
                message.isEmpty ? "exit \(process.terminationStatus)" : message)
        }
    }

    // MARK: - 形态①：images/*.info 布局

    static func findLibraryRoot(in unpacked: URL) -> URL? {
        let fm = FileManager.default
        func isLibrary(_ dir: URL) -> Bool {
            fm.fileExists(atPath: dir.appendingPathComponent("images").path)
        }
        if isLibrary(unpacked) { return unpacked }
        let names = (try? fm.contentsOfDirectory(atPath: unpacked.path)) ?? []
        for name in names.sorted() {
            let sub = unpacked.appendingPathComponent(name)
            guard !Self.isSymbolicLink(sub) else { continue }
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: sub.path, isDirectory: &isDir), isDir.boolValue
            else { continue }
            if isLibrary(sub) { return sub }
        }
        return nil
    }

    // MARK: - 形态②：扁平素材 + metadata.json 清单

    /// 扁平素材包清单（自造 schema，items.file 为相对包内路径）。
    struct PackManifest: Decodable {
        struct Item: Decodable {
            var file: String
            var name: String?
            var size: Int64?
            var btime: Int64?
            var mtime: Int64?
            var tags: [String]?
            var folders: [String]?
            var isDeleted: Bool?
            var url: String?
            var annotation: String?
            var modificationTime: Int64?
            var height: Int?
            var width: Int?
            var lastModified: Int64?
            var star: Int?
        }

        var applicationVersion: String?
        var folders: JSONValue?
        var tagsGroups: JSONValue?
        var items: [Item]?
    }

    static func findManifest(in unpacked: URL) -> (URL, PackManifest)? {
        let fm = FileManager.default
        func load(_ dir: URL) -> PackManifest? {
            let url = dir.appendingPathComponent("metadata.json")
            guard let data = try? Data(contentsOf: url),
                let manifest = try? JSONDecoder().decode(
                    PackManifest.self, from: data),
                !(manifest.items ?? []).isEmpty
            else { return nil }
            return manifest
        }
        if let m = load(unpacked) { return (unpacked, m) }
        let names = (try? fm.contentsOfDirectory(atPath: unpacked.path)) ?? []
        for name in names.sorted() {
            let sub = unpacked.appendingPathComponent(name)
            guard !Self.isSymbolicLink(sub) else { continue }
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: sub.path, isDirectory: &isDir), isDir.boolValue
            else { continue }
            if let m = load(sub) { return (sub, m) }
        }
        return nil
    }

    static func isSymbolicLink(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true
    }

    private func importManifest(
        _ manifest: PackManifest,
        root: URL,
        to target: URL,
        label: String,
        progress: ((Int, Int) -> Void)?
    ) throws -> MigrationReport {
        let store = try LibraryStore.create(at: target)
        let index = try IndexStore(
            path: target.appendingPathComponent("inspire/index.sqlite"))
        var report = MigrationReport()
        let origin = "library:\(label)"

        return try StoreWriteGate.shared.withLock {
            let mapping = try LibraryMigrationImporter.mapFolders(
                manifest.folders ?? .array([]), into: store, warnings: &report.warnings)
            report.foldersMapped = mapping.count
            try LibraryMigrationImporter.mergeTagsGroups(
                source: manifest.tagsGroups ?? .array([]), into: store,
                warnings: &report.warnings)

            let items = manifest.items ?? []
            let total = items.count
            progress?(0, total)
            for (offset, item) in items.enumerated() {
                let resolved = Self.resolve(file: item.file, under: root)
                guard let file = resolved else {
                    report.failed.append(
                        .init(sourceID: item.file, reason: "path escapes pack root"))
                    progress?(offset + 1, total)
                    continue
                }
                // M4：包内 symlink 条目一律不跟随（指向包外的已在 resolve 被拒）。
                guard !Self.isSymbolicLink(file) else {
                    report.failed.append(
                        .init(sourceID: item.file, reason: "symlink entry rejected"))
                    progress?(offset + 1, total)
                    continue
                }
                guard FileManager.default.fileExists(atPath: file.path) else {
                    report.failed.append(
                        .init(sourceID: item.file, reason: "file not found in pack"))
                    progress?(offset + 1, total)
                    continue
                }
                let outcome = Importer(store: store, index: index)
                    .importFile(file, idProvider: idProvider)
                report.warnings.append(contentsOf: outcome.warnings)
                switch outcome.outcome {
                case .imported(let id):
                    do {
                        try LibraryMigrationImporter.applyOverlay(
                            store: store, index: index, id: id, origin: origin,
                            originalName: file.lastPathComponent,
                            overlay: Self.overlay(for: item), folderMapping: mapping,
                            warnings: &report.warnings)
                        report.imported.append(id)
                    } catch {
                        try? FileManager.default.removeItem(at: store.itemDirURL(id: id))
                        try? index.remove(id: id)
                        report.failed.append(
                            .init(sourceID: item.file, reason: "\(error)"))
                    }
                case .skippedDuplicate(let existingID):
                    report.duplicates.append(
                        .init(sourceID: item.file, existingID: existingID))
                case .failed(let reason):
                    report.failed.append(.init(sourceID: item.file, reason: reason))
                }
                progress?(offset + 1, total)
            }
            return report
        }
    }

    private static func overlay(
        for item: PackManifest.Item
    ) -> LibraryMigrationImporter.SourceFieldOverlay {
        var overlay = LibraryMigrationImporter.SourceFieldOverlay(
            source: ItemMetadata(id: "", name: "", size: 0, btime: 0, mtime: 0, ext: ""))
        overlay.name = item.name
        overlay.size = item.size
        overlay.btime = item.btime
        overlay.mtime = item.mtime
        overlay.tags = item.tags
        overlay.folders = item.folders
        overlay.isDeleted = item.isDeleted
        overlay.url = item.url
        overlay.annotation = item.annotation
        overlay.modificationTime = item.modificationTime
        overlay.height = item.height
        overlay.width = item.width
        overlay.lastModified = item.lastModified
        overlay.star = item.star
        return overlay
    }

    /// 包内相对路径 → 绝对 URL；`..` 逃逸与 symlink 解析后落在 pack root 外一律拒绝
    /// （zip 条目可带指向包外的 symlink，不解析就跟随 = 读穿包边界）。
    static func resolve(file: String, under root: URL) -> URL? {
        guard !file.isEmpty else { return nil }
        let candidate = root.appendingPathComponent(file).standardizedFileURL
        guard LibraryMigrationImporter.isInside(candidate, of: root) else { return nil }
        return candidate
    }

    // MARK: - 降级：普通批量导入

    /// 识别不了布局：全部文件走普通导入（不丢素材）；README*/LICENSE*/metadata.json
    /// 这类包装/库元数据按非素材跳过并记 warning。
    private func degrade(
        from unpacked: URL,
        to target: URL,
        label: String,
        progress: ((Int, Int) -> Void)?
    ) throws -> MigrationReport {
        let fm = FileManager.default
        var report = MigrationReport()
        report.warnings.append(
            "unrecognized pack layout at \(unpacked.lastPathComponent); "
                + "falling back to plain import")

        guard
            let enumerator = fm.enumerator(
                at: unpacked, includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles])
        else {
            throw MigrationError.unzipFailed("cannot enumerate \(unpacked.path)")
        }
        var files: [URL] = []
        for case let url as URL in enumerator {
            if Self.isSymbolicLink(url) {
                // 不跟随指向包外的目录 symlink（enumerator 会继续下钻，须显式跳过子树）。
                enumerator.skipDescendants()
                report.warnings.append("skipped symlink entry: \(url.path)")
                continue
            }
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
            else { continue }
            let name = url.lastPathComponent
            if Self.isNonAssetFile(name) {
                report.warnings.append("skipped non-asset file: \(name)")
                continue
            }
            files.append(url)
        }
        files.sort { $0.path < $1.path }

        let store = try LibraryStore.create(at: target)
        let index = try IndexStore(
            path: target.appendingPathComponent("inspire/index.sqlite"))
        let total = files.count
        progress?(0, total)
        StoreWriteGate.shared.withLock {
            for (offset, file) in files.enumerated() {
                let outcome = Importer(store: store, index: index)
                    .importFile(file, idProvider: idProvider)
                report.warnings.append(contentsOf: outcome.warnings)
                switch outcome.outcome {
                case .imported(let id):
                    do {
                        // 降级路径没有源库字段可映射，只打来源标记。
                        try LibraryMigrationImporter.applyOverlay(
                            store: store, index: index, id: id,
                            origin: "library:\(label)",
                            originalName: file.lastPathComponent,
                            overlay: LibraryMigrationImporter.SourceFieldOverlay(),
                            folderMapping: [:], warnings: &report.warnings)
                        report.imported.append(id)
                    } catch {
                        try? fm.removeItem(at: store.itemDirURL(id: id))
                        try? index.remove(id: id)
                        report.failed.append(
                            .init(sourceID: file.lastPathComponent, reason: "\(error)"))
                    }
                case .skippedDuplicate(let existingID):
                    report.duplicates.append(
                        .init(sourceID: file.lastPathComponent, existingID: existingID))
                case .failed(let reason):
                    report.failed.append(
                        .init(sourceID: file.lastPathComponent, reason: reason))
                }
                progress?(offset + 1, total)
            }
        }
        return report
    }

    /// 包装性文件：不是素材，任何形态都不入库。
    static func isNonAssetFile(_ name: String) -> Bool {
        if name.lowercased() == "metadata.json" { return true }
        let upper = name.uppercased()
        for prefix in ["README", "LICENSE", "CHANGELOG", "AUTHORS", "NOTICE"] {
            if upper.hasPrefix(prefix) { return true }
        }
        return false
    }
}
