import Foundation
import TestKit

@testable import InspireCore

/// 显式「创建副本」的语义：与导入 SHA 判重相反——用户明确要求复制时不跳过。
final class ItemDuplicatorTests {
    private func makeLibrary() throws -> (dir: URL, store: LibraryStore, index: IndexStore) {
        let dir = try TestSupport.tempDir()
        let store = try LibraryStore.create(at: dir.appendingPathComponent("Demo.library"))
        let index = try IndexStore(
            path: store.rootURL.appendingPathComponent("inspire/index.sqlite"))
        return (dir, store, index)
    }

    /// 导入一张合成图并把组织字段补齐，供「副本继承」断言使用。
    private func importAnnotatedPNG(
        dir: URL, store: LibraryStore, index: IndexStore
    ) throws -> String {
        let src = dir.appendingPathComponent("海报.png")
        try TestSupport.makePNG(at: src, width: 40, height: 20, r: 200, g: 30, b: 30)
        let id = try Importer(store: store, index: index).importFileThrowing(src)
        var meta = try store.readItemMetadata(id: id)
        meta.tags = ["海报", "国潮"]
        meta.folders = ["FOLDER001"]
        meta.star = 4
        try store.writeItemMetadata(meta)
        return id
    }

    func testDuplicateCopiesFilesAndMetadata() throws {
        let (dir, store, index) = try makeLibrary()
        let id = try importAnnotatedPNG(dir: dir, store: store, index: index)
        let source = try store.originalFileURL(id: id)
        let sourceMeta = try store.readItemMetadata(id: id)
        let sourceInspire = try store.readInspireMeta(id: id)

        let newID = try ItemDuplicator(store: store, index: index).duplicate(id: id)
        expectNotEqual(newID, id)
        expect(store.itemExists(id: newID))

        let copied = try store.originalFileURL(id: newID)
        expect(FileManager.default.fileExists(atPath: copied.path))
        expectEqual(copied.lastPathComponent, source.lastPathComponent)

        let thumb = try store.thumbnailFileURL(id: newID)
        expect(FileManager.default.fileExists(atPath: thumb.path))

        let meta = try store.readItemMetadata(id: newID)
        expectEqual(meta.name, sourceMeta.name + " 副本")
        expectEqual(meta.tags, sourceMeta.tags)
        expectEqual(meta.folders, sourceMeta.folders)
        expectEqual(meta.star, sourceMeta.star)
        expectEqual(try store.readInspireMeta(id: newID).palette10, sourceInspire.palette10)

        expectEqual(try index.count(), 2)
        expect(try index.activeIDs().contains(newID))
    }

    func testDuplicateSameSHAIsAllowed() throws {
        let (dir, store, index) = try makeLibrary()
        let id = try importAnnotatedPNG(dir: dir, store: store, index: index)
        let originalSHA = try store.readInspireMeta(id: id).sha256

        let newID = try ItemDuplicator(store: store, index: index).duplicate(id: id)
        expectEqual(try store.readInspireMeta(id: newID).sha256, originalSHA)
        expectEqual(try store.listItemIDs().count, 2)
    }

    func testDuplicateMissingItemThrows() throws {
        let (_, store, index) = try makeLibrary()
        let missing = "ZZZZZZZZZZZZZ"
        expectThrows(try ItemDuplicator(store: store, index: index).duplicate(id: missing)) {
            error in
            expectEqual(error as? DuplicateError, .itemNotFound(missing))
        }
    }

    func testDuplicatePreservesOriginalUntouched() throws {
        let (dir, store, index) = try makeLibrary()
        let id = try importAnnotatedPNG(dir: dir, store: store, index: index)
        let source = try store.originalFileURL(id: id)
        let hashBefore = try Integrity.sha256(ofFile: source)
        let mtimeBefore = try source.resourceValues(forKeys: [.contentModificationDateKey])
            .contentModificationDate

        _ = try ItemDuplicator(store: store, index: index).duplicate(id: id)

        expectEqual(try Integrity.sha256(ofFile: source), hashBefore)
        expectEqual(
            try source.resourceValues(forKeys: [.contentModificationDateKey])
                .contentModificationDate, mtimeBefore)
        expectEqual(try store.originalFileURL(id: id).path, source.path)
    }
}
