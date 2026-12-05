import Foundation
import TestKit

@testable import InspireCore

/// v0.1.5 S1：筛选器形状/颜色/注释/链接/排除维（维度间取交集，先包含后排除）。
final class FilterDimensionsTests {
    private func makeService() throws -> (SearchService, LibraryStore, IndexStore) {
        let dir = try TestSupport.tempDir()
        let store = try LibraryStore.create(at: dir.appendingPathComponent("Demo.library"))
        let index = try IndexStore(
            path: store.rootURL.appendingPathComponent("inspire/index.sqlite"))
        return (SearchService(store: store, index: index), store, index)
    }

    /// 合成图 → 真实调色板；`image` 为 nil 时落一条无尺寸的非图片项（宽高 0、无 palette）。
    private func addItem(
        _ store: LibraryStore, _ index: IndexStore, id: String, ext: String = "png",
        tags: [String] = [], annotation: String = "", url: String = "",
        image: (width: Int, height: Int, rgb: (UInt8, UInt8, UInt8))? = nil
    ) throws {
        var palette: [NamedColor] = []
        var width = 0
        var height = 0
        if let image {
            let dir = try TestSupport.tempDir()
            let src = dir.appendingPathComponent("\(id).png")
            try TestSupport.makePNG(
                at: src, width: image.width, height: image.height,
                r: image.rgb.0, g: image.rgb.1, b: image.rgb.2)
            palette = try PaletteExtractor.extract(from: src).colors
            width = image.width
            height = image.height
        }
        let meta = ItemMetadata(
            id: id, name: id, size: 1000, btime: 1000, mtime: 1000, ext: ext,
            tags: tags, url: url, annotation: annotation, height: height, width: width)
        let inspire = InspireMeta(sha256: "sha-\(id)", palette10: palette)
        try store.addItem(meta, ext: inspire)
        try index.upsert(meta: meta, inspire: inspire)
    }

    private func addShapeSamples(
        _ store: LibraryStore, _ index: IndexStore
    ) throws {
        // 40×20 → 2.0（landscape）、20×40 → 0.5（portrait）、32×32 → 1.0（square）。
        try addItem(
            store, index, id: "SHP00000000001", image: (40, 20, (200, 30, 30)))
        try addItem(
            store, index, id: "SHP00000000002", image: (20, 40, (200, 30, 30)))
        try addItem(
            store, index, id: "SHP00000000003", image: (32, 32, (200, 30, 30)))
    }

    // S1.1 形状三态：单选取各自档位，多选取并集。
    func testShapeFilterSelectsEachTier() throws {
        let (search, store, index) = try makeService()
        try addShapeSamples(store, index)

        expectEqual(try search.filter(ItemFilter(shapes: [.landscape])), ["SHP00000000001"])
        expectEqual(try search.filter(ItemFilter(shapes: [.portrait])), ["SHP00000000002"])
        expectEqual(try search.filter(ItemFilter(shapes: [.square])), ["SHP00000000003"])
        expectEqual(
            try search.filter(ItemFilter(shapes: [.landscape, .portrait])),
            ["SHP00000000001", "SHP00000000002"])
        // 空集 = 不限。
        expectEqual(
            try search.filter(ItemFilter()),
            ["SHP00000000001", "SHP00000000002", "SHP00000000003"])
    }

    // 宽高任一为 0（非图片）比率无意义：不归入任何档，也不因选了全部三档而复活。
    func testShapeFilterSkipsItemsWithoutDimensions() throws {
        let (search, store, index) = try makeService()
        try addItem(store, index, id: "SHP00000000010", ext: "pdf")

        expectEqual(try search.filter(ItemFilter()), ["SHP00000000010"])
        expect(
            try search.filter(ItemFilter(shapes: Set(AspectShape.allCases))).isEmpty)
    }

    // S1.1 颜色：与 palette 的 OKLab 距离 ≤ 阈值才命中。
    func testColorFilterHitsPaletteColorAndMissesOtherColor() throws {
        let (search, store, index) = try makeService()
        try addItem(store, index, id: "COL00000000001", image: (32, 32, (255, 0, 0)))
        try addItem(store, index, id: "COL00000000002", image: (32, 32, (0, 0, 255)))

        expectEqual(try search.filter(ItemFilter(colorHex: "#FF0000")), ["COL00000000001"])
        expectEqual(try search.filter(ItemFilter(colorHex: "#0000FF")), ["COL00000000002"])
        expect(try search.filter(ItemFilter(colorHex: "#00FF00")).isEmpty)
    }

