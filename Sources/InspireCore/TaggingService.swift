import Foundation

/// 视觉后端抽象（S2.1）：四维结构化分析（物品/风格/节日/字体）。
public protocol AIVisionBackend: Sendable {
    var backendID: String { get }
    /// 批量打标并发度（S2.5）：本地推理 2（ONNX Run 线程安全），API 串行 1。
    var batchConcurrency: Int { get }
    /// 首图前预热（加载模型 session，避免首图加载感知）；默认无操作。
    func warmup() async
    func analyze(imageURL: URL) async throws -> AIAnalysis
}

public extension AIVisionBackend {
    var batchConcurrency: Int { 1 }
    func warmup() async {}
}

// MARK: - MockBackend（测试）

public enum MockBackendError: Error, Equatable {
    case programmed(String)
}

/// 可编程测试后端：按调用序返回/抛错；记录被分析的图片路径。
/// final class + 串行队列（非 actor）：同步 `backendID` 满足协议且不跨 actor 隔离。
public final class MockBackend: AIVisionBackend, @unchecked Sendable {
    public enum Script: Sendable {
        case analysis(AIAnalysis)
        case failure(String)
        /// 模拟 MimoBackend 无 key：抛 notConfigured（合同 S2.1 → skipped(no-backend)）。
        case notConfigured
    }

    private let queue = DispatchQueue(label: "inspire.mock-backend")
    private var script: [Script]
    private var defaultAnalysis: AIAnalysis
    private var _analyzedPaths: [String] = []
    private var _callCount = 0
    private var _warmupCount = 0
    private var _activeCount = 0
    private var _maxActiveCount = 0
    /// 每次 analyze 的人为延迟（并发串行化测试用）。
    private let delaySeconds: Double
    /// 注入并发度（S2.5 合同测试用）；默认 1 = 串行。
    public let batchConcurrency: Int

    public var backendID: String { "mock" }

    public var analyzedPaths: [String] {
        queue.sync { _analyzedPaths }
    }

    public var callCount: Int {
        queue.sync { _callCount }
    }

    public var warmupCount: Int {
        queue.sync { _warmupCount }
    }

    /// analyze 在途峰值并发（S2.5 并发 2 验证）。
    public var maxConcurrentAnalyzes: Int {
        queue.sync { _maxActiveCount }
    }

    public init(
        script: [Script] = [],
        // 默认给一个非空 object：四维全空在 TaggingService 语义是 skipped（S2.1），
        // 「成功返回」的默认替身必须有内容。
        defaultAnalysis: AIAnalysis = AIAnalysis(
            backend: "mock", status: .done,
            objects: [AIObject(label: "mock", confidence: 1)]),
        delaySeconds: Double = 0,
        batchConcurrency: Int = 1
    ) {
        self.script = script
        self.defaultAnalysis = defaultAnalysis
        self.delaySeconds = delaySeconds
        self.batchConcurrency = batchConcurrency
    }

    public func enqueue(_ scripts: Script...) {
        queue.sync { script.append(contentsOf: scripts) }
    }

    public func warmup() async {
        queue.sync { _warmupCount += 1 }
    }

    public func analyze(imageURL: URL) async throws -> AIAnalysis {
        enum Step: Sendable {
            case analysis(AIAnalysis)
            case failure(String)
            case fallback(AIAnalysis)
            case notConfigured
        }
        let step: Step = queue.sync {
            _callCount += 1
            _analyzedPaths.append(imageURL.path)
            _activeCount += 1
            _maxActiveCount = max(_maxActiveCount, _activeCount)
            if script.isEmpty { return .fallback(defaultAnalysis) }
            switch script.removeFirst() {
            case .analysis(let a): return .analysis(a)
            case .failure(let m): return .failure(m)
            case .notConfigured: return .notConfigured
            }
        }
        defer { queue.sync { _activeCount -= 1 } }
        if delaySeconds > 0 {
            try await Task.sleep(nanoseconds: UInt64(delaySeconds * 1_000_000_000))
        }
        switch step {
        case .analysis(let a): return a
        case .failure(let m): throw MockBackendError.programmed(m)
        case .fallback(let a): return a
        case .notConfigured:
            throw MimoBackendError.notConfigured("api key")
        }
    }
}

// MARK: - 进度

public struct TaggingProgress: Equatable, Sendable {
    public var totalCount: Int
    public var doneCount: Int
    public var failedCount: Int
    public var skippedCount: Int

