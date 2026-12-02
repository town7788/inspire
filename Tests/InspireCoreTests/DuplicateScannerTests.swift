import CoreGraphics
import Foundation
import TestKit

@testable import InspireCore

/// spec v0.1.5 S2.1/S2.2：dHash 汉明距离与重复扫描（LSH 分组、跳过项、回退原件）。
final class DuplicateScannerTests {
    private enum Pattern {
        case leftRight((UInt8, UInt8, UInt8), (UInt8, UInt8, UInt8))
        case solid((UInt8, UInt8, UInt8))
    }

    private func makeLibrary() throws -> (LibraryStore, URL) {
        let dir = try TestSupport.tempDir()
        let store = try LibraryStore.create(at: dir.appendingPathComponent("Demo.library"))
        return (store, dir)
    }

    /// 造一个素材：`images/<id>.info/<id>.png`（可选缩略图），返回文件 URL 供断言参考。
    @discardableResult
    private func addItem(
        _ store: LibraryStore, id: String, pattern: Pattern, width: Int = 64, height: Int = 32,
        btime: Int64 = 1000, isDeleted: Bool = false, thumbnail: Bool = true
    ) throws -> URL {
        let meta = ItemMetadata(
            id: id, name: id, size: 1, btime: btime, mtime: btime, ext: "png",
            isDeleted: isDeleted)
        try store.addItem(meta, ext: InspireMeta(sha256: "sha-\(id)"))
        let original = store.itemDirURL(id: id).appendingPathComponent("\(id).png")
        try writePNG(pattern, at: original, width: width, height: height)
        if thumbnail {
            try writePNG(
                pattern, at: store.thumbnailFileURL(id: id), width: width, height: height)
        }
        return original
    }

    private func writePNG(_ pattern: Pattern, at url: URL, width: Int, height: Int) throws {
        switch pattern {
        case .leftRight(let left, let right):
            try TestSupport.makeSplitPNG(
                at: url, width: width, height: height, left: left, right: right)
        case .solid(let color):
            try TestSupport.makePNG(
                at: url, width: width, height: height, r: color.0, g: color.1, b: color.2)
        }
    }

    private func items(_ store: LibraryStore) throws -> [ItemMetadata] {
        try store.listItems(includeDeleted: true)
    }

    // MARK: - dHash

    func testSameImageDifferentSizeHashDistanceWithinThreshold() throws {
        let dir = try TestSupport.tempDir()
        let small = dir.appendingPathComponent("small.png")
        let large = dir.appendingPathComponent("large.png")
        let left: (UInt8, UInt8, UInt8) = (250, 20, 20)
        let right: (UInt8, UInt8, UInt8) = (20, 20, 250)
        try TestSupport.makeSplitPNG(at: small, width: 32, height: 16, left: left, right: right)
        try TestSupport.makeSplitPNG(at: large, width: 320, height: 160, left: left, right: right)

        let a = try PerceptualHash.dHash(fileURL: small)
        let b = try PerceptualHash.dHash(fileURL: large)
        expectLessThanOrEqual(
            PerceptualHash.hamming(a, b), DuplicateScanner.defaultThreshold,
            "同一张图不同尺寸的 dHash 距离应落在默认阈值内")
    }

    func testUnrelatedImagesHashDistanceLarge() throws {
        let dir = try TestSupport.tempDir()
        let warm = dir.appendingPathComponent("warm.png")
        let cold = dir.appendingPathComponent("cold.png")
        try TestSupport.makeSplitPNG(
            at: warm, width: 64, height: 32,
            left: (250, 20, 20), right: (20, 20, 250))
        // 左右反色：每行的亮度方向整体反转，哈希应大面积翻转。
        try TestSupport.makeSplitPNG(
            at: cold, width: 64, height: 32,
            left: (20, 20, 250), right: (250, 20, 20))

        let distance = PerceptualHash.hamming(
            try PerceptualHash.dHash(fileURL: warm), try PerceptualHash.dHash(fileURL: cold))
        expectGreaterThan(
            distance, DuplicateScanner.defaultThreshold, "完全不同方向的图不应被判为重复")
    }

