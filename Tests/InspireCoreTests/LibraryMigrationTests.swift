import Foundation
import TestKit

@testable import InspireCore

/// T1：LibraryMigrationImporter（.library → Inspire 库）headless 验收。
final class LibraryMigrationTests {
    // MARK: - 夹具

    private struct Fixture {
        var root: URL
        var library: URL
        var target: URL
        /// 源库全部条目（文件+目录）的迁移前快照。
        var snapshot: [String: Entry]
    }

    private struct Entry: Equatable {
        var isDir: Bool
        var mtimeMs: Int64
        var sha256: String?
    }

    /// 多素材 + 两层文件夹 + 星级/标签/URL/备注 的素材库夹具。
    private func makeFixture() throws -> Fixture {
        let root = try TestSupport.tempDir()
        let lib = root.appendingPathComponent("1.library", isDirectory: true)
        let images = lib.appendingPathComponent("images", isDirectory: true)
        try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)

        let libraryMeta = """
            {
                "applicationVersion": "4.0.0",
                "folders": [
                    {"id": "FDES", "name": "设计", "children": ["FICON", "FPOSTER"],
                     "parentId": null},
                    {"id": "FICON", "name": "图标", "children": [], "parentId": "FDES"},
                    {"id": "FPOSTER", "name": "海报", "children": [], "parentId": "FDES"}
                ],
                "smartFolders": [],
                "quickAccess": [],
                "tagsGroups": [{"name": "风格", "tags": ["设计", "红色"]}],
                "modificationTime": 1795887847218
            }
            """
        try libraryMeta.write(
            to: lib.appendingPathComponent("metadata.json"), atomically: true, encoding: .utf8)

        let infoA = images.appendingPathComponent("MXAAA0001.info", isDirectory: true)
        let infoB = images.appendingPathComponent("MXBBB0002.info", isDirectory: true)
        try FileManager.default.createDirectory(at: infoA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: infoB, withIntermediateDirectories: true)

        try TestSupport.makePNG(at: infoA.appendingPathComponent("莱州2.png"), r: 6, g: 33, b: 27)
        try TestSupport.makePNG(
            at: infoA.appendingPathComponent("莱州2_thumbnail.png"), width: 8, height: 8,
            r: 6, g: 33, b: 27)
        let metaA = """
            {
                "id": "MXAAA0001",
                "name": "莱州2",
                "size": 2003966,
                "btime": 1785419149165,
                "mtime": 1785419149166,
                "ext": "png",
                "tags": ["设计", "红色"],
                "folders": ["FICON"],
                "isDeleted": false,
                "url": "https://example.com/a",
                "annotation": "备注A",
                "modificationTime": 1795889099619,
                "height": 32,
                "width": 32,
                "lastModified": 1795889102029,
                "palettes": [
                    {"color": [6, 33, 27], "ratio": 76},
                    {"color": [60, 107, 92], "ratio": 11}
                ],
                "star": 3
            }
            """
        try metaA.write(
            to: infoA.appendingPathComponent("metadata.json"), atomically: true, encoding: .utf8)

        try TestSupport.makePNG(at: infoB.appendingPathComponent("纯色B.png"), r: 200, g: 30, b: 30)
        let metaB = """
            {
                "id": "MXBBB0002",
                "name": "纯色B",
                "size": 4242,
                "btime": 1785419150000,
                "mtime": 1785419151000,
                "ext": "png",
                "tags": ["蓝色"],
                "folders": ["FPOSTER"],
                "isDeleted": false,
                "url": "",
                "annotation": "",
                "modificationTime": 1795889099700,
                "height": 32,
                "width": 32,
                "lastModified": 1795889103000,
                "palettes": [{"color": [200, 30, 30], "ratio": 100}],
                "star": null
            }
            """
        try metaB.write(
            to: infoB.appendingPathComponent("metadata.json"), atomically: true, encoding: .utf8)

