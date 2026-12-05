import Foundation
import TestKit

@testable import InspireCore

/// v0.3.0 S3 智能相册：库级 `inspire/smartAlbums.json` 的 CRUD、持久化、损坏处理、ID 规则、旧数据兼容。
final class SmartAlbumTests {
    private func makeService() throws -> SmartAlbumService {
        let dir = try TestSupport.tempDir()
        let store = try LibraryStore.create(at: dir.appendingPathComponent("Album.library"))
        return SmartAlbumService(store: store)
    }

    private func sampleFilter() -> ItemFilter {
        ItemFilter(
            exts: ["png"], minWidth: 800, minStar: 3, tagsAny: ["蒸汽波"],
            includeDeleted: false, shapes: [.landscape], colorHex: "#FF0000",
            excludeTags: ["作废"])
    }

    // MARK: - CRUD

    func testSaveListRenameDeleteAlbum() throws {
        let service = try makeService()
        expect(try service.list().isEmpty)

        let landscape = try service.save(name: "  横图 ", filter: sampleFilter())
        expectEqual(landscape.name, "横图")
        expectEqual(try service.list().map(\.name), ["横图"])

        let starred = try service.save(name: "三星以上", filter: ItemFilter(minStar: 3))
        expectEqual(try service.list().map(\.name), ["横图", "三星以上"])

        try service.rename(id: starred.id, name: "精选")
        expectEqual(try service.list().map(\.name), ["横图", "精选"])

        try service.delete(id: landscape.id)
        expectEqual(try service.list().map(\.name), ["精选"])
        expectThrows(try service.album(id: landscape.id)) { error in
            expectEqual(error as? SmartAlbumError, .albumNotFound(landscape.id))
        }

        expectThrows(try service.save(name: "精选", filter: ItemFilter())) { error in
            expectEqual(error as? SmartAlbumError, .duplicateName("精选"))
        }
        expectThrows(try service.save(name: "  ", filter: ItemFilter())) { error in
            expectEqual(error as? SmartAlbumError, .invalidName)
        }
        expectThrows(try service.delete(id: "ANOSUCHZ0")) { error in
            expectEqual(error as? SmartAlbumError, .albumNotFound("ANOSUCHZ0"))
        }
    }

    // MARK: - 持久化

    func testAlbumsPersistAcrossServiceInstancesWithFilterIntact() throws {
        let dir = try TestSupport.tempDir()
        let store = try LibraryStore.create(at: dir.appendingPathComponent("Album.library"))
        let first = SmartAlbumService(store: store)
        let album = try first.save(name: "横图", filter: sampleFilter())

        let reopened = SmartAlbumService(store: store)
        expectEqual(try reopened.list(), [album])
        expectEqual(try reopened.album(id: album.id).filter, sampleFilter())

        let json = try String(contentsOf: reopened.fileURL, encoding: .utf8)
        expect(json.contains("\"schema\" : 1"), "缺 schema 版本号: \(json)")
        expect(json.contains("\"albums\""), "缺 albums 数组: \(json)")
        expectEqual(
            reopened.fileURL.lastPathComponent, "smartAlbums.json",
            "文件名必须是 smartAlbums.json")
    }

    func testCorruptFileThrowsWithoutClearingIt() throws {
        let service = try makeService()
        let garbage = "{\"schema\": 1, \"albums\": [ {\"id\": \"AABC"
        try FileManager.default.createDirectory(
            at: service.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(garbage.utf8).write(to: service.fileURL)

        expectThrows(try service.list()) { error in
            guard let albumError = error as? SmartAlbumError, case .corrupt = albumError else {
                return fail("期望 SmartAlbumError.corrupt，实际 \(error)")
            }
        }
        expectThrows(try service.save(name: "横图", filter: ItemFilter())) { error in
            guard let albumError = error as? SmartAlbumError, case .corrupt = albumError else {
                return fail("写入前应先报损坏，实际 \(error)")
            }
        }
        // 损坏文件原样保留：不清空、不覆盖。
        expectEqual(try String(contentsOf: service.fileURL, encoding: .utf8), garbage)
    }

    // MARK: - ID 规则

    func testAlbumIDPrefixedAWithUppercaseAlnumAndUnique() throws {
        let service = try makeService()
        var ids: Set<String> = []
        for index in 0..<20 {
            let album = try service.save(name: "相册\(index)", filter: ItemFilter())
            expect(album.id.hasPrefix("A"))
            expectEqual(album.id.count, 8)
            let rest = album.id.dropFirst()
            expect(
                rest.allSatisfy { ("A"..."Z").contains($0) || ("0"..."9").contains($0) },
                "id 只允许大写字母/数字: \(album.id)")
            ids.insert(album.id)
        }
        expectEqual(ids.count, 20)
    }

    // MARK: - 旧数据兼容

    func testLegacyFileMissingAlbumsFieldLoadsEmpty() throws {
        let service = try makeService()
        try FileManager.default.createDirectory(
            at: service.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{\"schema\": 1}".utf8).write(to: service.fileURL)

        expect(try service.list().isEmpty)
        let album = try service.save(name: "横图", filter: ItemFilter(minStar: 4))
        expectEqual(try service.list(), [album])
    }

    func testAlbumMissingFilterFieldLoadsEmptyFilter() throws {
        let service = try makeService()
        try FileManager.default.createDirectory(
            at: service.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let legacy = "{\"schema\": 1, \"albums\": [{\"id\": \"A0000001\", \"name\": \"旧相册\"}]}"
        try Data(legacy.utf8).write(to: service.fileURL)

        let album = try service.album(id: "A0000001")
        expectEqual(album.name, "旧相册")
        expectEqual(album.filter, ItemFilter())
    }

    // MARK: - 排序

    func testMoveReordersAlbumsAndPersists() throws {
        let service = try makeService()
        let a = try service.save(name: "一", filter: ItemFilter())
        let b = try service.save(name: "二", filter: ItemFilter())
        let c = try service.save(name: "三", filter: ItemFilter())

        expect(try service.move(id: c.id, by: -1), "向后移一位应成功")
        expectEqual(try service.list().map(\.id), [a.id, c.id, b.id])
        // 顺序落在文件里，换一个 service 实例读回来一致。
        let reopened = SmartAlbumService(store: service.store)
        expectEqual(try reopened.list().map(\.id), [a.id, c.id, b.id])

        expect(try service.move(id: a.id, by: -1) == false, "已在首位应返回 false")
        expect(try service.move(id: b.id, by: 1) == false, "已在末位应返回 false")
    }

    func testMoveUnknownAlbumThrows() throws {
        let service = try makeService()
        _ = try service.save(name: "一", filter: ItemFilter())
        do {
            _ = try service.move(id: "A_NOPE", by: 1)
            fail("expected albumNotFound")
        } catch let SmartAlbumError.albumNotFound(id) {
            expectEqual(id, "A_NOPE")
        } catch {
            fail("wrong error: \(error)")
        }
    }
}
