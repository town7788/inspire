import Foundation
import TestKit

@testable import InspireCore

/// S2 XMP 互操作：sidecar 导出/解析/合并。验收口径 = 第三方（XMLDocument）能读懂。
final class XMPMetadataTests {
    private func makeItem(
        tags: [String] = [], star: Int? = nil, annotation: String = ""
    ) -> ItemMetadata {
        ItemMetadata(
            id: "I0000001", name: "poster.png", size: 128, btime: 0, mtime: 0, ext: "png",
            tags: tags, annotation: annotation, star: star)
    }

    private func sidecarURL(_ name: String = "poster.png.xmp") throws -> URL {
        try TestSupport.tempDir().appendingPathComponent(name)
    }

    private func writeSidecar(_ body: String, name: String = "raw.xmp") throws -> URL {
        let url = try sidecarURL(name)
        try Data(body.utf8).write(to: url)
        return url
    }

    private func readXML(_ url: URL) throws -> XMLDocument {
        try XMLDocument(data: try Data(contentsOf: url), options: [])
    }

    // MARK: - 导出

    func testExportThenParseRoundTripsFields() throws {
        let url = try sidecarURL()
        let meta = makeItem(tags: ["海报", "电影海报"], star: 4, annotation: "深色背景，适合暗色主题")
        try XMPMetadata.export(meta: meta, hierarchy: ["电影海报": "海报"], to: url)

        let raw = try String(contentsOf: url, encoding: .utf8)
        expect(raw.hasPrefix("<?xpacket begin="), "缺少 xpacket 头: \(raw.prefix(40))")
        expect(raw.contains("<?xpacket end=\"w\"?>"), "缺少 xpacket 尾")
        expectNotNil(try readXML(url).rootElement(), "sidecar 不是合法 XML")

        let parsed = try XMPMetadata.parse(at: url)
        expectEqual(parsed.tags, ["海报", "电影海报"])
        expectEqual(parsed.hierarchicalTags, ["海报|电影海报"])
        expectEqual(parsed.rating, 4)
        expectEqual(parsed.annotation, "深色背景，适合暗色主题")
    }

    func testExportEscapesSpecialCharacters() throws {
        let url = try sidecarURL("escape.xmp")
        let trickyTag = "a&b <tag> \"q\" 's'"
        let trickyNote = "5 < 6 & \"ok\" > 0"
        try XMPMetadata.export(
            meta: makeItem(tags: [trickyTag], annotation: trickyNote), hierarchy: [:], to: url)

        let raw = try String(contentsOf: url, encoding: .utf8)
        expect(raw.contains("a&amp;b &lt;tag&gt;"), "标签未转义 &/</>")
        expect(raw.contains("5 &lt; 6 &amp;"), "备注未转义 &/<")
        expectFalse(raw.contains("<tag>"), "裸 < 混进了 XML")

        let parsed = try XMPMetadata.parse(at: url)
        expectEqual(parsed.tags, [trickyTag], "转义后回读标签不一致")
        expectEqual(parsed.annotation, trickyNote, "转义后回读备注不一致")
    }

    func testExportOmitsEmptyFields() throws {
        let url = try sidecarURL("empty.xmp")
        try XMPMetadata.export(meta: makeItem(), hierarchy: [:], to: url)

        let raw = try String(contentsOf: url, encoding: .utf8)
        expectFalse(raw.contains("dc:subject"), "空标签仍写了 dc:subject")
        expectFalse(raw.contains("lr:hierarchicalSubject"), "空层级仍写了 lr:hierarchicalSubject")
        expectFalse(raw.contains("xmp:Rating"), "无星级仍写了 xmp:Rating")
        expectFalse(raw.contains("dc:description"), "空备注仍写了 dc:description")

        let parsed = try XMPMetadata.parse(at: url)
        expect(parsed.tags.isEmpty)
        expect(parsed.rating == nil)
        expect(parsed.annotation == nil)
    }

    func testExportBuildsHierarchicalPaths() throws {
        let url = try sidecarURL("hierarchy.xmp")
        let hierarchy = ["电影海报": "海报", "科幻片": "电影海报"]
        try XMPMetadata.export(
            meta: makeItem(tags: ["海报", "电影海报", "科幻片", "孤立标签"]), hierarchy: hierarchy,
            to: url)

        let parsed = try XMPMetadata.parse(at: url)
        expectEqual(parsed.hierarchicalTags, ["海报|电影海报", "海报|电影海报|科幻片"])
        expectEqual(parsed.tags, ["孤立标签", "海报", "电影海报", "科幻片"])
    }