    // 阈值收紧到 0 时近似色不再命中（默认 0.10 命中）。
    func testColorFilterThresholdControlsNearMiss() throws {
        let (search, store, index) = try makeService()
        try addItem(store, index, id: "COL00000000010", image: (32, 32, (255, 0, 0)))

        // #FE0000 与 #FF0000 差 1/255：默认阈值下命中，阈值 0 时只有完全相等才算。
        expectEqual(try search.filter(ItemFilter(colorHex: "#FE0000")), ["COL00000000010"])
        expect(
            try search.filter(ItemFilter(colorHex: "#FE0000", colorThreshold: 0)).isEmpty)
    }

    // S1.1 注释子串（大小写不敏感）。
    func testAnnotationContainsMatchesSubstring() throws {
        let (search, store, index) = try makeService()
        try addItem(store, index, id: "ANN00000000001", annotation: "产品设计说明 v2")
        try addItem(store, index, id: "ANN00000000002", annotation: "Brand Mockup")
        try addItem(store, index, id: "ANN00000000003", annotation: "")

        expectEqual(
            try search.filter(ItemFilter(annotationContains: "设计")), ["ANN00000000001"])
        expectEqual(
            try search.filter(ItemFilter(annotationContains: "mockup")), ["ANN00000000002"])
        // 空白输入视为未填：不能命中空注释之外的任何额外语义。
        expectEqual(
            try search.filter(ItemFilter(annotationContains: "  ")),
            ["ANN00000000001", "ANN00000000002", "ANN00000000003"])
    }

    // S1.1 链接子串。
    func testURLContainsMatchesSubstring() throws {
        let (search, store, index) = try makeService()
        try addItem(store, index, id: "URL00000000001", url: "https://www.behance.net/a")
        try addItem(store, index, id: "URL00000000002", url: "https://dribbble.com/b")

        expectEqual(
            try search.filter(ItemFilter(urlContains: "behance")), ["URL00000000001"])
        expectEqual(
            try search.filter(ItemFilter(urlContains: "dribbble")), ["URL00000000002"])
        expect(try search.filter(ItemFilter(urlContains: "pinterest")).isEmpty)
    }

    // S1.1 排除扩展名。
    func testExcludeExtsDropsMatchingExtensions() throws {
        let (search, store, index) = try makeService()
        try addItem(store, index, id: "EXT00000000001", ext: "png")
        try addItem(store, index, id: "EXT00000000002", ext: "gif")
        try addItem(store, index, id: "EXT00000000003", ext: "mp4")

        expectEqual(
            try search.filter(ItemFilter(excludeExts: ["gif"])),
            ["EXT00000000001", "EXT00000000003"])
        expectEqual(
            try search.filter(ItemFilter(excludeExts: ["gif", "mp4"])),
            ["EXT00000000001"])
    }

    // S1.1 排除标签：包含维先收窄，排除维再削减（含任一排除标签即出局）。
    func testExcludeTagsDropsItemsHoldingAnyExcludedTag() throws {
        let (search, store, index) = try makeService()
        try addItem(store, index, id: "TAG00000000001", tags: ["share"])
        try addItem(store, index, id: "TAG00000000002", tags: ["share", "hidden"])
        try addItem(store, index, id: "TAG00000000003", tags: ["share", "draft"])

        expectEqual(
            try search.filter(ItemFilter(tagsAll: ["share"], excludeTags: ["hidden"])),
            ["TAG00000000001", "TAG00000000003"])
        expectEqual(
            try search.filter(
                ItemFilter(tagsAll: ["share"], excludeTags: ["hidden", "draft"])),
            ["TAG00000000001"])
        // 不设包含维时排除维独立生效。
        expectEqual(
            try search.filter(ItemFilter(excludeTags: ["draft", "hidden"])),
            ["TAG00000000001"])
    }

    // 新维与旧维取交集。
    func testNewDimensionsIntersectWithEachOther() throws {
        let (search, store, index) = try makeService()
        try addItem(
            store, index, id: "COM00000000001", tags: ["share"], annotation: "产品设计说明",
            image: (40, 20, (255, 0, 0)))
        try addItem(
            store, index, id: "COM00000000002", tags: ["share"], annotation: "产品设计说明",
            image: (40, 20, (255, 0, 0)))
        try addItem(
            store, index, id: "COM00000000003", tags: ["share"], annotation: "产品设计说明",
            image: (20, 40, (255, 0, 0)))
        try addItem(
            store, index, id: "COM00000000004", tags: ["hidden"], annotation: "产品设计说明",
            image: (40, 20, (255, 0, 0)))
        try addItem(
            store, index, id: "COM00000000005", tags: ["share"], annotation: "另一张海报",
            image: (40, 20, (255, 0, 0)))

        // 排除维命中 COM00000000004，注释维剔除 COM00000000005，形状维剔除 COM00000000003。
        expectEqual(
            try search.filter(
                ItemFilter(
                    tagsAll: ["share"], shapes: [.landscape], colorHex: "#FF0000",
                    annotationContains: "设计",
                    excludeExts: ["gif"], excludeTags: ["hidden"])),
            ["COM00000000001", "COM00000000002"])
    }

