import Foundation

public enum OrganizeError: Error, Equatable, CustomStringConvertible {
    case folderNotFound(String)
    case invalidStar(Int)
    case invalidName
    case malformedFolderEntry(String)
    case folderRefsNotStripped(folderID: String, failures: [String])

    public var description: String {
        switch self {
        case .folderNotFound(let id): "Folder not found: \(id)"
        case .invalidStar(let v): "Star must be 0...5, got \(v)"
        case .invalidName: "Item name must not be blank"
        case .malformedFolderEntry(let what): "Malformed folder entry: \(what)"
        case .folderRefsNotStripped(let folderID, let failures):
            "Folder \(folderID) not deleted; \(failures.count) item(s) failed to strip: "
                + failures.joined(separator: "; ")
        }
    }
}

// MARK: - 撤销命令

/// 可逆整理命令：`apply` 正向执行，`revert` 恢复到该命令执行前的状态。
/// `referencedIDs` = 命令涉及的素材 ID；素材被 purge 后指向它的命令必须出栈
/// （否则 undo 会 itemNotFound 卡栈）。
public protocol OrganizeCommand {
    var referencedIDs: Set<String> { get }
    func apply() throws
    func revert() throws
}

/// 命令栈：新命令入栈清空 redo；undo 执行 revert 后转入 redo，redo 反之。
/// 空栈 undo/redo 为 no-op（调用方用 canUndo/canRedo 禁用入口）。
public final class UndoStack {
    private var undoable: [any OrganizeCommand] = []
    private var redoable: [any OrganizeCommand] = []

    public var canUndo: Bool { !undoable.isEmpty }
    public var canRedo: Bool { !redoable.isEmpty }

    func push(_ command: any OrganizeCommand) {
        undoable.append(command)
        redoable.removeAll()
    }

    /// 丢弃引用了任一给定素材 ID 的命令（undo/redo 两侧都清）。
    public func dropCommands(referencing ids: Set<String>) {
        guard !ids.isEmpty else { return }
        undoable.removeAll { !$0.referencedIDs.isDisjoint(with: ids) }
        redoable.removeAll { !$0.referencedIDs.isDisjoint(with: ids) }
    }

    public func dropCommands(referencing id: String) {
        dropCommands(referencing: [id])
    }

    public func undo() throws {
        guard let command = undoable.last else { return }
        try command.revert()
        undoable.removeLast()
        redoable.append(command)
    }

    public func redo() throws {
        guard let command = redoable.last else { return }
        try command.apply()
        redoable.removeLast()
        undoable.append(command)
    }

    public func clear() {
        undoable.removeAll()
        redoable.removeAll()
    }
}

/// 标签写入：整批同值；revert 按条恢复各自旧值。
/// 批量加标签：apply 对每条合并去重，revert 按条恢复各自旧值。
struct AddTagsCommand: OrganizeCommand {
    let store: LibraryStore
    let index: IndexStore
    let ids: [String]
    let add: [String]
    let old: [[String]]
    var referencedIDs: Set<String> { Set(ids) }

    func apply() throws {
        for id in ids {
            try OrganizeService.applyAddTags(
                store: store, index: index, id: id, add: add)
        }
    }

    func revert() throws {
        for (id, tags) in zip(ids, old) {
            try OrganizeService.applyTags(store: store, index: index, ids: [id], tags: tags)
        }
    }
}

/// 批量去标签：apply 从当前标签移除指定项，revert 按条恢复旧值。
struct RemoveTagsCommand: OrganizeCommand {
    let store: LibraryStore
    let index: IndexStore
    let ids: [String]
    let remove: [String]
    let old: [[String]]
    var referencedIDs: Set<String> { Set(ids) }

    func apply() throws {
        for id in ids {
            try OrganizeService.applyRemoveTags(
                store: store, index: index, id: id, remove: remove)
        }
    }

    func revert() throws {
        for (id, tags) in zip(ids, old) {
            try OrganizeService.applyTags(store: store, index: index, ids: [id], tags: tags)
        }
    }
}

