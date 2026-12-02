import Foundation
#if canImport(AppKit)
    import AppKit
#endif

public enum ImportError: Error, Equatable, CustomStringConvertible {
    case duplicate(existingID: String)
    case idExhausted
    case ioFailed(String)

    public var description: String {
        switch self {
        case .duplicate(let existingID):
            "Duplicate content (existing item \(existingID))"
        case .idExhausted: "Cannot allocate a free item ID"
        case .ioFailed(let what): "I/O failed: \(what)"
        }
    }
}

public struct ImportResult: Equatable, Sendable {
    public enum Outcome: Equatable, Sendable {
        case imported(id: String)
        case skippedDuplicate(id: String)
        case failed(String)
    }

    public var sourcePath: String
    public var outcome: Outcome
    /// 本次导入扫描中收集的非阻断警告（如跳过的损坏 inspire.json），不随 outcome 丢弃。
    public var warnings: [String]

    public init(sourcePath: String, outcome: Outcome, warnings: [String] = []) {
        self.sourcePath = sourcePath
        self.outcome = outcome
        self.warnings = warnings
    }
}

/// 导入管线：复制原件（只读保真）→ 对库内副本 SHA-256 → 判重 → 尺寸 → 缩略图 →
/// 10 主色 → 元数据落盘 → 更新索引行。copy 之后任一步失败回滚 `.info` 目录。
public struct Importer {
    public var store: LibraryStore
    public var index: IndexStore
    /// 成功导入（.imported）后的回调；duplicate/failed 不触发。
    public var importedHook: ImportHook?

    public init(store: LibraryStore, index: IndexStore) {
        self.store = store
        self.index = index
        self.importedHook = nil
    }

    public func importFile(
        _ source: URL, idProvider: @escaping () -> String = { ItemID.generate() }
    ) -> ImportResult {
        var warnings: [String] = []
        do {
            let id = try importFileThrowing(
                source, idProvider: idProvider, warnings: &warnings)
            importedHook?(id)
            return ImportResult(
                sourcePath: source.path, outcome: .imported(id: id), warnings: warnings)
        } catch let ImportError.duplicate(existingID) {
            return ImportResult(
                sourcePath: source.path, outcome: .skippedDuplicate(id: existingID),
                warnings: warnings)
        } catch {
            return ImportResult(
                sourcePath: source.path, outcome: .failed("\(error)"),
                warnings: warnings)
        }
    }

    /// 无收集器入口：警告落日志，不静默丢弃。
    @discardableResult
    public func importFileThrowing(
        _ source: URL, idProvider: @escaping () -> String = { ItemID.generate() }
    ) throws -> String {
        var warnings: [String] = []
        let id = try importFileThrowing(
            source, idProvider: idProvider, warnings: &warnings)
        for warning in warnings {
            NSLog("import warning: \(warning)")
        }
        return id
    }

    /// 扫描期警告（如 N2 跳过的损坏 inspire.json）通过 `warnings` 收集器带出；
    /// inout 在 throw 时保留已写入内容，duplicate/failed 路径的警告不丢。
    public func importFileThrowing(
        _ source: URL, idProvider: @escaping () -> String = { ItemID.generate() },
        warnings: inout [String]
    ) throws -> String {
        let fm = FileManager.default
        let ext = source.pathExtension.lowercased()

        // 目录占用（≠ itemExists 的 metadata.json 判据）：占用则重生成，避免污染既有 .info。
        var allocated: (id: String, dir: URL)?
        for _ in 0..<16 {
            let candidate = idProvider()
            let candidateDir = store.itemDirURL(id: candidate)
            if !fm.fileExists(atPath: candidateDir.path) {
                allocated = (candidate, candidateDir)
                break
            }
        }
        guard let (id, dir) = allocated else { throw ImportError.idExhausted }

        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            throw ImportError.ioFailed("\(error)")
        }