    func testExportRejectsHierarchyCycle() throws {
        let url = try sidecarURL("cycle.xmp")
        expectThrows(
            try XMPMetadata.export(
                meta: makeItem(tags: ["甲"]), hierarchy: ["甲": "乙", "乙": "甲"], to: url)
        ) { error in
            guard let xmpError = error as? XMPError, case .hierarchyCycle = xmpError else {
                fail("期望 hierarchyCycle，实际 \(error)")
                return
            }
        }
    }

    // MARK: - 解析

    func testParseMissingFieldsReturnsEmpty() throws {
        let url = try writeSidecar(
            """
            <?xpacket begin="\u{FEFF}" id="W5M0MpCehiHzreSzNTczkc9d"?>
            <x:xmpmeta xmlns:x="adobe:ns:meta/">
             <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
              <rdf:Description rdf:about=""
                xmlns:dc="http://purl.org/dc/elements/1.1/"
                xmlns:exif="http://ns.adobe.com/exif/1.0/">
               <dc:subject><rdf:Bag><rdf:li>夜景</rdf:li><rdf:li>  </rdf:li></rdf:Bag></dc:subject>
               <exif:ISOSpeedRatings><rdf:Seq><rdf:li>400</rdf:li></rdf:Seq></exif:ISOSpeedRatings>
              </rdf:Description>
             </rdf:RDF>
            </x:xmpmeta>
            <?xpacket end="w"?>
            """)

        let parsed = try XMPMetadata.parse(at: url)
        expectEqual(parsed.tags, ["夜景"], "空 li 未被丢弃")
        expect(parsed.hierarchicalTags.isEmpty)
        expect(parsed.rating == nil)
        expect(parsed.annotation == nil)
    }

    func testParseReadsRatingAttributeForm() throws {
        let url = try writeSidecar(
            """
            <x:xmpmeta xmlns:x="adobe:ns:meta/">
             <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
              <rdf:Description rdf:about=""
                xmlns:dc="http://purl.org/dc/elements/1.1/"
                xmlns:xmp="http://ns.adobe.com/xap/1.0/"
                xmp:Rating="3">
               <dc:description><rdf:Alt><rdf:li xml:lang="x-default">主图</rdf:li></rdf:Alt>
               </dc:description>
              </rdf:Description>
             </rdf:RDF>
            </x:xmpmeta>
            """)

        let parsed = try XMPMetadata.parse(at: url)
        expectEqual(parsed.rating, 3, "属性写法 xmp:Rating 未读到")
        expectEqual(parsed.annotation, "主图")
        expect(parsed.tags.isEmpty)
    }

    func testParseRejectsInvalidXML() throws {
        let url = try writeSidecar("<x:xmpmeta><rdf:RDF></x:xmpmeta>", name: "broken.xmp")
        expectThrows(try XMPMetadata.parse(at: url)) { error in
            guard let xmpError = error as? XMPError, case .invalidXML = xmpError else {
                fail("期望 invalidXML，实际 \(error)")
                return
            }
        }
    }

    // MARK: - 合并

    func testMergeUnionsTagsAndFillsEmptyFields() throws {
        let meta = makeItem(tags: ["已有"])
        let parsed = XMPMetadata.Parsed(
            tags: ["已有", "新标签"], hierarchicalTags: ["海报|电影海报"], rating: 5,
            annotation: "来自 sidecar")

        let result = XMPMerge.merge(parsed: parsed, into: meta)
        expectEqual(result.metadata.tags, ["已有", "新标签"])
        expectEqual(result.addedTags, ["新标签"])
        expectEqual(result.metadata.star, 5)
        expectEqual(result.metadata.annotation, "来自 sidecar")
        expect(result.conflicts.isEmpty, "空目标不应产生冲突")
        expect(result.isChanged)
        expectEqual(meta.tags, ["已有"], "入参元数据被就地改写")
    }

    func testMergeKeepsExistingValuesAndCountsConflicts() throws {
        let meta = makeItem(tags: ["已有"], star: 2, annotation: "我的备注")
        let parsed = XMPMetadata.Parsed(
            tags: ["已有", "新增"], rating: 5, annotation: "别人的备注")

        let result = XMPMerge.merge(parsed: parsed, into: meta)
        expectEqual(result.metadata.tags, ["已有", "新增"])
        expectEqual(result.metadata.star, 2, "星级被覆盖")
        expectEqual(result.metadata.annotation, "我的备注", "备注被覆盖")
        expectEqual(result.conflicts.map(\.field), [.rating, .annotation])
        expectEqual(
            result.conflicts.first(where: { $0.field == .rating })?.incoming, "5")
    }
}
