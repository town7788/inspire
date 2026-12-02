import Foundation
import TestKit

@testable import InspireCore

final class LibraryReaderTests {
    /// 夹具结构照通用素材库目录格式（`metadata.json` + `images/<id>.info/`）。
    private func makeFixture() throws -> URL {
        let dir = try TestSupport.tempDir()
        let lib = dir.appendingPathComponent("1.library", isDirectory: true)
        let images = lib.appendingPathComponent("images", isDirectory: true)
        let info = images.appendingPathComponent("MX0Q01TM0NZKY.info", isDirectory: true)
        try FileManager.default.createDirectory(at: info, withIntermediateDirectories: true)

        let libraryMeta = """
            {
                "applicationVersion": "4.0.0",
                "folders": [],
                "smartFolders": [],
                "quickAccess": [],
                "tagsGroups": [],
                "modificationTime": 1795887847218
            }
            """
        try libraryMeta.write(
            to: lib.appendingPathComponent("metadata.json"), atomically: true, encoding: .utf8)

        let itemMeta = """
            {
                "id": "MX0Q01TM0NZKY",
                "name": "莱州2",
                "size": 2003966,
                "btime": 1785419149165,
                "mtime": 1785419149166,
                "ext": "png",
                "tags": [],
                "folders": [],
                "isDeleted": false,
                "url": "",
                "annotation": "",
                "modificationTime": 1795889099619,
                "height": 1920,
                "width": 1080,
                "lastModified": 1795889102029,
                "palettes": [
                    { "color": [6, 33, 27], "ratio": 76 },
                    { "color": [60, 107, 92], "ratio": 11 },
                    { "color": [28, 75, 62], "ratio": 5 },
                    { "color": [178, 197, 155], "ratio": 3.15 },
                    { "color": [101, 156, 127], "ratio": 1.08 },
                    { "color": [38, 53, 23], "ratio": 0.85 },
                    { "color": [21, 59, 60], "ratio": 0.53 },
                    { "color": [38, 83, 84], "ratio": 0.46 }
                ]
            }
            """
        try itemMeta.write(
            to: info.appendingPathComponent("metadata.json"), atomically: true, encoding: .utf8)
        try TestSupport.makePNG(at: info.appendingPathComponent("莱州2.png"), r: 6, g: 33, b: 27)
        try TestSupport.makePNG(
            at: info.appendingPathComponent("莱州2_thumbnail.png"), width: 8, height: 8,
            r: 6, g: 33, b: 27)
        return lib
    }

    func testReadsRealWorldSchema() throws {
        let lib = try makeFixture()
        let reader = LibraryReader(rootURL: lib)
        expect(reader.isValid)

        let libMeta = try reader.readLibraryMetadata()
        expectEqual(libMeta.applicationVersion, "4.0.0")
        expectEqual(libMeta.modificationTime, 1795887847218)

        let items = try reader.listItems()
        expectEqual(items.count, 1)
        let item = try unwrap(items.first)
        expectEqual(item.meta.id, "MX0Q01TM0NZKY")
        expectEqual(item.meta.name, "莱州2")
        expectEqual(item.meta.size, 2003966)
        expectEqual(item.meta.btime, 1785419149165)
        expectEqual(item.meta.mtime, 1785419149166)
        expectEqual(item.meta.ext, "png")
        expectEqual(item.meta.tags, [])
        expectEqual(item.meta.folders, [])
        expectEqual(item.meta.isDeleted, false)
        expectEqual(item.meta.url, "")
        expectEqual(item.meta.annotation, "")
        expectEqual(item.meta.modificationTime, 1795889099619)
        expectEqual(item.meta.height, 1920)
        expectEqual(item.meta.width, 1080)
        expectEqual(item.meta.lastModified, 1795889102029)

        // palettes 8 色带占比（实测可变 N 色为 8）
        expectEqual(item.meta.palettes.count, 8)
        expectEqual(item.meta.palettes[0].color, [6, 33, 27])
        expectEqual(item.meta.palettes[0].ratio, 76)
        expectEqual(item.meta.palettes[3].ratio, 3.15)

        expect(item.originalPath.hasSuffix("莱州2.png"))
    }

    func testSkipsThumbnailAsOriginal() throws {
        let lib = try makeFixture()
        let items = try LibraryReader(rootURL: lib).listItems()
        expectFalse(items.first?.originalPath.hasSuffix("_thumbnail.png") ?? true)
    }
}
