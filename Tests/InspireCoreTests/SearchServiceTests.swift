import Foundation
import TestKit

@testable import InspireCore

/// T4 搜索数据层：关键词三路合并、OKLab 颜色距离、基础维筛选、快速切换。
final class SearchServiceTests {
    private func makeService() throws -> (SearchService, LibraryStore, IndexStore) {
        let dir = try TestSupport.tempDir()
        let store = try LibraryStore.create(at: dir.appendingPathComponent("Demo.library"))
        let index = try IndexStore(
            path: store.rootURL.appendingPathComponent("inspire/index.sqlite"))
        return (SearchService(store: store, index: index), store, index)
    }

    private func addItem(
        _ store: LibraryStore, _ index: IndexStore, id: String, name: String? = nil,
        ext: String = "png", tags: [String] = [], folders: [String] = [],
        star: Int? = nil, size: Int64 = 1000, btime: Int64 = 1000, mtime: Int64 = 1000,
        width: Int = 100, height: Int = 100, palette: [NamedColor] = []
    ) throws {
        let meta = ItemMetadata(
            id: id, name: name ?? id, size: size, btime: btime, mtime: mtime, ext: ext,
            tags: tags, folders: folders, height: height, width: width, star: star)
        let inspire = InspireMeta(sha256: "sha-\(id)", palette10: palette)
        try store.addItem(meta, ext: inspire)
        try index.upsert(meta: meta, inspire: inspire)
    }

    func testSearchKeywordsMergesThreePaths() throws {
        let (search, store, index) = try makeService()
        try addItem(store, index, id: "KW000000000001", name: "红色海报")
        try addItem(store, index, id: "KW000000000002", name: "poster mock")
        try addItem(store, index, id: "KW000000000003", name: "蓝色背景")

        // name LIKE 通路（CJK 子串）。
        let cn = try search.searchKeywords("红色")
        expectEqual(cn, ["KW000000000001"])

        // 拼音全拼通路。
        let full = try search.searchKeywords("hongse")
        expectEqual(full, ["KW000000000001"])

        // 拼音首字母通路。
        let initials = try search.searchKeywords("hs")
        expectEqual(initials, ["KW000000000001"])

        // 英文名：多路命中仍去重为单条。
        let en = try search.searchKeywords("poster")
        expectEqual(en, ["KW000000000002"])

        expect(try search.searchKeywords("").isEmpty)
        expect(try search.searchKeywords("不存在的词").isEmpty)
    }

    func testSearchKeywordsDegradesOnBadFTS() throws {
        let (search, store, index) = try makeService()
        try addItem(store, index, id: "KW000000000010", name: "meta AND")

        // 非法 MATCH 表达式只降级 FTS 通路：不抛错，LIKE 仍命中。
        let hits = try search.searchKeywords("a AND")
        expectEqual(hits, ["KW000000000010"])
    }

    func testSearchByColorOKLabDistanceSorted() throws {
        let (search, store, index) = try makeService()
        try addItem(
            store, index, id: "CLR000000000001", name: "red",
            palette: [NamedColor(hex: "#FF0000", pct: 100, name: "红")])
        try addItem(
            store, index, id: "CLR000000000002", name: "orange",
            palette: [NamedColor(hex: "#FF8000", pct: 100, name: "橙")])
        try addItem(
            store, index, id: "CLR000000000003", name: "blue",
            palette: [NamedColor(hex: "#0000FF", pct: 100, name: "蓝")])
        try addItem(store, index, id: "CLR000000000004", name: "nopalette")

        // 极小阈值：只有同色命中，距离为 0。
        let exact = try search.searchByColor(hex: "#FF0000", threshold: 0.001)
        expectEqual(exact.map(\.id), ["CLR000000000001"])
        expectEqual(exact[0].distance, 0)

        // 宽阈值：按距离升序（红 < 橙 < 蓝），无 palette 的素材不参与。
        let ranked = try search.searchByColor(hex: "#FF0000", threshold: 1.0)
        expectEqual(ranked.map(\.id), [
            "CLR000000000001", "CLR000000000002", "CLR000000000003",
        ])
        expectLessThan(ranked[0].distance, ranked[1].distance)
        expectLessThan(ranked[1].distance, ranked[2].distance)

        expect(try search.searchByColor(hex: "#00FF00", threshold: 0.001).isEmpty)
    }

