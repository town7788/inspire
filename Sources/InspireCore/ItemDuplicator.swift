import Foundation

public enum DuplicateError: Error, Equatable, CustomStringConvertible {
    case itemNotFound(String)
    case originalMissing(String)
    case io(String)

    public var description: String {
        switch self {
        case .itemNotFound(let id): "Item not found: \(id)"
        case .originalMissing(let id): "Original file missing: \(id)"
        case .io(let detail): "Duplicate failed: \(detail)"
        }
    }
}

/// 显式副本：与导入的 SHA 判重语义相反——用户明确要求复制时不跳过，
/// 否则「创建副本」会被重复导入规则吃掉。副本继承标签/文件夹/星级/调色板/AI 结果。
public struct ItemDuplicator {
    public let store: LibraryStore
    public let index: IndexStore
    public let suffix: String

    public init(store: LibraryStore, index: IndexStore, suffix: String = " 副本") {
        self.store = store
        self.index = index
        self.suffix = suffix
    }

    public func duplicate(
        id: String, newID: String = ItemID.generate(), now: Int64 = Date.nowMs
    ) throws -> String {
        guard store.itemExists(id: id) else { throw DuplicateError.itemNotFound(id) }
        let meta = try store.readItemMetadata(id: id)
        let inspire = try store.readInspireMeta(id: id)
        let source = try store.originalFileURL(id: id)
        let fm = FileManager.default
        guard fm.fileExists(atPath: source.path) else {
            throw DuplicateError.originalMissing(id)
        }

        let dir = store.itemDirURL(id: newID)
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            var dest = dir.appendingPathComponent(source.lastPathComponent)
            try fm.copyItem(at: source, to: dest)

            var newSource = inspire.source
            if LibraryStore.isReservedOriginalName(dest.lastPathComponent) {
                let renamed = dir.appendingPathComponent(
                    LibraryStore.reservedOriginalName(dest.lastPathComponent))
                try fm.moveItem(at: dest, to: renamed)
                newSource = SourceNote(originalName: dest.lastPathComponent)
                dest = renamed
            }

            try copyThumbnail(from: id, to: dest)

            var newMeta = meta
            newMeta.id = newID
            newMeta.name = meta.name + suffix
            newMeta.btime = now
            newMeta.mtime = now
            newMeta.modificationTime = now
            newMeta.lastModified = now

            var newInspire = inspire
            newInspire.source = newSource

            try store.addItem(newMeta, ext: newInspire)
            try index.upsert(meta: newMeta, inspire: newInspire)
            return newID
        } catch {
            // 副本目录是本次调用独占的，失败时只清自己，不碰原件。
            do {
                try fm.removeItem(at: dir)
            } catch let rollbackError {
                throw DuplicateError.io("\(error); rollback failed: \(rollbackError)")
            }
            throw error is DuplicateError ? error : DuplicateError.io("\(error)")
        }
    }

    /// 缩略图名跟随副本原件名（可能因保留名改写为 `*-original.ext`）。
    private func copyThumbnail(from id: String, to original: URL) throws {
        let fm = FileManager.default
        let thumb: URL
        do {
            thumb = try store.thumbnailFileURL(id: id)
        } catch {
            NSLog("duplicate: thumbnail url unavailable for \(id): \(error)")
            return
        }
        guard fm.fileExists(atPath: thumb.path) else { return }
        let base = original.deletingPathExtension().lastPathComponent
        let dest = original.deletingLastPathComponent()
            .appendingPathComponent("\(base)_thumbnail.png")
        if fm.fileExists(atPath: dest.path) { return }
        do {
            try fm.copyItem(at: thumb, to: dest)
        } catch {
            // 缩略图缺失可回退生成，不该让副本整体失败。
            NSLog("duplicate: thumbnail copy failed: \(error)")
        }
    }
}
