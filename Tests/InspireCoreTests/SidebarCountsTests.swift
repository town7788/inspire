import Foundation
import InspireCore
import TestKit

/// spec S1.1：侧栏计数（全库口径 + 子树递归）与「最近使用」数据源。
final class SidebarCountsTests {
    private func makeItem(
        id: String, folders: [String] = [], tags: [String] = [], isDeleted: Bool = false,
        mtime: Int64 = 0
    ) -> ItemMetadata {
        ItemMetadata(
            id: id, name: id, size: 1, btime: mtime, mtime: mtime, ext: "png",
            tags: tags, folders: folders, isDeleted: isDeleted)
    }

    func testCountsSplitSmartViewsAndIgnoreDeleted() throws {
        let items = [
            makeItem(id: "a", folders: ["F1"], tags: ["t"]),
            makeItem(id: "b"),
            makeItem(id: "c", tags: ["t"]),
            makeItem(id: "d", folders: ["F1"]),
            makeItem(id: "e", isDeleted: true),
        ]
        let counts = SidebarCounts.compute(
            items: items, folders: [FolderRecord(id: "F1", name: "文件夹一")])

        expectEqual(counts[SidebarCounts.allKey], 4)
        expectEqual(counts[SidebarCounts.uncategorizedKey], 2)
        expectEqual(counts[SidebarCounts.untaggedKey], 2)
        expectEqual(counts[SidebarCounts.trashKey], 1)
        expectEqual(counts[SidebarCounts.recentKey], 4)
    }

    func testFolderCountIncludesDescendantsButNotDeleted() throws {
        let folders = [
            FolderRecord(id: "root", name: "根", children: ["mid"]),
            FolderRecord(id: "mid", name: "中", children: ["leaf"]),
            FolderRecord(id: "leaf", name: "叶"),
        ]
        let items = [
            makeItem(id: "a", folders: ["leaf"]),
            makeItem(id: "b", folders: ["mid"]),
            makeItem(id: "c", folders: ["root"]),
            makeItem(id: "d", folders: ["leaf"], isDeleted: true),
        ]
        let counts = SidebarCounts.compute(items: items, folders: folders)

        expectEqual(counts["leaf"], 1)
        expectEqual(counts["mid"], 2)
        expectEqual(counts["root"], 3)
    }

    func testEmptyFolderCountsAsZeroInsteadOfMissing() throws {
        let counts = SidebarCounts.compute(
            items: [], folders: [FolderRecord(id: "empty", name: "空")])
        expectEqual(counts["empty"], 0)
        expectEqual(counts[SidebarCounts.allKey], 0)
    }

    /// 坏库（A⊂B⊂A）只能保证「终止且不重复计」，具体子树归属由断环点决定。
    func testCyclicFolderTreeTerminatesWithoutDoubleCounting() throws {
        let folders = [
            FolderRecord(id: "x", name: "x", children: ["y"]),
            FolderRecord(id: "y", name: "y", children: ["x"]),
        ]
        let counts = SidebarCounts.compute(
            items: [makeItem(id: "a", folders: ["x"])], folders: folders)

        expectEqual(counts["x"], 1)
        expect((counts["y"] ?? 0) <= 1)
    }

    func testRecentViewCapsAtLimitAndSortsByMtimeDescending() throws {
        var items: [ItemMetadata] = []
        for i in 0..<(SidebarCounts.recentLimit + 5) {
            items.append(makeItem(id: "id\(i)", mtime: Int64(i)))
        }
        items.append(makeItem(id: "deleted", isDeleted: true, mtime: Int64.max))

        let counts = SidebarCounts.compute(items: items, folders: [])
        expectEqual(counts[SidebarCounts.recentKey], SidebarCounts.recentLimit)

        let recent = SidebarCounts.recentItems(items)
        expectEqual(recent.count, SidebarCounts.recentLimit)
        expectEqual(recent.first?.id, "id\(SidebarCounts.recentLimit + 4)")
        expectFalse(recent.contains { $0.isDeleted })
    }

    func testTagCountsSkipsDeletedAndSortsByUsage() throws {
        let items = [
            makeItem(id: "a", tags: ["字体", "海报"]),
            makeItem(id: "b", tags: ["字体"]),
            makeItem(id: "c", tags: ["字体", ""]),
            makeItem(id: "d", tags: ["滤镜"], isDeleted: true),
        ]
        let counts = SidebarCounts.tagCounts(items: items)
        expectEqual(counts.count, 2, "deleted items and empty tags must be ignored")
        expectEqual(counts[0].tag, "字体")
        expectEqual(counts[0].count, 3)
        expectEqual(counts[1].tag, "海报")
        expectEqual(counts[1].count, 1)
    }
}
