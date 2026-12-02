import Foundation
import TestKit

@testable import InspireCore

final class IndexTests {
    private func importedStore() throws -> (LibraryStore, IndexStore, URL) {
        let dir = try TestSupport.tempDir()
        let store = try LibraryStore.create(at: dir.appendingPathComponent("Demo.library"))
        let index = try IndexStore(
            path: store.rootURL.appendingPathComponent("inspire/index.sqlite"))
        return (store, index, dir)
    }

    func testRebuildAndFTSQuery() throws {
        let (store, index, dir) = try importedStore()
        let src = dir.appendingPathComponent("莱州2.png")
        try TestSupport.makePNG(at: src, r: 1, g: 2, b: 3)
        let id = try Importer(store: store, index: index).importFileThrowing(src)

        try index.rebuild(store: store)
        expectEqual(try index.count(), 1)

        // FTS 前缀命中（unicode61 下「莱州2」为单 token）。
        expectEqual(try index.searchFTS("莱州*"), [id])
        expect(try index.searchFTS("不存在*").isEmpty)
        index.close()
    }

    func testPinyinInitialsHit() throws {
        let (store, index, dir) = try importedStore()
        let src = dir.appendingPathComponent("测试样张.png")
        try TestSupport.makePNG(at: src, r: 5, g: 5, b: 5)
        let id = try Importer(store: store, index: index).importFileThrowing(src)

        try index.rebuild(store: store)

        // 首字母命中：测试样张 → ceshiyangzhang / csyz
        expectEqual(try index.searchPinyin("csyz"), [id])
        // 全拼命中。
        expectEqual(try index.searchPinyin("ceshi"), [id])
        // 子串兜底。
        expectEqual(try index.searchNameLike("样张"), [id])
        index.close()
    }

    func testUpsertAndRemove() throws {
        let (store, index, dir) = try importedStore()
        let src = dir.appendingPathComponent("x.png")
        try TestSupport.makePNG(at: src, r: 0, g: 0, b: 0)
        let id = try Importer(store: store, index: index).importFileThrowing(src)

        try index.rebuild(store: store)

        var meta = try store.readItemMetadata(id: id)
        meta.name = "新名字"
        try store.writeItemMetadata(meta)
        try index.upsert(meta: meta, inspire: try store.readInspireMeta(id: id))
        expectEqual(try index.searchNameLike("新名字"), [id])

        try index.remove(id: id)
        expectEqual(try index.count(), 0)
        index.close()
    }

    func testDeletedFlagIndexed() throws {
        let (store, index, dir) = try importedStore()
        let src = dir.appendingPathComponent("y.png")
        try TestSupport.makePNG(at: src, r: 7, g: 7, b: 7)
        let id = try Importer(store: store, index: index).importFileThrowing(src)

        try index.rebuild(store: store)
        try store.setDeleted(id: id, true)
        try index.upsert(
            meta: try store.readItemMetadata(id: id), inspire: try store.readInspireMeta(id: id))

        // 回收站素材仍在索引里（由查询层按 is_deleted 过滤）。
        expectEqual(try index.count(), 1)
        index.close()
    }

    func testImportUpdatesIndexWithoutRebuild() throws {
        let (store, index, dir) = try importedStore()
        let src = dir.appendingPathComponent("即时索引.png")
        try TestSupport.makePNG(at: src, r: 11, g: 22, b: 33)
        let id = try Importer(store: store, index: index).importFileThrowing(src)

        // 不调 rebuild：导入管线已直接更新索引行。
        expectEqual(try index.count(), 1)
        expectEqual(try index.searchFTS("即时*"), [id])
        expectEqual(try index.searchPinyin("jssy"), [id])
        expectEqual(try index.searchNameLike("即时"), [id])
        index.close()
    }

    func testPaletteColumnPopulated() throws {
        let (store, index, dir) = try importedStore()
        let src = dir.appendingPathComponent("色卡.png")
        try TestSupport.makeSplitPNG(at: src, left: (255, 0, 0), right: (0, 0, 255))
        let id = try Importer(store: store, index: index).importFileThrowing(src)

        let inspire = try store.readInspireMeta(id: id)
        expectFalse(inspire.palette10.isEmpty)
        let json = try unwrap(index.paletteJSON(id: id))
        let decoded = try JSONDecoder().decode([NamedColor].self, from: Data(json.utf8))
        expectEqual(decoded, inspire.palette10)
        index.close()
    }

    func testBadQueryOnInvalidFTS() throws {
        let (_, index, _) = try importedStore()
        expectThrows(try index.searchFTS("a AND")) { error in
            guard case LibraryError.badQuery = error else {
                return fail("expected badQuery, got \(error)")
            }
        }
        index.close()
    }

