import Foundation
import TestKit

@testable import InspireCore

/// T3 整理数据层：文件夹 CRUD、标签/星级/备注/归属、批量、回收站、撤销命令。
final class OrganizeServiceTests {
    private func makeService() throws -> (OrganizeService, LibraryStore, IndexStore, URL) {
        let dir = try TestSupport.tempDir()
        let store = try LibraryStore.create(at: dir.appendingPathComponent("Demo.library"))
        let index = try IndexStore(
            path: store.rootURL.appendingPathComponent("inspire/index.sqlite"))
        return (OrganizeService(store: store, index: index), store, index, dir)
    }

    private func addItem(
        _ store: LibraryStore, _ index: IndexStore, id: String,
        tags: [String] = [], folders: [String] = []
    ) throws {
        let meta = ItemMetadata(
            id: id, name: id, size: 1, btime: 1, mtime: 1, ext: "png",
            tags: tags, folders: folders)
        let inspire = InspireMeta(sha256: "sha-\(id)")
        try store.addItem(meta, ext: inspire)
        try index.upsert(meta: meta, inspire: inspire)
    }

    func testFolderCRUDAndJSONRoundTrip() throws {
        let (service, store, _, _) = try makeService()
        let root = try service.createFolder(name: "设计")
        let child = try service.createFolder(name: "海报", parent: root.id)

        var listed = try service.listFolders()
        expectEqual(listed.count, 2)
        expectEqual(listed.first(where: { $0.id == root.id })?.children, [child.id])

        try service.renameFolder(id: child.id, name: "海报改")
        listed = try service.listFolders()
        expectEqual(listed.first(where: { $0.id == child.id })?.name, "海报改")

        // JSONValue 无损往返：旁路字段不动，改写后 encode→decode 等值。
        let lib = try store.readLibraryMetadata()
        expectEqual(lib.smartFolders, .array([]))
        expectEqual(lib.tagsGroups, .array([]))
        guard case .array(let entries) = lib.folders else {
            return fail("folders should be array")
        }
        expectEqual(entries.count, 2)
        let decoded = try JSONDecoder().decode(
            LibraryMetadata.self, from: JSONEncoder().encode(lib))
        expectEqual(decoded, lib)

        try service.deleteFolder(id: child.id)
        listed = try service.listFolders()
        expectEqual(listed.count, 1)
        expect(listed[0].children.isEmpty)

        try service.deleteFolder(id: root.id)
        expect(try service.listFolders().isEmpty)

        expectThrows(try service.createFolder(name: "x", parent: root.id)) { error in
            expectEqual(error as? OrganizeError, .folderNotFound(root.id))
        }
    }

    func testFolderDeleteStripsItemRefs() throws {
        let (service, store, index, _) = try makeService()
        let root = try service.createFolder(name: "R")
        let child = try service.createFolder(name: "C", parent: root.id)
        try addItem(
            store, index, id: "FOLDERITEM00001", folders: [child.id, "KEEPFOLDER00000"])

        try service.deleteFolder(id: root.id)
        expectEqual(
            try store.readItemMetadata(id: "FOLDERITEM00001").folders,
            ["KEEPFOLDER00000"])
        expect(try index.idsInFolders([child.id]).isEmpty)
        expectEqual(try index.idsInFolders(["KEEPFOLDER00000"]), ["FOLDERITEM00001"])

        // 删除不存在的文件夹 → folderNotFound。
        expectThrows(try service.deleteFolder(id: root.id)) { error in
            expectEqual(error as? OrganizeError, .folderNotFound(root.id))
        }
    }

