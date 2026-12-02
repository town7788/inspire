import Foundation
import TestKit

@testable import InspireCore

struct PromptBuilderTests {
    func testObjectPromptContainsSchemaAndVocabulary() {
        let p = PromptBuilder.objectPrompt()
        expect(p.contains("objects"), "schema key")
        expect(p.contains("label"), "schema field")
        expect(p.contains("灯笼") || p.contains("人物"), "vocab sample present")
        expect(p.contains("可复用") || p.contains("搜索价值"), "reuse principle")
        for word in PromptBuilder.objectVocabulary.prefix(3) {
            expect(p.contains(word), "vocab \(word)")
        }
    }

    func testStylePromptContainsStyleVocabulary() {
        let p = PromptBuilder.stylePrompt()
        expect(p.contains("style"), "schema")
        for word in ["国潮", "扁平插画", "喜庆", "水彩"] {
            expect(p.contains(word), "style vocab \(word)")
        }
    }

    func testHolidayPromptContainsChineseFestivalExamples() {
        let p = PromptBuilder.holidayPrompt()
        expect(p.contains("isHoliday"), "schema field")
        expect(p.contains("evidence"), "schema field")
        for festival in ["春节", "中秋", "端午", "国庆"] {
            expect(p.contains(festival), "festival \(festival)")
        }
    }

    func testFontPromptHasNoForbiddenPhrases() {
        let p = PromptBuilder.fontPrompt()
        expect(p.contains("相似推荐") || p.contains("相似字体推荐"), "similarity wording")
        let hits = PromptBuilder.validateFontPrompt(p)
        expectEqual(hits, [], "font prompt must not contain red-line phrases")
    }

    func testFullPromptHasFourDimensionsAndSchema() {
        let p = PromptBuilder.fullPrompt()
        for key in ["objects", "style", "holiday", "fonts"] {
            expect(p.contains(key), "dimension \(key)")
        }
        expect(p.contains("JSON"), "json instruction")
        expect(p.contains("可复用") || p.contains("搜索价值"), "reuse principle")
    }

    func testFullPromptFontSectionAvoidsForbiddenPhrases() {
        // 全量 prompt 中字体段同样不得出现确证字样。
        let p = PromptBuilder.fullPrompt()
        let hits = PromptBuilder.fontForbiddenHits(in: p)
        expectEqual(hits, [], "full prompt must not contain font red-line phrases")
    }

    func testForbiddenPhraseDetectorWorks() {
        expectEqual(PromptBuilder.fontForbiddenHits(in: "这是识别结果"), ["识别"])
        expectEqual(PromptBuilder.fontForbiddenHits(in: "一定是宋体"), ["一定是"])
        expectEqual(PromptBuilder.fontForbiddenHits(in: "相似推荐很好"), [])
    }
}

// MARK: - M5 字体维 UI 展示消毒

struct PromptSanitizerTests {
    func testSanitizeFontNoteRewritesIdentifyAsSimilar() {
        // 模型返「识别为 X」→「与 X 相似（推荐）」，输出不含禁词。
        let cases = [
            "识别为思源宋体",
            "识别是楷体",
            "识别出黑体",
            "确定是宋体",
            "一定是仿宋",
            "真实字体是行楷",
        ]
        for input in cases {
            let out = PromptSanitizer.sanitizeFontNote(input)
            let hits = PromptBuilder.fontForbiddenHits(in: out)
            expectEqual(hits, [], "no forbidden phrases in \"\(input)\" → \"\(out)\"")
            expect(out.contains("相似（推荐）"), "similarity wording in \"\(out)\"")
        }
        expectEqual(PromptSanitizer.sanitizeFontNote("识别为思源宋体"), "与思源宋体相似（推荐）")
    }

    func testSanitizeFontNoteFallsBackWhenUnrepairable() {
        // 无法定位宾语的残句 → 整句回退，仍保证无禁词。
        let out = PromptSanitizer.sanitizeFontNote("确认字体")
        expectEqual(PromptBuilder.fontForbiddenHits(in: out), [])
        expectEqual(out, "相似推荐")
        expectEqual(PromptSanitizer.sanitizeFontNote("  "), "相似推荐")
    }

    func testSanitizeFontNoteKeepsCleanNoteUnchanged() {
        expectEqual(PromptSanitizer.sanitizeFontNote("相似推荐"), "相似推荐")
        expectEqual(PromptSanitizer.sanitizeFontNote("与楷体相似（推荐）"), "与楷体相似（推荐）")
    }
}
