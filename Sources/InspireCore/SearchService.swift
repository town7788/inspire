import Foundation

public enum SearchError: Error, Equatable, CustomStringConvertible {
    case invalidHex(String)

    public var description: String {
        switch self {
        case .invalidHex(let hex): "Invalid hex color: \(hex)"
        }
    }
}

/// 颜色命中：素材与其 palette10 中最佳（最小）OKLab 距离。
public struct ColorMatch: Equatable, Sendable {
    public var id: String
    public var distance: Double
    /// 命中色在调色板里的面积占比（0–1）。排序用：占比越大越靠前。
    public var share: Double

    public init(id: String, distance: Double, share: Double = 0) {
        self.id = id
        self.distance = distance
        self.share = share
    }
}

/// 宽高形状分档：landscape（w/h > 1.05）/ portrait（< 0.95）/ square（0.95–1.05）。
public enum AspectShape: String, Codable, Sendable, CaseIterable {
    case landscape
    case portrait
    case square

    static let landscapeAbove = 1.05
    static let portraitBelow = 0.95

    /// 宽高任一为 0（非图片 / 尺寸未解出）返回 nil：比率无意义，不归入任何档。
    static func shape(width: Int, height: Int) -> AspectShape? {
        guard width > 0, height > 0 else { return nil }
        let ratio = Double(width) / Double(height)
        if ratio > landscapeAbove { return .landscape }
        if ratio < portraitBelow { return .portrait }
        return .square
    }
}

/// 基础维组合筛选：各维度内部 OR、维度之间 AND；nil/空 = 该维不参与。
public struct ItemFilter: Equatable, Sendable, Codable {
    /// OKLab 距离阈值。0.10 太松——会把「偏紫的深灰」也算成紫色，收到 0.06。
    public static let defaultColorThreshold = 0.06
    /// 命中色在调色板里的最小占比：低于 2% 的色块肉眼几乎看不出，
    /// 不该让整张图因为它被算作「有紫色」。
    public static let defaultColorMinShare = 0.02

    public var exts: Set<String>?
    public var minWidth: Int?
    public var maxWidth: Int?
    public var minHeight: Int?
    public var maxHeight: Int?
    public var minAspectRatio: Double?
    public var maxAspectRatio: Double?
    public var minStar: Int?
    public var maxStar: Int?
    public var createdFrom: Int64?
    public var createdTo: Int64?
    public var modifiedFrom: Int64?
    public var modifiedTo: Int64?
    public var minSize: Int64?
    public var maxSize: Int64?
    public var tagsAll: [String]?
    public var tagsAny: [String]?
    /// 标签维是否连后代一起命中（层级来自 `TagGroupService`，默认开）。
    public var includeTagDescendants: Bool
    public var folderIDs: [String]?
    public var includeDeleted: Bool
    /// 空集 = 不限；命中任一选中档即通过。
    public var shapes: Set<AspectShape>
    public var colorHex: String?
    public var colorThreshold: Double
    public var annotationContains: String?
    public var urlContains: String?
    /// 排除维：与包含维同时生效时先包含后排除；空集 = 不排除。
    public var excludeExts: Set<String>
    public var excludeTags: Set<String>
    /// 嵌套条件组（一层）：整体语义是「主条件 AND（任一组命中）」。
    /// 组的 `anyOf` 会被忽略，避免无限递归。
    public var anyOf: [ItemFilter]?

    public init(
        exts: Set<String>? = nil,
        minWidth: Int? = nil, maxWidth: Int? = nil,
        minHeight: Int? = nil, maxHeight: Int? = nil,
        minAspectRatio: Double? = nil, maxAspectRatio: Double? = nil,
        minStar: Int? = nil, maxStar: Int? = nil,
        createdFrom: Int64? = nil, createdTo: Int64? = nil,
        modifiedFrom: Int64? = nil, modifiedTo: Int64? = nil,
        minSize: Int64? = nil, maxSize: Int64? = nil,
        tagsAll: [String]? = nil, tagsAny: [String]? = nil,
        includeTagDescendants: Bool = true,
        folderIDs: [String]? = nil,
        includeDeleted: Bool = false,
        shapes: Set<AspectShape> = [],
        colorHex: String? = nil,
        colorThreshold: Double = defaultColorThreshold,
        annotationContains: String? = nil,
        urlContains: String? = nil,
        excludeExts: Set<String> = [],
        excludeTags: Set<String> = []
    ) {
        self.exts = exts
        self.minWidth = minWidth
        self.maxWidth = maxWidth
        self.minHeight = minHeight
        self.maxHeight = maxHeight
        self.minAspectRatio = minAspectRatio
        self.maxAspectRatio = maxAspectRatio
        self.minStar = minStar
        self.maxStar = maxStar
        self.createdFrom = createdFrom
        self.createdTo = createdTo
        self.modifiedFrom = modifiedFrom
        self.modifiedTo = modifiedTo
        self.minSize = minSize
        self.maxSize = maxSize
        self.tagsAll = tagsAll
        self.tagsAny = tagsAny
        self.includeTagDescendants = includeTagDescendants
        self.folderIDs = folderIDs
        self.includeDeleted = includeDeleted
        self.shapes = shapes
        self.colorHex = colorHex
        self.colorThreshold = colorThreshold
        self.annotationContains = annotationContains
        self.urlContains = urlContains
        self.excludeExts = excludeExts
        self.excludeTags = excludeTags
    }

