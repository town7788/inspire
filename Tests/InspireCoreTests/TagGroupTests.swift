import Foundation
import TestKit

@testable import InspireCore

/// T11 标签体系：标签组 CRUD/持久化/损坏处理，全库改名/合并/删除计数，使用次数统计。
final class TagGroupTests {
    private func makeLibrary() throws -> (
        store: LibraryStore, index: IndexStore, organize: OrganizeService,
        search: SearchService, dir: URL
    ) {
        let dir = try TestSupport.tempDir()
        let store = try LibraryStore.create(at: dir.appendingPathComponent("Tags.library"))
        let index = try IndexStore(
            path: store.rootURL.appendingPathComponent("inspire/index.sqlite"))
        return (
            store, index, OrganizeService(store: store, index: index),
            SearchService(store: store, index: index), dir
        )
    }

    private func importPNG(
        _ dir: URL, _ store: LibraryStore, _ index: IndexStore, name: String,
        rgb: (UInt8, UInt8, UInt8)
    ) throws -> String {
        let source = dir.appendingPathComponent("src-\(name).png")
        try TestSupport.makePNG(at: source, width: 8, height: 8, r: rgb.0, g: rgb.1, b: rgb.2)
        let result = Importer(store: store, index: index).importFile(source)
        switch result.outcome {
        case .imported(let id): return id
        case .skippedDuplicate(let id): return id
        case .failed(let message): throw LibraryError.corrupt("import \(name): \(message)")
        }
    }

    private func makeGroupService() throws -> TagGroupService {
        let dir = try TestSupport.tempDir()
        let store = try LibraryStore.create(at: dir.appendingPathComponent("Tags.library"))
        return TagGroupService(store: store)
    }

    // MARK: - 标签组

    func testCreateListRenameDeleteGroup() throws {
        let service = try makeGroupService()
        expect(try service.listGroups().isEmpty)

        let style = try service.createGroup(name: "  风格 ")
        expectEqual(style.name, "风格")
        let mood = try service.createGroup(name: "情绪")
        expectEqual(try service.listGroups().map(\.name), ["风格", "情绪"])

        try service.renameGroup(id: mood.id, name: "氛围")
        expectEqual(try service.listGroups().map(\.name), ["风格", "氛围"])

        try service.deleteGroup(id: style.id)
        let left = try service.listGroups()
        expectEqual(left.count, 1)
        expectEqual(left.first?.id, mood.id)

        expectThrows(try service.createGroup(name: "氛围")) { error in
            expectEqual(error as? TagGroupError, .duplicateName("氛围"))
        }
        expectThrows(try service.createGroup(name: "   ")) { error in
            expectEqual(error as? TagGroupError, .invalidName)
        }
        expectThrows(try service.deleteGroup(id: "GNOSUCHZ0")) { error in
            expectEqual(error as? TagGroupError, .groupNotFound("GNOSUCHZ0"))
        }
    }

    func testGroupIDPrefixedGWithUppercaseAlnumAndUnique() throws {
        let service = try makeGroupService()
        var ids: Set<String> = []
        for index in 0..<20 {
            let group = try service.createGroup(name: "组\(index)")
            expect(group.id.hasPrefix("G"))
            expectEqual(group.id.count, 8)
            let rest = group.id.dropFirst()
            expect(
                rest.allSatisfy { ("A"..."Z").contains($0) || ("0"..."9").contains($0) },
                "id 只允许大写字母/数字: \(group.id)")
            ids.insert(group.id)
        }
        expectEqual(ids.count, 20)
    }

    func testAddAndRemoveTagInGroup() throws {
        let service = try makeGroupService()
        let style = try service.createGroup(name: "风格")
        let mood = try service.createGroup(name: "情绪")

        expect(try service.addTag(groupID: style.id, tag: "  蒸汽波 "))
        expectFalse(try service.addTag(groupID: style.id, tag: "蒸汽波"))
        // 同名标签可同时进多个组（spec：不强制唯一）。
        expect(try service.addTag(groupID: mood.id, tag: "蒸汽波"))

        let groups = try service.listGroups()
        expectEqual(groups.first(where: { $0.id == style.id })?.tags, ["蒸汽波"])
        expectEqual(groups.first(where: { $0.id == mood.id })?.tags, ["蒸汽波"])

        expect(try service.removeTag(groupID: style.id, tag: "蒸汽波"))
        expectFalse(try service.removeTag(groupID: style.id, tag: "蒸汽波"))
        expectEqual(try service.listGroups().first(where: { $0.id == mood.id })?.tags, ["蒸汽波"])

        expectThrows(try service.addTag(groupID: "GNOSUCHZ0", tag: "x")) { error in
            expectEqual(error as? TagGroupError, .groupNotFound("GNOSUCHZ0"))
        }
        expectThrows(try service.addTag(groupID: mood.id, tag: " ")) { error in
            expectEqual(error as? TagGroupError, .invalidTag)
        }
    }

