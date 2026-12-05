import Foundation
import InspireCore
import TestKit

/// v0.3.5 搜索谓词：`tag:` / `size:>` / `-ext:` / `|` 等的解析。
final class SearchQueryTests {
    func testConjunctionParsesMultipleDimensions() throws {
        let filter = try SearchQuery.parse("tag:海报 size:>1MB star:>=4")
        expectEqual(filter.tagsAll ?? [], ["海报"])
        expectEqual(filter.minStar, 4)
        expect((filter.minSize ?? 0) > 1_048_576, "size:>1MB must exceed 1MB")
        expect(filter.maxSize == nil)
    }

    func testNegationMapsToExcludeDimensions() throws {
        let filter = try SearchQuery.parse("-ext:gif -tag:作废")
        expectEqual(filter.excludeExts, ["gif"])
        expectEqual(filter.excludeTags, ["作废"])
        expect(filter.exts == nil)
    }

    func testPipeCreatesAnyOfGroups() throws {
        let filter = try SearchQuery.parse("tag:红 | tag:蓝 ext:png")
        let groups = filter.anyOf ?? []
        expectEqual(groups.count, 2)
        expectEqual(groups[0].tagsAll ?? [], ["红"])
        expectEqual(groups[1].exts ?? [], ["png"])
    }

    func testRangesParse() throws {
        let size = try SearchQuery.parse("size:1KB..2KB")
        expectEqual(size.minSize, 1024)
        expectEqual(size.maxSize, 2048)
        let ratio = try SearchQuery.parse("ratio:>1.5")
        expectEqual(ratio.minAspectRatio ?? 0, 1.5)
        let star = try SearchQuery.parse("star:3..5")
        expectEqual(star.minStar, 3)
        expectEqual(star.maxStar, 5)
    }

    func testColorAndQuotedTag() throws {
        let filter = try SearchQuery.parse("color:#ff8800 tag:\"带 空格\"")
        expectEqual(filter.colorHex, "#FF8800")
        expectEqual(filter.tagsAll ?? [], ["带 空格"])
    }

    func testUnknownKeyAndBadValueThrow() throws {
        do {
            _ = try SearchQuery.parse("author:me")
            fail("expected unknownKey")
        } catch let SearchQueryError.unknownKey(key) {
            expectEqual(key, "author")
        }
        do {
            _ = try SearchQuery.parse("color:red")
            fail("expected badValue")
        } catch SearchQueryError.badValue {
        }
        do {
            _ = try SearchQuery.parse("-size:>1MB")
            fail("expected unsupportedNegation")
        } catch SearchQueryError.unsupportedNegation {
        }
    }

    func testLooksLikeQueryDistinguishesFromKeywords() throws {
        expect(SearchQuery.looksLikeQuery("tag:海报"))
        expect(SearchQuery.looksLikeQuery("foo tag:海报"))
        expectFalse(SearchQuery.looksLikeQuery("海报"))
        expectFalse(SearchQuery.looksLikeQuery(""))
    }
}
