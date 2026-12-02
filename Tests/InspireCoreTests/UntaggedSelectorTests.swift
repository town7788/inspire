import Foundation
import TestKit

@testable import InspireCore

// MARK: - v0.1.3 S2：未打标选择

struct UntaggedSelectorTests {
    private func item(id: String, btime: Int64, isDeleted: Bool = false) -> ItemMetadata {
        ItemMetadata(
            id: id, name: "\(id).png", size: 1, btime: btime, mtime: btime, ext: "png",
            isDeleted: isDeleted)
    }

    /// status = nil → inspire 存在但 ai 为 nil（历史数据/未打标）。
    private func inspire(_ id: String, _ state: AIStatus?) -> InspireMeta {
        InspireMeta(
            sha256: "sha-\(id)",
            ai: state.map { AIAnalysis(backend: "mock", status: $0) })
    }

    /// 未打标（无 inspire / 无 ai / pending）按 btime 升序返回，done 混在里面也不影响。
    func testUntaggedIdsAreSortedByBtimeAscending() {
        let items = [
            item(id: "c", btime: 300),
            item(id: "a", btime: 100),
            item(id: "done", btime: 50),
            item(id: "b", btime: 200),
        ]
        let inspire: [String: InspireMeta] = [
            "done": inspire("done", .done),
            "b": inspire("b", .pending),
        ]

        let ids = UntaggedSelector.untaggedIDs(items: items, inspire: inspire)

        expectEqual(ids, ["a", "b", "c"], "no-inspire/no-ai/pending 都算未打标，按 btime 升序")
    }

    /// 已 done 的素材跳过（不参与补打）。
    func testDoneItemsAreSkipped() {
        let items = [item(id: "x", btime: 10), item(id: "y", btime: 20)]
        let inspire: [String: InspireMeta] = [
            "x": inspire("x", .done),
            "y": inspire("y", .done),
        ]

        expectEqual(
            UntaggedSelector.untaggedIDs(items: items, inspire: inspire), [],
            "done 已打标，必须跳过")
    }

    /// 回收站（isDeleted）即便未打标也排除。
    func testDeletedItemsAreExcluded() {
        let items = [
            item(id: "live", btime: 10),
            item(id: "trash", btime: 5, isDeleted: true),
        ]

        let ids = UntaggedSelector.untaggedIDs(items: items, inspire: [:])

        expectEqual(ids, ["live"], "回收站素材不补打")
    }

    /// failed / skipped 都算未打标（这次没拿到可用标签，要重试）。
    func testFailedAndSkippedCountAsUntagged() {
        let items = [
            item(id: "f", btime: 1), item(id: "s", btime: 2), item(id: "r", btime: 3),
        ]
        let inspire: [String: InspireMeta] = [
            "f": inspire("f", .failed),
            "s": inspire("s", .skipped),
            "r": inspire("r", .running),
        ]

        let ids = UntaggedSelector.untaggedIDs(items: items, inspire: inspire)

        expectEqual(ids, ["f", "s", "r"], "failed/skipped/running 都要补打")
    }

    /// 空库返回空（不崩、不给默认值）。
    func testEmptyInputReturnsEmpty() {
        expectEqual(
            UntaggedSelector.untaggedIDs(items: [], inspire: [:]), [],
            "空输入返回空")
    }
}
