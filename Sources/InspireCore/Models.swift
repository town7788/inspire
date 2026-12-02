import Foundation

/// 素材库素材元数据（`images/<ID>.info/metadata.json`），严格 15 字段，保持格式纯净。
/// 字段集由通用素材库目录格式固定，不额外扩展。
public struct ItemMetadata: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var size: Int64
    public var btime: Int64
    public var mtime: Int64
    public var ext: String
    public var tags: [String]
    public var folders: [String]
    public var isDeleted: Bool
    public var url: String
    public var annotation: String
    public var modificationTime: Int64
    public var height: Int
    public var width: Int
    public var lastModified: Int64
    public var palettes: [PaletteEntry]
    /// 格式内建 `star` 字段（0–5，缺省不写）；只落 metadata.json，不进 inspire.json。
    public var star: Int?

    public init(
        id: String, name: String, size: Int64, btime: Int64, mtime: Int64, ext: String,
        tags: [String] = [], folders: [String] = [], isDeleted: Bool = false,
        url: String = "", annotation: String = "",
        modificationTime: Int64 = Date.nowMs, height: Int = 0, width: Int = 0,
        lastModified: Int64 = Date.nowMs, palettes: [PaletteEntry] = [],
        star: Int? = nil
    ) {
        self.id = id
        self.name = name
        self.size = size
        self.btime = btime
        self.mtime = mtime
        self.ext = ext
        self.tags = tags
        self.folders = folders
        self.isDeleted = isDeleted
        self.url = url
        self.annotation = annotation
        self.modificationTime = modificationTime
        self.height = height
        self.width = width
        self.lastModified = lastModified
        self.palettes = palettes
        self.star = star
    }
}

/// 主色条目：`color` 为 [R, G, B]，`ratio` 为百分比（合计约 100）。
public struct PaletteEntry: Codable, Equatable, Sendable {
    public var color: [Int]
    public var ratio: Double

    public init(color: [Int], ratio: Double) {
        self.color = color
        self.ratio = ratio
    }

    public init(rgb: (Int, Int, Int), ratio: Double) {
        self.color = [rgb.0, rgb.1, rgb.2]
        self.ratio = ratio
    }
}

/// 库级 `metadata.json`：与通用素材库目录同构；folders 等保持原样 JSON 以无损往返。
public struct LibraryMetadata: Codable, Equatable, Sendable {
    public var applicationVersion: String
    public var folders: JSONValue
    public var smartFolders: JSONValue
    public var quickAccess: JSONValue
    public var tagsGroups: JSONValue
    public var modificationTime: Int64

    public init(
        applicationVersion: String = "Inspire \(InspireCoreInfo.version)",
        folders: JSONValue = .array([]),
        smartFolders: JSONValue = .array([]),
        quickAccess: JSONValue = .array([]),
        tagsGroups: JSONValue = .array([]),
        modificationTime: Int64 = Date.nowMs
    ) {
        self.applicationVersion = applicationVersion
        self.folders = folders
        self.smartFolders = smartFolders
        self.quickAccess = quickAccess
        self.tagsGroups = tagsGroups
        self.modificationTime = modificationTime
    }
}

/// 文件夹记录（库级 metadata.json 的 folders 数组元素）：扁平存储，children 为子文件夹 ID。
public struct FolderRecord: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var children: [String]

    public init(id: String, name: String, children: [String] = []) {
        self.id = id
        self.name = name
        self.children = children
    }

    /// 条目缺失 id 视为损坏（name/children 缺省宽松处理，保留旁路键需走 JSONValue 路径）。
    public static func fromJSONValue(_ value: JSONValue) throws -> FolderRecord {
        guard case .object(let obj) = value, case .string(let id)? = obj["id"] else {
            throw OrganizeError.malformedFolderEntry(String(describing: value))
        }
        let name: String
        if case .string(let n)? = obj["name"] {
            name = n
        } else {
            name = ""
        }
        return FolderRecord(id: id, name: name, children: stringArray(obj["children"]))
    }

    public static func parseList(_ value: JSONValue) throws -> [FolderRecord] {
        guard case .array(let entries) = value else { return [] }
        return try entries.map { try fromJSONValue($0) }
    }

    public static func id(of value: JSONValue) -> String? {
        guard case .object(let obj) = value, case .string(let id)? = obj["id"] else {
            return nil
        }
        return id
    }

    public static func stringArray(_ value: JSONValue?) -> [String] {
        guard case .array(let array)? = value else { return [] }
        return array.compactMap {
            if case .string(let s) = $0 { return s }
            return nil
        }
    }

    public func toJSONValue() -> JSONValue {
        .object([
            "id": .string(id),
            "name": .string(name),
            "children": .array(children.map { .string($0) }),
        ])
    }
}

