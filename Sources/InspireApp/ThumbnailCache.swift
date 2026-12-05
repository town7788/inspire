import AppKit
import Foundation
import InspireCore

/// 异步缩略图：调度走核心 `ThumbnailScheduler`（预取/取消/并发上限 2/零同步 IO），
/// 本层只做 NSImage 载荷与 LibraryStore 路径解码。滚动路径只读内存缓存。
@MainActor
final class ThumbnailCache {
    static let shared = ThumbnailCache()

    private let scheduler = ThumbnailScheduler<ImageBox> { box in
        Int(box.image.size.width * box.image.size.height * 4)
    }

    private init() {}

    /// 同步取缓存；禁止在滚动路径触发磁盘 IO。
    func cached(id: String) -> NSImage? {
        scheduler.cached(id: id)?.image
    }

    func request(id: String, store: LibraryStore, completion: @escaping (NSImage?) -> Void) {
        let ref = LibraryStoreRef(store)
        scheduler.request(
            id: id,
            load: { Self.decode(id: $0, store: ref).map(ImageBox.init) },
            completion: { box in completion(box?.image) })
    }

    /// 可视区预取：无回调，只灌缓存。
    func prefetch(ids: [String], store: LibraryStore) {
        guard !ids.isEmpty else { return }
        let ref = LibraryStoreRef(store)
        scheduler.prefetch(ids: ids) { Self.decode(id: $0, store: ref).map(ImageBox.init) }
    }

    /// 离屏取消：丢弃待发回调；未开跑的解码跳过 IO。
    func cancel(id: String) {
        scheduler.cancel(id: id)
    }

    func invalidate(id: String) {
        scheduler.invalidate(id: id)
    }

    func invalidateAll() {
        scheduler.invalidateAll()
    }

    /// 路径解析 + 解码：只在 scheduler 后台队列执行（滚动路径零同步 IO）。
    private nonisolated static func decode(id: String, store ref: LibraryStoreRef) -> NSImage? {
        let store = ref.store
        if let thumb = try? store.thumbnailFileURL(id: id),
            FileManager.default.fileExists(atPath: thumb.path),
            let img = NSImage(contentsOf: thumb)
        {
            return img
        }
        if let orig = try? store.originalFileURL(id: id),
            let img = NSImage(contentsOf: orig)
        {
            return img
        }
        return nil
    }

    /// 详情/预览：按需读原图（非滚动路径）。
    nonisolated static func loadOriginal(id: String, store: LibraryStore) -> NSImage? {
        guard let url = try? store.originalFileURL(id: id) else { return nil }
        return NSImage(contentsOf: url)
    }
}
