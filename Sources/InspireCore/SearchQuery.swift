import Foundation

/// 搜索谓词：把 `tag:海报 size:>1MB star:>=4 -ext:gif` 这类命令行式查询解析成 `ItemFilter`。
///
/// 语法（刻意做小）：
/// - 空白分隔即 AND；
/// - `|` 分隔 OR 组（每组内部仍是 AND），编译到 `ItemFilter.anyOf`；
/// - `-` 前缀表示排除，仅支持 `tag:` / `ext:` / `star:`（其余维度排除语义不明确，直接报错）；
/// - 支持的键：`tag` `ext` `size` `ratio` `star` `color`。
///
/// 解析失败抛 `SearchQueryError`，调用方回落到全文搜索——绝不因为查询语法写错就清空结果。
public enum SearchQueryError: Error, Equatable, CustomStringConvertible {
    case empty
    case unknownKey(String)
    case missingValue(String)
    case badValue(key: String, value: String)
    case unsupportedNegation(String)

    public var description: String {
        switch self {
        case .empty: "查询为空"
        case .unknownKey(let key): "不认识的谓词: \(key)"
        case .missingValue(let key): "谓词缺少取值: \(key)"
        case .badValue(let key, let value): "谓词取值非法: \(key):\(value)"
        case .unsupportedNegation(let key): "该谓词不支持排除: \(key)"
        }
    }
}

public enum SearchQuery {
    /// 是否像谓词查询：含 `:` 且冒号前是已知键。用来决定走谓词还是全文搜索。
    public static func looksLikeQuery(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return knownKeys.contains { trimmed.hasPrefix($0 + ":") || trimmed.contains(" \($0):") }
    }

    public static func parse(_ text: String) throws -> ItemFilter {
        let tokens = tokenize(text)
        guard !tokens.isEmpty else { throw SearchQueryError.empty }

        var groups: [[String]] = [[]]
        for token in tokens {
            if token == "|" {
                groups.append([])
            } else {
                groups[groups.count - 1].append(token)
            }
        }

        var filters: [ItemFilter] = []
        for group in groups {
            guard !group.isEmpty else { throw SearchQueryError.empty }
            filters.append(try conjunction(group))
        }
        if filters.count == 1 { return filters[0] }
        var merged = ItemFilter()
        merged.anyOf = filters
        return merged
    }

    // MARK: - 词法

    private static let knownKeys: Set<String> = ["tag", "ext", "size", "ratio", "star", "color"]

    /// 按空白切分，但保留 `tag:"带 空格 的标签"` 这种引号内的空白。
    static func tokenize(_ text: String) -> [String] {
        var tokens: [String] = []
        var buffer = ""
        var inQuotes = false
        for char in text {
            if char == "\"" {
                inQuotes.toggle()
                continue
            }
            if !inQuotes, char == "|" {
                if !buffer.isEmpty { tokens.append(buffer); buffer = "" }
                tokens.append("|")
                continue
            }
            if !inQuotes, char.isWhitespace {
                if !buffer.isEmpty { tokens.append(buffer); buffer = "" }
                continue
            }
            buffer.append(char)
        }
        if !buffer.isEmpty { tokens.append(buffer) }
        return tokens
    }

    // MARK: - 语法

    private static func conjunction(_ tokens: [String]) throws -> ItemFilter {
        var filter = ItemFilter()
        var exts: Set<String> = []
        var excludedExts: Set<String> = []
        var tags: [String] = []
        var excludedTags: [String] = []

        for token in tokens {
            var body = token
            var negated = false
            while body.hasPrefix("-") || body.hasPrefix("!") {
                negated.toggle()
                body.removeFirst()
            }
            let parts = body.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else {
                throw SearchQueryError.unknownKey(token)
            }
            let key = String(parts[0]).lowercased()
            let value = String(parts[1])
            guard knownKeys.contains(key) else { throw SearchQueryError.unknownKey(key) }
            guard !value.isEmpty else { throw SearchQueryError.missingValue(key) }

            switch key {
            case "tag":
                if negated { excludedTags.append(value) } else { tags.append(value) }
            case "ext":
                let normalized = value.lowercased().hasPrefix(".")
                    ? String(value.lowercased().dropFirst()) : value.lowercased()
                if negated { excludedExts.insert(normalized) } else { exts.insert(normalized) }
            case "size":
                guard !negated else { throw SearchQueryError.unsupportedNegation(key) }
                let (min, max) = try byteRange(value, key: key)
                filter.minSize = min
                filter.maxSize = max
            case "ratio":
                guard !negated else { throw SearchQueryError.unsupportedNegation(key) }
                let (min, max) = try doubleRange(value, key: key)
                filter.minAspectRatio = min
                filter.maxAspectRatio = max
            case "star":
                let (min, max) = try intRange(value, key: key)
                if negated {
                    // 「不是 5 星」= 其余所有档；用反转后的区间表达。
                    guard let lo = max, let hi = min else {
                        throw SearchQueryError.unsupportedNegation(key)
                    }
                    filter.minStar = lo + 1
                    filter.maxStar = hi - 1
                } else {
                    filter.minStar = min
                    filter.maxStar = max
                }
            case "color":
                guard !negated else { throw SearchQueryError.unsupportedNegation(key) }
                guard value.hasPrefix("#"), value.count == 7 else {
                    throw SearchQueryError.badValue(key: key, value: value)
                }
                filter.colorHex = value.uppercased()
            default:
                throw SearchQueryError.unknownKey(key)
            }
        }

        if !exts.isEmpty { filter.exts = exts }
        if !excludedExts.isEmpty { filter.excludeExts = excludedExts }
        if !tags.isEmpty { filter.tagsAll = tags }
        if !excludedTags.isEmpty { filter.excludeTags = Set(excludedTags) }
        return filter
    }