    /// 手写解码：旧存档（含未写入新维的版本）缺字段一律落默认值，不允许解码失败。
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        exts = try c.decodeIfPresent(Set<String>.self, forKey: .exts)
        minWidth = try c.decodeIfPresent(Int.self, forKey: .minWidth)
        maxWidth = try c.decodeIfPresent(Int.self, forKey: .maxWidth)
        minHeight = try c.decodeIfPresent(Int.self, forKey: .minHeight)
        maxHeight = try c.decodeIfPresent(Int.self, forKey: .maxHeight)
        minAspectRatio = try c.decodeIfPresent(Double.self, forKey: .minAspectRatio)
        maxAspectRatio = try c.decodeIfPresent(Double.self, forKey: .maxAspectRatio)
        minStar = try c.decodeIfPresent(Int.self, forKey: .minStar)
        maxStar = try c.decodeIfPresent(Int.self, forKey: .maxStar)
        createdFrom = try c.decodeIfPresent(Int64.self, forKey: .createdFrom)
        createdTo = try c.decodeIfPresent(Int64.self, forKey: .createdTo)
        modifiedFrom = try c.decodeIfPresent(Int64.self, forKey: .modifiedFrom)
        modifiedTo = try c.decodeIfPresent(Int64.self, forKey: .modifiedTo)
        minSize = try c.decodeIfPresent(Int64.self, forKey: .minSize)
        maxSize = try c.decodeIfPresent(Int64.self, forKey: .maxSize)
        tagsAll = try c.decodeIfPresent([String].self, forKey: .tagsAll)
        tagsAny = try c.decodeIfPresent([String].self, forKey: .tagsAny)
        includeTagDescendants =
            try c.decodeIfPresent(Bool.self, forKey: .includeTagDescendants) ?? true
        folderIDs = try c.decodeIfPresent([String].self, forKey: .folderIDs)
        includeDeleted = try c.decodeIfPresent(Bool.self, forKey: .includeDeleted) ?? false
        shapes = try c.decodeIfPresent(Set<AspectShape>.self, forKey: .shapes) ?? []
        colorHex = try c.decodeIfPresent(String.self, forKey: .colorHex)
        colorThreshold =
            try c.decodeIfPresent(Double.self, forKey: .colorThreshold)
            ?? Self.defaultColorThreshold
        annotationContains = try c.decodeIfPresent(String.self, forKey: .annotationContains)
        urlContains = try c.decodeIfPresent(String.self, forKey: .urlContains)
        excludeExts = try c.decodeIfPresent(Set<String>.self, forKey: .excludeExts) ?? []
        excludeTags = try c.decodeIfPresent(Set<String>.self, forKey: .excludeTags) ?? []
        anyOf = try c.decodeIfPresent([ItemFilter].self, forKey: .anyOf)
    }
}

/// ⌘K 快速切换候选项。
public struct QuickSwitchItem: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case folder
        case tag
    }

    public var kind: Kind
    public var id: String
    public var name: String

    public init(kind: Kind, id: String, name: String) {
        self.kind = kind
        self.id = id
        self.name = name
    }
}

/// 搜索数据层：关键词三路合并、OKLab 颜色距离、基础维组合筛选、快速切换。
public struct SearchService {
    public let store: LibraryStore
    public let index: IndexStore
    /// 标签 → 自身 + 全部后代。nil = 不展开（旧调用点/无层级库的行为）。
    /// 用闭包注入而不是直接依赖 TagGroupService：筛选层不读 `tags.json`，也不引入循环依赖。
    public var tagExpander: ((String) -> [String])?

    public init(store: LibraryStore, index: IndexStore, tagExpander: ((String) -> [String])? = nil) {
        self.store = store
        self.index = index
        self.tagExpander = tagExpander
    }