    func testHammingBoundaries() throws {
        expectEqual(PerceptualHash.hamming(0, 0), 0)
        expectEqual(PerceptualHash.hamming(UInt64.max, UInt64.max), 0)
        expectEqual(PerceptualHash.hamming(0, UInt64.max), 64)
        expectEqual(PerceptualHash.hamming(0b1011, 0b0010), 2)
        expectEqual(PerceptualHash.hamming(UInt64.max, 0), PerceptualHash.hamming(0, UInt64.max))
    }

    func testDecodeFailureThrowsInsteadOfZero() throws {
        let dir = try TestSupport.tempDir()
        let broken = dir.appendingPathComponent("broken.png")
        try Data("not an image".utf8).write(to: broken)
        expectThrows(try PerceptualHash.dHash(fileURL: broken), "坏文件必须抛错而不是给 0")
    }

    // MARK: - 扫描

    func testScanGroupsSameImageAndOrdersByBtime() throws {
        let (store, _) = try makeLibrary()
        let warm: (UInt8, UInt8, UInt8) = (240, 40, 40)
        let cold: (UInt8, UInt8, UInt8) = (40, 40, 240)
        try addItem(store, id: "a2", pattern: .leftRight(warm, cold), btime: 2000)
        try addItem(
            store, id: "a1", pattern: .leftRight(warm, cold), width: 128, height: 64, btime: 1000)
        try addItem(store, id: "b1", pattern: .leftRight(cold, warm), btime: 3000)

        let groups = try DuplicateScanner.scan(items: try items(store), store: store)
        expectEqual(groups.count, 1, "只有两张同图应聚成一组")
        expectEqual(groups.first?.ids ?? [], ["a1", "a2"], "组内按 btime 升序")
        expectLessThanOrEqual(groups.first?.maxDistance ?? 64, DuplicateScanner.defaultThreshold)
    }

    func testScanOrdersLargerGroupFirst() throws {
        let (store, _) = try makeLibrary()
        let warm: (UInt8, UInt8, UInt8) = (250, 30, 30)
        let cold: (UInt8, UInt8, UInt8) = (30, 30, 250)
        try addItem(store, id: "p1", pattern: .leftRight(warm, cold), btime: 1000)
        try addItem(store, id: "p2", pattern: .leftRight(warm, cold), btime: 1100)
        try addItem(store, id: "q1", pattern: .leftRight(cold, warm), btime: 2000)
        try addItem(store, id: "q2", pattern: .leftRight(cold, warm), btime: 2100)
        try addItem(store, id: "q3", pattern: .leftRight(cold, warm), btime: 2200)

        let groups = try DuplicateScanner.scan(items: try items(store), store: store)
        expectEqual(groups.count, 2)
        expectEqual(groups.first?.ids.count ?? 0, 3, "组内数量降序")
        expectEqual(groups.first?.ids ?? [], ["q1", "q2", "q3"])
    }

    func testScanExcludesDeletedItems() throws {
        let (store, _) = try makeLibrary()
        let warm: (UInt8, UInt8, UInt8) = (250, 30, 30)
        let cold: (UInt8, UInt8, UInt8) = (30, 30, 250)
        try addItem(store, id: "alive", pattern: .leftRight(warm, cold), btime: 1000)
        try addItem(
            store, id: "trashed", pattern: .leftRight(warm, cold), btime: 1100, isDeleted: true)

        let report = try DuplicateScanner.scanDetailed(
            items: try items(store), store: store)
        expectEqual(report.total, 1, "删除项不进扫描")
        expect(report.groups.isEmpty, "回收站里的同图不构成重复组")
    }

    func testScanFallsBackToOriginalWhenThumbnailMissing() throws {
        let (store, _) = try makeLibrary()
        let warm: (UInt8, UInt8, UInt8) = (250, 30, 30)
        let cold: (UInt8, UInt8, UInt8) = (30, 30, 250)
        try addItem(store, id: "withThumb", pattern: .leftRight(warm, cold), btime: 1000)
        try addItem(
            store, id: "noThumb", pattern: .leftRight(warm, cold), btime: 1100, thumbnail: false)
        expectFalse(
            FileManager.default.fileExists(
                atPath: try store.thumbnailFileURL(id: "noThumb").path), "缩略图确实缺失")

        let report = try DuplicateScanner.scanDetailed(items: try items(store), store: store)
        expect(report.skipped.isEmpty, "缺缩略图的项应从原件算出哈希")
        expectEqual(report.groups.count, 1)
        expectEqual(report.groups.first?.ids ?? [], ["withThumb", "noThumb"])
    }

