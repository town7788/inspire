import Foundation

/// 中文拼音索引辅助：全拼 + 首字母（「产品设计」→ chanshējì → `chanpǐnshèjì` / `cpsj`）。
public enum Pinyin {
    public static func normalize(_ text: String) -> (full: String, initials: String) {
        let mutable = NSMutableString(string: text)
        CFStringTransform(mutable, nil, kCFStringTransformToLatin, false)
        CFStringTransform(mutable, nil, kCFStringTransformStripCombiningMarks, false)
        let latin = mutable as String
        let lowered = latin.lowercased()

        var full = ""
        var initials = ""
        for token in lowered.split(whereSeparator: { !$0.isLetter }) {
            full += token
            if let first = token.first { initials.append(first) }
        }
        return (full, initials)
    }

    /// 索引列内容：`全拼 首字母`。
    public static func indexText(_ text: String) -> String {
        let (full, initials) = normalize(text)
        return "\(full) \(initials)"
    }
}
