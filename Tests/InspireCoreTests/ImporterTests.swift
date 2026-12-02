import Foundation
import TestKit

@testable import InspireCore

final class ImporterTests {
    private func makeImporter(_ store: LibraryStore) throws -> Importer {
        let index = try IndexStore(
            path: store.rootURL.appendingPathComponent("inspire/index.sqlite"))
        return Importer(store: store, index: index)
    }

    func testImportSingleFile() throws {
        let dir = try TestSupport.tempDir()
        let store = try LibraryStore.create(at: dir.appendingPathComponent("Demo.library"))
        let src = dir.appendingPathComponent("海报.png")
        try TestSupport.makePNG(at: src, width: 40, height: 20, r: 200, g: 30, b: 30)

        let result = try makeImporter(store).importFile(src)
        guard case .imported(let id) = result.outcome else {
            return fail("expected imported, got \(result.outcome)")
        }

        let meta = try store.readItemMetadata(id: id)
        expectEqual(meta.name, "海报")
        expectEqual(meta.ext, "png")
        expectEqual(meta.width, 40)
        expectEqual(meta.height, 20)
        expectGreaterThan(meta.size, 0)
        expectFalse(meta.isDeleted)

        // 库内原件保留原文件名，且是拷贝（源文件与库内文件哈希一致）。
        let original = try store.originalFileURL(id: id)
        expectEqual(original.lastPathComponent, "海报.png")
        expectEqual(
            try Integrity.sha256(ofFile: original), try Integrity.sha256(ofFile: src))

        // 缩略图按通用素材库目录约定命名。
        let thumb = try store.thumbnailFileURL(id: id)
        expectEqual(thumb.lastPathComponent, "海报_thumbnail.png")
        expect(FileManager.default.fileExists(atPath: thumb.path))

        // 主色写入 inspire.json，前 8 色镜像进 metadata.json 的 palettes。
        let inspire = try store.readInspireMeta(id: id)
        expectFalse(inspire.palette10.isEmpty)
        expectLessThanOrEqual(inspire.palette10.count, 10)
        expectLessThanOrEqual(meta.palettes.count, 8)
    }

    func testDuplicateContentSkipped() throws {
        let dir = try TestSupport.tempDir()
        let store = try LibraryStore.create(at: dir.appendingPathComponent("Demo.library"))
        let a = dir.appendingPathComponent("a.png")
        let b = dir.appendingPathComponent("b.png")
        try TestSupport.makePNG(at: a, r: 1, g: 2, b: 3)
        try FileManager.default.copyItem(at: a, to: b)

        let importer = try makeImporter(store)
        let first = importer.importFile(a)
        let second = importer.importFile(b)
        guard case .imported = first.outcome else {
            return fail("first import should succeed")
        }
        guard case .skippedDuplicate(let existing) = second.outcome else {
            return fail("second import should be duplicate, got \(second.outcome)")
        }
        expectFalse(existing.isEmpty)
        expectEqual(try store.listItemIDs().count, 1)
    }

