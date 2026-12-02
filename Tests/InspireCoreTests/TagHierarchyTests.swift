import Foundation
import InspireCore
import TestKit

/// v0.3.0 S1 层级标签：设/清父、多层继承、环检测、展开、旧文件兼容、删标签后子上提、
/// 筛选按「自身 + 后代」命中。
final class TagHierarchyTests {
    private func makeService() throws -> TagGroupService {
        let dir = try TestSupport.tempDir()
        let store = try LibraryStore.create(at: dir.appendingPathComponent("Tags.library"))
        return TagGroupService(store: store)
    }

    private func makeLibrary() throws -> (
        store: LibraryStore, index: IndexStore, organize: OrganizeService, dir: URL
    ) {
        let dir = try TestSupport.tempDir()
        let store = try LibraryStore.create(at: dir.appendingPathComponent("Hierarchy.library"))
        let index = try IndexStore(
            path: store.rootURL.appendingPathComponent("inspire/index.sqlite"))
        return (store, index, OrganizeService(store: store, index: index), dir)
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

    // MARK: - 设父 / 清父

    func testSetAndClearParentPersistsAcrossInstances() throws {
        let service = try makeService()
        try service.setParent(tag: " 蒸汽波 ", parent: " 复古 ")
        expectEqual(try service.parent(of: "蒸汽波"), "复古")

        let reopened = TagGroupService(store: service.store)
        expectEqual(try reopened.parent(of: "蒸汽波"), "复古")
        let json = try String(contentsOf: reopened.fileURL, encoding: .utf8)
        expect(json.contains("\"hierarchy\""), "缺 hierarchy 字段: \(json)")

        expect(try reopened.clearParent(tag: "蒸汽波"))
        expectEqual(try reopened.parent(of: "蒸汽波"), nil)
        expectFalse(try reopened.clearParent(tag: "蒸汽波"), "本来就是根标签，不该再写盘")
    }

    func testSetParentRejectsSelfParentWithoutWritingFile() throws {
        let service = try makeService()
        try service.setParent(tag: "蒸汽波", parent: "复古")
        let before = try String(contentsOf: service.fileURL, encoding: .utf8)

        expectThrows(try service.setParent(tag: "复古", parent: "复古")) { error in
            expectEqual(error as? TagGroupError, .cycle(tag: "复古", parent: "复古"))
        }
        expectEqual(try String(contentsOf: service.fileURL, encoding: .utf8), before)
    }

    func testSetParentRejectsIndirectCycleWithoutWritingFile() throws {
        let service = try makeService()
        try service.setParent(tag: "蒸汽波", parent: "复古")
        try service.setParent(tag: "复古", parent: "设计")
        let before = try String(contentsOf: service.fileURL, encoding: .utf8)

        // 设计 → 复古 → 蒸汽波 已成链：再把「设计」挂到「蒸汽波」下就成环。
        expectThrows(try service.setParent(tag: "设计", parent: "蒸汽波")) { error in
            expectEqual(error as? TagGroupError, .cycle(tag: "设计", parent: "蒸汽波"))
        }
        expectEqual(try String(contentsOf: service.fileURL, encoding: .utf8), before)
    }

    // MARK: - 多层继承

    func testDescendantsAndAncestorsWalkMultipleLevels() throws {
        let service = try makeService()
        try service.setParent(tag: "蒸汽波", parent: "复古")
        try service.setParent(tag: "复古", parent: "设计")

        expectEqual(Set(try service.descendants(of: "设计")), ["复古", "蒸汽波"])
        expectEqual(try service.descendants(of: "复古"), ["蒸汽波"])
        expect(try service.descendants(of: "蒸汽波").isEmpty)
        expectEqual(try service.ancestors(of: "蒸汽波"), ["复古", "设计"])
        expectEqual(try service.ancestors(of: "设计"), [])
    }

    func testExpandIncludesSelfAndAllDescendants() throws {
        let service = try makeService()
        try service.setParent(tag: "蒸汽波", parent: "复古")
        try service.setParent(tag: "复古", parent: "设计")

        let expanded = try service.expand("复古")
        expectEqual(expanded.first, "复古", "自身必须排在最前")
        expectEqual(Set(expanded), ["复古", "蒸汽波"])
        expectEqual(Set(try service.expand("设计")), ["设计", "复古", "蒸汽波"])
        expectEqual(try service.expand("复古", includeChildren: false), ["复古"])
        expectEqual(try service.expand("没挂过层级"), ["没挂过层级"])
    }

    // MARK: - 旧文件兼容

    func testOldTagsFileWithoutHierarchyLoadsEmptyHierarchy() throws {
        let service = try makeService()
        let legacy = """
            {
              "groups" : [
                {
                  "id" : "GAAAAAAA",
                  "name" : "风格",
                  "tags" : [
                    "蒸汽波"
                  ]
                }
              ],
              "schema" : 1
            }
            """
        try FileManager.default.createDirectory(
            at: service.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(legacy.utf8).write(to: service.fileURL)

        expectEqual(
            try service.listGroups(),
            [TagGroup(id: "GAAAAAAA", name: "风格", tags: ["蒸汽波"])])
        expect(try service.hierarchy().isEmpty, "旧文件没有 hierarchy 应解成空表")

        // 旧文件照样能加层级，且原有组数据不被抹掉。
        try service.setParent(tag: "蒸汽波", parent: "复古")
        expectEqual(try service.parent(of: "蒸汽波"), "复古")
        expectEqual(try service.listGroups().count, 1)
    }

    // MARK: - 删标签后子上提

    func testRemovingTagPromotesItsChildrenOneLevel() throws {
        let service = try makeService()
        try service.setParent(tag: "复古", parent: "设计")
        try service.setParent(tag: "蒸汽波", parent: "复古")
        try service.setParent(tag: "赛博", parent: "复古")

        expectEqual(Set(try service.removeFromHierarchy(tag: "复古")), ["蒸汽波", "赛博"])
        expectEqual(try service.parent(of: "蒸汽波"), "设计")
        expectEqual(try service.parent(of: "赛博"), "设计")
        expectEqual(try service.parent(of: "复古"), nil)

        // 再删根标签：它的子标签（上一步上提上来的两个）再上提一级 → 没有父，直接变根。
        expectEqual(Set(try service.removeFromHierarchy(tag: "设计")), ["蒸汽波", "赛博"])
        expectEqual(try service.parent(of: "蒸汽波"), nil)
        expectEqual(try service.parent(of: "赛博"), nil)
        expectEqual(try service.parent(of: "复古"), nil)
        expect(try service.removeFromHierarchy(tag: "设计").isEmpty, "已删过，不该再写盘")
    }

    // MARK: - 筛选接线

    func testFilterExpandsSelectedTagToDescendants() throws {
        let (store, index, organize, dir) = try makeLibrary()
        let root = try importPNG(dir, store, index, name: "root", rgb: (10, 20, 30))
        let leaf = try importPNG(dir, store, index, name: "leaf", rgb: (200, 20, 30))
        try organize.addTags(["复古"], to: [root])
        try organize.addTags(["蒸汽波"], to: [leaf])
        let groups = TagGroupService(store: store)
        try groups.setParent(tag: "蒸汽波", parent: "复古")

        let expanding = SearchService(store: store, index: index, tagExpander: groups.makeExpander())
        expectEqual(
            try expanding.filter(ItemFilter(tagsAll: ["复古"])), [root, leaf].sorted(),
            "父标签要连带命中子标签素材")
        expectEqual(
            try expanding.filter(ItemFilter(tagsAny: ["复古"])), [root, leaf].sorted())
        expectEqual(
            try expanding.filter(ItemFilter(tagsAll: ["复古"], includeTagDescendants: false)),
            [root])
        expectEqual(try expanding.filter(ItemFilter(tagsAll: ["蒸汽波"])), [leaf])
    }

    func testFilterWithoutExpanderKeepsExactTagMatch() throws {
        let (store, index, organize, dir) = try makeLibrary()
        let root = try importPNG(dir, store, index, name: "root", rgb: (40, 60, 80))
        let leaf = try importPNG(dir, store, index, name: "leaf", rgb: (90, 60, 20))
        try organize.addTags(["复古"], to: [root])
        try organize.addTags(["蒸汽波"], to: [leaf])
        try TagGroupService(store: store).setParent(tag: "蒸汽波", parent: "复古")

        // 旧调用点（不带 expander）行为必须与升级前一致：只按标签字面命中。
        let plain = SearchService(store: store, index: index)
        expectEqual(try plain.filter(ItemFilter(tagsAll: ["复古"])), [root])
    }

    func testMaintenanceRenameIgnoresDescendantsEvenWithExpander() throws {
        let (store, index, organize, dir) = try makeLibrary()
        let root = try importPNG(dir, store, index, name: "root", rgb: (10, 90, 90))
        let leaf = try importPNG(dir, store, index, name: "leaf", rgb: (90, 90, 10))
        try organize.addTags(["复古"], to: [root])
        try organize.addTags(["蒸汽波"], to: [leaf])
        let groups = TagGroupService(store: store)
        try groups.setParent(tag: "蒸汽波", parent: "复古")

        // 宿主已把层级注入搜索：改名仍然只能动「复古」自己，不能顺手改掉子标签素材。
        let search = SearchService(store: store, index: index, tagExpander: groups.makeExpander())
        let maintenance = TagMaintenance(
            store: store, index: index, organize: organize, search: search)
        expectEqual(try maintenance.rename(old: "复古", to: "怀旧"), 1)
        expectEqual(try store.readItemMetadata(id: root).tags, ["怀旧"])
        expectEqual(try store.readItemMetadata(id: leaf).tags, ["蒸汽波"])
    }
}
