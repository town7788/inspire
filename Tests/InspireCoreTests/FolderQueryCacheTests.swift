import Foundation
import TestKit

@testable import InspireCore

/// T4 菜单校验缓存（消 M3 残余 m6）：同版本命中、数据版本/文件夹变更失效。
final class FolderQueryCacheTests {
    func testSameFolderAndVersionReusesCachedIDs() throws {
        let cache = FolderQueryCache()
        var computes = 0
        let compute: () -> [String] = {
            computes += 1
            return ["id1", "id2"]
        }
        let first = cache.ids(for: "F1", version: 7, compute: compute)
        let second = cache.ids(for: "F1", version: 7, compute: compute)
        expectEqual(first, ["id1", "id2"])
        expectEqual(second, ["id1", "id2"])
        expectEqual(computes, 1, "same folder+version must hit cache")
    }

    func testVersionBumpRecomputes() throws {
        let cache = FolderQueryCache()
        var computes = 0
        let compute: () -> [String] = {
            computes += 1
            return ["v\(computes)"]
        }
        _ = cache.ids(for: "F1", version: 1, compute: compute)
        let afterBump = cache.ids(for: "F1", version: 2, compute: compute)
        expectEqual(computes, 2, "data change (version++) invalidates")
        expectEqual(afterBump, ["v2"])
    }

    func testDifferentFolderRecomputes() throws {
        let cache = FolderQueryCache()
        var computes = 0
        let compute: () -> [String] = {
            computes += 1
            return ["f\(computes)"]
        }
        _ = cache.ids(for: "F1", version: 1, compute: compute)
        _ = cache.ids(for: "F2", version: 1, compute: compute)
        expectEqual(computes, 2, "folder switch invalidates")
    }

    func testInvalidateForcesRecompute() throws {
        let cache = FolderQueryCache()
        var computes = 0
        let compute: () -> [String] = {
            computes += 1
            return ["x"]
        }
        _ = cache.ids(for: "F1", version: 1, compute: compute)
        cache.invalidate()
        _ = cache.ids(for: "F1", version: 1, compute: compute)
        expectEqual(computes, 2, "explicit invalidate drops entry")
    }
}