    func testFolderImportRecursive() throws {
        let dir = try TestSupport.tempDir()
        let store = try LibraryStore.create(at: dir.appendingPathComponent("Demo.library"))
        let folder = dir.appendingPathComponent("batch", isDirectory: true)
        let sub = folder.appendingPathComponent("sub", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try TestSupport.makePNG(at: folder.appendingPathComponent("one.png"), r: 10, g: 10, b: 10)
        try TestSupport.makePNG(at: sub.appendingPathComponent("two.png"), r: 20, g: 20, b: 20)
        try "text".write(
            to: folder.appendingPathComponent("note.txt"), atomically: true, encoding: .utf8)

        let results = try makeImporter(store).importFolder(folder, recursive: true)
        expectEqual(results.count, 3)
        for r in results {
            guard case .imported = r.outcome else {
                return fail("expected imported, got \(r.outcome)")
            }
        }
        expectEqual(try store.listItemIDs().count, 3)

        // txt 也入库，但走元数据-only 路径（无缩略图、宽高 0）。
        guard let txtResult = results.first(where: { $0.sourcePath.hasSuffix("note.txt") }),
            case .imported(let txtID) = txtResult.outcome
        else {
            return fail("note.txt should be imported")
        }
        let txtMeta = try store.readItemMetadata(id: txtID)
        expectEqual(txtMeta.width, 0)
        expectEqual(txtMeta.height, 0)
        expectFalse(
            FileManager.default.fileExists(
                atPath: try store.thumbnailFileURL(id: txtID).path))
    }

    func testNonImageImportsMetadataOnly() throws {
        let dir = try TestSupport.tempDir()
        let store = try LibraryStore.create(at: dir.appendingPathComponent("Demo.library"))
        let src = dir.appendingPathComponent("doc.pdf")
        try Data("%PDF-1.4 fake".utf8).write(to: src)

        let result = try makeImporter(store).importFile(src)
        guard case .imported(let id) = result.outcome else {
            return fail("expected imported, got \(result.outcome)")
        }

        let meta = try store.readItemMetadata(id: id)
        expectEqual(meta.ext, "pdf")
        expectEqual(meta.width, 0)
        expectEqual(meta.height, 0)
        expect(meta.palettes.isEmpty)
        expectFalse(
            FileManager.default.fileExists(
                atPath: try store.thumbnailFileURL(id: id).path))
        expectEqual(try store.originalFileURL(id: id).lastPathComponent, "doc.pdf")
    }

    func testPasteboardImport() throws {
        let dir = try TestSupport.tempDir()
        let store = try LibraryStore.create(at: dir.appendingPathComponent("Demo.library"))
        let png = try TestSupport.solidPNGData(width: 8, height: 8, r: 9, g: 9, b: 9)
        struct StubPB: PasteboardReading {
            let data: Data
            func imageData() -> Data? { data }
        }
        let result = try makeImporter(store).importPasteboard(StubPB(data: png))
        expectNotNil(result)
        guard case .imported = result!.outcome else {
            return fail("pasteboard import failed: \(result!.outcome)")
        }
    }

    func testPaletteMirroredToMetadataField() throws {
        let dir = try TestSupport.tempDir()
        let store = try LibraryStore.create(at: dir.appendingPathComponent("Demo.library"))
        let src = dir.appendingPathComponent("bi.png")
        try TestSupport.makeSplitPNG(at: src, left: (255, 0, 0), right: (0, 0, 255))
        let id = try makeImporter(store).importFileThrowing(src)
        let meta = try store.readItemMetadata(id: id)
        expectFalse(meta.palettes.isEmpty)
        let sum = meta.palettes.map(\.ratio).reduce(0, +)
        expectLessThan(abs(sum - 100), 3)
    }

    func testIDCollisionDoesNotPollute() throws {
        let dir = try TestSupport.tempDir()
        let store = try LibraryStore.create(at: dir.appendingPathComponent("Demo.library"))
        let src = dir.appendingPathComponent("pic.png")
        try TestSupport.makePNG(at: src, r: 4, g: 5, b: 6)

        // 预占 provider 首次会返回的 ID 的 .info 目录，放入“他人”原件。
        let occupiedID = ItemID.generate()
        let occupiedDir = store.itemDirURL(id: occupiedID)
        try FileManager.default.createDirectory(at: occupiedDir, withIntermediateDirectories: true)
        let foreign = occupiedDir.appendingPathComponent("foreign.png")
        try Data("foreign".utf8).write(to: foreign)

        var providerCalls = 0
        let id = try makeImporter(store).importFileThrowing(src, idProvider: {
            providerCalls += 1
            return providerCalls == 1 ? occupiedID : ItemID.generate()
        })

        expectNotEqual(id, occupiedID)
        expect(store.itemExists(id: id))
        // 预建目录内容原封不动：没有外来文件写入。
        let contents = try FileManager.default.contentsOfDirectory(atPath: occupiedDir.path)
        expectEqual(contents, ["foreign.png"])
        expectEqual(providerCalls, 2)
    }

    // N1：源名 metadata.json / inspire.json 改写为 <stem>-original.<ext>，真名进 source。
    func testReservedJSONSourceNameRenamed() throws {
        let dir = try TestSupport.tempDir()
        let store = try LibraryStore.create(at: dir.appendingPathComponent("Demo.library"))
        let srcMeta = dir.appendingPathComponent("metadata.json")
        try Data("{\"id\":\"x\"}".utf8).write(to: srcMeta)
        let srcInspire = dir.appendingPathComponent("inspire.json")
        try Data("{\"sha256\":\"y\"}".utf8).write(to: srcInspire)

        let importer = try makeImporter(store)
        let first = importer.importFile(srcMeta)
        let second = importer.importFile(srcInspire)
        guard case .imported(let id1) = first.outcome,
            case .imported(let id2) = second.outcome
        else {
            return fail("expected imported, got \(first.outcome) / \(second.outcome)")
        }

        let original1 = try store.originalFileURL(id: id1)
        expectEqual(original1.lastPathComponent, "metadata-original.json")
        expectEqual(
            try Integrity.sha256(ofFile: original1), try Integrity.sha256(ofFile: srcMeta))
        let inspire1 = try store.readInspireMeta(id: id1)
        expectEqual(inspire1.source?.originalName, "metadata.json")

        let original2 = try store.originalFileURL(id: id2)
        expectEqual(original2.lastPathComponent, "inspire-original.json")
        expectEqual(
            try Integrity.sha256(ofFile: original2), try Integrity.sha256(ofFile: srcInspire))
        let inspire2 = try store.readInspireMeta(id: id2)
        expectEqual(inspire2.source?.originalName, "inspire.json")
    }

    // N4：源名 *_thumbnail.* 改写落盘，真名进 source。
    func testThumbnailNamedSourceRenamed() throws {
        let dir = try TestSupport.tempDir()
        let store = try LibraryStore.create(at: dir.appendingPathComponent("Demo.library"))
        let src = dir.appendingPathComponent("shot_thumbnail.png")
        try TestSupport.makePNG(at: src, r: 11, g: 22, b: 33)

        let result = try makeImporter(store).importFile(src)
        guard case .imported(let id) = result.outcome else {
            return fail("expected imported, got \(result.outcome)")
        }

        let original = try store.originalFileURL(id: id)
        expectEqual(original.lastPathComponent, "shot_thumbnail-original.png")
        expectEqual(original.pathExtension, "png")
        let inspire = try store.readInspireMeta(id: id)
        expectEqual(inspire.source?.originalName, "shot_thumbnail.png")
        expectEqual(try store.readItemMetadata(id: id).name, "shot_thumbnail")
    }

    // M7 / N2：findItemID 扫描期警告随 ImportResult 带出，不被丢弃。
    func testImportCarriesFindItemIDWarnings() throws {
        let dir = try TestSupport.tempDir()
        let store = try LibraryStore.create(at: dir.appendingPathComponent("Demo.library"))
        let importer = try makeImporter(store)

        let first = dir.appendingPathComponent("first.png")
        try TestSupport.makePNG(at: first, r: 1, g: 2, b: 3)
        let firstResult = importer.importFile(first)
        guard case .imported(let firstID) = firstResult.outcome else {
            return fail("first import failed: \(firstResult.outcome)")
        }
        // 干净库：扫描无损坏文件，无警告。
        expect(firstResult.warnings.isEmpty)

        // 弄坏已入库 item 的 inspire.json → 后续导入扫描记警告但不阻断。
        let inspireURL = store.itemDirURL(id: firstID).appendingPathComponent("inspire.json")
        try Data("{corrupt".utf8).write(to: inspireURL, options: .atomic)

        let second = dir.appendingPathComponent("second.png")
        try TestSupport.makePNG(at: second, r: 4, g: 5, b: 6)
        let secondResult = importer.importFile(second)
        guard case .imported = secondResult.outcome else {
            return fail("second import failed: \(secondResult.outcome)")
        }
        expect(secondResult.warnings.contains { $0.contains("inspire.json") })
        expectEqual(try store.listItemIDs().count, 2)
    }

    // M7：folder 导入逐文件携带警告，整批可聚合。
    func testFolderImportAggregatesWarnings() throws {
        let dir = try TestSupport.tempDir()
        let store = try LibraryStore.create(at: dir.appendingPathComponent("Demo.library"))
        let importer = try makeImporter(store)

        // 预置一个损坏 inspire.json 的已入库 item。
        let seed = dir.appendingPathComponent("seed.png")
        try TestSupport.makePNG(at: seed, r: 9, g: 9, b: 9)
        guard case .imported(let seedID) = importer.importFile(seed).outcome else {
            return fail("seed import failed")
        }
        try Data("{bad".utf8).write(
            to: store.itemDirURL(id: seedID).appendingPathComponent("inspire.json"),
            options: .atomic)

        let folder = dir.appendingPathComponent("batch", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try TestSupport.makePNG(at: folder.appendingPathComponent("one.png"), r: 1, g: 2, b: 3)

        let results = try importer.importFolder(folder, recursive: false)
        expectEqual(results.count, 1)
        guard case .imported = results[0].outcome else {
            return fail("expected imported, got \(results[0].outcome)")
        }
        let aggregated = results.flatMap(\.warnings)
        expect(aggregated.contains { $0.contains("inspire.json") })
    }

    // N3：单文件失败记 .failed，整批不中止、已得结果不丢。
    func testFolderImportContinuesAfterFileFailure() throws {
        let dir = try TestSupport.tempDir()
        let store = try LibraryStore.create(at: dir.appendingPathComponent("Demo.library"))
        let folder = dir.appendingPathComponent("batch", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try TestSupport.makePNG(at: folder.appendingPathComponent("good1.png"), r: 1, g: 2, b: 3)
        try TestSupport.makePNG(at: folder.appendingPathComponent("good2.png"), r: 4, g: 5, b: 6)
        let bad = folder.appendingPathComponent("bad.png")
        try TestSupport.makePNG(at: bad, r: 7, g: 8, b: 9)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o000], ofItemAtPath: bad.path)
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o644], ofItemAtPath: bad.path)
        }

        let results = try makeImporter(store).importFolder(folder, recursive: true)
        expectEqual(results.count, 3)
        let failed = results.filter {
            if case .failed = $0.outcome { return true }
            return false
        }
        expectEqual(failed.count, 1)
        expect(failed.first?.sourcePath.hasSuffix("bad.png") == true)
        expectEqual(try store.listItemIDs().count, 2)
    }
}