    func testSearchByColorInvalidHexThrows() throws {
        let (search, _, _) = try makeService()
        expectThrows(try search.searchByColor(hex: "zzz")) { error in
            expectEqual(error as? SearchError, .invalidHex("zzz"))
        }
        expectThrows(try search.searchByColor(hex: "#12")) { error in
            expectEqual(error as? SearchError, .invalidHex("#12"))
        }
    }

    func testFilterCombinesDimensions() throws {
        let (search, store, index) = try makeService()
        let organize = OrganizeService(store: store, index: index)
        let folder = try organize.createFolder(name: "筛选用")

        try addItem(
            store, index, id: "FLT000000000001", name: "a", ext: "png",
            tags: ["x", "y"], folders: [folder.id], star: 4,
            size: 1000, btime: 1000, mtime: 1000, width: 200, height: 100)
        try addItem(
            store, index, id: "FLT000000000002", name: "b", ext: "jpg",
            tags: ["x"], folders: [folder.id], star: 2,
            size: 5000, btime: 2000, mtime: 4000, width: 100, height: 100)
        try addItem(
            store, index, id: "FLT000000000003", name: "c", ext: "png",
            tags: [], folders: [], star: nil,
            size: 500, btime: 3000, mtime: 3000, width: 10, height: 10)
        try store.setDeleted(id: "FLT000000000003", true)
        try index.upsert(
            meta: try store.readItemMetadata(id: "FLT000000000003"),
            inspire: try store.readInspireMeta(id: "FLT000000000003"))

        // 单维：格式（默认排除回收站）。
        expectEqual(try search.filter(ItemFilter(exts: ["png"])), ["FLT000000000001"])
        expectEqual(
            try search.filter(ItemFilter(exts: ["png"], includeDeleted: true)),
            ["FLT000000000001", "FLT000000000003"])

        // 单维：评分（NULL 不参与比较）。
        expectEqual(try search.filter(ItemFilter(minStar: 3)), ["FLT000000000001"])
        expectEqual(
            try search.filter(ItemFilter(minStar: 1, maxStar: 3)),
            ["FLT000000000002"])

        // 单维：宽高比（a = 2.0；非图片维 0 不参与）。
        expectEqual(try search.filter(ItemFilter(minAspectRatio: 1.5)), ["FLT000000000001"])

        // 单维：大小 / 时间。
        expectEqual(
            try search.filter(ItemFilter(minSize: 2000, maxSize: 6000)),
            ["FLT000000000002"])
        expectEqual(try search.filter(ItemFilter(createdFrom: 1500)), ["FLT000000000002"])
        expectEqual(try search.filter(ItemFilter(modifiedFrom: 3500)), ["FLT000000000002"])

        // 标签 AND / OR、文件夹。
        expectEqual(
            try search.filter(ItemFilter(tagsAll: ["x", "y"])), ["FLT000000000001"])
        expectEqual(
            try search.filter(ItemFilter(tagsAny: ["y"])), ["FLT000000000001"])
        expectEqual(
            try search.filter(ItemFilter(tagsAny: ["x", "y"])),
            ["FLT000000000001", "FLT000000000002"])
        expectEqual(
            try search.filter(ItemFilter(folderIDs: [folder.id])),
            ["FLT000000000001", "FLT000000000002"])

        // 多维 AND 组合。
        expectEqual(
            try search.filter(
                ItemFilter(
                    exts: ["png"], minStar: 3, tagsAll: ["x"],
                    folderIDs: [folder.id])),
            ["FLT000000000001"])

        // 空条件 = 全集（默认仍排除回收站）。
        expectEqual(
            try search.filter(ItemFilter()),
            ["FLT000000000001", "FLT000000000002"])
    }

