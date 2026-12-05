import Foundation
import InspireCore
import TestKit

/// v0.3.1 标签产出：英文 WD14 标签 → 中文设计词（含一词多译），未收录不丢。
final class TagVocabularyTests {
    func testKnownTagsMapToChineseDisplayNames() throws {
        expectEqual(TagVocabulary.displayName(for: "black_background"), "黑色背景")
        expectEqual(TagVocabulary.displayName(for: "no_humans"), "无人")
        expectEqual(TagVocabulary.displayName(for: "text_focus"), "文字焦点")
        // 大小写与空格都做归一，模型词表里有 `Close-Up` 这类写法。
        expectEqual(TagVocabulary.displayName(for: " Close Up "), "特写")
    }

    func testUnknownTagFallsBackToRawAndIsNeverDropped() throws {
        expectEqual(TagVocabulary.displayName(for: "custom_user_tag"), "custom_user_tag")
        expectEqual(TagVocabulary.spokenTags(for: "custom_user_tag"), ["custom_user_tag"])
        expect(TagVocabulary.spokenTags(for: "   ").isEmpty, "blank labels are dropped")
    }

    /// 一个英文标签要能扩成多个中文词，这才是「标签不够多」的真正解法。
    func testOneEnglishTagExpandsToMultipleChineseTerms() throws {
        let terms = TagVocabulary.spokenTags(for: "text_focus")
        expectEqual(terms.count, 3)
        expect(terms.contains("排版"))
        expect(terms.contains("字体设计"))
    }

    func testMirroredTagsTranslateLocalEnglishLabels() throws {
        let analysis = AIAnalysis(
            backend: "wd14",
            objects: [
                AIObject(label: "black_background", confidence: 0.9),
                AIObject(label: "text_focus", confidence: 0.7),
            ])
        let tags = aiMirroredTags(from: analysis)
        expect(tags.contains("黑色背景"), "English local tag must be translated")
        expect(tags.contains("文字焦点"))
        expect(tags.contains("排版"), "expansion terms must be mirrored too")
        expectFalse(tags.contains("black_background"), "English original must not leak into tags")
    }

    func testMirroredTagsKeepChineseCloudLabelsUntouched() throws {
        let analysis = AIAnalysis(
            backend: "mimo",
            objects: [AIObject(label: "灯笼", confidence: 0.9)],
            style: AIStyle(labels: ["国潮"], mood: nil))
        let tags = aiMirroredTags(from: analysis)
        expectEqual(tags, ["灯笼", "国潮"])
    }
}