    /// 关键词：FTS5 ∪ 拼音 ∪ name LIKE 三路合并去重（通路间 OR；FTS 内部 AND）。
    /// 非法 MATCH 表达式只降级 FTS 通路，不阻断搜索。
    public func searchKeywords(_ query: String, includeDeleted: Bool = false) throws -> [String]
    {
        guard !query.isEmpty else { return [] }
        var collected: [String] = []
        do {
            collected.append(contentsOf: try index.searchFTS(query))
        } catch let error as LibraryError {
            if case .badQuery = error {
                // 用户输入不是合法 FTS 表达式：保留拼音/名称两路。
            } else {
                throw error
            }
        }
        collected.append(contentsOf: try index.searchPinyin(query))
        collected.append(contentsOf: try index.searchNameLike(query))
        // 标签也要能搜：FTS 只覆盖名称/注释/链接，不查标签库就等于搜不到标签。
        collected.append(contentsOf: try index.idsWithTag(containing: query))

        var seen = Set<String>()
        var deduped = collected.filter { seen.insert($0).inserted }
        if !includeDeleted {
            let active = try index.activeIDs()
            deduped = deduped.filter { active.contains($0) }
        }
        return deduped
    }

    /// 与 palette10 的 OKLab 距离匹配，按距离升序；`threshold` 可调。
    /// 按颜色找图：只算「调色板里确有这个色、且占比 ≥ minShare」的素材，
    /// 并按该色占比降序返回——用户点紫色，最紫的应该排最前。
    public func searchByColor(
        hex: String, threshold: Double = ItemFilter.defaultColorThreshold,
        minShare: Double = ItemFilter.defaultColorMinShare, includeDeleted: Bool = false
    ) throws -> [ColorMatch] {
        let target = try Self.okLab(hex: hex)
        let active = includeDeleted ? nil : try index.activeIDs()

        var matches: [ColorMatch] = []
        for (id, json) in try index.palettes() {
            if let active, !active.contains(id) { continue }
            guard
                let best = Self.bestPaletteMatch(
                    json: json, target: target, threshold: threshold, minShare: minShare)
            else { continue }
            matches.append(ColorMatch(id: id, distance: best.distance, share: best.share))
        }
        matches.sort {
            if $0.share != $1.share { return $0.share > $1.share }
            if $0.distance != $1.distance { return $0.distance < $1.distance }
            return $0.id < $1.id
        }
        return matches
    }

    /// hex → OKLab：颜色筛与 `searchByColor` 共用这一处转换，口径不会漂移。
    static func okLab(hex: String) throws -> OKLab {
        guard let rgb = NamedColor.parseHex(hex) else {
            throw SearchError.invalidHex(hex)
        }
        return OKLab(
            r: Double(rgb[0]) / 255, g: Double(rgb[1]) / 255, b: Double(rgb[2]) / 255)
    }

    /// palette JSON 与目标的最近 OKLab 距离；空 palette / 损坏行返回 nil。
    /// 索引可重建：单行 palette 损坏跳过，不阻断颜色筛。
    /// 在调色板里找「像目标色且占比够大」的色块：按占比降序取第一个达标的。
    /// 只比距离不看占比，是「点紫色却出来一堆看不出紫色」的根因。
    static func bestPaletteMatch(
        json: String, target: OKLab, threshold: Double, minShare: Double
    ) -> (share: Double, distance: Double)? {
        let colors = Self.decodePalette(json: json)
        var best: (share: Double, distance: Double)?
        for color in colors {
            guard color.pct >= minShare else { continue }
            let lab = OKLab(
                r: Double(color.rgb[0]) / 255,
                g: Double(color.rgb[1]) / 255,
                b: Double(color.rgb[2]) / 255)
            let d = target.distance(to: lab)
            guard d <= threshold else { continue }
            if let current = best {
                if color.pct > current.share
                    || (color.pct == current.share && d < current.distance)
                {
                    best = (color.pct, d)
                }
            } else {
                best = (color.pct, d)
            }
        }
        return best
    }

    static func decodePalette(json: String) -> [NamedColor] {
        guard let data = json.data(using: .utf8),
            let colors = try? JSONDecoder().decode([NamedColor].self, from: data)
        else { return [] }
        return colors
    }

    static func bestPaletteDistance(json: String, target: OKLab) -> Double? {
        guard let data = json.data(using: .utf8) else { return nil }
        let colors: [NamedColor]
        do {
            colors = try JSONDecoder().decode([NamedColor].self, from: data)
        } catch {
            // 索引可重建：单行 palette 损坏就跳过该行，不阻断整个颜色筛（不向上传播）。
            return nil
        }
        var best = Double.greatestFiniteMagnitude
        for color in colors {
            let lab = OKLab(
                r: Double(color.rgb[0]) / 255,
                g: Double(color.rgb[1]) / 255,
                b: Double(color.rgb[2]) / 255)
            let d = target.distance(to: lab)
            if d < best { best = d }
        }
        return best == .greatestFiniteMagnitude ? nil : best
    }