    // M10：文件夹筛选/浏览含子树（自身 + 后代），非仅直接归属。
    func testFilterFolderIncludesDescendants() throws {
        let (search, store, index) = try makeService()
        let organize = OrganizeService(store: store, index: index)
        let parent = try organize.createFolder(name: "父")
        let child = try organize.createFolder(name: "子", parent: parent.id)
        let grandchild = try organize.createFolder(name: "孙", parent: child.id)
        try addItem(store, index, id: "SUB000000000001", folders: [parent.id])
        try addItem(store, index, id: "SUB000000000002", folders: [child.id])
        try addItem(store, index, id: "SUB000000000003", folders: [grandchild.id])
        try addItem(store, index, id: "SUB000000000004", folders: [])

        // descendantFolderIDs 含自身与全部后代；空入参空集。
        let subtree = try search.descendantFolderIDs([parent.id])
        expectEqual(subtree, Set([parent.id, child.id, grandchild.id]))
        expectEqual(try search.descendantFolderIDs([]), Set<String>())

        // 筛选父文件夹 → 子/孙归属都命中；未归属不命中。
        expectEqual(
            try search.filter(ItemFilter(folderIDs: [parent.id])),
            ["SUB000000000001", "SUB000000000002", "SUB000000000003"])
        // 中层视角：只含自己与孙。
        expectEqual(
            try search.filter(ItemFilter(folderIDs: [child.id])),
            ["SUB000000000002", "SUB000000000003"])
        // 叶子视角 = 直接归属。
        expectEqual(
            try search.filter(ItemFilter(folderIDs: [grandchild.id])),
            ["SUB000000000003"])
    }

    func testQuickSwitchMatchesNameAndPinyin() throws {
        let (search, store, index) = try makeService()
        let organize = OrganizeService(store: store, index: index)
        let design = try organize.createFolder(name: "产品设计")
        _ = try organize.createFolder(name: "海报库")
        try addItem(store, index, id: "QS0000000000001", tags: ["国潮"])

        // 名称子串。
        let byName = try search.quickSwitch(query: "产品")
        expectEqual(byName.map(\.id), [design.id])
        expectEqual(byName[0].kind, .folder)

        // 拼音全拼 + 首字母。
        expectEqual(
            try search.quickSwitch(query: "chanpin").map(\.id), [design.id])
        expectEqual(try search.quickSwitch(query: "cpsj").map(\.id), [design.id])

        // 标签命中（名称与拼音）。
        let tagByName = try search.quickSwitch(query: "国潮")
        expectEqual(tagByName.map(\.id), ["国潮"])
        expectEqual(tagByName[0].kind, .tag)
        expectEqual(try search.quickSwitch(query: "guochao").map(\.id), ["国潮"])
        expectEqual(try search.quickSwitch(query: "gc").map(\.id), ["国潮"])

        expect(try search.quickSwitch(query: "").isEmpty)
        expect(try search.quickSwitch(query: "zzzz").isEmpty)
    }

    /// 搜索必须能命中标签：FTS 只索引名称/注释/链接，标签曾完全搜不到。
    func testSearchKeywordsMatchesTags() throws {
        let (search, store, index) = try makeService()
        try addItem(store, index, id: "A", tags: ["海报", "极简"])
        try addItem(store, index, id: "B", tags: ["人物"])

        expectEqual(try search.searchKeywords("海报").sorted(), ["A"])
        expectEqual(try search.searchKeywords("极简").sorted(), ["A"])
        // 子串也应命中，用户很少完整敲标签
        expectEqual(try search.searchKeywords("人").sorted(), ["B"])
        expectEqual(try search.searchKeywords("不存在的标签"), [])
    }
}