    // M4：剥引用阶段失败 → 不删树，无「指向已删文件夹」的残留引用。
    func testDeleteFolderAbortOnUnstripableItemKeepsTree() throws {
        let (service, store, index, _) = try makeService()
        let folder = try service.createFolder(name: "R")
        try addItem(
            store, index, id: "STRIPITEM000001", folders: [folder.id])

        // 造一个无法 decode 的 item：目录在、metadata.json 是坏 JSON。
        let brokenID = "STRIPBROKEN0001"
        let brokenDir = store.itemDirURL(id: brokenID)
        try FileManager.default.createDirectory(
            at: brokenDir, withIntermediateDirectories: true)
        try Data("{not json".utf8).write(
            to: brokenDir.appendingPathComponent("metadata.json"))

        expectThrows(try service.deleteFolder(id: folder.id)) { error in
            guard case OrganizeError.folderRefsNotStripped(let failedID, let failures) =
                error
            else {
                return fail("expected folderRefsNotStripped, got \(error)")
            }
            expectEqual(failedID, folder.id)
            expect(failures.contains { $0.hasPrefix(brokenID) })
        }

        // 树保留（folder 仍在）；可读 item 的引用指向仍存在的文件夹 —— 无残留已删 ID。
        expect(try service.listFolders().contains { $0.id == folder.id })
        expectEqual(
            try store.readItemMetadata(id: "STRIPITEM000001").folders, [folder.id])
        expectEqual(try index.idsInFolders([folder.id]), ["STRIPITEM000001"])

        // 修复坏 item（换成合法 metadata，且不引用该文件夹）后删除成功（对照）。
        let fixed = ItemMetadata(
            id: brokenID, name: "fixed", size: 1, btime: 1, mtime: 1, ext: "png")
        try JSONEncoder().encode(fixed).write(
            to: brokenDir.appendingPathComponent("metadata.json"), options: .atomic)
        try service.deleteFolder(id: folder.id)
        expect(try service.listFolders().isEmpty)
        expectEqual(try store.readItemMetadata(id: "STRIPITEM000001").folders, [])
    }

    // M2 残余②：剥引用半程失败（索引写失败）→ 补偿回滚，事实源与文件夹树
    // 保持操作前状态，不留「半剥」引用。
    func testDeleteFolderIndexFailureRollsBackStrippedRefs() throws {
        let (service, store, index, _) = try makeService()
        let folder = try service.createFolder(name: "回滚夹")
        let id = "DELLSTRIP00001"
        try addItem(store, index, id: id, folders: [folder.id])
        index.close()  // 阶段 1b 的 index.upsert 抛错（writeItemMetadata 已成功）

        expectThrows(try service.deleteFolder(id: folder.id))

        // 事实源回滚：引用仍在（半程剥除被撤销）。
        expectEqual(try store.readItemMetadata(id: id).folders, [folder.id])
        // 文件夹树未动。
        expect(try service.listFolders().contains { $0.id == folder.id })
    }

    func testSetTagsWritesAndSyncsIndex() throws {
        let (service, store, index, _) = try makeService()
        let id = "TAGITEM00000001"
        try addItem(store, index, id: id)

        try service.setTags(id: id, tags: ["海报", "国潮"])
        expectEqual(try store.readItemMetadata(id: id).tags, ["海报", "国潮"])
        expectEqual(try index.idsByTags(["海报"], mode: .all), [id])
        expectEqual(try index.idsByTags(["海报", "国潮"], mode: .all), [id])
        expectEqual(try index.idsByTags(["海报", "摄影"], mode: .all), [])
        expectEqual(try index.idsByTags(["不存在"], mode: .any), [])

        try service.setTags(id: id, tags: [])
        expect(try store.readItemMetadata(id: id).tags.isEmpty)
        expect(try index.idsByTags(["海报"], mode: .all).isEmpty)
    }

    // M6：批量加/去标签（合并去重、索引同步、整批 undo/redo）。
    func testAddRemoveTagsBatchWithUndo() throws {
        let (service, store, index, _) = try makeService()
        let a = "ADDTAGITEM0001"
        let b = "ADDTAGITEM0002"
        try addItem(store, index, id: a, tags: ["base"])
        try addItem(store, index, id: b, tags: ["base", "x"])

        try service.addTags(["x", "y"], to: [a, b], undoable: true)
        expectEqual(try store.readItemMetadata(id: a).tags, ["base", "x", "y"])
        // b 已有 x：合并去重不重复追加。
        expectEqual(try store.readItemMetadata(id: b).tags, ["base", "x", "y"])
        expectEqual(try index.idsByTags(["y"], mode: .all), Set([a, b]))

        try service.removeTags(["x"], from: [a, b], undoable: true)
        expectEqual(try store.readItemMetadata(id: a).tags, ["base", "y"])
        expectEqual(try store.readItemMetadata(id: b).tags, ["base", "y"])
        expect(try index.idsByTags(["x"], mode: .all).isEmpty)
        expectEqual(try index.idsByTags(["y"], mode: .all), Set([a, b]))

        // LIFO undo ×2 → 原始标签；redo ×2 → 去标后状态。
        try service.undoStack.undo()
        expectEqual(try store.readItemMetadata(id: a).tags, ["base", "x", "y"])
        try service.undoStack.undo()
        expectEqual(try store.readItemMetadata(id: a).tags, ["base"])
        expectEqual(try store.readItemMetadata(id: b).tags, ["base", "x"])
        expectFalse(service.undoStack.canUndo)

        try service.undoStack.redo()
        try service.undoStack.redo()
        expectEqual(try store.readItemMetadata(id: a).tags, ["base", "y"])
        expectEqual(try store.readItemMetadata(id: b).tags, ["base", "y"])

        // 空入参 no-op：不入栈、不改数据。
        try service.addTags([], to: [a], undoable: true)
        expectEqual(try store.readItemMetadata(id: a).tags, ["base", "y"])
    }