    // Codable 兼容：旧存档缺新字段按默认值解码，往返不丢。
    func testLegacyFilterArchiveDecodesWithDefaults() throws {
        let legacy = Data(#"{"exts":["png"],"includeDeleted":true}"#.utf8)
        let decoded = try JSONDecoder().decode(ItemFilter.self, from: legacy)

        expectEqual(decoded.exts, Set(["png"]))
        expect(decoded.includeDeleted)
        expect(decoded.shapes.isEmpty)
        expectEqual(decoded.colorHex, nil)
        expectEqual(decoded.colorThreshold, ItemFilter.defaultColorThreshold)
        expectEqual(decoded.excludeExts, Set<String>())
        expectEqual(decoded.excludeTags, Set<String>())

        let again = try JSONDecoder().decode(
            ItemFilter.self, from: try JSONEncoder().encode(decoded))
        expectEqual(again, decoded)
    }

    // MARK: - 嵌套条件组（v0.3.2）

    /// 语义：主条件 AND（任一组命中）。
    func testAnyOfGroupIntersectsWithMainFilter() throws {
        let (search, store, index) = try makeService()
        try addItem(store, index, id: "keep-red", tags: ["红"], annotation: "标")
        try addItem(store, index, id: "drop-blue", tags: ["蓝"], annotation: "标")
        try addItem(store, index, id: "drop-green", tags: ["绿"], annotation: "")

        var filter = ItemFilter()
        filter.annotationContains = "标"
        filter.anyOf = [ItemFilter(tagsAny: ["红"])]
        let ids = try search.filter(filter)
        // 主条件命中 keep-red/drop-blue，但只有 red 命中「或组」。
        expectEqual(ids, ["keep-red"])
    }

    /// 组之间是并集：命中任一组的都要留下来。
    func testAnyOfGroupsUnion() throws {
        let (search, store, index) = try makeService()
        try addItem(store, index, id: "a", tags: ["红"])
        try addItem(store, index, id: "b", tags: ["蓝"])
        try addItem(store, index, id: "c", tags: ["绿"])

        var filter = ItemFilter()
        filter.anyOf = [ItemFilter(tagsAny: ["红"]), ItemFilter(tagsAny: ["蓝"])]
        let ids = try search.filter(filter)
        expectEqual(ids, ["a", "b"])
    }

    /// 组内的 anyOf 必须被忽略（否则递归无底）。
    func testNestedAnyOfInsideGroupIsIgnored() throws {
        let (search, store, index) = try makeService()
        try addItem(store, index, id: "a", tags: ["红"])
        try addItem(store, index, id: "b", tags: ["蓝"])

        var inner = ItemFilter(tagsAny: ["红"])
        inner.anyOf = [ItemFilter(tagsAny: ["蓝"])]
        var filter = ItemFilter()
        filter.anyOf = [inner]
        let ids = try search.filter(filter)
        expectEqual(ids, ["a"], "inner anyOf must be dropped, not OR-expanded")
    }

    /// 旧存档没有 anyOf 字段，解码后必须是 nil 而不是失败。
    func testFilterArchiveWithoutAnyOfDecodes() throws {
        let json = #"{"includeTagDescendants":true,"colorThreshold":0.1,"includeDeleted":false,"shapes":[],"excludeExts":[],"excludeTags":[]}"#
        let filter = try JSONDecoder().decode(ItemFilter.self, from: Data(json.utf8))
        expect(filter.anyOf == nil)
    }

    // MARK: - 颜色筛选质量（v0.3.8）

    /// 只有「占比够大且色差够小」的色块才算命中：一点点紫色不该让整张图入选。
    func testColorMatchRequiresMinimumShare() throws {
        let (search, store, index) = try makeService()
        // 主体是灰色，但角落有一小块紫色：不应命中紫色
        try addItem(store, index, id: "mostly-gray", tags: [], image: (100, 100, (128, 128, 128)))
        try addItem(store, index, id: "purple", tags: [], image: (100, 100, (128, 0, 128)))

        let matches = try search.searchByColor(hex: "#800080")
        expectEqual(matches.map(\.id), ["purple"])
    }

    /// 结果按命中色占比降序：更「紫」的排前面。
    func testColorMatchSortsByShareDescending() throws {
        let (search, store, index) = try makeService()
        try addItem(store, index, id: "solid", tags: [], image: (100, 100, (128, 0, 128)))
        try addItem(store, index, id: "mixed", tags: [], image: (100, 100, (160, 96, 160)))

        let matches = try search.searchByColor(hex: "#800080", minShare: 0)
        expectEqual(matches.first?.id, "solid", "纯色那张占比更高，应排第一")
        expect(matches.allSatisfy { $0.share >= 0 })
    }
}
