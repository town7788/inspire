import Foundation

/// AI 打标结果状态机（落 `inspire.json.ai.status`，断点续跑依据）。
public enum AIStatus: String, Codable, Equatable, Sendable {
    case pending
    case running
    case done
    case failed
    case skipped
}

public struct AIObject: Codable, Equatable, Sendable {
    public var label: String
    public var confidence: Double

    public init(label: String, confidence: Double) {
        self.label = label
        self.confidence = confidence
    }
}

public struct AIStyle: Codable, Equatable, Sendable {
    public var labels: [String]
    public var mood: String?

    public init(labels: [String] = [], mood: String? = nil) {
        self.labels = labels
        self.mood = mood
    }
}

/// 节日三元组：是否节日 + 具体节日名 + 依据元素（S2.4）。
public struct AIHoliday: Codable, Equatable, Sendable {
    public var isHoliday: Bool
    public var name: String?
    public var evidence: [String]

    public init(isHoliday: Bool, name: String? = nil, evidence: [String] = []) {
        self.isHoliday = isHoliday
        self.name = name
        self.evidence = evidence
    }
}

/// 图中字体「相似推荐」（不进 tags；文案红线见 PromptBuilder）。
public struct AIFont: Codable, Equatable, Sendable {
    public var name: String
    public var confidence: Double
    public var note: String?

    public init(name: String, confidence: Double, note: String? = nil) {
        self.name = name
        self.confidence = confidence
        self.note = note
    }
}

/// `inspire.json.ai` 结构（S2.2）。字段级 decodeIfPresent 容错缺省。
public struct AIAnalysis: Codable, Equatable, Sendable {
    public var schema: Int
    public var backend: String
    public var analyzedAt: Int64
    public var status: AIStatus
    public var objects: [AIObject]
    public var style: AIStyle?
    public var holiday: AIHoliday?
    public var fonts: [AIFont]
    public var error: String?

    public init(
        schema: Int = 1,
        backend: String,
        analyzedAt: Int64 = Date.nowMs,
        status: AIStatus = .done,
        objects: [AIObject] = [],
        style: AIStyle? = nil,
        holiday: AIHoliday? = nil,
        fonts: [AIFont] = [],
        error: String? = nil
    ) {
        self.schema = schema
        self.backend = backend
        self.analyzedAt = analyzedAt
        self.status = status
        self.objects = objects
        self.style = style
        self.holiday = holiday
        self.fonts = fonts
        self.error = error
    }

    /// 四维任一有内容（S2.1）：objects/style.labels/holiday/fonts。
    public var hasContent: Bool {
        !objects.isEmpty || !(style?.labels.isEmpty ?? true) || holiday != nil
            || !fonts.isEmpty
    }

    private enum CodingKeys: String, CodingKey {
        case schema, backend, analyzedAt, status, objects, style, holiday, fonts, error
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // backend 必填：缺键视为非 AIAnalysis（旧数据任意 JSON → 上层容错为 nil）。
        backend = try c.decode(String.self, forKey: .backend)
        schema = try c.decodeIfPresent(Int.self, forKey: .schema) ?? 1
        analyzedAt = try c.decodeIfPresent(Int64.self, forKey: .analyzedAt) ?? 0
        status = try c.decodeIfPresent(AIStatus.self, forKey: .status) ?? .pending
        objects = try c.decodeIfPresent([AIObject].self, forKey: .objects) ?? []
        style = try c.decodeIfPresent(AIStyle.self, forKey: .style)
        holiday = try c.decodeIfPresent(AIHoliday.self, forKey: .holiday)
        fonts = try c.decodeIfPresent([AIFont].self, forKey: .fonts) ?? []
        error = try c.decodeIfPresent(String.self, forKey: .error)
    }
}

// MARK: - 标签镜像（S2.2）

/// objects.labels / style.labels / holiday.name（isHoliday 时）→ metadata.tags。
/// fonts 只进 `ai.fonts` 不进 tags。返回去重后的追加标签（保序）。
public func aiMirroredTags(from analysis: AIAnalysis) -> [String] {
    var seen = Set<String>()
    var out: [String] = []
    func append(_ tag: String) {
        let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { return }
        out.append(trimmed)
    }
    // 本地 tagger 给的是英文 WD14 标签，经词表翻成中文并允许一词多译；
    // 云端给的本就是中文，词表查不到时原样保留（不丢标签）。
    for object in analysis.objects {
        for tag in TagVocabulary.spokenTags(for: object.label) {
            append(tag)
        }
    }
    if let style = analysis.style {
        for label in style.labels {
            for tag in TagVocabulary.spokenTags(for: label) {
                append(tag)
            }
        }
    }
    if let holiday = analysis.holiday, holiday.isHoliday, let name = holiday.name {
        append(name)
    }
    return out
}

// MARK: - 结果落库（S2.3 顺序：ai → tags 镜像 → index.upsert）

public enum AIStoreError: Error, Equatable, CustomStringConvertible {
    case itemNotFound(String)

    public var description: String {
        switch self {
        case .itemNotFound(let id): "Item not found: \(id)"
        }
    }
}

/// 写 `inspire.json.ai`，再镜像 tags（经 OrganizeService.addTags undoable: false），
/// 最后 index.upsert（addTags 内部已同步索引，此处以落库后全量行再 upsert 保证顺序契约）。
public final class AIResultStore {
    public let store: LibraryStore
    public let index: IndexStore
    public let organize: OrganizeService

    public init(store: LibraryStore, index: IndexStore, organize: OrganizeService) {
        self.store = store
        self.index = index
        self.organize = organize
    }

    /// 落库顺序：inspire.json.ai → tags 镜像 → index.upsert。
    public func persist(id: String, analysis: AIAnalysis) throws {
        guard store.itemExists(id: id) else { throw AIStoreError.itemNotFound(id) }
        var inspire = try store.readInspireMeta(id: id)
        inspire.ai = analysis
        try store.writeInspireMeta(inspire, id: id)

        let mirrored = aiMirroredTags(from: analysis)
        if !mirrored.isEmpty {
            try organize.addTags(mirrored, to: [id], undoable: false)
        }

        let meta = try store.readItemMetadata(id: id)
        try index.upsert(meta: meta, inspire: inspire)
    }

    /// 只更新 `ai.status`（排队/运行中状态，不触发 tags 镜像）。
    public func writeStatus(id: String, status: AIStatus, backend: String, error: String? = nil)
        throws
    {
        guard store.itemExists(id: id) else { throw AIStoreError.itemNotFound(id) }
        var inspire = try store.readInspireMeta(id: id)
        var ai = inspire.ai ?? AIAnalysis(backend: backend, status: status)
        ai.status = status
        ai.backend = backend
        ai.error = error
        inspire.ai = ai
        try store.writeInspireMeta(inspire, id: id)
    }

    public func readAI(id: String) throws -> AIAnalysis? {
        guard store.itemExists(id: id) else { throw AIStoreError.itemNotFound(id) }
        return try store.readInspireMeta(id: id).ai
    }
}