    func testSetStarWritesMetadataFieldOnly() throws {
        let (service, store, index, _) = try makeService()
        let id = "STARITEM0000001"
        try addItem(store, index, id: id)
        expect(try store.readItemMetadata(id: id).star == nil)

        try service.setStar(id: id, star: 3)
        expectEqual(try store.readItemMetadata(id: id).star, 3)

        // star 只在 metadata.json；inspire.json 不出现该键。
        let metaURL = store.itemDirURL(id: id).appendingPathComponent("metadata.json")
        let metaObj = try JSONSerialization.jsonObject(
            with: Data(contentsOf: metaURL)) as? [String: Any]
        expectEqual(metaObj?["star"] as? Int, 3)
        let inspireURL = store.itemDirURL(id: id).appendingPathComponent("inspire.json")
        let inspireObj = try JSONSerialization.jsonObject(
            with: Data(contentsOf: inspireURL)) as? [String: Any]
        expectFalse(inspireObj?.keys.contains("star") ?? true)

        // 索引同步（star 列可筛）。
        expectEqual(try index.count(), 1)

        expectThrows(try service.setStar(id: id, star: 6)) { error in
            expectEqual(error as? OrganizeError, .invalidStar(6))
        }
        expectThrows(try service.setStar(id: id, star: -1)) { error in
            expectEqual(error as? OrganizeError, .invalidStar(-1))
        }

        try service.setStar(id: id, star: 0)
        expectEqual(try store.readItemMetadata(id: id).star, 0)
    }

    func testAnnotationAndFolderMembership() throws {
        let (service, store, index, _) = try makeService()
        let id = "ANNOTITEM000001"
        try addItem(store, index, id: id)
        let folder = try service.createFolder(name: "收藏夹")

        try service.setAnnotation(id: id, annotation: "重要参考")
        expectEqual(try store.readItemMetadata(id: id).annotation, "重要参考")

        try service.addToFolders(id: id, folderIDs: [folder.id])
        expectEqual(try store.readItemMetadata(id: id).folders, [folder.id])
        expectEqual(try index.idsInFolders([folder.id]), [id])

        // 重复加入幂等。
        try service.addToFolders(id: id, folderIDs: [folder.id])
        expectEqual(try store.readItemMetadata(id: id).folders, [folder.id])

        expectThrows(try service.addToFolders(id: id, folderIDs: ["NOPEFOLDER000"])) {
            error in
            expectEqual(error as? OrganizeError, .folderNotFound("NOPEFOLDER000"))
        }

        try service.removeFromFolders(id: id, folderIDs: [folder.id])
        expect(try store.readItemMetadata(id: id).folders.isEmpty)
        expect(try index.idsInFolders([folder.id]).isEmpty)
    }