    /// 文件夹子树展开：输入文件夹 ID（含自身）→ 自身 + 全部后代的 ID 集合。
    /// 筛选/浏览选中父文件夹时按子树口径命中（直接归属只是子集）。
    public func descendantFolderIDs(_ folderIDs: [String]) throws -> Set<String> {
        guard !folderIDs.isEmpty else { return [] }
        var children: [String: [String]] = [:]
        for record in try store.readFolderRecords() {
            children[record.id] = record.children
        }
        var result: Set<String> = []
        var queue = folderIDs
        while let current = queue.popLast() {
            guard result.insert(current).inserted else { continue }
            queue.append(contentsOf: children[current] ?? [])
        }
        return result
    }

    /// 基础维 + 形状/颜色/注释/链接/排除维组合筛选，维度间 AND；先包含后排除。
    /// folderIDs 按子树展开（含后代归属）。
    public func filter(_ f: ItemFilter) throws -> [String] {
        var ids = try filterCore(f)
        if let groups = f.anyOf, !groups.isEmpty {
            var union: Set<String> = []
            for var group in groups {
                group.anyOf = nil
                union.formUnion(try filterCore(group))
            }
            ids.formIntersection(union)
        }
        return ids.sorted()
    }

    /// 不含嵌套组的基础筛选；`filter` 在其结果上再与「任一组命中」求交。
    private func filterCore(_ f: ItemFilter) throws -> Set<String> {
        var rows = try index.allItems()
        if !f.includeDeleted {
            rows = rows.filter { !$0.isDeleted }
        }
        if let exts = f.exts {
            rows = rows.filter { exts.contains($0.ext.lowercased()) }
        }
        if let min = f.minWidth { rows = rows.filter { $0.width >= min } }
        if let max = f.maxWidth { rows = rows.filter { $0.width <= max } }
        if let min = f.minHeight { rows = rows.filter { $0.height >= min } }
        if let max = f.maxHeight { rows = rows.filter { $0.height <= max } }
        if f.minAspectRatio != nil || f.maxAspectRatio != nil {
            rows = rows.filter { row in
                guard row.width > 0, row.height > 0 else { return false }
                let ar = Double(row.width) / Double(row.height)
                if let min = f.minAspectRatio, ar < min { return false }
                if let max = f.maxAspectRatio, ar > max { return false }
                return true
            }
        }
        if !f.shapes.isEmpty {
            rows = rows.filter { row in
                guard let shape = AspectShape.shape(width: row.width, height: row.height)
                else { return false }
                return f.shapes.contains(shape)
            }
        }
        if let min = f.minStar {
            rows = rows.filter { if let star = $0.star { return star >= min }; return false }
        }
        if let max = f.maxStar {
            rows = rows.filter { if let star = $0.star { return star <= max }; return false }
        }
        if let from = f.createdFrom { rows = rows.filter { $0.btime >= from } }
        if let to = f.createdTo { rows = rows.filter { $0.btime <= to } }
        if let from = f.modifiedFrom { rows = rows.filter { $0.mtime >= from } }
        if let to = f.modifiedTo { rows = rows.filter { $0.mtime <= to } }
        if let min = f.minSize { rows = rows.filter { $0.size >= min } }
        if let max = f.maxSize { rows = rows.filter { $0.size <= max } }

        var idSet = Set(rows.map(\.id))
        if let tagsAll = f.tagsAll, !tagsAll.isEmpty {
            idSet.formIntersection(try idsTagged(with: tagsAll, mode: .all, in: f))
        }
        if let tagsAny = f.tagsAny, !tagsAny.isEmpty {
            idSet.formIntersection(try idsTagged(with: tagsAny, mode: .any, in: f))
        }
        if let folders = f.folderIDs, !folders.isEmpty {
            let subtree = try descendantFolderIDs(folders)
            idSet.formIntersection(try index.idsInFolders(Array(subtree)))
        }
        if let needle = Self.nonEmpty(f.annotationContains) {
            idSet.formIntersection(try index.idsWithAnnotation(containing: needle))
        }
        if let needle = Self.nonEmpty(f.urlContains) {
            idSet.formIntersection(try index.idsWithURL(containing: needle))
        }
        // 颜色维最贵（逐行解码 palette），放在包含维之后：候选集已缩小，只需解码其中的行。
        if let hex = Self.nonEmpty(f.colorHex), !idSet.isEmpty {
            idSet.formIntersection(
                try idsMatchingColor(hex: hex, threshold: f.colorThreshold, among: idSet))
        }

        let excludedExts = Self.normalizedSet(f.excludeExts)
        if !excludedExts.isEmpty {
            idSet.subtract(
                rows.lazy.filter { excludedExts.contains($0.ext.lowercased()) }.map(\.id))
        }
        let excludedTags = Self.nonEmpty(f.excludeTags)
        if !excludedTags.isEmpty {
            idSet.subtract(try index.idsByTags(Array(excludedTags), mode: .any))
        }
        return idSet
    }

