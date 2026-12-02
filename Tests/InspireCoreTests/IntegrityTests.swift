import Foundation
import TestKit

@testable import InspireCore

final class IntegrityTests {
    private func storeWithImportedPNG() throws -> (LibraryStore, URL, String) {
        let dir = try TestSupport.tempDir()
        let store = try LibraryStore.create(at: dir.appendingPathComponent("Demo.library"))
        let src = dir.appendingPathComponent("src.png")
        try TestSupport.makePNG(at: src, r: 10, g: 200, b: 30)
        let index = try IndexStore(
            path: store.rootURL.appendingPathComponent("inspire/index.sqlite"))
        let importer = Importer(store: store, index: index)
        let id = try importer.importFileThrowing(src)
        return (store, try store.originalFileURL(id: id), id)
    }

    func testHashAnchoredAtImport() throws {
        let (store, original, id) = try storeWithImportedPNG()
        let expected = try Integrity.sha256(ofFile: original)
        let stored = try store.readInspireMeta(id: id)
        expectEqual(stored.sha256, expected)
        expectEqual(stored.sha256.count, 64)
    }

    func testOriginalNeverTouchedByOperations() throws {
        let (store, original, id) = try storeWithImportedPNG()
        let hashBefore = try Integrity.sha256(ofFile: original)
        let mtimeBefore = try original.resourceValues(forKeys: [.contentModificationDateKey])
            .contentModificationDate

        _ = try IntegrityChecker.check(store: store)
        _ = try store.readItemMetadata(id: id)
        try store.setDeleted(id: id, true)
        try store.setDeleted(id: id, false)

        let hashAfter = try Integrity.sha256(ofFile: original)
        let mtimeAfter = try original.resourceValues(forKeys: [.contentModificationDateKey])
            .contentModificationDate
        expectEqual(hashAfter, hashBefore)
        expectEqual(mtimeAfter, mtimeBefore)
    }

    func testCleanLibraryPassesCheck() throws {
        let (store, _, _) = try storeWithImportedPNG()
        let report = try IntegrityChecker.check(store: store)
        expectEqual(report.checkedCount, 1)
        expect(report.isClean)
    }

    func testTamperedOriginalDetected() throws {
        let (store, original, _) = try storeWithImportedPNG()
        try Data("tampered".utf8).write(to: original)
        let report = try IntegrityChecker.check(store: store)
        expectFalse(report.isClean)
        expectEqual(report.problems.count, 1)
        expectEqual(report.problems.first?.kind, .mismatch)
    }

    func testMissingOriginalDetected() throws {
        let (store, original, _) = try storeWithImportedPNG()
        try FileManager.default.removeItem(at: original)
        let report = try IntegrityChecker.check(store: store)
        expectEqual(report.problems.first?.kind, .missing)
    }

    func testManifestExport() throws {
        let dir = try TestSupport.tempDir()
        let (store, _, id) = try storeWithImportedPNG()
        let manifestURL = dir.appendingPathComponent("manifest-sha256.txt")
        let count = try IntegrityChecker.writeManifest(store: store, to: manifestURL)
        expectEqual(count, 1)

        let body = try String(contentsOf: manifestURL, encoding: .utf8)
        let stored = try store.readInspireMeta(id: id)
        expect(body.hasPrefix(stored.sha256 + "  "))
        expect(body.contains(".info/"))
        expect(body.hasSuffix("\n"))
    }

    // M2 残余 M15：巡检结果数据层——check 落库级记录，load 读回真实通过状态。
    func testCheckPersistsCleanRecord() throws {
        let (store, _, _) = try storeWithImportedPNG()
        expect(
            IntegrityCheckStore.load(from: store) == nil, "no record before check")

        let report = try IntegrityChecker.check(store: store)
        let record = try unwrap(IntegrityCheckStore.load(from: store))
        expect(record.isClean)
        expectEqual(record.checkedCount, report.checkedCount)
        expectEqual(record.okCount, 1)
        expect(record.checkedAt > 0)
        expectEqual(IntegrityCheckStore.load(from: store), record, "round-trip stable")
    }

    // M2 残余 M15：失败计数（损坏/丢失/通过）从报告正确落盘。
    func testCheckPersistsFailureCounts() throws {
        let dir = try TestSupport.tempDir()
        let store = try LibraryStore.create(at: dir.appendingPathComponent("Demo.library"))
        let index = try IndexStore(
            path: store.rootURL.appendingPathComponent("inspire/index.sqlite"))
        let importer = Importer(store: store, index: index)
        let cleanSrc = dir.appendingPathComponent("clean.png")
        let badSrc = dir.appendingPathComponent("bad.png")
        try TestSupport.makePNG(at: cleanSrc, r: 1, g: 2, b: 3)
        try TestSupport.makePNG(at: badSrc, r: 4, g: 5, b: 6)
        _ = try importer.importFileThrowing(cleanSrc)
        let badID = try importer.importFileThrowing(badSrc)
        let badOriginal = try store.originalFileURL(id: badID)
        try Data("tampered".utf8).write(to: badOriginal)

        _ = try IntegrityChecker.check(store: store)
        let record = try unwrap(IntegrityCheckStore.load(from: store))
        expectFalse(record.isClean)
        expectEqual(record.checkedCount, 2)
        expectEqual(record.mismatchCount, 1)
        expectEqual(record.missingCount, 0)
        expectEqual(record.unreadableCount, 0)
        expectEqual(record.okCount, 1)
    }
}
