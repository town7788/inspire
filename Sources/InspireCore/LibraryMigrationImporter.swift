import Foundation

public enum MigrationError: Error, Equatable, CustomStringConvertible {
    case notALibrary(String)
    case targetInsideSource(source: String, target: String)
    case unzipFailed(String)

    public var description: String {
        switch self {
        case .notALibrary(let p): "Not a library: \(p)"
        case .targetInsideSource(let s, let t):
            "Target library \(t) is inside source \(s)"
        case .unzipFailed(let what): "Unzip failed: \(what)"
        }
    }
}

/// 迁移结果：计数由明细派生（imported/duplicates/failed 即各自数组长度）。
public struct MigrationReport: Equatable, Sendable {
    public struct Duplicate: Equatable, Sendable {
        /// 源库素材 ID（素材包扁平形态可能没有，给文件名）。
        public var sourceID: String
        /// 目标库中已存在的重复素材 ID。
        public var existingID: String
    }

    public struct Failure: Equatable, Sendable {
        public var sourceID: String
        public var reason: String
    }

    public var imported: [String]
    public var duplicates: [Duplicate]
    public var failed: [Failure]
    public var warnings: [String]
    /// 映射进目标库的源文件夹数（源无文件夹时为 0）。
    public var foldersMapped: Int

    public init(
        imported: [String] = [],
        duplicates: [Duplicate] = [],
        failed: [Failure] = [],
        warnings: [String] = [],
        foldersMapped: Int = 0
    ) {
        self.imported = imported
        self.duplicates = duplicates
        self.failed = failed
        self.warnings = warnings
        self.foldersMapped = foldersMapped
    }

    public var totalCount: Int {
        imported.count + duplicates.count + failed.count
    }
}

/// 通用素材库目录 → Inspire 库迁移导入器（headless）。
/// 源库只读：全部写操作只落在目标库路径（`migrate` 入口即校验目标不在源内）。
public struct LibraryMigrationImporter {
    public var idProvider: () -> String

    public init(idProvider: @escaping () -> String = { ItemID.generate() }) {
        self.idProvider = idProvider
    }

    /// 逐素材迁移：复制原件（保留名规则）→ 库内副本 sha256 判重 → 主色量化 →
    /// 15 字段 metadata（star 原样）→ inspire.json（source=`library:<库名>`）
    /// → 文件夹树/标签组映射 → 索引同步。
    public func migrate(
        sourceLibrary: URL,
        to target: URL,
        sourceLabel: String? = nil,
        progress: ((Int, Int) -> Void)? = nil
    ) throws -> MigrationReport {
        let reader = LibraryReader(rootURL: sourceLibrary)
        let fm = FileManager.default
        let hasMetadata = reader.isValid
        let hasImages = fm.fileExists(
            atPath: sourceLibrary.appendingPathComponent("images").path)
        guard hasMetadata || hasImages else {
            throw MigrationError.notALibrary(sourceLibrary.path)
        }
        guard !Self.isInside(target, of: sourceLibrary) else {
            throw MigrationError.targetInsideSource(
                source: sourceLibrary.path, target: target.path)
        }

        let label = sourceLabel ?? sourceLibrary.lastPathComponent
        let store = try LibraryStore.create(at: target)
        let index = try IndexStore(
            path: target.appendingPathComponent("inspire/index.sqlite"))
        var report = MigrationReport()

        return try StoreWriteGate.shared.withLock {
            let sourceMeta: LibraryMetadata
            if hasMetadata {
                sourceMeta = try reader.readLibraryMetadata()
            } else {
                sourceMeta = LibraryMetadata()
                report.warnings.append(
                    "missing library metadata.json; folders/tagsGroups left empty")
            }

            let mapping = try Self.mapFolders(
                sourceMeta.folders, into: store, warnings: &report.warnings)
            report.foldersMapped = mapping.count
            try Self.mergeTagsGroups(
                source: sourceMeta.tagsGroups, into: store, warnings: &report.warnings)

            let items = try reader.listItems()
            let infoDirCount = Self.countInfoDirs(at: sourceLibrary)
            if infoDirCount > items.count {
                report.warnings.append(
                    "skipped \(infoDirCount - items.count) item dir(s) without metadata.json")
            }

            let total = items.count
            progress?(0, total)
            for (offset, item) in items.enumerated() {
                let sourceID = item.meta.id.isEmpty
                    ? URL(fileURLWithPath: item.originalPath).deletingPathExtension()
                        .lastPathComponent
                    : item.meta.id
                guard !item.originalPath.isEmpty else {
                    report.failed.append(
                        .init(sourceID: sourceID, reason: "missing original file"))
                    continue
                }
                let original = URL(fileURLWithPath: item.originalPath)
                let outcome = Self.makeImporter(store: store, index: index)
                    .importFile(original, idProvider: idProvider)
                report.warnings.append(contentsOf: outcome.warnings)
                switch outcome.outcome {
                case .imported(let id):
                    do {
                        try Self.applyOverlay(
                            store: store, index: index, id: id, origin: "library:\(label)",
                            originalName: original.lastPathComponent,
                            overlay: .init(source: item.meta), folderMapping: mapping,
                            warnings: &report.warnings)
                        report.imported.append(id)
                    } catch {
                        try? fm.removeItem(at: store.itemDirURL(id: id))
                        try? index.remove(id: id)
                        report.failed.append(
                            .init(sourceID: sourceID, reason: "\(error)"))
                    }
                case .skippedDuplicate(let existingID):
                    report.duplicates.append(
                        .init(sourceID: sourceID, existingID: existingID))
                case .failed(let reason):
                    report.failed.append(.init(sourceID: sourceID, reason: reason))
                }
                progress?(offset + 1, total)
            }
            return report
        }
    }

