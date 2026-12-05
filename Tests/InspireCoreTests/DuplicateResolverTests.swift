import Foundation
import InspireCore
import TestKit

/// v0.3.5 重复合并三态：角色校验 + 合并计划（只读）+ 落库顺序。
final class DuplicateResolverTests {
    private func meta(
        _ id: String, tags: [String] = [], star: Int? = nil, annotation: String = ""
    ) -> ItemMetadata {
        ItemMetadata(
            id: id, name: id, size: 1, btime: 0, mtime: 0, ext: "png",
            tags: tags, annotation: annotation, star: star)
    }

    func testValidateRequiresExactlyOneKing() throws {
        let group = ["a", "b", "c"]
        try DuplicateResolver.validate(group: group, roles: ["a": .king, "b": .alternate])
        do {
            try DuplicateResolver.validate(group: group, roles: ["a": .alternate])
            fail("expected missingKing")
        } catch DuplicateResolveError.missingKing {
        }
        do {
            try DuplicateResolver.validate(group: group, roles: ["a": .king, "b": .king])
            fail("expected multipleKings")
        } catch DuplicateResolveError.multipleKings(let ids) {
            expectEqual(ids.sorted(), ["a", "b"])
        }
        do {
            try DuplicateResolver.validate(group: group, roles: ["a": .king, "z": .alternate])
            fail("expected unknownMember")
        } catch DuplicateResolveError.unknownMember(let id) {
            expectEqual(id, "z")
        }
    }

    func testPlanMergesTagsAndKeepsHighestStar() throws {
        let metas = [
            "king": meta("king", tags: ["海报"], star: 2),
            "b": meta("b", tags: ["海报", "红色"], star: 5),
            "c": meta("c", tags: ["排版"], star: nil),
        ]
        let plan = try DuplicateResolver.plan(
            group: ["king", "b", "c"], roles: ["king": .king, "b": .alternate, "c": .alternate],
            read: { metas[$0] })
        expectEqual(plan.king, "king")
        expectEqual(plan.removals, ["b", "c"])
        expectEqual(plan.tagsToAdd, ["排版", "红色"])
        expectEqual(plan.star, 5)
        expect(plan.conflicts.isEmpty)
    }

    func testPlanInheritsAnnotationOnlyWhenKingEmptyAndReportsConflicts() throws {
        let empty = [
            "king": meta("king"),
            "b": meta("b", annotation: "备用说明"),
        ]
        let inherited = try DuplicateResolver.plan(
            group: ["king", "b"], roles: ["king": .king, "b": .alternate],
            read: { empty[$0] })
        expectEqual(inherited.annotation, "备用说明")

        let conflict = [
            "king": meta("king", annotation: "主说明"),
            "b": meta("b", annotation: "另一份说明"),
        ]
        let reported = try DuplicateResolver.plan(
            group: ["king", "b"], roles: ["king": .king, "b": .alternate],
            read: { conflict[$0] })
        expectEqual(reported.annotation, nil, "king 已有备注时不覆盖")
        expectEqual(reported.conflicts, ["b"])
    }

    func testIgnoredMembersAreNeitherMergedNorRemoved() throws {
        let metas = [
            "king": meta("king"),
            "b": meta("b", tags: ["不该并入"]),
            "c": meta("c", tags: ["应当并入"]),
        ]
        let plan = try DuplicateResolver.plan(
            group: ["king", "b", "c"], roles: ["king": .king, "b": .ignored, "c": .alternate],
            read: { metas[$0] })
        expectEqual(plan.removals, ["c"])
        expectEqual(plan.tagsToAdd, ["应当并入"])
    }
}