    func testBatchOperations() throws {
        let (service, store, index, _) = try makeService()
        let ids = ["BATCHITEM000001", "BATCHITEM000002"]
        for id in ids { try addItem(store, index, id: id) }
        let folder = try service.createFolder(name: "批量夹")

        try service.setTags(ids: ids, tags: ["批量"])
        try service.setStar(ids: ids, star: 5)
        try service.setAnnotation(ids: ids, annotation: "batch note")
        try service.addToFolders(ids: ids, folderIDs: [folder.id])
        try service.softDelete(ids: ids)

        for id in ids {
            let meta = try store.readItemMetadata(id: id)
            expectEqual(meta.tags, ["批量"])
            expectEqual(meta.star, 5)
            expectEqual(meta.annotation, "batch note")
            expectEqual(meta.folders, [folder.id])
            expect(meta.isDeleted)
        }
        expectEqual(try index.idsByTags(["批量"], mode: .all).count, 2)
        expectEqual(try index.idsInFolders([folder.id]).count, 2)
        expectEqual(try store.listItems(includeDeleted: false).count, 0)
        expectEqual(try index.count(), 2)
    }

    // M3：批量中途失败 → 已应用子项回滚、无残留、不入 undo 栈。
    func testBatchFailureRollsBackAtomically() throws {
        let (service, store, index, _) = try makeService()
        let first = "ATOMITEM0000001"
        let missing = "ATOMMISS000001"
        let last = "ATOMITEM0000002"
        try addItem(store, index, id: first)
        try addItem(store, index, id: last)

        // 第 2 条 readOld 抛 itemNotFound：第 1 条已写入的 star 必须回滚。
        expectThrows(try service.setStar(ids: [first, missing, last], star: 5)) { error in
            expectEqual(error as? LibraryError, .itemNotFound(missing))
        }
        expect(try store.readItemMetadata(id: first).star == nil)
        expect(try store.readItemMetadata(id: last).star == nil)
        expectFalse(service.undoStack.canUndo)

        // undoable 批量同样全成或回滚，部分失败不入栈。
        expectThrows(
            try service.setTags(ids: [first, missing], tags: ["x"], undoable: true)
        ) { error in
            expectEqual(error as? LibraryError, .itemNotFound(missing))
        }
        expect(try store.readItemMetadata(id: first).tags.isEmpty)
        expectFalse(service.undoStack.canUndo)

        // 对照：全部有效时正常完成并入栈。
        try service.setTags(ids: [first, last], tags: ["ok"], undoable: true)
        expect(service.undoStack.canUndo)
        expectEqual(try store.readItemMetadata(id: first).tags, ["ok"])
        expectEqual(try store.readItemMetadata(id: last).tags, ["ok"])
    }

    func testSoftDeleteRestoreAndPurge() throws {
        let (service, store, index, _) = try makeService()
        let id = "PURGEITEM000001"
        try addItem(store, index, id: id)
        try service.setTags(id: id, tags: ["t1"])

        try service.softDelete(ids: [id])
        expect(try store.readItemMetadata(id: id).isDeleted)
        expectEqual(try store.listItems(includeDeleted: false).count, 0)
        expectEqual(try index.count(), 1)

        try service.restore(ids: [id])
        expectFalse(try store.readItemMetadata(id: id).isDeleted)
        expectEqual(try store.listItems(includeDeleted: false).count, 1)

        try service.purge(id: id)
        expectFalse(
            FileManager.default.fileExists(atPath: store.itemDirURL(id: id).path))
        expectEqual(try index.count(), 0)
        expect(try index.idsByTags(["t1"], mode: .all).isEmpty)

        expectThrows(try service.purge(id: id)) { error in
            expectEqual(error as? LibraryError, .itemNotFound(id))
        }
    }

    // M5：purge 后引用该素材的 undo/redo 命令出栈，其余命令仍可正常 undo。
    func testPurgeDropsReferencingUndoCommands() throws {
        let (service, store, index, _) = try makeService()
        let a = "PURGEUNDO00001"
        let b = "PURGEUNDO00002"
        try addItem(store, index, id: a)
        try addItem(store, index, id: b)

        try service.setStar(id: a, star: 3, undoable: true)  // 引用 a
        try service.setTags(id: b, tags: ["keep"], undoable: true)  // 引用 b（栈顶）

        try service.purge(id: a)
        expectFalse(
            FileManager.default.fileExists(atPath: store.itemDirURL(id: a).path))

        // 栈顶仍是 b 的 tags 命令：undo 不会碰已 purge 的 a。
        expect(service.undoStack.canUndo)
        try service.undoStack.undo()
        expect(try store.readItemMetadata(id: b).tags.isEmpty)
        expectFalse(service.undoStack.canUndo)
        expect(service.undoStack.canRedo)

        // redo 同样只作用于 b。
        try service.undoStack.redo()
        expectEqual(try store.readItemMetadata(id: b).tags, ["keep"])
    }