    private static func makeImporter(store: LibraryStore, index: IndexStore) -> Importer {
        Importer(store: store, index: index)
    }

    static func countInfoDirs(at root: URL) -> Int {
        let images = root.appendingPathComponent("images")
        guard
            let names = try? FileManager.default.contentsOfDirectory(atPath: images.path)
        else { return 0 }
        return names.filter { $0.hasSuffix(".info") }.count
    }

    // MARK: - 路径边界

    /// `child` 是否位于 `parent` 内（含相等）。
    /// 两侧先规范化（symlink 解析 + 大小写不敏感比较）：
    /// `standardizedFileURL` 不跟链接；APFS 默认大小写不敏感，`MyLib` 与 `mylib/out` 同路径。
    static func isInside(_ child: URL, of parent: URL) -> Bool {
        let parentPath = canonicalPath(parent)
        let childPath = canonicalPath(child)
        if childPath.caseInsensitiveCompare(parentPath) == .orderedSame { return true }
        let prefix = parentPath.hasSuffix("/") ? parentPath : parentPath + "/"
        return childPath.lowercased().hasPrefix(prefix.lowercased())
    }

    /// 规范化为可比较的绝对路径：`resolvingSymlinksInPath` 对「中间是 symlink 且
    /// 尾部组件不存在」不解析中间链接，故先剥掉不存在的尾组件、解析剩余路径再拼回。
    static func canonicalPath(_ url: URL) -> String {
        let fm = FileManager.default
        var resolved = url.standardizedFileURL
        var missing: [String] = []
        while resolved.path != "/" && !fm.fileExists(atPath: resolved.path) {
            missing.append(resolved.lastPathComponent)
            resolved.deleteLastPathComponent()
        }
        resolved = resolved.resolvingSymlinksInPath()
        for name in missing.reversed() {
            resolved.appendPathComponent(name)
        }
        return resolved.path
    }

    // MARK: - 源库字段覆写

    /// 覆写到目标素材的源库字段（nil = 不覆盖，沿用导入管线实测值）。
    struct SourceFieldOverlay {
        var name: String?
        var size: Int64?
        var btime: Int64?
        var mtime: Int64?
        var ext: String?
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
        var palettes: [PaletteEntry]?

        /// 全 nil：只打来源标记、不改任何字段（降级导入用）。
        init() {}

        init(source: ItemMetadata) {
            name = source.name
            size = source.size
            btime = source.btime
            mtime = source.mtime
            ext = source.ext
            tags = source.tags
            folders = source.folders
            isDeleted = source.isDeleted
            url = source.url
            annotation = source.annotation
            modificationTime = source.modificationTime
            height = source.height
            width = source.width
            lastModified = source.lastModified
            star = source.star
            palettes = source.palettes
        }
    }

    /// 把源库字段覆写到已导入素材（name/15 字段/star/tags/url/annotation），
    /// folders 引用换新 ID；同时给 inspire.json 打 `library:<库名>` 来源标记并同步索引。
    static func applyOverlay(
        store: LibraryStore,
        index: IndexStore,
        id: String,
        origin: String,
        originalName: String,
        overlay: SourceFieldOverlay,
        folderMapping: [String: String],
        warnings: inout [String]
    ) throws {
        var meta = try store.readItemMetadata(id: id)
        if let v = overlay.name { meta.name = v }
        if let v = overlay.size { meta.size = v }
        if let v = overlay.btime { meta.btime = v }
        if let v = overlay.mtime { meta.mtime = v }
        if let v = overlay.ext { meta.ext = v }
        if let v = overlay.tags { meta.tags = v }
        if let v = overlay.isDeleted { meta.isDeleted = v }
        if let v = overlay.url { meta.url = v }
        if let v = overlay.annotation { meta.annotation = v }
        if let v = overlay.modificationTime { meta.modificationTime = v }
        if let v = overlay.lastModified { meta.lastModified = v }
        if let v = overlay.star { meta.star = v }
        // 宽高/主色以库内实测为准；解码失败（0/空）时回退源字段，避免丢信息。
        if meta.width == 0, let v = overlay.width { meta.width = v }
        if meta.height == 0, let v = overlay.height { meta.height = v }
        if meta.palettes.isEmpty, let v = overlay.palettes { meta.palettes = v }

        var mappedFolders: [String] = []
        for folderID in overlay.folders ?? [] {
            if let mapped = folderMapping[folderID] {
                if !mappedFolders.contains(mapped) { mappedFolders.append(mapped) }
            } else {
                warnings.append("item \(id): unknown folder \(folderID) dropped")
            }
        }
        meta.folders = mappedFolders

        var inspire = try store.readInspireMeta(id: id)
        inspire.source = SourceNote(originalName: originalName, origin: origin)
        try store.writeItemMetadata(meta)
        try store.writeInspireMeta(inspire, id: id)
        try index.upsert(meta: meta, inspire: inspire)
    }