struct SetTagsCommand: OrganizeCommand {
    let store: LibraryStore
    let index: IndexStore
    let ids: [String]
    var referencedIDs: Set<String> { Set(ids) }
    let old: [[String]]
    let new: [String]

    func apply() throws {
        try OrganizeService.applyTags(store: store, index: index, ids: ids, tags: new)
    }

    func revert() throws {
        for (id, tags) in zip(ids, old) {
            try OrganizeService.applyTags(store: store, index: index, ids: [id], tags: tags)
        }
    }
}

/// 星级写入：old 与 ids 平行（nil = 此前未评分）。
struct SetStarCommand: OrganizeCommand {
    let store: LibraryStore
    let index: IndexStore
    let ids: [String]
    var referencedIDs: Set<String> { Set(ids) }
    let old: [Int?]
    let new: Int

    func apply() throws {
        for id in ids {
            try OrganizeService.applyStar(store: store, index: index, id: id, star: new)
        }
    }

    func revert() throws {
        for (id, star) in zip(ids, old) {
            try OrganizeService.applyStar(store: store, index: index, id: id, star: star)
        }
    }
}

struct SetAnnotationCommand: OrganizeCommand {
    let store: LibraryStore
    let index: IndexStore
    let ids: [String]
    var referencedIDs: Set<String> { Set(ids) }
    let old: [String]
    let new: String

    func apply() throws {
        for id in ids {
            try OrganizeService.applyAnnotation(
                store: store, index: index, id: id, annotation: new)
        }
    }

    func revert() throws {
        for (id, annotation) in zip(ids, old) {
            try OrganizeService.applyAnnotation(
                store: store, index: index, id: id, annotation: annotation)
        }
    }
}

/// 单行文本字段（标题/链接）写入：old 与 ids 平行，revert 逐条恢复旧值。
struct SetItemTextCommand: OrganizeCommand {
    let store: LibraryStore
    let index: IndexStore
    let ids: [String]
    var referencedIDs: Set<String> { Set(ids) }
    let field: OrganizeService.ItemText
    let old: [String]
    let new: String

    func apply() throws {
        for id in ids {
            try OrganizeService.applyText(
                store: store, index: index, id: id, field: field, value: new)
        }
    }

    func revert() throws {
        for (id, value) in zip(ids, old) {
            try OrganizeService.applyText(
                store: store, index: index, id: id, field: field, value: value)
        }
    }
}

/// 归属变更：apply 按 add/remove 增删，revert 恢复整段旧归属。
struct FoldersCommand: OrganizeCommand {
    enum Kind {
        case add
        case remove
    }

    let store: LibraryStore
    let index: IndexStore
    let ids: [String]
    var referencedIDs: Set<String> { Set(ids) }
    let folderIDs: [String]
    let kind: Kind
    let old: [[String]]

    func apply() throws {
        for id in ids {
            switch kind {
            case .add:
                try OrganizeService.applyAddFolders(
                    store: store, index: index, id: id, folderIDs: folderIDs)
            case .remove:
                try OrganizeService.applyRemoveFolders(
                    store: store, index: index, id: id, folderIDs: folderIDs)
            }
        }
    }

    func revert() throws {
        for (id, folders) in zip(ids, old) {
            try OrganizeService.applyFolders(
                store: store, index: index, id: id, folders: folders)
        }
    }
}

struct SetDeletedCommand: OrganizeCommand {
    let store: LibraryStore
    let index: IndexStore
    let ids: [String]
    var referencedIDs: Set<String> { Set(ids) }
    let old: [Bool]
    let new: Bool

    func apply() throws {
        try OrganizeService.applyDeleted(store: store, index: index, ids: ids, deleted: new)
    }

    func revert() throws {
        for (id, deleted) in zip(ids, old) {
            try OrganizeService.applyDeleted(store: store, index: index, ids: [id], deleted: deleted)
        }
    }
}

// MARK: - 整理服务