    // M5 变体：被 purge 素材的命令若在 redo 栈，同样被丢弃。
    func testPurgeDropsRedoCommands() throws {
        let (service, store, index, _) = try makeService()
        let a = "PURGEREDO00001"
        let b = "PURGEREDO00002"
        try addItem(store, index, id: a)
        try addItem(store, index, id: b)

        try service.setStar(id: a, star: 2, undoable: true)
        try service.undoStack.undo()  // a 的命令进入 redo 栈
        expect(service.undoStack.canRedo)

        try service.purge(id: a)
        expectFalse(service.undoStack.canRedo)
        expectFalse(service.undoStack.canUndo)

        // 其余命令不受影响：新命令照常入栈可撤销。
        try service.setTags(id: b, tags: ["x"], undoable: true)
        try service.undoStack.undo()
        expect(try store.readItemMetadata(id: b).tags.isEmpty)
    }

    func testUndoRedoJourney() throws {
        let (service, store, index, _) = try makeService()
        let id = "UNDOITEM0000001"
        try addItem(store, index, id: id)
        let folder = try service.createFolder(name: "撤销夹")

        try service.setTags(id: id, tags: ["a"], undoable: true)
        try service.setStar(id: id, star: 4, undoable: true)
        try service.setAnnotation(id: id, annotation: "note", undoable: true)
        try service.addToFolders(id: id, folderIDs: [folder.id], undoable: true)
        try service.softDelete(ids: [id], undoable: true)

        var meta = try store.readItemMetadata(id: id)
        expectEqual(meta.tags, ["a"])
        expectEqual(meta.star, 4)
        expectEqual(meta.annotation, "note")
        expectEqual(meta.folders, [folder.id])
        expect(meta.isDeleted)
        expect(service.undoStack.canUndo)
        expectFalse(service.undoStack.canRedo)

        // undo ×5（LIFO）→ 初始状态，索引同步回滚。
        for _ in 0..<5 { try service.undoStack.undo() }
        meta = try store.readItemMetadata(id: id)
        expectEqual(meta.tags, [])
        expectEqual(meta.star, nil)
        expectEqual(meta.annotation, "")
        expect(meta.folders.isEmpty)
        expectFalse(meta.isDeleted)
        expectFalse(service.undoStack.canUndo)
        expect(service.undoStack.canRedo)
        expect(try index.idsByTags(["a"], mode: .all).isEmpty)
        expect(try index.idsInFolders([folder.id]).isEmpty)

        // redo ×5 → 最终状态。
        for _ in 0..<5 { try service.undoStack.redo() }
        meta = try store.readItemMetadata(id: id)
        expectEqual(meta.tags, ["a"])
        expectEqual(meta.star, 4)
        expectEqual(meta.annotation, "note")
        expectEqual(meta.folders, [folder.id])
        expect(meta.isDeleted)
        expectFalse(service.undoStack.canRedo)
        expectEqual(try index.idsByTags(["a"], mode: .all), [id])
        expectEqual(try index.idsInFolders([folder.id]), [id])
    }

    func testNewOperationClearsRedoAndEmptyUndoNoop() throws {
        let (service, store, _, _) = try makeService()
        let id = "REDOITEM0000001"
        try addItem(service.store, service.index, id: id)

        try service.setTags(id: id, tags: ["first"], undoable: true)
        try service.undoStack.undo()
        expectEqual(try store.readItemMetadata(id: id).tags, [])
        expect(service.undoStack.canRedo)

        // 新的可撤销操作清空 redo：被 undo 过的 first 命令随之丢弃。
        try service.setTags(id: id, tags: ["second"], undoable: true)
        expectFalse(service.undoStack.canRedo)
        expectEqual(try store.readItemMetadata(id: id).tags, ["second"])

        try service.undoStack.undo()
        expectEqual(try store.readItemMetadata(id: id).tags, [])
        expectFalse(service.undoStack.canUndo)
        expect(service.undoStack.canRedo)
        // 空 undo 栈 no-op，不抛错。
        try service.undoStack.undo()
        expectFalse(service.undoStack.canUndo)
        expectEqual(try store.readItemMetadata(id: id).tags, [])

        try service.undoStack.redo()
        expectEqual(try store.readItemMetadata(id: id).tags, ["second"])
        expectFalse(service.undoStack.canRedo)
        // 空 redo 栈 no-op。
        try service.undoStack.redo()
        expectFalse(service.undoStack.canRedo)
        expectEqual(try store.readItemMetadata(id: id).tags, ["second"])
    }