    func testScanReportsUndecodableThumbnailInsteadOfHidingIt() throws {
        let (store, _) = try makeLibrary()
        let warm: (UInt8, UInt8, UInt8) = (250, 30, 30)
        let cold: (UInt8, UInt8, UInt8) = (30, 30, 250)
        try addItem(store, id: "ok1", pattern: .leftRight(warm, cold), btime: 1000)
        try addItem(store, id: "ok2", pattern: .leftRight(warm, cold), btime: 1100)
        try addItem(store, id: "bad", pattern: .leftRight(warm, cold), btime: 1200)
        // 缩略图与原件都写成垃圾字节：该项必须出现在 skipped 里而不是静默消失。
        let dir = store.itemDirURL(id: "bad")
        try Data("broken".utf8).write(to: dir.appendingPathComponent("bad.png"))
        try Data("broken".utf8).write(to: dir.appendingPathComponent("bad_thumbnail.png"))

        let report = try DuplicateScanner.scanDetailed(items: try items(store), store: store)
        expectEqual(report.skipped.count, 1)
        expectEqual(report.skipped.first?.id ?? "", "bad")
        expectEqual(report.hashedCount, 2)
        expectEqual(report.groups.first?.ids ?? [], ["ok1", "ok2"])
    }

    func testScanPrefersThumbnailOverOriginal() throws {
        let (store, _) = try makeLibrary()
        let warm: (UInt8, UInt8, UInt8) = (250, 30, 30)
        let cold: (UInt8, UInt8, UInt8) = (30, 30, 250)
        try addItem(store, id: "twin", pattern: .leftRight(warm, cold), btime: 1000)
        try addItem(store, id: "mixed", pattern: .leftRight(warm, cold), btime: 1100)
        // 原件换成反色、缩略图仍留原图：命中说明扫描读的是缩略图。
        try TestSupport.makeSplitPNG(
            at: store.itemDirURL(id: "mixed").appendingPathComponent("mixed.png"),
            width: 64, height: 32, left: cold, right: warm)

        let report = try DuplicateScanner.scanDetailed(items: try items(store), store: store)
        expectEqual(report.groups.count, 1, "缩略图优先：原件已被替换也不影响分组")
        expectEqual(report.groups.first?.ids ?? [], ["twin", "mixed"])
    }

    func testScanCancelledThrowsExplicitError() throws {
        let (store, _) = try makeLibrary()
        try addItem(
            store, id: "only", pattern: .solid((128, 128, 128)), thumbnail: true)
        let token = OperationCancelToken()
        token.cancel()
        expectThrows(
            try DuplicateScanner.scanDetailed(
                items: try self.items(store), store: store, cancelToken: token),
            "取消要抛显式错误")
    }

    func testScanThresholdZeroKeepsOnlyIdenticalHash() throws {
        let (store, _) = try makeLibrary()
        let warm: (UInt8, UInt8, UInt8) = (250, 30, 30)
        let cold: (UInt8, UInt8, UInt8) = (30, 30, 250)
        try addItem(store, id: "s1", pattern: .leftRight(warm, cold), btime: 1000)
        try addItem(
            store, id: "s2", pattern: .leftRight(warm, cold), width: 96, height: 48, btime: 1100)
        let strict = try DuplicateScanner.scan(
            items: try items(store), store: store, threshold: 0)
        let loose = try DuplicateScanner.scan(
            items: try items(store), store: store, threshold: DuplicateScanner.defaultThreshold)
        expectEqual(loose.count, 1, "默认阈值下同图不同尺寸应并组")
        expectLessThanOrEqual(strict.count, loose.count, "阈值 0 不该比默认阈值更宽松")
    }
}