    // MARK: - 库级结构映射

    /// 源库 folders 树 → 目标库 FolderRecord（ID 重映射、层级保留）。
    /// 返回 旧ID→新ID 映射；追加到目标库既有 folders 之后。
    static func mapFolders(
        _ source: JSONValue, into store: LibraryStore,
        warnings: inout [String]
    ) throws -> [String: String] {
        guard case .array(let entries) = source, !entries.isEmpty else { return [:] }

        struct RawFolder {
            var id: String
            var name: String
            var children: [String]
            var parentId: String?
        }
        var raw: [RawFolder] = []
        var seen: Set<String> = []
        for entry in entries {
            guard case .object(let obj) = entry, case .string(let id)? = obj["id"] else {
                warnings.append("malformed folder entry skipped: \(entry)")
                continue
            }
            guard seen.insert(id).inserted else {
                warnings.append("duplicate folder id \(id) skipped")
                continue
            }
            let name = (obj["name"]).flatMap {
                if case .string(let n) = $0 { return n }
                return nil
            } ?? ""
            let parentId = (obj["parentId"] ?? obj["parentID"]).flatMap {
                if case .string(let p) = $0 { return p }
                return nil
            }
            raw.append(
                RawFolder(
                    id: id, name: name,
                    children: FolderRecord.stringArray(obj["children"]),
                    parentId: parentId))
        }
        guard !raw.isEmpty else { return [:] }

        // 该格式有两种层级载体：children 数组，或仅 parentId 反查。
        var childOf: [String: [String]] = [:]
        for f in raw {
            if let p = f.parentId {
                childOf[p, default: []].append(f.id)
            }
        }
        let needsParentDerivation = raw.contains {
            $0.children.isEmpty && $0.parentId != nil
        }
        if needsParentDerivation {
            for i in raw.indices where raw[i].children.isEmpty {
                raw[i].children = childOf[raw[i].id] ?? []
            }
        }

        var mapping: [String: String] = [:]
        mapping.reserveCapacity(raw.count)
        for f in raw { mapping[f.id] = ItemID.generate() }

        var records: [FolderRecord] = []
        for f in raw {
            var children: [String] = []
            for child in f.children {
                if let mapped = mapping[child] {
                    if !children.contains(mapped) { children.append(mapped) }
                } else {
                    warnings.append("folder \(f.id): unknown child \(child) dropped")
                }
            }
            records.append(
                FolderRecord(id: mapping[f.id]!, name: f.name, children: children))
        }

        var lib = try store.readLibraryMetadata()
        var existing: [JSONValue]
        if case .array(let array) = lib.folders {
            existing = array
        } else {
            existing = []
        }
        existing.append(contentsOf: records.map { $0.toJSONValue() })
        lib.folders = .array(existing)
        lib.modificationTime = Date.nowMs
        try store.writeLibraryMetadata(lib)
        return mapping
    }

    /// 源 tagsGroups → 目标库 metadata：目标为空才写入，非空不覆盖（防丢既有分组）。
    static func mergeTagsGroups(
        source: JSONValue, into store: LibraryStore,
        warnings: inout [String]
    ) throws {
        let sourceIsEmpty: Bool = {
            if case .array(let a) = source { return a.isEmpty }
            return false
        }()
        guard !sourceIsEmpty else { return }
        var lib = try store.readLibraryMetadata()
        let targetIsEmpty: Bool = {
            if case .array(let a) = lib.tagsGroups { return a.isEmpty }
            return true
        }()
        if targetIsEmpty {
            lib.tagsGroups = source
            lib.modificationTime = Date.nowMs
            try store.writeLibraryMetadata(lib)
        } else if lib.tagsGroups != source {
            warnings.append("existing tagsGroups kept; source tagsGroups not merged")
        }
    }
}