/// 我方扩展数据（`images/<ID>.info/inspire.json`），与源库字段命名空间隔离。
public struct InspireMeta: Codable, Equatable, Sendable {
    public var schema: Int
    public var sha256: String
    public var palette10: [NamedColor]
    public var foreground: String?
    public var background: String?
    public var ai: AIAnalysis?
    public var integrity: IntegrityNote
    public var source: SourceNote?

    public init(
        schema: Int = 1, sha256: String, palette10: [NamedColor] = [],
        foreground: String? = nil, background: String? = nil,
        ai: AIAnalysis? = nil, integrity: IntegrityNote = IntegrityNote(),
        source: SourceNote? = nil
    ) {
        self.schema = schema
        self.sha256 = sha256
        self.palette10 = palette10
        self.foreground = foreground
        self.background = background
        self.ai = ai
        self.integrity = integrity
        self.source = source
    }

    private enum CodingKeys: String, CodingKey {
        case schema, sha256, palette10, foreground, background, ai, integrity, source
    }

    /// 旧数据 `ai` 可能是任意 JSONValue；decode 失败容错为 nil，不拖垮整份 inspire.json。
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schema = try c.decodeIfPresent(Int.self, forKey: .schema) ?? 1
        sha256 = try c.decode(String.self, forKey: .sha256)
        palette10 = try c.decodeIfPresent([NamedColor].self, forKey: .palette10) ?? []
        foreground = try c.decodeIfPresent(String.self, forKey: .foreground)
        background = try c.decodeIfPresent(String.self, forKey: .background)
        ai = try? c.decodeIfPresent(AIAnalysis.self, forKey: .ai)
        integrity = try c.decodeIfPresent(IntegrityNote.self, forKey: .integrity)
            ?? IntegrityNote()
        source = try c.decodeIfPresent(SourceNote.self, forKey: .source)
    }
}

/// 保留名冲突时记录原件真名（`metadata.json` / `inspire.json` / `*_thumbnail.*` 被改写落盘）。
/// `origin` 为迁移来源标记（如 `library:1.library`），常规导入为 nil（编码省略）。
public struct SourceNote: Codable, Equatable, Sendable {
    public var originalName: String
    public var origin: String?

    public init(originalName: String, origin: String? = nil) {
        self.originalName = originalName
        self.origin = origin
    }
}

public struct IntegrityNote: Codable, Equatable, Sendable {
    public var lastCheck: Int64

    public init(lastCheck: Int64 = 0) {
        self.lastCheck = lastCheck
    }
}

/// 10 主色输出形态：`[{hex, pct, name}]`。
public struct NamedColor: Codable, Equatable, Sendable {
    public var hex: String
    public var pct: Double
    public var name: String

    public init(hex: String, pct: Double, name: String) {
        self.hex = hex
        self.pct = pct
        self.name = name
    }

    /// `#RRGGBB` → [R, G, B]；非法 hex 返回 [0, 0, 0]。
    public var rgb: [Int] {
        Self.parseHex(hex) ?? [0, 0, 0]
    }

    /// 严格 hex 解析（带/不带 # 均可）；非法返回 nil，由调用方决定如何报错。
    public static func parseHex(_ hex: String) -> [Int]? {
        let s = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        let chars = Array(s)
        guard chars.count == 6 else { return nil }
        var out: [Int] = []
        out.reserveCapacity(3)
        for i in 0..<3 {
            guard let v = Int(String(chars[i * 2...i * 2 + 1]), radix: 16) else {
                return nil
            }
            out.append(v)
        }
        return out
    }
}

/// 无损通用 JSON（保序保字段往返库级 metadata 的任意结构）。
public enum JSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let b = try? container.decode(Bool.self) {
            self = .bool(b)
        } else if let n = try? container.decode(Double.self) {
            self = .number(n)
        } else if let s = try? container.decode(String.self) {
            self = .string(s)
        } else if let a = try? container.decode([JSONValue].self) {
            self = .array(a)
        } else if let o = try? container.decode([String: JSONValue].self) {
            self = .object(o)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container, debugDescription: "Unsupported JSON value")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let b): try container.encode(b)
        case .number(let n): try container.encode(n)
        case .string(let s): try container.encode(s)
        case .array(let a): try container.encode(a)
        case .object(let o): try container.encode(o)
        }
    }
}

extension Date {
    public static var nowMs: Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

    public var epochMs: Int64 { Int64(timeIntervalSince1970 * 1000) }
}