        do {
            // 原件复制进库（保留原文件名），之后永不改写。
            let dest = dir.appendingPathComponent(source.lastPathComponent)
            try fm.copyItem(at: source, to: dest)

            // 保留名冲突：改写为 <stem>-original.<ext> 落盘，真名记入 inspire.json.source。
            var stored = dest
            var sourceNote: SourceNote?
            if LibraryStore.isReservedOriginalName(dest.lastPathComponent) {
                let renamed = dir.appendingPathComponent(
                    LibraryStore.reservedOriginalName(dest.lastPathComponent))
                try fm.moveItem(at: dest, to: renamed)
                sourceNote = SourceNote(originalName: dest.lastPathComponent)
                stored = renamed
            }

            // 合同顺序：hash 锚定库内副本；判重走事实源（扫库内 inspire.json）。
            let hash = try Integrity.sha256(ofFile: stored)
            if let existing = try store.findItemID(bySHA256: hash, warnings: &warnings) {
                throw ImportError.duplicate(existingID: existing)
            }

            let values = try stored.resourceValues(forKeys: [
                .fileSizeKey, .creationDateKey, .contentModificationDateKey,
            ])
            let size = Int64(values.fileSize ?? 0)
            let btime = values.creationDate?.epochMs ?? Date.nowMs
            let mtime = values.contentModificationDate?.epochMs ?? btime

            // 非 ImageIO 可解码格式：宽高 0、无缩略图、无主色，仅元数据入库。
            var width = 0
            var height = 0
            var palette: PaletteExtractor.Result?
            if let dims = Thumbnailer.pixelSize(of: stored) {
                width = dims.width
                height = dims.height
            }
            do {
                try Thumbnailer.generate(from: stored, to: try store.thumbnailFileURL(id: id))
            } catch {
                // 缩略图失败不阻断导入（如格式边缘样本），元数据仍保留。
            }
            if let pal = try? PaletteExtractor.extract(from: stored) {
                palette = pal
            }

            let name = source.deletingPathExtension().lastPathComponent
            let meta = ItemMetadata(
                id: id, name: name, size: size, btime: btime, mtime: mtime, ext: ext,
                height: height, width: width,
                palettes: (palette?.colors ?? []).prefix(8).map {
                    let c = $0.rgb
                    return PaletteEntry(rgb: (c[0], c[1], c[2]), ratio: $0.pct)
                })
            let inspire = InspireMeta(
                sha256: hash, palette10: palette?.colors ?? [],
                foreground: palette?.foregroundHex, background: palette?.backgroundHex,
                source: sourceNote)

            try store.addItem(meta, ext: inspire)
            try index.upsert(meta: meta, inspire: inspire)
            return id
        } catch {
            throw Self.rollback(dir, because: error)
        }
    }

    /// copy 后失败的统一出口：清掉本次创建的 `.info` 目录；清理失败拼进错误不静默。
    private static func rollback(_ dir: URL, because error: Error) -> Error {
        do {
            try FileManager.default.removeItem(at: dir)
            return error
        } catch let rollbackError {
            return ImportError.ioFailed("\(error); rollback failed: \(rollbackError)")
        }
    }

    /// 文件夹批量导入（递归）。逐文件独立成败；枚举失败向上传播。
    /// 每个 `ImportResult.warnings` 携带该文件扫描期警告，整批聚合用 `results.flatMap(\.warnings)`。
    /// `onFileProcessed` 每处理完一个文件调用一次（进度按 item 计数，M3.5 残余③）。
    public func importFolder(
        _ folder: URL, recursive: Bool = true,
        idProvider: @escaping () -> String = { ItemID.generate() },
        onFileProcessed: (() -> Void)? = nil
    ) throws -> [ImportResult] {
        let fm = FileManager.default
        var results: [ImportResult] = []
        if recursive {
            guard
                let enumerator = fm.enumerator(
                    at: folder, includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles])
            else {
                throw ImportError.ioFailed("cannot enumerate \(folder.path)")
            }
            for case let file as URL in enumerator {
                do {
                    let values = try file.resourceValues(forKeys: [.isRegularFileKey])
                    guard values.isRegularFile == true else { continue }
                    results.append(importFile(file, idProvider: idProvider))
                } catch {
                    // 逐文件独立成败：单文件异常记 .failed，整批不中止、已得结果不丢。
                    results.append(
                        ImportResult(sourcePath: file.path, outcome: .failed("\(error)")))
                }
                onFileProcessed?()
            }
        } else {
            let names = try fm.contentsOfDirectory(atPath: folder.path)
            for name in names where !name.hasPrefix(".") {
                let file = folder.appendingPathComponent(name)
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: file.path, isDirectory: &isDir), !isDir.boolValue
                else { continue }
                results.append(importFile(file, idProvider: idProvider))
                onFileProcessed?()
            }
        }
        return results
    }

    /// 剪贴板导入（PNG/TIFF 表示优先）。
    public func importPasteboard(
        _ pasteboard: PasteboardReading = SystemPasteboard(),
        idProvider: @escaping () -> String = { ItemID.generate() }
    ) -> ImportResult? {
        guard let data = pasteboard.imageData(),
            let source = PasteboardWriting.tempFileURL(data: data)
        else { return nil }
        defer { try? FileManager.default.removeItem(at: source) }
        return importFile(source, idProvider: idProvider)
    }

}

// MARK: - 剪贴板抽象（可测试）

public protocol PasteboardReading {
    func imageData() -> Data?
}

public enum PasteboardWriting {
    public static func tempFileURL(data: Data) -> URL? {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("inspire-paste-\(UUID().uuidString).png")
        do {
            try data.write(to: url)
            return url
        } catch {
            return nil
        }
    }
}

public struct SystemPasteboard: PasteboardReading {
    public init() {}

    public func imageData() -> Data? {
        #if canImport(AppKit)
            let pb = NSPasteboard.general
            if let png = pb.data(forType: .png) { return png }
            return pb.data(forType: .tiff)
        #else
            return nil
        #endif
    }
}