    /// 标签维：每个标签先按「自身 + 全部后代」求并集，再按 mode 组合各标签的并集。
    /// 不能把展开结果整串丢给 `idsByTags(.all)`——那会要求同一祖先下的每个后代都同时存在。
    private func idsTagged(
        with tags: [String], mode: IndexStore.TagMatchMode, in f: ItemFilter
    ) throws -> Set<String> {
        guard f.includeTagDescendants, let expander = tagExpander else {
            return try index.idsByTags(tags, mode: mode)
        }
        var result: Set<String>?
        for tag in tags {
            let hits = try index.idsByTags(
                Self.deduped(expander(tag), fallback: tag), mode: .any)
            switch mode {
            case .all: result = result.map { $0.intersection(hits) } ?? hits
            case .any: result = (result ?? []).union(hits)
            }
        }
        return result ?? []
    }

    /// 展开结果去重；退化的 expander（连自身都没返回）按「只命中自身」兜底，避免静默筛空。
    static func deduped(_ names: [String], fallback: String) -> [String] {
        var seen: Set<String> = []
        let kept = names.filter { !$0.isEmpty && seen.insert($0).inserted }
        return kept.isEmpty ? [fallback] : kept
    }

    /// 颜色维：单趟扫 palette 列，每行最多解码一次，且只在候选集内解码。
    private func idsMatchingColor(
        hex: String, threshold: Double, among candidates: Set<String>
    ) throws -> Set<String> {
        let target = try Self.okLab(hex: hex)
        var hits: Set<String> = []
        for (id, json) in try index.palettes() where candidates.contains(id) {
            guard
                Self.bestPaletteMatch(
                    json: json, target: target, threshold: threshold,
                    minShare: ItemFilter.defaultColorMinShare) != nil
            else { continue }
            hits.insert(id)
        }
        return hits
    }

    /// 输入框空白视为未填：空串不能变成「必须包含空串」的通过条件。
    static func nonEmpty(_ value: String?) -> String? {
        guard
            let text = value?.trimmingCharacters(in: .whitespacesAndNewlines),
            !text.isEmpty
        else { return nil }
        return text
    }

    static func nonEmpty(_ values: Set<String>) -> Set<String> {
        Set(values.compactMap { nonEmpty($0) })
    }

    static func normalizedSet(_ values: Set<String>) -> Set<String> {
        Set(values.compactMap { nonEmpty($0)?.lowercased() })
    }

    /// ⌘K：文件夹 + 标签按名称/拼音直达（文件夹在前，各自保持稳定顺序）。
    public func quickSwitch(query: String) throws -> [QuickSwitchItem] {
        guard !query.isEmpty else { return [] }
        var out: [QuickSwitchItem] = []
        for folder in try store.readFolderRecords()
        where Self.nameMatches(folder.name, query: query) {
            out.append(QuickSwitchItem(kind: .folder, id: folder.id, name: folder.name))
        }
        for tag in try index.allTags() where Self.nameMatches(tag, query: query) {
            out.append(QuickSwitchItem(kind: .tag, id: tag, name: tag))
        }
        return out
    }

    /// 名称子串（大小写不敏感）∪ 拼音全拼/首字母命中。
    static func nameMatches(_ name: String, query: String) -> Bool {
        let q = query.lowercased()
        if name.lowercased().contains(q) { return true }
        let (full, initials) = Pinyin.normalize(name)
        if full.contains(q) || initials.contains(q) { return true }
        let (qFull, qInitials) = Pinyin.normalize(query)
        if !qFull.isEmpty, full.contains(qFull) || initials.contains(qFull) { return true }
        // 查询侧首字母模式只对非 ASCII 查询启用：拉丁查询会退化成单字母误伤全库。
        if qInitials.count > 1, query.contains(where: { !$0.isASCII }),
            full.contains(qInitials) || initials.contains(qInitials) {
            return true
        }
        return false
    }
}