        let target = root.appendingPathComponent("Target.library", isDirectory: true)
        return Fixture(
            root: root, library: lib, target: target,
            snapshot: try snapshotTree(at: lib))
    }

    private func snapshotTree(at root: URL) throws -> [String: Entry] {
        let fm = FileManager.default
        guard
            let enumerator = fm.enumerator(
                at: root, includingPropertiesForKeys: [
                    .isDirectoryKey, .contentModificationDateKey,
                ])
        else { return [:] }
        var out: [String: Entry] = [:]
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: [
                .isDirectoryKey, .contentModificationDateKey,
            ])
            let isDir = values.isDirectory == true
            let mtime = Int64((values.contentModificationDate ?? Date()).timeIntervalSince1970 * 1000)
            let sha = isDir ? nil : (try? Integrity.sha256(ofFile: url))
            out[url.path] = Entry(isDir: isDir, mtimeMs: mtime, sha256: sha)
        }
        return out
    }

    private func targetIndex(_ target: URL) throws -> IndexStore {
        try IndexStore(path: target.appendingPathComponent("inspire/index.sqlite"))
    }

    // MARK: - T1 测试

    /// 全字段 + 文件夹树 + 报告计数 + 进度回调一次验完（同一迁移的同一结果面）。
    func testMigratesFieldsFoldersAndReport() throws {
        let fx = try makeFixture()
        var progress: [(Int, Int)] = []
        let report = try LibraryMigrationImporter().migrate(
            sourceLibrary: fx.library, to: fx.target,
            progress: { progress.append(($0, $1)) })

        expectEqual(report.imported.count, 2)
        expect(report.duplicates.isEmpty)
        expect(report.failed.isEmpty)
        expect(report.warnings.isEmpty)
        expectEqual(report.foldersMapped, 3)
        expectEqual(report.totalCount, 2)
        expectEqual(
            progress.map { "\($0.0)/\($0.1)" }, ["0/2", "1/2", "2/2"])

        let store = try LibraryStore.open(fx.target)
        expectEqual(try store.listItemIDs().count, 2)

        // —— 素材 A 全字段 ——
        let items = try store.listItems()
        guard let a = items.first(where: { $0.name == "莱州2" }),
            let b = items.first(where: { $0.name == "纯色B" })
        else { return fail("expected items named 莱州2/纯色B, got \(items.map(\.name))") }

        expectEqual(a.size, 2003966)
        expectEqual(a.btime, 1785419149165)
        expectEqual(a.mtime, 1785419149166)
        expectEqual(a.ext, "png")
        expectEqual(a.tags, ["设计", "红色"])
        expectEqual(a.isDeleted, false)
        expectEqual(a.url, "https://example.com/a")
        expectEqual(a.annotation, "备注A")
        expectEqual(a.modificationTime, 1795889099619)
        expectEqual(a.lastModified, 1795889102029)
        expectEqual(a.star, 3)
        expectEqual(a.width, 32)
        expectEqual(a.height, 32)
        expectFalse(a.palettes.isEmpty)
        expectEqual(b.star, nil)
        expectEqual(b.tags, ["蓝色"])
        expectEqual(b.size, 4242)

        // —— 文件夹树：ID 重映射 + 层级保留，素材引用换新 ID ——
        let folders = try store.readFolderRecords()
        expectEqual(folders.count, 3)
        guard let design = folders.first(where: { $0.name == "设计" }),
            let icon = folders.first(where: { $0.name == "图标" }),
            let poster = folders.first(where: { $0.name == "海报" })
        else { return fail("folder names not preserved: \(folders.map(\.name))")
        }
        expectFalse(design.id.hasPrefix("F"))
        expectEqual(design.children, [icon.id, poster.id])
        expectEqual(a.folders, [icon.id])
        expectEqual(b.folders, [poster.id])

        // —— 库级 tagsGroups 原样带入 ——
        let libMeta = try store.readLibraryMetadata()
        guard case .array(let groups) = libMeta.tagsGroups else {
            return fail("tagsGroups should be array")
        }
        expectEqual(groups.count, 1)

        // —— inspire.json：库内副本哈希 + palette10 + 来源标记 ——
        let inspireA = try store.readInspireMeta(id: a.id)
        let originalA = try store.originalFileURL(id: a.id)
        expectEqual(originalA.lastPathComponent, "莱州2.png")
        expectEqual(inspireA.sha256, try Integrity.sha256(ofFile: originalA))
        expectFalse(inspireA.palette10.isEmpty)
        expectLessThanOrEqual(inspireA.palette10.count, 10)
        expectEqual(inspireA.source?.origin, "library:1.library")
        expectEqual(inspireA.source?.originalName, "莱州2.png")

        // —— 索引同步 ——
        let index = try targetIndex(fx.target)
        expectEqual(try index.count(), 2)
        expect(try index.idsByTags(["设计"]).contains(a.id))
        expect(try index.idsInFolders([icon.id]).contains(a.id))
        expectEqual(try index.searchFTS("莱州2"), [a.id])
    }

    /// 库内副本哈希相同 → 重复跳过（与 Importer 同语义），源素材只进一份。
    func testDuplicateContentSkipped() throws {
        let fx = try makeFixture()
        // 第三个素材与 A 字节完全相同。
        let dupInfo = fx.library.appendingPathComponent(
            "images/MXCCC0003.info", isDirectory: true)
        try FileManager.default.createDirectory(at: dupInfo, withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: fx.library.appendingPathComponent("images/MXAAA0001.info/莱州2.png"),
            to: dupInfo.appendingPathComponent("重复C.png"))
        let metaC = """
            {
                "id": "MXCCC0003",
                "name": "重复C",
                "size": 10,
                "btime": 1,
                "mtime": 2,
                "ext": "png",
                "tags": [], "folders": [], "isDeleted": false,
                "url": "", "annotation": "",
                "modificationTime": 3, "height": 32, "width": 32,
                "lastModified": 4, "palettes": [], "star": 1
            }
            """
        try metaC.write(
            to: dupInfo.appendingPathComponent("metadata.json"), atomically: true,
            encoding: .utf8)

        let report = try LibraryMigrationImporter().migrate(
            sourceLibrary: fx.library, to: fx.target)
        expectEqual(report.imported.count, 2)
        expectEqual(report.duplicates.count, 1)
        expectEqual(report.duplicates.first?.sourceID, "MXCCC0003")
        expectEqual(report.duplicates.first?.existingID, report.imported.first)
        expect(report.failed.isEmpty)
        expectEqual(try LibraryStore.open(fx.target).listItemIDs().count, 2)
    }

    /// 红线：迁移全程源库文件集合/内容/mtime 一律不变。
    func testSourceLibraryRemainsUntouched() throws {
        let fx = try makeFixture()
        let before = fx.snapshot
        expectFalse(before.isEmpty)

        _ = try LibraryMigrationImporter().migrate(
            sourceLibrary: fx.library, to: fx.target)

        let after = try snapshotTree(at: fx.library)
        expectEqual(
            Set(after.keys), Set(before.keys),
            "source file set changed")
        for (path, old) in before {
            guard let new = after[path] else { continue }
            expectEqual(new.isDir, old.isDir, "type changed: \(path)")
            expectEqual(new.sha256, old.sha256, "content changed: \(path)")
            expectEqual(new.mtimeMs, old.mtimeMs, "mtime changed: \(path)")
        }
    }

    /// 有 metadata.json 无原件的素材记 failed，整批不中止。
    func testMissingOriginalRecordedAsFailed() throws {
        let fx = try makeFixture()
        let ghost = fx.library.appendingPathComponent(
            "images/MXDDD0004.info", isDirectory: true)
        try FileManager.default.createDirectory(at: ghost, withIntermediateDirectories: true)
        let meta = """
            {"id": "MXDDD0004", "name": "幽灵", "size": 1, "btime": 1, "mtime": 1,
             "ext": "png", "tags": [], "folders": [], "isDeleted": false, "url": "",
             "annotation": "", "modificationTime": 1, "height": 0, "width": 0,
             "lastModified": 1, "palettes": []}
            """
        try meta.write(
            to: ghost.appendingPathComponent("metadata.json"), atomically: true,
            encoding: .utf8)

        let report = try LibraryMigrationImporter().migrate(
            sourceLibrary: fx.library, to: fx.target)
        expectEqual(report.imported.count, 2)
        expectEqual(report.failed.count, 1)
        expectEqual(report.failed.first?.sourceID, "MXDDD0004")
        expect(report.failed.first?.reason.contains("missing original") == true)
        expectEqual(try LibraryStore.open(fx.target).listItemIDs().count, 2)
    }

    /// 目标库路径位于源库内 → 拒绝（防止写操作落进源）。
    func testTargetInsideSourceRejected() throws {
        let fx = try makeFixture()
        let nested = fx.library.appendingPathComponent("Nested.library")
        expectThrows(
            try LibraryMigrationImporter().migrate(
                sourceLibrary: fx.library, to: nested)
        ) { error in
            guard case MigrationError.targetInsideSource = error else {
                return fail("wrong error: \(error)")
            }
        }
        expectFalse(FileManager.default.fileExists(atPath: nested.path))
    }

    /// C1①：源库是 symlink、目标在真身目录内 → 拒绝（standardized 不解析链接会写穿源）。
    func testTargetInsideSymlinkedSourceRejected() throws {
        let fx = try makeFixture()
        let link = fx.root.appendingPathComponent("link.library")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: fx.library)
        let nested = fx.library.appendingPathComponent("Nested.library")

        expectThrows(
            try LibraryMigrationImporter().migrate(sourceLibrary: link, to: nested)
        ) { error in
            guard case MigrationError.targetInsideSource = error else {
                return fail("wrong error: \(error)")
            }
        }
        expectFalse(FileManager.default.fileExists(atPath: nested.path))

        // 目标经 symlink 路径表达也拒绝。
        let nestedViaLink = link.appendingPathComponent("Nested2.library")
        expectThrows(
            try LibraryMigrationImporter().migrate(sourceLibrary: link, to: nestedViaLink)
        ) { error in
            guard case MigrationError.targetInsideSource = error else {
                return fail("wrong error: \(error)")
            }
        }
        expectFalse(FileManager.default.fileExists(atPath: nestedViaLink.path))
    }

    /// C1②：大小写不同但同一路径（APFS 大小写不敏感，`MyLib` = `mylib`）→ 拒绝。
    func testTargetInsideSourceCaseInsensitiveRejected() throws {
        let root = try TestSupport.tempDir()
        let source = root.appendingPathComponent("MyLib", isDirectory: true)
        try FileManager.default.createDirectory(
            at: source.appendingPathComponent("images"), withIntermediateDirectories: true)
        // 只有 images/ 即算合法素材库（hasImages）。
        let target = root.appendingPathComponent("mylib/out", isDirectory: true)

        expectThrows(
            try LibraryMigrationImporter().migrate(sourceLibrary: source, to: target)
        ) { error in
            guard case MigrationError.targetInsideSource = error else {
                return fail("wrong error: \(error)")
            }
        }
        expectFalse(FileManager.default.fileExists(atPath: target.path))
    }
}