    public init(
        totalCount: Int, doneCount: Int = 0, failedCount: Int = 0, skippedCount: Int = 0
    ) {
        self.totalCount = totalCount
        self.doneCount = doneCount
        self.failedCount = failedCount
        self.skippedCount = skippedCount
    }
}

public enum TaggingError: Error, Equatable, CustomStringConvertible {
    case noBackend
    case itemNotFound(String)
    case persistFailed(String)

    public var description: String {
        switch self {
        case .noBackend: "No vision backend configured"
        case .itemNotFound(let id): "Item not found: \(id)"
        case .persistFailed(let what): "Persist failed: \(what)"
        }
    }
}

// MARK: - TaggingService（S2.3）

/// 串行批量打标：状态机 pending→running→done|failed|skipped；
/// 失败指数退避重试 2 次；断点续跑只处理非 done；rerun(force:) 可重跑已完成。
/// 落库顺序由 AIResultStore 保证：inspire.json.ai → tags 镜像 → index.upsert。
/// 写库段（writeStatus/persist）与 ImportCoordinator.run 共用 StoreWriteGate。
public final class TaggingService: @unchecked Sendable {
    public typealias ProgressHandler = @Sendable (TaggingProgress) -> Void

    public let store: LibraryStore
    public let index: IndexStore
    public let organize: OrganizeService
    /// 生产退避上限（秒）；测试注入更小值以加速。
    public static let productionMaxBackoffSeconds: Double = 30
    public let maxBackoffSeconds: Double
    private let aiStore: AIResultStore
    private let backend: (any AIVisionBackend)?
    private let retryLimit: Int
    private let sleep: @Sendable (Double) async -> Void
    /// 与 ImportCoordinator.run 共用的写段互斥门（分类/AIResultStore 写库）。
    private let writeGate: StoreWriteGate
    /// 并发 enqueue 串行化。
    private let batchGate = BatchGate()
    /// 库关闭取消（M3 残余 m4）：置位后 in-flight 批量在下一项前停止。
    private let cancelLock = NSLock()
    private var isCancelled = false
    /// 首图预热只做一次（S2.5）。
    private let warmupLock = NSLock()
    private var hasWarmedUp = false

    /// 测试注入：默认真实 Task.sleep。
    public init(
        store: LibraryStore,
        index: IndexStore,
        organize: OrganizeService,
        backend: (any AIVisionBackend)?,
        retryLimit: Int = 2,
        maxBackoffSeconds: Double = TaggingService.productionMaxBackoffSeconds,
        sleep: @escaping @Sendable (Double) async -> Void = { seconds in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        },
        writeGate: StoreWriteGate = .shared
    ) {
        self.store = store
        self.index = index
        self.organize = organize
        self.aiStore = AIResultStore(store: store, index: index, organize: organize)
        self.backend = backend
        self.retryLimit = retryLimit
        self.maxBackoffSeconds = maxBackoffSeconds
        self.sleep = sleep
        self.writeGate = writeGate
    }

    /// 指数退避：1s、2s、4s… 封顶 `maxSeconds`（生产默认 30s）。
    public static func backoffDelay(attempt: Int, maxSeconds: Double) -> Double {
        guard attempt > 0 else { return 0 }
        return min(pow(2, Double(attempt - 1)), maxSeconds)
    }

    /// 库关闭（closeLibrary）时调用：in-flight 批量在下一项前停止、不再写库。
    /// 置位后本实例不再接受有效批量（关闭语义，重建服务用新实例）。
    public func cancelAll() {
        cancelLock.lock()
        isCancelled = true
        cancelLock.unlock()
    }

    private var cancelled: Bool {
        cancelLock.lock()
        defer { cancelLock.unlock() }
        return isCancelled
    }

    /// 断点续跑候选：无 ai 记录或 status ≠ done 的素材 ID（保持库内排序）。
    public func resumeCandidates(ids: [String]? = nil) throws -> [String] {
        let all = try ids ?? store.listItemIDs()
        var out: [String] = []
        for id in all where store.itemExists(id: id) {
            let ai = try aiStore.readAI(id: id)
            if ai?.status != .done {
                out.append(id)
            }
        }
        return out
    }

    /// 批量打标。`force`：重跑已完成项；否则跳过 done（记 skipped）。
    /// 返回进度快照。并发调用经 gate 串行化（API 稳妥，S2.3）。
    @discardableResult
    public func enqueue(
        ids: [String],
        force: Bool = false,
        onProgress: ProgressHandler? = nil
    ) async throws -> TaggingProgress {
        await batchGate.enter()
        do {
            let progress = try await runBatch(ids: ids, force: force, onProgress: onProgress)
            await batchGate.exit()
            return progress
        } catch {
            await batchGate.exit()
            throw error
        }
    }

