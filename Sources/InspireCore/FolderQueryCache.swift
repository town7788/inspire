import Foundation

/// 文件夹成员查询缓存（消 M3 残余 m6）：`validateMenuItem` 的高频文件夹查询
/// 复用上一次结果；以调用方维护的 `version`（数据版本）为失效键——数据变更
/// （导入/整理/刷新）时 version 递增，下一次查询自动重算。
/// 单线程（主线程）使用，不做并发防护。
public final class FolderQueryCache {
    private var cached: (folderID: String, version: Int, ids: [String])?

    public init() {}

    /// 命中且 folderID/version 均未变 → 直接返回；否则 `compute` 重算并记档。
    public func ids(
        for folderID: String, version: Int, compute: () -> [String]
    ) -> [String] {
        if let cached, cached.folderID == folderID, cached.version == version {
            return cached.ids
        }
        let ids = compute()
        cached = (folderID, version, ids)
        return ids
    }

    public func invalidate() {
        cached = nil
    }
}