    // M2 残余①：index.remove 失败时 dropCommands 仍须执行（defer）——
    // 原件目录已删，栈里不能留引用该素材的悬空命令（undo 会 itemNotFound 卡栈）。
    func testPurgeIndexFailureStillDropsCommands() throws {
        let (service, store, index, _) = try makeService()
        let id = "PURGEIDXFAIL01"
        try addItem(store, index, id: id)
        try service.setStar(id: id, star: 5, undoable: true)
        expect(service.undoStack.canUndo)

        index.close()  // 索引失效 → purge 的 index.remove 抛错
        expectThrows(try service.purge(id: id))

        expectFalse(
            FileManager.default.fileExists(atPath: store.itemDirURL(id: id).path))
        expectFalse(service.undoStack.canUndo)
    }

    // M2 残余①目录侧：目录删除失败时同样走 defer 丢弃命令，保持栈与实际状态一致。
    func testPurgeDirectoryFailureStillDropsCommands() throws {
        let (service, store, index, _) = try makeService()
        let id = "PURGEDIRFAIL01"
        try addItem(store, index, id: id)
        try service.setStar(id: id, star: 4, undoable: true)
        expect(service.undoStack.canUndo)

        let images = store.imagesURL
        // images/ 去写权限 → removeItem(.info) 失败（unlink 需要父目录写权限）。
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o500], ofItemAtPath: images.path)
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o700], ofItemAtPath: images.path)
        }
        expectThrows(try service.purge(id: id))

        // 删除失败：目录仍在；但命令已出栈，栈不留悬空引用。
        expect(
            FileManager.default.fileExists(atPath: store.itemDirURL(id: id).path))
        expectFalse(service.undoStack.canUndo)
    }

    // MARK: - UI-P0 T2：检查器可编辑标题/链接

    func testSetNameWritesMetadataAndIndexSearchable() throws {
        let (service, store, index, _) = try makeService()
        let id = "RENAMEITEM00001"
        try addItem(store, index, id: id)

        try service.setName(id: id, name: "  海边日落  ", undoable: true)

        // 首尾空白由服务层裁掉，落盘即最终值。
        expectEqual(try store.readItemMetadata(id: id).name, "海边日落")
        expect(try index.searchFTS("海边日落").contains(id))
        expect(try index.searchNameLike("海边").contains(id))
        expect(try index.searchPinyin("haibian").contains(id))
        expectEqual(try index.allItems().first(where: { $0.id == id })?.star, nil)

        try service.undoStack.undo()
        expectEqual(try store.readItemMetadata(id: id).name, id)
        expectFalse(try index.searchFTS("海边日落").contains(id))
    }

    func testSetNameRejectsBlankWithoutTouchingStore() throws {
        let (service, store, index, _) = try makeService()
        let id = "RENAMEBLANK0001"
        try addItem(store, index, id: id)

        expectThrows(try service.setName(id: id, name: "  \n ", undoable: true)) { error in
            expectEqual(error as? OrganizeError, .invalidName)
        }
        expectEqual(try store.readItemMetadata(id: id).name, id)
        // 被拒的写入不入 undo 栈：undo 不能把「没发生的变更」当成历史。
        expectFalse(service.undoStack.canUndo)
    }

    func testSetURLWritesMetadataAndIndexSearchable() throws {
        let (service, store, index, _) = try makeService()
        let id = "URLITEM00000001"
        try addItem(store, index, id: id)

        try service.setURL(id: id, url: "https://example.com/a", undoable: true)
        expectEqual(try store.readItemMetadata(id: id).url, "https://example.com/a")
        // unicode61 按标点切词，主机名以 `example` 词元进 FTS。
        expect(try index.searchFTS("example").contains(id))

        try service.undoStack.undo()
        expectEqual(try store.readItemMetadata(id: id).url, "")
    }
}