    // MARK: - 取值

    /// `>1MB` / `<500KB` / `1MB..3MB` / `100KB`（含）
    static func byteRange(_ raw: String, key: String) throws -> (Int64?, Int64?) {
        if raw.contains("..") {
            let bounds = raw.components(separatedBy: "..")
            guard bounds.count == 2 else {
                throw SearchQueryError.badValue(key: key, value: raw)
            }
            let lower = bounds[0].isEmpty ? nil : try bytes(bounds[0], key: key)
            let upper = bounds[1].isEmpty ? nil : try bytes(bounds[1], key: key)
            return (lower, upper)
        }
        if raw.hasPrefix(">=") { return (try bytes(String(raw.dropFirst(2)), key: key), nil) }
        if raw.hasPrefix("<=") { return (nil, try bytes(String(raw.dropFirst(2)), key: key)) }
        if raw.hasPrefix(">") { return (try bytes(String(raw.dropFirst()), key: key) + 1, nil) }
        if raw.hasPrefix("<") { return (nil, try bytes(String(raw.dropFirst()), key: key) - 1) }
        let exact = try bytes(raw, key: key)
        return (exact, exact)
    }

    static func bytes(_ raw: String, key: String) throws -> Int64 {
        let text = raw.trimmingCharacters(in: .whitespaces).uppercased()
        let units: [(String, Double)] = [
            ("TB", 1_099_511_627_776), ("GB", 1_073_741_824),
            ("MB", 1_048_576), ("KB", 1024), ("B", 1),
        ]
        for (suffix, multiplier) in units where text.hasSuffix(suffix) {
            let number = String(text.dropLast(suffix.count))
            guard let value = Double(number) else {
                throw SearchQueryError.badValue(key: key, value: raw)
            }
            return Int64(value * multiplier)
        }
        guard let value = Int64(text) else {
            throw SearchQueryError.badValue(key: key, value: raw)
        }
        return value
    }

    static func doubleRange(_ raw: String, key: String) throws -> (Double?, Double?) {
        if raw.contains("..") {
            let bounds = raw.components(separatedBy: "..")
            guard bounds.count == 2 else {
                throw SearchQueryError.badValue(key: key, value: raw)
            }
            let lower = bounds[0].isEmpty ? nil : try double(bounds[0], key: key)
            let upper = bounds[1].isEmpty ? nil : try double(bounds[1], key: key)
            return (lower, upper)
        }
        if raw.hasPrefix(">") { return (try double(String(raw.dropFirst()), key: key), nil) }
        if raw.hasPrefix("<") { return (nil, try double(String(raw.dropFirst()), key: key)) }
        let exact = try double(raw, key: key)
        return (exact, exact)
    }

    static func double(_ raw: String, key: String) throws -> Double {
        guard let value = Double(raw.trimmingCharacters(in: .whitespaces)) else {
            throw SearchQueryError.badValue(key: key, value: raw)
        }
        return value
    }

    static func intRange(_ raw: String, key: String) throws -> (Int?, Int?) {
        if raw.contains("..") {
            let bounds = raw.components(separatedBy: "..")
            guard bounds.count == 2 else {
                throw SearchQueryError.badValue(key: key, value: raw)
            }
            let lower = bounds[0].isEmpty ? nil : try int(bounds[0], key: key)
            let upper = bounds[1].isEmpty ? nil : try int(bounds[1], key: key)
            return (lower, upper)
        }
        if raw.hasPrefix(">=") { return (try int(String(raw.dropFirst(2)), key: key), nil) }
        if raw.hasPrefix("<=") { return (nil, try int(String(raw.dropFirst(2)), key: key)) }
        if raw.hasPrefix(">") { return (try int(String(raw.dropFirst()), key: key) + 1, nil) }
        if raw.hasPrefix("<") { return (nil, try int(String(raw.dropFirst()), key: key) - 1) }
        let exact = try int(raw, key: key)
        return (exact, exact)
    }

    static func int(_ raw: String, key: String) throws -> Int {
        guard let value = Int(raw.trimmingCharacters(in: .whitespaces)) else {
            throw SearchQueryError.badValue(key: key, value: raw)
        }
        return value
    }
}