    func testGroupsPersistAcrossServiceInstances() throws {
        let dir = try TestSupport.tempDir()
        let store = try LibraryStore.create(at: dir.appendingPathComponent("Tags.library"))
        let first = TagGroupService(store: store)
        let group = try first.createGroup(name: "风格")
        try first.addTag(groupID: group.id, tag: "复古")

        let reopened = TagGroupService(store: store)
        expectEqual(try reopened.listGroups(), [TagGroup(id: group.id, name: "风格", tags: ["复古"])])

        let json = try String(contentsOf: reopened.fileURL, encoding: .utf8)
        expect(json.contains("\"schema\" : 1"), "缺 schema 版本号: \(json)")
        expect(json.contains("\"groups\""), "缺 groups 数组: \(json)")
    }

    func testCorruptTagFileThrowsWithoutClearingIt() throws {
        let service = try makeGroupService()
        let garbage = "{\"schema\": 1, \"groups\": [ {\"id\": \"GABC"
        try FileManager.default.createDirectory(
            at: service.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(garbage.utf8).write(to: service.fileURL)

        expectThrows(try service.listGroups()) { error in
            guard let tagError = error as? TagGroupError, case .corrupt = tagError else {
                return fail("期望 TagGroupError.corrupt，实际 \(error)")
            }
        }
        expectThrows(try service.createGroup(name: "风格")) { error in
            guard let tagError = error as? TagGroupError, case .corrupt = tagError else {
                return fail("写入前应先报损坏，实际 \(error)")
            }
        }
        // 损坏文件原样保留：不清空、不覆盖。
        expectEqual(try String(contentsOf: service.fileURL, encoding: .utf8), garbage)
    }

    // MARK: - 全库标签维护

    func testRenameTagCountsAffectedItemsAndIsIdempotent() throws {
        let (store, index, organize, search, dir) = try makeLibrary()
        let first = try importPNG(dir, store, index, name: "a", rgb: (200, 10, 10))
        let second = try importPNG(dir, store, index, name: "b", rgb: (10, 200, 10))
        try organize.addTags(["蒸汽波", "复古"], to: [first])
        try organize.addTags(["蒸汽波"], to: [second])
        let maintenance = TagMaintenance(
            store: store, index: index, organize: organize, search: search)

        expectEqual(try maintenance.rename(old: "蒸汽波", to: "复古"), 2)
        expectEqual(try store.readItemMetadata(id: first).tags, ["复古"])
        expectEqual(try store.readItemMetadata(id: second).tags, ["复古"])
        expectEqual(
            try search.filter(ItemFilter(tagsAll: ["复古"])).sorted(),
            [first, second].sorted())
        expect(try search.filter(ItemFilter(tagsAll: ["蒸汽波"])).isEmpty)

        expectEqual(try maintenance.rename(old: "蒸汽波", to: "复古"), 0)
    }

    func testMergeTagDeduplicatesAndCountsAffectedItems() throws {
        let (store, index, organize, search, dir) = try makeLibrary()
        let first = try importPNG(dir, store, index, name: "a", rgb: (30, 30, 200))
        let second = try importPNG(dir, store, index, name: "b", rgb: (200, 200, 30))
        try organize.addTags(["蒸汽波", "复古"], to: [first])
        try organize.addTags(["蒸汽波", "其他"], to: [second])
        let maintenance = TagMaintenance(
            store: store, index: index, organize: organize, search: search)

        expectEqual(try maintenance.merge(from: "蒸汽波", into: "复古"), 2)
        expectEqual(try store.readItemMetadata(id: first).tags, ["复古"])
        expectEqual(try store.readItemMetadata(id: second).tags, ["复古", "其他"])
        expect(try search.filter(ItemFilter(tagsAll: ["蒸汽波"])).isEmpty)

        expectEqual(try maintenance.merge(from: "蒸汽波", into: "复古"), 0)
    }

    func testDeleteTagRemovesEverywhereAndIsIdempotent() throws {
        let (store, index, organize, search, dir) = try makeLibrary()
        let first = try importPNG(dir, store, index, name: "a", rgb: (90, 90, 90))
        let second = try importPNG(dir, store, index, name: "b", rgb: (120, 120, 120))
        try organize.addTags(["旧标签", "保留"], to: [first])
        try organize.addTags(["旧标签"], to: [second])
        let maintenance = TagMaintenance(
            store: store, index: index, organize: organize, search: search)

        expectEqual(try maintenance.delete(tag: "旧标签"), 2)
        expectEqual(try store.readItemMetadata(id: first).tags, ["保留"])
        expect(try store.readItemMetadata(id: second).tags.isEmpty)
        expect(try search.filter(ItemFilter(tagsAll: ["旧标签"])).isEmpty)

        expectEqual(try maintenance.delete(tag: "旧标签"), 0)
    }

    func testUsageCountsTagsDescending() throws {
        let (store, index, organize, search, dir) = try makeLibrary()
        let first = try importPNG(dir, store, index, name: "a", rgb: (5, 100, 150))
        let second = try importPNG(dir, store, index, name: "b", rgb: (150, 100, 5))
        try organize.addTags(["今天", "壁纸"], to: [first])
        try organize.addTags(["今天"], to: [second])
        let maintenance = TagMaintenance(
            store: store, index: index, organize: organize, search: search)

        expectEqual(
            try maintenance.usage(),
            [TagUsage(tag: "今天", count: 2), TagUsage(tag: "壁纸", count: 1)])
    }
}
