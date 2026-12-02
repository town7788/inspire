import Foundation
import TestKit

@testable import InspireCore

/// T2：LibraryPackImporter（ZIP 双形态 + 降级）headless 验收。
final class LibraryPackTests {
    // MARK: - 夹具工具

    /// 用 /usr/bin/zip 把 `entry`（相对 cwd）打进 `zipURL`（禁自写 ZIP 解析的对偶面：
    /// 夹具生成同样走系统工具）。`storeSymlinks`：-y 原样存链接而非跟随取内容。
    private func zip(
        _ entry: String, from cwd: URL, to zipURL: URL, storeSymlinks: Bool = false,
        extraEntries: [String] = []
    ) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        var args = ["-r", "-q"]
        if storeSymlinks { args.append("-y") }
        args.append(contentsOf: [zipURL.path, entry])
        args.append(contentsOf: extraEntries)
        process.arguments = args
        process.currentDirectoryURL = cwd
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            fail("zip failed with status \(process.terminationStatus)")
            throw MigrationError.unzipFailed("zip fixture failed")
        }
    }

    private func tempPackDirCount() -> Int {
        let base = FileManager.default.temporaryDirectory.path
        let names = (try? FileManager.default.contentsOfDirectory(atPath: base)) ?? []
        return names.filter { $0.hasPrefix("inspire-pack-") }.count
    }

    /// 形态①夹具：完整 .library（1 素材 + 两层文件夹 + star/tags）。
    private func makeLibraryPackSource(_ root: URL) throws -> URL {
        let lib = root.appendingPathComponent("src", isDirectory: true)
        let images = lib.appendingPathComponent("images", isDirectory: true)
        let info = images.appendingPathComponent("MXPACK0001.info", isDirectory: true)
        try FileManager.default.createDirectory(at: info, withIntermediateDirectories: true)
        try """
            {
                "applicationVersion": "4.0.0",
                "folders": [
                    {"id": "PFDES", "name": "设计", "children": ["PFICON"]},
                    {"id": "PFICON", "name": "图标", "children": []}
                ],
                "smartFolders": [], "quickAccess": [],
                "tagsGroups": [{"name": "组A", "tags": ["标签A"]}],
                "modificationTime": 1795887847218
            }
            """.write(
            to: lib.appendingPathComponent("metadata.json"), atomically: true,
            encoding: .utf8)
        try """
            {
                "id": "MXPACK0001", "name": "包内图", "size": 1234,
                "btime": 1785419149165, "mtime": 1785419149166, "ext": "png",
                "tags": ["标签A"], "folders": ["PFICON"], "isDeleted": false,
                "url": "https://example.com/p", "annotation": "包备注",
                "modificationTime": 1795889099619, "height": 32, "width": 32,
                "lastModified": 1795889102029,
                "palettes": [{"color": [10, 20, 30], "ratio": 100}],
                "star": 5
            }
            """.write(
            to: info.appendingPathComponent("metadata.json"), atomically: true,
            encoding: .utf8)
        try TestSupport.makePNG(at: info.appendingPathComponent("包内图.png"), r: 10, g: 20, b: 30)
        try TestSupport.makePNG(
            at: info.appendingPathComponent("包内图_thumbnail.png"), width: 8, height: 8,
            r: 10, g: 20, b: 30)
        return lib
    }

    /// 形态②夹具：扁平素材 + metadata.json 清单（含 folders/tagsGroups/items）。
    private func makeFlatPackSource(_ root: URL) throws -> URL {
        let dir = root.appendingPathComponent("flat", isDirectory: true)
        let sub = dir.appendingPathComponent("sub", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try """
            {
                "applicationVersion": "4.0.0",
                "folders": [
                    {"id": "MF1", "name": "收藏", "children": ["MF2"]},
                    {"id": "MF2", "name": "子夹", "children": []}
                ],
                "tagsGroups": [{"name": "组", "tags": ["甲"]}],
                "items": [
                    {"file": "a.png", "name": "甲图", "tags": ["甲"],
                     "folders": ["MF1"], "star": 4, "url": "https://x",
                     "annotation": "备注甲"},
                    {"file": "sub/b.png", "name": "乙图", "tags": ["乙"],
                     "folders": ["MF2"], "star": 2}
                ]
            }
            """.write(
            to: dir.appendingPathComponent("metadata.json"), atomically: true,
            encoding: .utf8)
        try TestSupport.makePNG(at: dir.appendingPathComponent("a.png"), r: 200, g: 30, b: 30)
        try TestSupport.makePNG(at: sub.appendingPathComponent("b.png"), r: 30, g: 30, b: 200)
        return dir
    }

    // MARK: - 形态①

    /// 解包后含 images/*.info → 走迁移内核（字段/文件夹/star/来源标记全带入）。
    func testLibraryLayoutPackImportsViaMigrationCore() throws {
        let root = try TestSupport.tempDir()
        let src = try makeLibraryPackSource(root)
        let pack = root.appendingPathComponent("libpack.zip")
        try zip(src.lastPathComponent, from: root, to: pack)
        let target = root.appendingPathComponent("Target.library")

        let before = tempPackDirCount()
        var progress: [(Int, Int)] = []
        let report = try LibraryPackImporter().importPack(pack, to: target) {
            progress.append(($0, $1))
        }
        expectEqual(tempPackDirCount(), before, "temp unpack dir not cleaned")

        expectEqual(report.imported.count, 1)
        expect(report.duplicates.isEmpty)
        expect(report.failed.isEmpty)
        expect(report.warnings.isEmpty)
        expectEqual(report.foldersMapped, 2)
        expectEqual(progress.map { "\($0.0)/\($0.1)" }, ["0/1", "1/1"])

        let store = try LibraryStore.open(target)
        let meta = try unwrap(store.listItems().first)
        expectEqual(meta.name, "包内图")
        expectEqual(meta.star, 5)
        expectEqual(meta.tags, ["标签A"])
        expectEqual(meta.url, "https://example.com/p")
        expectEqual(meta.annotation, "包备注")
        expectEqual(meta.size, 1234)

        let folders = try store.readFolderRecords()
        guard let design = folders.first(where: { $0.name == "设计" }),
            let icon = folders.first(where: { $0.name == "图标" })
        else { return fail("folder tree missing: \(folders.map(\.name))") }
        expectEqual(design.children, [icon.id])
        expectEqual(meta.folders, [icon.id])

        let inspire = try store.readInspireMeta(id: meta.id)
        expectEqual(inspire.source?.origin, "library:libpack")
        expectFalse(inspire.palette10.isEmpty)

        let index = try IndexStore(path: target.appendingPathComponent("inspire/index.sqlite"))
        expectEqual(try index.count(), 1)
    }

    // MARK: - 形态②

    /// 扁平素材 + metadata.json 清单：按清单映射 tags/folders/star/name/备注。
    func testFlatManifestPackMapsTagsAndFolders() throws {
        let root = try TestSupport.tempDir()
        let src = try makeFlatPackSource(root)
        let pack = root.appendingPathComponent("flatpack.zip")
        try zip(src.lastPathComponent, from: root, to: pack)
        let target = root.appendingPathComponent("Target.library")

        var progress: [(Int, Int)] = []
        let report = try LibraryPackImporter().importPack(pack, to: target) {
            progress.append(($0, $1))
        }

        expectEqual(report.imported.count, 2)
        expect(report.duplicates.isEmpty)
        expect(report.failed.isEmpty)
        expectEqual(report.foldersMapped, 2)
        expectEqual(progress.map { "\($0.0)/\($0.1)" }, ["0/2", "1/2", "2/2"])

        let store = try LibraryStore.open(target)
        let items = try store.listItems()
        guard let a = items.first(where: { $0.name == "甲图" }),
            let b = items.first(where: { $0.name == "乙图" })
        else { return fail("manifest names not applied: \(items.map(\.name))") }

        expectEqual(a.tags, ["甲"])
        expectEqual(a.star, 4)
        expectEqual(a.url, "https://x")
        expectEqual(a.annotation, "备注甲")
        expectEqual(b.tags, ["乙"])
        expectEqual(b.star, 2)

        let folders = try store.readFolderRecords()
        guard let collect = folders.first(where: { $0.name == "收藏" }),
            let child = folders.first(where: { $0.name == "子夹" })
        else { return fail("manifest folder tree missing: \(folders.map(\.name))") }
        expectEqual(collect.children, [child.id])
        expectEqual(a.folders, [collect.id])
        expectEqual(b.folders, [child.id])

        // 清单 tagsGroups 映射进目标库。
        let libMeta = try store.readLibraryMetadata()
        guard case .array(let groups) = libMeta.tagsGroups else {
            return fail("tagsGroups should be array")
        }
        expectEqual(groups.count, 1)

        let inspireA = try store.readInspireMeta(id: a.id)
        expectEqual(inspireA.source?.origin, "library:flatpack")
        expectEqual(inspireA.source?.originalName, "a.png")
        expectFalse(inspireA.palette10.isEmpty)

        // 索引同步 + 来源标记可查。
        let index = try IndexStore(path: target.appendingPathComponent("inspire/index.sqlite"))
        expectEqual(try index.count(), 2)
        expect(try index.idsByTags(["甲"]).contains(a.id))
    }

    // MARK: - 降级

    /// 识别不了布局 → 普通批量导入；README*/metadata.json 按非素材跳过 + warning。
    func testUnrecognizedPackDegradesToPlainImport() throws {
        let root = try TestSupport.tempDir()
        let src = root.appendingPathComponent("junk", isDirectory: true)
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        try TestSupport.makePNG(at: src.appendingPathComponent("one.png"), r: 1, g: 2, b: 3)
        try TestSupport.makePNG(at: src.appendingPathComponent("two.png"), r: 4, g: 5, b: 6)
        try "read me".write(
            to: src.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        // 解不开 items 的 metadata.json：不是形态②，也不该当素材入库。
        try "{\"foo\": 1}".write(
            to: src.appendingPathComponent("metadata.json"), atomically: true, encoding: .utf8)
        let pack = root.appendingPathComponent("junkpack.zip")
        try zip("junk", from: root, to: pack)
        let target = root.appendingPathComponent("Target.library")

        let report = try LibraryPackImporter().importPack(pack, to: target)

        expectEqual(report.imported.count, 2)
        expect(report.duplicates.isEmpty)
        expect(report.failed.isEmpty)
        expect(report.warnings.contains { $0.contains("falling back to plain import") })
        expect(report.warnings.contains { $0.contains("skipped non-asset file: README.md") })
        expect(report.warnings.contains { $0.contains("skipped non-asset file: metadata.json") })

        let store = try LibraryStore.open(target)
        let ids = try store.listItemIDs()
        expectEqual(ids.count, 2)
        for id in ids {
            let name = try store.readItemMetadata(id: id).name
            expect(name == "one" || name == "two", "unexpected item \(name)")
        }
        // 降级也带来源标记。
        let inspire = try store.readInspireMeta(id: ids[0])
        expectEqual(inspire.source?.origin, "library:junkpack")
    }

    // MARK: - 错误路径

    /// 缺失/损坏的包 → unzipFailed，不写目标库。
    func testMissingOrCorruptPackThrowsUnzipFailed() throws {
        let root = try TestSupport.tempDir()
        let target = root.appendingPathComponent("Target.library")
        let missing = root.appendingPathComponent("nope.zip")
        expectThrows(
            try LibraryPackImporter().importPack(missing, to: target)
        ) { error in
            guard case MigrationError.unzipFailed = error else {
                return fail("wrong error: \(error)")
            }
        }

        let corrupt = root.appendingPathComponent("corrupt.zip")
        try Data("this is not a zip".utf8).write(to: corrupt)
        expectThrows(
            try LibraryPackImporter().importPack(corrupt, to: target)
        ) { error in
            guard case MigrationError.unzipFailed = error else {
                return fail("wrong error: \(error)")
            }
        }
        expectFalse(FileManager.default.fileExists(atPath: target.path))
    }

    // MARK: C1/M4 — 包边界（`..` / symlink）

    /// C1③：清单条目 `..` 逃逸 pack root → 拒绝（failed，不导入）。
    func testManifestDotDotEscapeRejected() throws {
        let root = try TestSupport.tempDir()
        let src = root.appendingPathComponent("flat", isDirectory: true)
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        try """
            {
                "items": [
                    {"file": "../escape.png", "name": "逃逸"}
                ]
            }
            """.write(
            to: src.appendingPathComponent("metadata.json"), atomically: true,
            encoding: .utf8)
        let pack = root.appendingPathComponent("escape-pack.zip")
        try zip("flat", from: root, to: pack)
        let target = root.appendingPathComponent("Target.library")

        let report = try LibraryPackImporter().importPack(pack, to: target)

        expectEqual(report.imported.count, 0)
        expectEqual(report.failed.count, 1)
        expect(report.failed[0].reason.contains("path escapes pack root"))
        expectEqual(try LibraryStore.open(target).listItemIDs().count, 0)
    }

    /// C1④：zip 内 symlink 指向 pack root 外（解包目录内）→ 不跟随（resolve 解析后拒绝）。
    /// 注：Apple unzip 拒绝创建解析到解包目录外的链接，故夹具用 `../secret.png`
    /// 指向解包根的顶层文件（在解包目录内、在 pack root 外）。
    func testSymlinkToOutsidePackNotFollowed() throws {
        let root = try TestSupport.tempDir()
        let src = root.appendingPathComponent("flat", isDirectory: true)
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        try TestSupport.makePNG(at: src.appendingPathComponent("a.png"), r: 1, g: 2, b: 3)
        try TestSupport.makePNG(at: root.appendingPathComponent("secret.png"), r: 9, g: 9, b: 9)
        // 相对链接：目标在解包目录内（unzip 允许），但在 pack root（flat/）外。
        try FileManager.default.createSymbolicLink(
            atPath: src.appendingPathComponent("link.png").path,
            withDestinationPath: "../secret.png")
        try """
            {
                "items": [
                    {"file": "a.png", "name": "甲"},
                    {"file": "link.png", "name": "乙"}
                ]
            }
            """.write(
            to: src.appendingPathComponent("metadata.json"), atomically: true,
            encoding: .utf8)
        let pack = root.appendingPathComponent("symlink-pack.zip")
        try zip("flat", from: root, to: pack, storeSymlinks: true, extraEntries: ["secret.png"])
        let target = root.appendingPathComponent("Target.library")

        let report = try LibraryPackImporter().importPack(pack, to: target)

        expectEqual(report.imported.count, 1, "only the real manifest file imports")
        expectEqual(report.failed.count, 1)
        expect(report.failed[0].reason.contains("path escapes pack root"))
        let items = try LibraryStore.open(target).listItems()
        expectEqual(items.count, 1)
        expectEqual(items[0].name, "甲", "outside secret never imported")

        // 单元面：绝对路径指向包外的链接（unzip 会拒，其它解包器可能放出）同样拒绝。
        let packRoot = root.appendingPathComponent("manual", isDirectory: true)
        try FileManager.default.createDirectory(at: packRoot, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: packRoot.appendingPathComponent("abs.png"),
            withDestinationURL: root.appendingPathComponent("secret.png"))
        expect(
            LibraryPackImporter.resolve(file: "abs.png", under: packRoot) == nil,
            "absolute outside symlink rejected")
        expect(
            LibraryPackImporter.resolve(file: "../secret.png", under: packRoot) == nil,
            "dot-dot escape rejected")
        expect(
            LibraryPackImporter.resolve(file: "ok.png", under: packRoot) != nil,
            "plain in-pack path accepted")
    }

    /// M4：降级 walk 遇 symlink 条目 → 跳过 + warning，不跟随、不入库。
    func testDegradeSkipsSymlinkEntriesWithWarning() throws {
        let root = try TestSupport.tempDir()
        let src = root.appendingPathComponent("junk", isDirectory: true)
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        try TestSupport.makePNG(at: src.appendingPathComponent("one.png"), r: 1, g: 2, b: 3)
        // 解包目录内、pack root（junk/）外的链接目标：unzip 允许创建。
        try TestSupport.makePNG(at: root.appendingPathComponent("secret.png"), r: 7, g: 7, b: 7)
        try FileManager.default.createSymbolicLink(
            atPath: src.appendingPathComponent("evil.png").path,
            withDestinationPath: "../secret.png")
        let pack = root.appendingPathComponent("junkpack.zip")
        try zip("junk", from: root, to: pack, storeSymlinks: true, extraEntries: ["secret.png"])
        let target = root.appendingPathComponent("Target.library")

        let report = try LibraryPackImporter().importPack(pack, to: target)

        expectEqual(report.imported.count, 2, "one.png + secret.png; symlink never imported")
        expect(report.failed.isEmpty)
        expect(
            report.warnings.contains { $0.contains("skipped symlink entry") },
            "symlink skip must be surfaced: \(report.warnings)")
        expectEqual(try LibraryStore.open(target).listItemIDs().count, 2)
    }
}