    func testLikeWildcardsEscaped() throws {
        let (store, index, dir) = try importedStore()
        let withPct = dir.appendingPathComponent("100%off.png")
        let plain = dir.appendingPathComponent("plain.png")
        try TestSupport.makePNG(at: withPct, r: 1, g: 1, b: 1)
        try TestSupport.makePNG(at: plain, r: 2, g: 2, b: 2)
        let importer = Importer(store: store, index: index)
        let pctID = try importer.importFileThrowing(withPct)
        _ = try importer.importFileThrowing(plain)

        // 输入中的 % 按字面匹配：只有名字真含 % 的素材命中。
        expectEqual(try index.searchNameLike("%"), [pctID])
        expectEqual(try index.searchNameLike("100%o"), [pctID])
        index.close()
    }

    // 标签规范化表：upsert 同步、AND/OR 查询、remove 清行、rebuild 后一致。
    func testItemTagsIndexedAndQueried() throws {
        let (store, index, _) = try importedStore()
        let a = ItemMetadata(
            id: "TAGAAAAAAAAAAA", name: "a", size: 1, btime: 1, mtime: 1, ext: "png",
            tags: ["海报", "国潮"])
        let b = ItemMetadata(
            id: "TAGBBBBBBBBBBB", name: "b", size: 1, btime: 1, mtime: 1, ext: "png",
            tags: ["国潮", "摄影"])
        try store.addItem(a, ext: InspireMeta(sha256: "sa"))
        try store.addItem(b, ext: InspireMeta(sha256: "sb"))
        try index.upsert(meta: a, inspire: InspireMeta(sha256: "sa"))
        try index.upsert(meta: b, inspire: InspireMeta(sha256: "sb"))

        expectEqual(
            try index.idsByTags(["海报", "国潮"], mode: .all), ["TAGAAAAAAAAAAA"])
        expectEqual(
            try index.idsByTags(["海报", "摄影"], mode: .all), [])
        expectEqual(
            try index.idsByTags(["海报", "摄影"], mode: .any),
            ["TAGAAAAAAAAAAA", "TAGBBBBBBBBBBB"])
        expectEqual(try index.idsByTags([], mode: .all), [])

        // upsert 先清后插：去掉 a 的「国潮」后 AND 不再命中。
        var a2 = a
        a2.tags = ["海报"]
        try index.upsert(meta: a2, inspire: InspireMeta(sha256: "sa"))
        expectEqual(try index.idsByTags(["海报", "国潮"], mode: .all), [])

        // rebuild 后与事实源一致。
        try index.rebuild(store: store)
        expectEqual(
            try index.idsByTags(["海报", "国潮"], mode: .all), ["TAGAAAAAAAAAAA"])

        try index.remove(id: "TAGAAAAAAAAAAA")
        expectEqual(try index.idsByTags(["海报"], mode: .all), [])
        index.close()
    }

    // 文件夹规范化表：直接归属查询、多文件夹并集、rebuild 后一致。
    func testItemFoldersIndexedAndQueried() throws {
        let (store, index, _) = try importedStore()
        let a = ItemMetadata(
            id: "FLDAAAAAAAAAAAA", name: "a", size: 1, btime: 1, mtime: 1, ext: "png",
            folders: ["F1"])
        let b = ItemMetadata(
            id: "FLDBBBBBBBBBBBB", name: "b", size: 1, btime: 1, mtime: 1, ext: "png",
            folders: ["F1", "F2"])
        try store.addItem(a, ext: InspireMeta(sha256: "fa"))
        try store.addItem(b, ext: InspireMeta(sha256: "fb"))
        try index.upsert(meta: a, inspire: InspireMeta(sha256: "fa"))
        try index.upsert(meta: b, inspire: InspireMeta(sha256: "fb"))

        expectEqual(
            try index.idsInFolders(["F1"]), ["FLDAAAAAAAAAAAA", "FLDBBBBBBBBBBBB"])
        expectEqual(try index.idsInFolders(["F2"]), ["FLDBBBBBBBBBBBB"])
        expectEqual(try index.idsInFolders(["F3"]), [])
        expectEqual(try index.idsInFolders([]), [])
        expectEqual(try index.idsInFolders(["F1", "F2"]).count, 2)

        // rebuild 后与事实源一致。
        try index.rebuild(store: store)
        expectEqual(try index.idsInFolders(["F2"]), ["FLDBBBBBBBBBBBB"])

        try index.remove(id: "FLDBBBBBBBBBBBB")
        expectEqual(try index.idsInFolders(["F2"]), [])
        index.close()
    }
}