/// 整理数据层：文件夹树（库级 metadata.json）、素材标签/星级/备注/归属/回收站，
/// 每次变更同步 IndexStore；undoable 变更进 UndoStack。
public final class OrganizeService {
    public let store: LibraryStore
    public let index: IndexStore
    public let undoStack = UndoStack()

    public init(store: LibraryStore, index: IndexStore) {
        self.store = store
        self.index = index
    }

    // MARK: 文件夹 CRUD

    public func listFolders() throws -> [FolderRecord] {
        try store.readFolderRecords()
    }

    /// 新建文件夹；`parent` 非 nil 时挂到其 children（parent 必须存在）。
    public func createFolder(name: String, parent: String? = nil) throws -> FolderRecord {
        let record = FolderRecord(id: ItemID.generate(), name: name)
        try mutateFolders { entries in
            if let parent {
                guard let idx = entries.firstIndex(where: { FolderRecord.id(of: $0) == parent })
                else {
                    throw OrganizeError.folderNotFound(parent)
                }
                guard case .object(var obj) = entries[idx] else {
                    throw OrganizeError.malformedFolderEntry(parent)
                }
                var children = FolderRecord.stringArray(obj["children"])
                children.append(record.id)
                obj["children"] = .array(children.map { .string($0) })
                entries[idx] = .object(obj)
            }
            entries.append(record.toJSONValue())
        }
        return record
    }

    /// 重命名：只改目标记录的 name 键，其余键原样保留。
    public func renameFolder(id: String, name: String) throws {
        try mutateFolders { entries in
            guard let idx = entries.firstIndex(where: { FolderRecord.id(of: $0) == id }) else {
                throw OrganizeError.folderNotFound(id)
            }
            guard case .object(var obj) = entries[idx] else {
                throw OrganizeError.malformedFolderEntry(id)
            }
            obj["name"] = .string(name)
            entries[idx] = .object(obj)
        }
    }

    /// 删除文件夹及其子树。顺序保证「无残留引用」：先逐条剥掉各素材 metadata.folders
    /// 里的相关 ID（逐条容错收集 failures，未注册的孤儿目录只记 warning），全部成功
    /// 后再删树；中途失败时树仍在，不存在指向已删文件夹的残留 ID。
    public func deleteFolder(id: String) throws {
        let all = try listFolders()
        guard all.contains(where: { $0.id == id }) else {
            throw OrganizeError.folderNotFound(id)
        }
        var subtree: Set<String> = []
        var queue = [id]
        while let current = queue.popLast() {
            guard subtree.insert(current).inserted else { continue }
            if let record = all.first(where: { $0.id == current }) {
                queue.append(contentsOf: record.children)
            }
        }

        // 阶段 1a：先收集全部引用该子树的可读元数据（逐条容错）——任何一条读失败
        // 都在写入前中止，保证失败时连剥除动作都未发生。
        var failures: [String] = []
        var toStrip: [(id: String, meta: ItemMetadata)] = []
        for itemID in try store.listItemIDs() {
            do {
                let meta = try store.readItemMetadata(id: itemID)
                guard meta.folders.contains(where: { subtree.contains($0) }) else {
                    continue
                }
                toStrip.append((itemID, meta))
            } catch LibraryError.itemNotFound {
                // 未登记的孤儿 .info 目录（无 metadata.json）：无引用可剥，记警告继续。
                NSLog("deleteFolder \(id): skip unregistered item dir \(itemID)")
            } catch {
                failures.append("\(itemID): \(error)")
            }
        }
        guard failures.isEmpty else {
            throw OrganizeError.folderRefsNotStripped(folderID: id, failures: failures)
        }

        // 阶段 1b：全部可读后再逐条剥除并同步索引。任一条失败（含 write 成功但
        // index.upsert 失败的半程）补偿回滚全部已剥项——事实源/索引回到操作前
        // （M2 残余②），树保持未删，错误原样上抛。
        var applied: [(id: String, old: ItemMetadata)] = []
        do {
            for (itemID, current) in toStrip {
                // 先记账再应用：本条半程失败也纳入回滚范围。
                applied.append((itemID, current))
                var meta = current
                meta.folders = meta.folders.filter { !subtree.contains($0) }
                meta.modificationTime = Date.nowMs
                try store.writeItemMetadata(meta)
                try index.upsert(
                    meta: meta, inspire: try store.readInspireMeta(id: itemID))
            }
        } catch {
            for (itemID, old) in applied.reversed() {
                do {
                    try store.writeItemMetadata(old)
                    try index.upsert(
                        meta: old, inspire: try store.readInspireMeta(id: itemID))
                } catch {
                    // 回滚失败仅记录：原始错误仍须上报，不能被回滚错误掩盖。
                    NSLog("deleteFolder \(id): rollback failed for \(itemID): \(error)")
                }
            }
            throw error
        }

        // 阶段 2：剥引用全部成功后才删树。
        try mutateFolders { entries in
            entries.removeAll { value in
                guard let fid = FolderRecord.id(of: value) else { return false }
                return subtree.contains(fid)
            }
            for i in entries.indices {
                guard case .object(var obj) = entries[i],
                    case .array = obj["children"]
                else { continue }
                let children = FolderRecord.stringArray(obj["children"])
                guard children.contains(id) else { continue }
                obj["children"] = .array(
                    children.filter { $0 != id }.map { .string($0) })
                entries[i] = .object(obj)
            }
        }
    }

