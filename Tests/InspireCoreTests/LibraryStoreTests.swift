import Foundation
import TestKit

@testable import InspireCore

final class LibraryStoreTests {
    func testCreateAndOpen() throws {
        let dir = try TestSupport.tempDir()
        let libURL = dir.appendingPathComponent("Demo.library")
        _ = try LibraryStore.create(at: libURL)
        expect(
            FileManager.default.fileExists(atPath: libURL.appendingPathComponent("images").path))

        let reopened = try LibraryStore.open(libURL)
        let meta = try reopened.readLibraryMetadata()
        expect(meta.applicationVersion.contains("Inspire"))
        expectEqual(meta.folders, .array([]))
    }

    func testItemMetadataRoundTrip15Fields() throws {
        let dir = try TestSupport.tempDir()
        let store = try LibraryStore.create(at: dir.appendingPathComponent("Demo.library"))

        let original = ItemMetadata(
            id: "MX0Q01TM0NZKY", name: "莱州2", size: 2003966, btime: 1785419149165,
            mtime: 1785419149166, ext: "png",
            tags: ["海报", "国潮"], folders: ["FOLDER001", "FOLDER002"],
            isDeleted: false, url: "https://example.com/a.png", annotation: "备注",
            modificationTime: 1795889099619, height: 1920, width: 1080,
            lastModified: 1795889102029,
            palettes: [
                PaletteEntry(rgb: (6, 33, 27), ratio: 76),
                PaletteEntry(rgb: (60, 107, 92), ratio: 11),
                PaletteEntry(rgb: (28, 75, 62), ratio: 5),
                PaletteEntry(rgb: (178, 197, 155), ratio: 3.15),
            ])
        let inspire = InspireMeta(
            sha256: "abc123", palette10: [NamedColor(hex: "#06231B", pct: 76, name: "墨绿")],
            foreground: "#06231B", background: "#B2C59B")

        try store.addItem(original, ext: inspire)
        let read = try store.readItemMetadata(id: "MX0Q01TM0NZKY")
        expectEqual(read, original)

        let ext = try store.readInspireMeta(id: "MX0Q01TM0NZKY")
        expectEqual(ext.sha256, "abc123")
        expectEqual(ext.palette10.first?.name, "墨绿")
        expectEqual(ext.foreground, "#06231B")

        expectEqual(try store.listItemIDs(), ["MX0Q01TM0NZKY"])
    }

    func testSoftDeleteAndRestore() throws {
        let dir = try TestSupport.tempDir()
        let store = try LibraryStore.create(at: dir.appendingPathComponent("Demo.library"))
        let meta = ItemMetadata(
            id: "AAAAAAAAAAAAA", name: "a", size: 1, btime: 1, mtime: 1, ext: "png")
        try store.addItem(meta, ext: InspireMeta(sha256: "x"))

        try store.setDeleted(id: "AAAAAAAAAAAAA", true)
        expect(try store.readItemMetadata(id: "AAAAAAAAAAAAA").isDeleted)
        expect(try store.listItems(includeDeleted: false).isEmpty)
        expectEqual(try store.listItems(includeDeleted: true).count, 1)

        try store.setDeleted(id: "AAAAAAAAAAAAA", false)
        expectEqual(try store.listItems(includeDeleted: false).count, 1)
    }

    func testDuplicateAddRejected() throws {
        let dir = try TestSupport.tempDir()
        let store = try LibraryStore.create(at: dir.appendingPathComponent("Demo.library"))
        let meta = ItemMetadata(
            id: "BBBBBBBBBBBBB", name: "b", size: 1, btime: 1, mtime: 1, ext: "png")
        try store.addItem(meta, ext: InspireMeta(sha256: "y"))
        expectThrows(try store.addItem(meta, ext: InspireMeta(sha256: "y"))) { error in
            expectEqual(error as? LibraryError, .itemExists("BBBBBBBBBBBBB"))
        }
    }

    func testItemIDShape() {
        let id = ItemID.generate()
        expectEqual(id.count, 13)
        expect(id.allSatisfy { $0.isUppercase || $0.isNumber })
    }

    // N2：单条坏 inspire.json 跳过并计入 warnings，不阻断全库查重。
    func testFindItemIDSkipsCorruptInspire() throws {
        let dir = try TestSupport.tempDir()
        let store = try LibraryStore.create(at: dir.appendingPathComponent("Demo.library"))
        let corruptID = "0000000000000"
        let goodID = "ZZZZZZZZZZZZZ"
        for (id, sha) in [(corruptID, "corrupt"), (goodID, "goodhash")] {
            let meta = ItemMetadata(
                id: id, name: id, size: 1, btime: 1, mtime: 1, ext: "png")
            try store.addItem(meta, ext: InspireMeta(sha256: sha))
        }
        try Data("not json at all".utf8).write(
            to: store.itemDirURL(id: corruptID).appendingPathComponent("inspire.json"))

        var warnings: [String] = []
        let found = try store.findItemID(bySHA256: "goodhash", warnings: &warnings)
        expectEqual(found, goodID)
        expectEqual(warnings.count, 1)
        expect(warnings[0].contains(corruptID))

        // 便捷重载同样不抛错。
        let foundPlain = try store.findItemID(bySHA256: "goodhash")
        expectEqual(foundPlain, goodID)
    }
}
