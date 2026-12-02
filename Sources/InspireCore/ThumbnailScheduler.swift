import Foundation

// MARK: - 探针（S2.3 测试断言）

/// 管线探针：滚动路径零同步 IO / 解码并发上限 / 解码次数，供 headless 断言。
public final class ThumbnailProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var _ioCount = 0
    private var _decodeCount = 0
    private var _activeDecodes = 0
    private var _maxActiveDecodes = 0

    public init() {}

    /// `load` 被调用次数（= 后台解码 IO 次数；`cached()` 永不增加）。
    public var ioCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _ioCount
    }

    public var decodeCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _decodeCount
    }

    public var maxActiveDecodes: Int {
        lock.lock()
        defer { lock.unlock() }
        return _maxActiveDecodes
    }

    public func noteIO() {
        lock.lock()
        _ioCount += 1
        lock.unlock()
    }

    public func noteStart() {
        lock.lock()
        _activeDecodes += 1
        _decodeCount += 1
        _maxActiveDecodes = max(_maxActiveDecodes, _activeDecodes)
        lock.unlock()
    }

    public func noteEnd() {
        lock.lock()
        _activeDecodes -= 1
        lock.unlock()
    }

    public func reset() {
        lock.lock()
        _ioCount = 0
        _decodeCount = 0
        _activeDecodes = 0
        _maxActiveDecodes = 0
        lock.unlock()
    }
}

// MARK: - ThumbnailScheduler（S2.3）

/// 缩略图调度管线：可视区预取、离屏取消、解码并发上限 2、滚动路径零同步 IO。
/// - `cached()` 只查内存缓存，绝不触盘（滚动路径唯一查询入口）。
/// - 解码 IO（`load`）只发生在并发上限 2 的后台队列里；入队后离屏取消的请求
///   在开跑前跳过 IO（`beginWork` 无兴趣即跳过）。
/// - 载荷 `Image: AnyObject & Sendable`：App 层用 NSImage，测试用合成载荷。
/// 跨线程共享经锁保护的 registry + `@unchecked Sendable`（无可变裸共享状态）。
public final class ThumbnailScheduler<Image: AnyObject & Sendable>: @unchecked Sendable {
    public static var decodeConcurrencyLimit: Int { 2 }

    public let probe = ThumbnailProbe()

    private let cache = NSCache<NSString, Image>()
    private let decodeQueue: OperationQueue
    private let registry = Registry()
    private let costOf: (Image) -> Int

    public init(cost: @escaping (Image) -> Int = { _ in 0 }) {
        self.costOf = cost
        cache.totalCostLimit = 200 * 1024 * 1024
        cache.countLimit = 4096
        decodeQueue = OperationQueue()
        decodeQueue.name = "inspire.thumbnail"
        decodeQueue.maxConcurrentOperationCount = Self.decodeConcurrencyLimit
        decodeQueue.qualityOfService = .userInitiated
    }

    /// 同步内存缓存查询：滚动路径唯一入口，禁止触发磁盘 IO。
    public func cached(id: String) -> Image? {
        cache.object(forKey: id as NSString)
    }

    /// 请求解码并回调（主线程交付）。缓存命中同步回调。
    public func request(
        id: String,
        load: @escaping @Sendable (String) -> Image?,
        completion: @escaping (Image?) -> Void
    ) {
        if let hit = cached(id: id) {
            completion(hit)
            return
        }
        if registry.addObserver(completion, for: id) == .enqueue {
            enqueue(id: id, load: load)
        }
    }

    /// 可视区预取：无回调，只把结果灌进缓存。
    public func prefetch(ids: [String], load: @escaping @Sendable (String) -> Image?) {
        for id in ids where cached(id: id) == nil {
            if registry.addPrefetch(for: id) == .enqueue {
                enqueue(id: id, load: load)
            }
        }
    }

    /// 离屏/失效取消：丢弃该 id 全部待发回调与预取兴趣；
    /// 已入队未开跑的解码在 `beginWork` 时跳过 IO。
    public func cancel(id: String) {
        registry.cancel(id: id)
    }

    public func invalidate(id: String) {
        cache.removeObject(forKey: id as NSString)
        registry.cancel(id: id)
    }

    public func invalidateAll() {
        cache.removeAllObjects()
        registry.cancelAll()
    }

    private func enqueue(id: String, load: @escaping @Sendable (String) -> Image?) {
        let registry = self.registry
        let probe = self.probe
        decodeQueue.addOperation { [weak self] in
            // 无任何兴趣（回调/预取皆空，离屏已取消）→ 跳过 IO，释放 inflight。
            guard registry.beginWork(id: id) else { return }
            probe.noteStart()
            defer { probe.noteEnd() }
            probe.noteIO()
            let image = load(id)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                // 缓存写入与 inflight 释放同在主线程交接，消除重复入队窗口。
                if let image {
                    let cost = self.costOf(image)
                    self.cache.setObject(image, forKey: id as NSString, cost: cost)
                }
                for cb in registry.finishWork(id: id) { cb(image) }
            }
        }
    }

    // MARK: 兴趣注册表（锁保护，主线程与解码队列共用）

    private final class Registry: @unchecked Sendable {
        enum EnqueueResult {
            case enqueue
            case wait
        }

        private let lock = NSLock()
        private var observers: [String: [UUID: (Image?) -> Void]] = [:]
        private var prefetchIDs: Set<String> = []
        private var inflight: Set<String> = []

        func addObserver(_ cb: @escaping (Image?) -> Void, for id: String) -> EnqueueResult {
            lock.lock()
            defer { lock.unlock() }
            observers[id, default: [:]][UUID()] = cb
            return inflight.insert(id).inserted ? .enqueue : .wait
        }

        func addPrefetch(for id: String) -> EnqueueResult {
            lock.lock()
            defer { lock.unlock() }
            prefetchIDs.insert(id)
            return inflight.insert(id).inserted ? .enqueue : .wait
        }

        func cancel(id: String) {
            lock.lock()
            defer { lock.unlock() }
            observers[id] = nil
            prefetchIDs.remove(id)
        }

        func cancelAll() {
            lock.lock()
            defer { lock.unlock() }
            observers = [:]
            prefetchIDs = []
            inflight = []
        }

        /// 解码开始：还被关心（有回调或预取）→ true 继续；否则跳过并释放 inflight。
        func beginWork(id: String) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            let interested = !(observers[id]?.isEmpty ?? true) || prefetchIDs.contains(id)
            if !interested {
                inflight.remove(id)
            }
            return interested
        }

        /// 解码结束：释放 inflight 并取出待发回调（与 request 同锁原子交接）。
        func finishWork(id: String) -> [(Image?) -> Void] {
            lock.lock()
            defer { lock.unlock() }
            inflight.remove(id)
            prefetchIDs.remove(id)
            let cbs = observers[id] ?? [:]
            observers[id] = nil
            return Array(cbs.values)
        }
    }
}