    // MARK: 素材字段

    /// 检查器可编辑的单行文本字段（标题 / 链接）。
    public enum ItemText {
        case name
        case url
    }

    /// 标题：空白名直接拒绝（网格/列表以名称为主标签，空名会让素材不可辨认）。
    public func setName(id: String, name: String, undoable: Bool = false) throws {
        try setName(ids: [id], name: name, undoable: undoable)
    }

    public func setName(ids: [String], name: String, undoable: Bool = false) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw OrganizeError.invalidName }
        try setText(ids: ids, field: .name, value: trimmed, undoable: undoable)
    }

    public func setURL(id: String, url: String, undoable: Bool = false) throws {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        try setText(ids: [id], field: .url, value: trimmed, undoable: undoable)
    }

    private func setText(
        ids: [String], field: ItemText, value: String, undoable: Bool
    ) throws {
        let olds: [String] = try applyBatch(
            ids: ids,
            readOld: { id in
                let meta = try self.store.readItemMetadata(id: id)
                return field == .name ? meta.name : meta.url
            },
            apply: { id, _ in
                try Self.applyText(
                    store: self.store, index: self.index, id: id, field: field, value: value)
            },
            rollback: { id, old in
                try Self.applyText(
                    store: self.store, index: self.index, id: id, field: field, value: old)
            })
        if undoable {
            undoStack.push(
                SetItemTextCommand(
                    store: store, index: index, ids: ids, field: field, old: olds, new: value))
        }
    }

    public func setTags(id: String, tags: [String], undoable: Bool = false) throws {
        try setTags(ids: [id], tags: tags, undoable: undoable)
    }

    public func setTags(ids: [String], tags: [String], undoable: Bool = false) throws {
        let olds: [[String]] = try applyBatch(
            ids: ids,
            readOld: { id in try self.store.readItemMetadata(id: id).tags },
            apply: { id, _ in
                try Self.applyTags(store: self.store, index: self.index, ids: [id], tags: tags)
            },
            rollback: { id, old in
                try Self.applyTags(store: self.store, index: self.index, ids: [id], tags: old)
            })
        if undoable {
            undoStack.push(
                SetTagsCommand(store: store, index: index, ids: ids, old: olds, new: tags))
        }
    }

    /// 批量加标签：逐 id 合并（已有标签去重、新标签保序追加）；整批一个 undo 命令。
    public func addTags(_ tags: [String], to ids: [String], undoable: Bool = false) throws {
        guard !ids.isEmpty, !tags.isEmpty else { return }
        let olds: [[String]] = try applyBatch(
            ids: ids,
            readOld: { id in try self.store.readItemMetadata(id: id).tags },
            apply: { id, _ in
                try Self.applyAddTags(
                    store: self.store, index: self.index, id: id, add: tags)
            },
            rollback: { id, old in
                try Self.applyTags(store: self.store, index: self.index, ids: [id], tags: old)
            })
        if undoable {
            undoStack.push(
                AddTagsCommand(store: store, index: index, ids: ids, add: tags, old: olds))
        }
    }

    /// 批量去标签：逐 id 移除指定标签（不存在的静默跳过）；整批一个 undo 命令。
    public func removeTags(_ tags: [String], from ids: [String], undoable: Bool = false)
        throws
    {
        guard !ids.isEmpty, !tags.isEmpty else { return }
        let olds: [[String]] = try applyBatch(
            ids: ids,
            readOld: { id in try self.store.readItemMetadata(id: id).tags },
            apply: { id, _ in
                try Self.applyRemoveTags(
                    store: self.store, index: self.index, id: id, remove: tags)
            },
            rollback: { id, old in
                try Self.applyTags(store: self.store, index: self.index, ids: [id], tags: old)
            })
        if undoable {
            undoStack.push(
                RemoveTagsCommand(
                    store: store, index: index, ids: ids, remove: tags, old: olds))
        }
    }

    public func setStar(id: String, star: Int, undoable: Bool = false) throws {
        try setStar(ids: [id], star: star, undoable: undoable)
    }

    public func setStar(ids: [String], star: Int, undoable: Bool = false) throws {
        guard (0...5).contains(star) else { throw OrganizeError.invalidStar(star) }
        let olds: [Int?] = try applyBatch(
            ids: ids,
            readOld: { id in try self.store.readItemMetadata(id: id).star },
            apply: { id, _ in
                try Self.applyStar(store: self.store, index: self.index, id: id, star: star)
            },
            rollback: { id, old in
                try Self.applyStar(store: self.store, index: self.index, id: id, star: old)
            })
        if undoable {
            undoStack.push(
                SetStarCommand(store: store, index: index, ids: ids, old: olds, new: star))
        }
    }

    public func setAnnotation(id: String, annotation: String, undoable: Bool = false) throws {
        try setAnnotation(ids: [id], annotation: annotation, undoable: undoable)
    }

    public func setAnnotation(ids: [String], annotation: String, undoable: Bool = false) throws
    {
        let olds: [String] = try applyBatch(
            ids: ids,
            readOld: { id in try self.store.readItemMetadata(id: id).annotation },
            apply: { id, _ in
                try Self.applyAnnotation(
                    store: self.store, index: self.index, id: id, annotation: annotation)
            },
            rollback: { id, old in
                try Self.applyAnnotation(
                    store: self.store, index: self.index, id: id, annotation: old)
            })
        if undoable {
            undoStack.push(
                SetAnnotationCommand(
                    store: store, index: index, ids: ids, old: olds, new: annotation))
        }
    }

    public func addToFolders(id: String, folderIDs: [String], undoable: Bool = false) throws {
        try addToFolders(ids: [id], folderIDs: folderIDs, undoable: undoable)
    }

    public func addToFolders(ids: [String], folderIDs: [String], undoable: Bool = false) throws
    {
        try requireFoldersExist(folderIDs)
        let olds: [[String]] = try applyBatch(
            ids: ids,
            readOld: { id in try self.store.readItemMetadata(id: id).folders },
            apply: { id, _ in
                try Self.applyAddFolders(
                    store: self.store, index: self.index, id: id, folderIDs: folderIDs)
            },
            rollback: { id, old in
                try Self.applyFolders(
                    store: self.store, index: self.index, id: id, folders: old)
            })
        if undoable {
            undoStack.push(
                FoldersCommand(
                    store: store, index: index, ids: ids, folderIDs: folderIDs,
                    kind: .add, old: olds))
        }
    }

    public func removeFromFolders(
        id: String, folderIDs: [String], undoable: Bool = false
    ) throws {
        try removeFromFolders(ids: [id], folderIDs: folderIDs, undoable: undoable)
    }

    public func removeFromFolders(
        ids: [String], folderIDs: [String], undoable: Bool = false
    ) throws {
        let olds: [[String]] = try applyBatch(
            ids: ids,
            readOld: { id in try self.store.readItemMetadata(id: id).folders },
            apply: { id, _ in
                try Self.applyRemoveFolders(
                    store: self.store, index: self.index, id: id, folderIDs: folderIDs)
            },
            rollback: { id, old in
                try Self.applyFolders(
                    store: self.store, index: self.index, id: id, folders: old)
            })
        if undoable {
            undoStack.push(
                FoldersCommand(
                    store: store, index: index, ids: ids, folderIDs: folderIDs,
                    kind: .remove, old: olds))
        }
    }

    public func softDelete(ids: [String], undoable: Bool = false) throws {
        try setDeleted(ids: ids, deleted: true, undoable: undoable)
    }

    public func restore(ids: [String], undoable: Bool = false) throws {
        try setDeleted(ids: ids, deleted: false, undoable: undoable)
    }

    /// 彻底删除：移除 .info 目录 + 素引行（不可撤销）。
    /// 同时丢弃 undo/redo 栈中引用该素材的命令，防止残留命令 undo 时 itemNotFound 卡栈。
    public func purge(id: String) throws {
        let dir = store.itemDirURL(id: id)
        // defer：目录删除/索引删除任一步失败也必须丢弃引用命令（M2 残余①）——
        // 目录删除可能已半程删掉素材，索引失败时命令指向的素材已不在，栈不能留悬空引用。
        defer { undoStack.dropCommands(referencing: id) }
        guard FileManager.default.fileExists(atPath: dir.path) else {
            throw LibraryError.itemNotFound(id)
        }
        try FileManager.default.removeItem(at: dir)
        try index.remove(id: id)
    }

    // MARK: 内部：写入 + 索引同步

    private func setDeleted(ids: [String], deleted: Bool, undoable: Bool) throws {
        let olds: [Bool] = try applyBatch(
            ids: ids,
            readOld: { id in try self.store.readItemMetadata(id: id).isDeleted },
            apply: { id, _ in
                try Self.applyDeleted(
                    store: self.store, index: self.index, ids: [id], deleted: deleted)
            },
            rollback: { id, old in
                try Self.applyDeleted(
                    store: self.store, index: self.index, ids: [id], deleted: old)
            })
        if undoable {
            undoStack.push(
                SetDeletedCommand(
                    store: store, index: index, ids: ids, old: olds, new: deleted))
        }
    }

    /// 批量逐条「读旧值 → 应用」：第 i 条失败时回滚 0..<i 已应用子项（含当前条可能的
    /// 半程写入）后重抛——批量要么全成，要么无残留、无 undo 入栈。
    private func applyBatch<T>(
        ids: [String],
        readOld: (String) throws -> T,
        apply: (String, T) throws -> Void,
        rollback: (String, T) throws -> Void
    ) throws -> [T] {
        var olds: [T] = []
        olds.reserveCapacity(ids.count)
        var applied: [(id: String, old: T)] = []
        func rollbackApplied() {
            for (aid, aold) in applied.reversed() {
                do {
                    try rollback(aid, aold)
                } catch {
                    // 回滚失败仅记录：原始错误仍须上报，不能被回滚错误掩盖。
                    NSLog("batch rollback failed for \(aid): \(error)")
                }
            }
        }
        for id in ids {
            let old: T
            do {
                old = try readOld(id)
            } catch {
                rollbackApplied()
                throw error
            }
            applied.append((id, old))
            do {
                try apply(id, old)
            } catch {
                rollbackApplied()
                throw error
            }
            olds.append(old)
        }
        return olds
    }

    private func requireFoldersExist(_ folderIDs: [String]) throws {
        guard !folderIDs.isEmpty else { return }
        let existing = Set(try listFolders().map(\.id))
        for folderID in folderIDs where !existing.contains(folderID) {
            throw OrganizeError.folderNotFound(folderID)
        }
    }

    private func mutateFolders(_ body: (inout [JSONValue]) throws -> Void) throws {
        var lib = try store.readLibraryMetadata()
        var entries: [JSONValue]
        if case .array(let array) = lib.folders {
            entries = array
        } else {
            entries = []
        }
        try body(&entries)
        lib.folders = .array(entries)
        lib.modificationTime = Date.nowMs
        try store.writeLibraryMetadata(lib)
    }

    static func applyTags(
        store: LibraryStore, index: IndexStore, ids: [String], tags: [String]
    ) throws {
        for id in ids {
            var meta = try store.readItemMetadata(id: id)
            meta.tags = tags
            try write(store: store, index: index, meta: meta)
        }
    }

    static func applyAddTags(
        store: LibraryStore, index: IndexStore, id: String, add: [String]
    ) throws {
        var meta = try store.readItemMetadata(id: id)
        for tag in add where !meta.tags.contains(tag) {
            meta.tags.append(tag)
        }
        try write(store: store, index: index, meta: meta)
    }

    static func applyRemoveTags(
        store: LibraryStore, index: IndexStore, id: String, remove: [String]
    ) throws {
        var meta = try store.readItemMetadata(id: id)
        let drop = Set(remove)
        meta.tags = meta.tags.filter { !drop.contains($0) }
        try write(store: store, index: index, meta: meta)
    }

    static func applyStar(
        store: LibraryStore, index: IndexStore, id: String, star: Int?
    ) throws {
        var meta = try store.readItemMetadata(id: id)
        meta.star = star
        try write(store: store, index: index, meta: meta)
    }

    static func applyAnnotation(
        store: LibraryStore, index: IndexStore, id: String, annotation: String
    ) throws {
        var meta = try store.readItemMetadata(id: id)
        meta.annotation = annotation
        try write(store: store, index: index, meta: meta)
    }

    static func applyText(
        store: LibraryStore, index: IndexStore, id: String, field: OrganizeService.ItemText,
        value: String
    ) throws {
        var meta = try store.readItemMetadata(id: id)
        switch field {
        case .name: meta.name = value
        case .url: meta.url = value
        }
        try write(store: store, index: index, meta: meta)
    }

    static func applyFolders(
        store: LibraryStore, index: IndexStore, id: String, folders: [String]
    ) throws {
        var meta = try store.readItemMetadata(id: id)
        meta.folders = folders
        try write(store: store, index: index, meta: meta)
    }

    static func applyAddFolders(
        store: LibraryStore, index: IndexStore, id: String, folderIDs: [String]
    ) throws {
        var meta = try store.readItemMetadata(id: id)
        var folders = meta.folders
        for folderID in folderIDs where !folders.contains(folderID) {
            folders.append(folderID)
        }
        meta.folders = folders
        try write(store: store, index: index, meta: meta)
    }

    static func applyRemoveFolders(
        store: LibraryStore, index: IndexStore, id: String, folderIDs: [String]
    ) throws {
        var meta = try store.readItemMetadata(id: id)
        let removal = Set(folderIDs)
        meta.folders = meta.folders.filter { !removal.contains($0) }
        try write(store: store, index: index, meta: meta)
    }

    static func applyDeleted(
        store: LibraryStore, index: IndexStore, ids: [String], deleted: Bool
    ) throws {
        for id in ids {
            try store.setDeleted(id: id, deleted)
            let meta = try store.readItemMetadata(id: id)
            try index.upsert(meta: meta, inspire: try store.readInspireMeta(id: id))
        }
    }

    private static func write(store: LibraryStore, index: IndexStore, meta: ItemMetadata)
        throws
    {
        var meta = meta
        meta.modificationTime = Date.nowMs
        try store.writeItemMetadata(meta)
        try index.upsert(meta: meta, inspire: try store.readInspireMeta(id: meta.id))
    }
}
