import Foundation

/// 重复组合并（v0.3.5）：三态判定 + 删除前把标签/评分并到保留项。
///
/// 背景：扫描只能给出「这几张长得像」，不能替用户决定「留哪张、哪张是真重复」。
/// 竞品（Hydrus）的做法是给每个成员一个角色，再把要删那几张的元数据并进保留项，
/// 避免「删了重复图，标签也跟着丢了」。
public enum DuplicateRole: String, Codable, Sendable, CaseIterable {
    /// 保留项（每组恰好一个）。
    case king
    /// 真重复，可删除；元数据并入 king。
    case alternate
    /// 误报：既不留也不删，只是不再打扰。
    case ignored
}

public enum DuplicateResolveError: Error, Equatable, CustomStringConvertible {
    case emptyGroup
    case unknownMember(String)
    case missingKing
    case multipleKings([String])

    public var description: String {
        switch self {
        case .emptyGroup: "重复组为空"
        case .unknownMember(let id): "成员不在该组内: \(id)"
        case .missingKing: "必须先指定保留项"
        case .multipleKings(let ids): "只能有一个保留项，实际: \(ids.joined(separator: ","))"
        }
    }
}

/// 合并报告：删除前给用户看的「会发生什么」。
public struct DuplicateMergePlan: Equatable, Sendable {
    public var king: String
    /// 将被删除的成员（alternate）。
    public var removals: [String]
    public var tagsToAdd: [String]
    public var star: Int?
    public var annotation: String?
    public var conflicts: [String]
}

public enum DuplicateResolver {
    /// 校验角色分配：每组恰好一个 king，角色只能落在组内成员上。
    public static func validate(group: [String], roles: [String: DuplicateRole]) throws {
        guard !group.isEmpty else { throw DuplicateResolveError.emptyGroup }
        let members = Set(group)
        for id in roles.keys where !members.contains(id) {
            throw DuplicateResolveError.unknownMember(id)
        }
        let kings = group.filter { roles[$0] == .king }
        if kings.isEmpty { throw DuplicateResolveError.missingKing }
        if kings.count > 1 { throw DuplicateResolveError.multipleKings(kings) }
    }

    /// 计算合并计划（只读，不改库）：标签取并集、星级取最高、备注仅在保留项为空时继承。
    /// 冲突（多张都有不同备注）记进 `conflicts`，由 UI 提示，绝不静默覆盖。
    public static func plan(
        group: [String], roles: [String: DuplicateRole],
        read: (String) -> ItemMetadata?
    ) throws -> DuplicateMergePlan {
        try validate(group: group, roles: roles)
        guard let king = group.first(where: { roles[$0] == .king }) else {
            throw DuplicateResolveError.missingKing
        }
        guard let kingMeta = read(king) else {
            throw DuplicateResolveError.unknownMember(king)
        }
        let removals = group.filter { roles[$0] == .alternate }
        var tags = Set(kingMeta.tags)
        var star = kingMeta.star
        var annotation: String = kingMeta.annotation
        var conflicts: [String] = []

        for id in removals {
            guard let meta = read(id) else { continue }
            tags.formUnion(meta.tags)
            if let candidate = meta.star {
                let current = star ?? 0
                if candidate > current { star = candidate }
            }
            let trimmed = meta.annotation.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                let kingText = annotation.trimmingCharacters(in: .whitespacesAndNewlines)
                if kingText.isEmpty {
                    annotation = trimmed
                } else if kingText != trimmed {
                    conflicts.append(id)
                }
            }
        }

        let added = tags.subtracting(kingMeta.tags)
        return DuplicateMergePlan(
            king: king,
            removals: removals,
            tagsToAdd: added.sorted(),
            star: star == kingMeta.star ? nil : star,
            annotation: annotation == kingMeta.annotation ? nil : annotation,
            conflicts: conflicts)
    }

    /// 执行合并：先并元数据，再由调用方删除 `removals`（移动回收站而非彻底删除）。
    /// 顺序不能反——先删再并会丢掉待删项的标签。
    public static func apply(
        _ plan: DuplicateMergePlan, store: LibraryStore, index: IndexStore,
        organize: OrganizeService
    ) throws {
        if !plan.tagsToAdd.isEmpty {
            try organize.addTags(plan.tagsToAdd, to: [plan.king], undoable: true)
        }
        if let star = plan.star {
            try organize.setStar(id: plan.king, star: star, undoable: true)
        }
        if let annotation = plan.annotation {
            try organize.setAnnotation(id: plan.king, annotation: annotation, undoable: true)
        }
        // 索引跟随：OrganizeService 已同步自身写入的部分，这里兜底一次全量行。
        if let meta = try? store.readItemMetadata(id: plan.king),
            let inspire = try? store.readInspireMeta(id: plan.king)
        {
            try index.upsert(meta: meta, inspire: inspire)
        }
    }
}