    private func runBatch(
        ids: [String],
        force: Bool,
        onProgress: ProgressHandler?
    ) async throws -> TaggingProgress {
        guard let backend else {
            // 无后端：skipped(no-backend)，不阻塞。id 校验口径与有 backend 分支一致。
            for id in ids {
                if cancelled { break }
                guard store.itemExists(id: id) else { throw TaggingError.itemNotFound(id) }
                do {
                    try writeGate.withLock {
                        try aiStore.writeStatus(
                            id: id, status: .skipped, backend: "none",
                            error: "no-backend")
                    }
                } catch {
                    NSLog("tagging: write skipped status failed for \(id): \(error)")
                }
            }
            let progress = TaggingProgress(
                totalCount: ids.count, skippedCount: ids.count)
            onProgress?(progress)
            return progress
        }

        let workIDs: [String] = try ids.filter { id in
            guard store.itemExists(id: id) else { throw TaggingError.itemNotFound(id) }
            if force { return true }
            let ai = try aiStore.readAI(id: id)
            return ai?.status != .done
        }

        var progress = TaggingProgress(totalCount: ids.count)
        // 被 force/续跑规则跳过的 done 项计入 skipped。
        progress.skippedCount = ids.count - workIDs.count
        onProgress?(progress)

        // 首图前预热 session（S2.5）：每服务一次，失败由后端落日志不影响批量。
        if !workIDs.isEmpty {
            await warmupIfNeeded(backend: backend)
        }

        let box = ProgressBox(progress)
        let width = max(1, backend.batchConcurrency)
        if width == 1 || workIDs.count <= 1 {
            for id in workIDs {
                // 库关闭取消：停止处理剩余项，已得进度原样返回（M3 残余 m4）。
                if cancelled { break }
                guard await runOne(id: id, backend: backend, box: box) else { break }
                onProgress?(box.snapshot)
            }
        } else {
            // 本地 primary 批量并发 width（S2.5）；进度增量经 box 加锁。
            let cursor = WorkCursor(ids: workIDs)
            await withTaskGroup(of: Void.self) { group in
                for _ in 0..<min(width, workIDs.count) {
                    group.addTask {
                        while !self.cancelled {
                            guard let id = cursor.next() else { return }
                            guard await self.runOne(id: id, backend: backend, box: box)
                            else { return }
                            onProgress?(box.snapshot)
                        }
                    }
                }
            }
        }
        return box.snapshot
    }

    /// 单项：写状态 → 分析 → 落库/跳过；进度增量进 box。
    /// 返回 false = 本项遇 cancel（批量应在下一项前停止）。
    private func runOne(
        id: String, backend: any AIVisionBackend, box: ProgressBox
    ) async -> Bool {
        do {
            switch try await process(id: id, backend: backend) {
            case .done:
                box.update { $0.doneCount += 1 }
            case .skippedNoBackend, .skippedEmpty:
                box.update { $0.skippedCount += 1 }
            case .cancelled:
                return false
            }
        } catch {
            box.update { $0.failedCount += 1 }
            // 失败状态也是写库：取消后不再落（TOCTOU 收口）。
            if !cancelled {
                do {
                    try writeGate.withLock {
                        try aiStore.writeStatus(
                            id: id, status: .failed, backend: backend.backendID,
                            error: "\(error)")
                    }
                } catch {
                    NSLog("tagging: write failed status failed for \(id): \(error)")
                }
            }
        }
        return true
    }

    private func warmupIfNeeded(backend: any AIVisionBackend) async {
        guard claimWarmup() else { return }
        await backend.warmup()
    }

    /// 同步段持锁（async 上下文禁直接 NSLock.lock，包一层）。
    private func claimWarmup() -> Bool {
        warmupLock.lock()
        defer { warmupLock.unlock() }
        if hasWarmedUp { return false }
        hasWarmedUp = true
        return true
    }

    /// rerun：force=true 时含已完成项；force=false 等价续跑。
    @discardableResult
    public func rerun(force: Bool, ids: [String]? = nil, onProgress: ProgressHandler? = nil)
        async throws -> TaggingProgress
    {
        let targets = try ids ?? store.listItemIDs()
        return try await enqueue(ids: targets, force: force, onProgress: onProgress)
    }

    private enum ProcessOutcome: Sendable {
        case done
        case skippedNoBackend
        /// 分析结果四维全空（S2.1）：无内容可落，skipped 不算失败。
        case skippedEmpty
        /// 库已关闭（cancelAll）：不落库、不计 done/failed，剩余项停止。
        case cancelled
    }

