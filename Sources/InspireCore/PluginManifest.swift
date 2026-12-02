import Foundation

/// 插件清单。`inspire` 为本方格式，`thirdParty` 为第三方插件包
/// 字段映射后的结果；解析完两者同构，运行期不再区分来源。
public struct PluginManifest: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case window
        case inspector
        case format
        case background
    }

    public enum Source: String, Codable, Sendable {
        case inspire
        case thirdParty
    }

    public var schema: Int
    public var id: String
    public var name: String
    public var version: String
    public var description: String
    public var author: String
    public var entry: String
    public var icon: String?
    public var kind: Kind
    /// 可预览的扩展名（小写、不带点）；空数组表示不声明。第三方包的 `extensions` 映射到这里。
    public var formats: [String]
    public var permissions: [String]
    public var source: Source

    public init(
        schema: Int = 1,
        id: String,
        name: String,
        version: String = "0.0.0",
        description: String = "",
        author: String = "",
        entry: String,
        icon: String? = nil,
        kind: Kind = .window,
        formats: [String] = [],
        permissions: [String] = [],
        source: Source = .inspire
    ) {
        self.schema = schema
        self.id = id
        self.name = name
        self.version = version
        self.description = description
        self.author = author
        self.entry = entry
        self.icon = icon
        self.kind = kind
        self.formats = formats
        self.permissions = permissions
        self.source = source
    }

    /// 旧 registry.json 没有 `formats`：一律按空数组补齐，解码不能抛（spec v021 S1.1）。
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schema = try container.decode(Int.self, forKey: .schema)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        version = try container.decode(String.self, forKey: .version)
        description = try container.decode(String.self, forKey: .description)
        author = try container.decode(String.self, forKey: .author)
        entry = try container.decode(String.self, forKey: .entry)
        icon = try container.decodeIfPresent(String.self, forKey: .icon)
        kind = try container.decode(Kind.self, forKey: .kind)
        formats = try container.decodeIfPresent([String].self, forKey: .formats) ?? []
        permissions = try container.decode([String].self, forKey: .permissions)
        source = try container.decode(Source.self, forKey: .source)
    }

    /// id 形状：`[A-Za-z0-9._-]{1,128}`。`.` 单独成段落（`.` / `..`）会让安装目录逃出
    /// plugins root，故整体排除含 `..` 与纯 `.` 的 id。
    static func isValidID(_ id: String) -> Bool {
        guard (1...128).contains(id.count), id != ".", !id.contains("..") else { return false }
        return id.allSatisfy { char in
            char.isASCII && (char.isLetter || char.isNumber || char == "." || char == "_"
                || char == "-")
        }
    }
}

public enum PluginManifestError: Error, Equatable, CustomStringConvertible {
    case notFound(String)
    case unreadable(String)
    case invalid(String)

    public var description: String {
        switch self {
        case .notFound(let path): "Plugin manifest not found: \(path)"
        case .unreadable(let what): "Plugin manifest unreadable: \(what)"
        case .invalid(let what): "Invalid plugin manifest: \(what)"
        }
    }
}

public enum PluginManifestParser {
    public static func parse(data: Data, source: PluginManifest.Source) throws -> PluginManifest {
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw PluginManifestError.unreadable("\(error)")
        }
        guard let fields = object as? [String: Any] else {
            throw PluginManifestError.unreadable("root is not a JSON object")
        }
        return try make(fields, source: source)
    }

    public static func load(at url: URL, source: PluginManifest.Source) throws -> PluginManifest {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw PluginManifestError.notFound(url.path)
        }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw PluginManifestError.unreadable("\(url.path): \(error)")
        }
        return try parse(data: data, source: source)
    }

    private static func make(
        _ fields: [String: Any], source: PluginManifest.Source
    ) throws -> PluginManifest {
        guard let rawID = string(fields["id"])?.trimmingCharacters(in: .whitespacesAndNewlines),
            !rawID.isEmpty
        else { throw PluginManifestError.invalid("missing id") }
        guard PluginManifest.isValidID(rawID) else {
            throw PluginManifestError.invalid("id not allowed: \(rawID)")
        }

        let name = nonEmpty(string(fields["name"])) ?? rawID
        let version = nonEmpty(string(fields["version"])) ?? "0.0.0"
        let description = string(fields["description"]) ?? ""
        let author = string(fields["author"]) ?? ""
        let formats = normalizedFormats(fields)
        let rawType = nonEmpty(string(fields["type"]))

        switch source {
        case .inspire:
            guard let entry = nonEmpty(string(fields["entry"])) else {
                throw PluginManifestError.invalid("missing entry")
            }
            let rawKind = string(fields["type"]) ?? PluginManifest.Kind.window.rawValue
            guard let kind = PluginManifest.Kind(rawValue: rawKind) else {
                throw PluginManifestError.invalid("unknown type: \(rawKind)")
            }
            return PluginManifest(
                schema: int(fields["schema"]) ?? 1,
                id: rawID,
                name: name,
                version: version,
                description: description,
                author: author,
                entry: entry,
                icon: nonEmpty(string(fields["icon"])),
                kind: resolvedKind(declared: kind, formats: formats, rawType: rawType),
                formats: formats,
                permissions: fields["permissions"] as? [String] ?? [],
                source: .inspire)

        case .thirdParty:
            // 第三方包：`main` 是入口，无 type/permissions 概念（不收最小权限之外的声明）。
            return PluginManifest(
                schema: 1,
                id: rawID,
                name: name,
                version: version,
                description: description,
                author: author,
                entry: nonEmpty(string(fields["main"])) ?? "index.html",
                icon: nonEmpty(string(fields["logo"])),
                kind: resolvedKind(declared: .window, formats: formats, rawType: rawType),
                formats: formats,
                permissions: ["library.read"],
                source: .thirdParty)
        }
    }

    /// `type == "format"` 或声明了可预览扩展名即视为 format 型（spec v021 S1.1）。
    private static func resolvedKind(
        declared: PluginManifest.Kind, formats: [String], rawType: String?
    ) -> PluginManifest.Kind {
        if rawType?.lowercased() == PluginManifest.Kind.format.rawValue || !formats.isEmpty {
            return .format
        }
        return declared
    }

    /// 扩展名规范：小写、去前导点、丢空值与重复项。`formats` 优先，第三方包的 `extensions`
    /// 映射到同一份列表（spec v021 S1.1）。
    private static func normalizedFormats(_ fields: [String: Any]) -> [String] {
        let raw = (fields["formats"] as? [Any]) ?? (fields["extensions"] as? [Any]) ?? []
        var seen = Set<String>()
        var formats: [String] = []
        for case let value as String in raw {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let normalized = String(trimmed.drop(while: { $0 == "." }))
            guard !normalized.isEmpty, seen.insert(normalized).inserted else { continue }
            formats.append(normalized)
        }
        return formats
    }

    private static func string(_ value: Any?) -> String? {
        value as? String
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
            !trimmed.isEmpty
        else { return nil }
        return trimmed
    }

    private static func int(_ value: Any?) -> Int? {
        value as? Int
    }
}
