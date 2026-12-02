import Foundation

/// 字体维展示文案消毒（S2.4 红线兜底）。
/// 模型 note 可能违规输出「识别/确定是/一定是」等确证字样，
/// Inspector 展示前改写为「相似推荐」语义，保证 UI 不出现禁词。
public enum PromptSanitizer {
    /// 改写确证句式为「与X相似（推荐）」；仍含禁词则整句回退「相似推荐」。
    public static func sanitizeFontNote(_ note: String) -> String {
        var text = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "相似推荐" }

        // 宾语以标点/空白为界，避免吞掉后半句。
        let objectGroup = #"([^\s，。；、,]+)"#
        let rewritePatterns: [(pattern: String, template: String)] = [
            (#"识别(?:出|为|是)\s*"# + objectGroup, "与$1相似（推荐）"),
            (#"确定是\s*"# + objectGroup, "与$1相似（推荐）"),
            (#"一定是\s*"# + objectGroup, "与$1相似（推荐）"),
            (#"真实字体是\s*"# + objectGroup, "与$1相似（推荐）"),
        ]
        for (pattern, template) in rewritePatterns {
            text = text.replacingOccurrences(
                of: pattern, with: template, options: .regularExpression)
        }

        if PromptBuilder.fontForbiddenHits(in: text).isEmpty {
            return text
        }
        // 残句仍含禁词（无法定位宾语）→ 整句回退。
        return "相似推荐"
    }
}