    private func process(id: String, backend: any AIVisionBackend) async throws -> ProcessOutcome {
        // 写库前最后一刻复查取消（TOCTOU：循环边界检查后、写入前库可能被关闭）。
        if cancelled { return .cancelled }
        try writeGate.withLock {
            try aiStore.writeStatus(id: id, status: .running, backend: backend.backendID)
        }

        let imageURL = try store.originalFileURL(id: id)
        var lastError: Error = MockBackendError.programmed("unreachable")
        for attempt in 0...retryLimit {
            if attempt > 0 {
                await sleep(Self.backoffDelay(attempt: attempt, maxSeconds: maxBackoffSeconds))
            }
            do {
                var analysis = try await backend.analyze(imageURL: imageURL)
                analysis.backend = backend.backendID
                // analyze 跨 await：期间可能 cancelAll，写库前再查一次。
                if cancelled { return .cancelled }
                // 四维全空（S2.1）：无内容可 persist → skipped，不重试。
                guard analysis.hasContent else {
                    do {
                        try writeGate.withLock {
                            try aiStore.writeStatus(
                                id: id, status: .skipped, backend: backend.backendID,
                                error: "empty-result")
                        }
                    } catch {
                        NSLog("tagging: write skipped status failed for \(id): \(error)")
                    }
                    return .skippedEmpty
                }
                analysis.status = .done
                analysis.analyzedAt = Date.nowMs
                try writeGate.withLock {
                    try aiStore.persist(id: id, analysis: analysis)
                }
                return .done
            } catch let error as MimoBackendError {
                if case .notConfigured = error {
                    // 无 key（S2.1/S2.3）：不重试，直接落 skipped(no-backend)。
                    if cancelled { return .cancelled }
                    do {
                        try writeGate.withLock {
                            try aiStore.writeStatus(
                                id: id, status: .skipped, backend: "none",
                                error: "no-backend")
                        }
                    } catch {
                        NSLog("tagging: write skipped status failed for \(id): \(error)")
                    }
                    return .skippedNoBackend
                }
                lastError = error
            } catch let error as ModelBundleError {
                if case .notInstalled = error {
                    // 本地模型未安装（离线/无模型）：与 no-backend 同语义，不重试。
                    if cancelled { return .cancelled }
                    do {
                        try writeGate.withLock {
                            try aiStore.writeStatus(
                                id: id, status: .skipped, backend: "none",
                                error: "local-model-not-installed")
                        }
                    } catch {
                        NSLog("tagging: write skipped status failed for \(id): \(error)")
                    }
                    return .skippedNoBackend
                }
                lastError = error
            } catch let error as OnnxRuntimeError {
                if case .runtimeUnavailable = error {
                    // 运行时降级（INSPIRE_ONNX_DISABLED）：离线语义，不重试。
                    if cancelled { return .cancelled }
                    do {
                        try writeGate.withLock {
                            try aiStore.writeStatus(
                                id: id, status: .skipped, backend: "none",
                                error: "onnx-unavailable")
                        }
                    } catch {
                        NSLog("tagging: write skipped status failed for \(id): \(error)")
                    }
                    return .skippedNoBackend
                }
                lastError = error
            } catch {
                lastError = error
            }
        }
        // 重试耗尽：失败状态也是写库，取消后不再落。
        if cancelled { return .cancelled }
        throw lastError
    }
}

/// 跨 await 互斥的批量门闸：actor 方法可重入，不能直接当锁用，
/// 故用等待队列交接（exit 时唤醒队首并保持 busy）。
private actor BatchGate {
    private var isBusy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func enter() async {
        if !isBusy {
            isBusy = true
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    func exit() {
        if waiters.isEmpty {
            isBusy = false
        } else {
            waiters.removeFirst().resume()
        }
    }
}

/// 并发批量的进度快照（S2.5）：增量更新加锁，读侧拿一致拷贝。
private final class ProgressBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: TaggingProgress

    init(_ value: TaggingProgress) {
        self.value = value
    }

    var snapshot: TaggingProgress {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func update(_ body: (inout TaggingProgress) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        body(&value)
    }
}

/// 并发 worker 共享的任务游标：每个 id 只被取走一次。
private final class WorkCursor: @unchecked Sendable {
    private let lock = NSLock()
    private let ids: [String]
    private var index = 0

    init(ids: [String]) {
        self.ids = ids
    }

    func next() -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard index < ids.count else { return nil }
        defer { index += 1 }
        return ids[index]
    }
}
