import Foundation

/// 导入后自动打标 + 空闲补打编排（v0.1.3 S3）。
///
/// 与导入打标共用同一个 `TaggingService`：批量门闸保证补打批次永远排在手写批次之后，
/// 不会两条流水线同时啃一个库。
public final class AutoTagCoordinator: @unchecked Sendable {
    /// 未打标 ids 数据源：每批前重新取（用户可能刚导入/删除）。
    /// App 侧从内存投影算（`UntaggedSelector`），避免每轮扫全库 inspire.json。
    public typealias UntaggedIDsProvider = @Sendable () async -> [String]

    /// 空闲补打节奏（S3）。
    public struct IdleSweepTiming: Sendable {
        /// 启动后首次触发延迟。
        public var firstDelay: Double
        /// 每批条数。
        public var batchSize: Int
        /// 两轮之间的间隔。
        public var roundInterval: Double
        /// 同一素材本路补打累计尝试次数上限，超了本轮不再试（避免死循环刷错误）。
        public var failureLimit: Int
        /// 导入活动静默多久后开跑：`handleImported` 逐项回调，
        /// Core 看不到 UI 的 `isImporting`，用「活动时间戳 + 静默期」当导入中判据。
        public var importDebounce: Double

        public init(
            firstDelay: Double = 30,
            batchSize: Int = 20,
            roundInterval: Double = 5,
            failureLimit: Int = 2,
            importDebounce: Double = 5
        ) {
            self.firstDelay = firstDelay
            self.batchSize = batchSize
            self.roundInterval = roundInterval
            self.failureLimit = failureLimit
            self.importDebounce = importDebounce
        }
    }

    private let settings: SettingsStore
    private let tagging: TaggingService
    private let untaggedIDs: UntaggedIDsProvider?
    private let timing: IdleSweepTiming
    private let sleep: @Sendable (Double) async -> Void

    /// 外部活动探针（手动打标/导入进行中）：返回 true 时本轮推迟。
    /// 宿主未接线时为 nil——那时只靠 TaggingService 的批量门闸做互斥。
    private let probeLock = NSLock()
    private var activityProbe: (@Sendable () -> Bool)?

    /// 每批落库后的回调：宿主据此刷新内存投影，否则「未打标集合」永远是旧快照，
    /// 同一批会被当成未打标反复重打。
    private let batchHookLock = NSLock()
    private var batchCompletion: (@Sendable ([String]) async -> Void)?

    /// 补打状态机：单 Task 串行推进，字段经锁读写（非 actor：worker 内部要 await）。
    private let stateLock = NSLock()
    private var sweepTask: Task<Void, Never>?
    private var isStopped = false
    private var lastImportActivity: Date?

    /// 测试注入 sleep；旧 init 调用点（只做导入打标）不受影响。
    public init(
        settings: SettingsStore,
        tagging: TaggingService,
        untaggedIDs: UntaggedIDsProvider? = nil,
        timing: IdleSweepTiming = IdleSweepTiming(),
        sleep: @escaping @Sendable (Double) async -> Void = { seconds in
            do {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            } catch {
                NSLog("idle sweep sleep interrupted: \(error)")
            }
        }
    ) {
        self.settings = settings
        self.tagging = tagging
        self.untaggedIDs = untaggedIDs
        self.timing = timing
        self.sleep = sleep
    }

    /// 绑定到 Importer 的 importedHook。
    public func bind(to importer: inout Importer) {
        importer.setOnImported { [weak self] id in
            self?.handleImported(id: id)
        }
    }

    /// 同步入口（钩子回调线程）：fire-and-forget，不等待打标完成，
    /// 导入路径不被 API 阻塞（S2.3「排队/不阻塞」）。
    public func handleImported(id: String) {
        markImportActivity()
        // 导入完成一次补打：导入还在跑时会被静默期挡住，结束后自然开跑。
        startIdleSweepIfNeeded(delay: timing.importDebounce)
        guard settings.autoTagOnImport else { return }
        Task { [weak self] in
            await self?.runTagging(id: id)
        }
    }

    /// 异步入口（手动/测试更干净）。
    public func handleImportedAsync(id: String) async {
        guard settings.autoTagOnImport else { return }
        await runTagging(id: id)
    }

    private func runTagging(id: String) async {
        do {
            _ = try await tagging.enqueue(ids: [id])
        } catch {
            NSLog("auto-tag enqueue failed for \(id): \(error)")
        }
    }

    // MARK: - 空闲补打（S3）

    /// 外部活动探针：宿主有「手动打标中/导入中」标志时注入，空闲补打据此避让。
    public func setExternalActivityProbe(_ probe: (@Sendable () -> Bool)?) {
        probeLock.lock()
        activityProbe = probe
        probeLock.unlock()
    }

    /// 每批补打结束（成功或失败都已落库）后回调本批 ids。
    public func setBatchCompletionHook(_ hook: (@Sendable ([String]) async -> Void)?) {
        batchHookLock.lock()
        batchCompletion = hook
        batchHookLock.unlock()
    }

    /// 启动空闲补打：`firstDelay`（默认 30s）后首轮，之后每轮清一批。
    /// 幂等：已在跑或已停止时不做任何事。
    public func startIdleSweep() {
        startIdleSweepIfNeeded(delay: timing.firstDelay)
    }

    /// 库关闭/换库时调用：置停止位并取消 in-flight 循环，之后不再启动。
    public func stopIdleSweep() {
        stateLock.lock()
        isStopped = true
        let task = sweepTask
        sweepTask = nil
        stateLock.unlock()
        task?.cancel()
    }

    private func markImportActivity() {
        stateLock.lock()
        lastImportActivity = Date()
        stateLock.unlock()
    }

    /// 两个开关都开 + 未停止 + 未在跑时才起一个循环。
    private func startIdleSweepIfNeeded(delay: Double) {
        guard settings.autoTagOnImport, settings.idleAutoTagEnabled else { return }
        guard untaggedIDs != nil else { return }
        stateLock.lock()
        guard !isStopped, sweepTask == nil else {
            stateLock.unlock()
            return
        }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.runIdleSweep(firstDelay: delay)
        }
        sweepTask = task
        stateLock.unlock()
    }

    private func runIdleSweep(firstDelay: Double) async {
        await sleep(firstDelay)
        // 本轮累计尝试次数：成功后素材不再出现在未打标集合里，故计数天然只对失败项累加。
        var attempts: [String: Int] = [:]
        var isFirstGate = true
        while !isStoppedState {
            if !isFirstGate {
                await sleep(timing.roundInterval)
                if isStoppedState { break }
            }
            isFirstGate = false
            if hasExternalActivity() { continue }
            if isImportActive() { continue }
            guard let provider = untaggedIDs else { break }
            let ids = await provider()
            if ids.isEmpty { break }
            // 连续失败达上限的素材本轮放弃：否则每次回来都同一张失败图，白刷错误。
            let batchable = ids.filter { attempts[$0, default: 0] < timing.failureLimit }
            if batchable.isEmpty {
                NSLog(
                    "idle sweep: \(ids.count) untagged left, all hit failure limit "
                        + "\(timing.failureLimit); stop this round")
                break
            }
            let batch = Array(batchable.prefix(timing.batchSize))
            do {
                let progress = try await tagging.enqueue(ids: batch)
                NSLog(
                    "idle sweep: batch \(batch.count) → done \(progress.doneCount) "
                        + "failed \(progress.failedCount) skipped \(progress.skippedCount)")
            } catch {
                // 库关闭（cancelAll → store 断开）等致命错：本轮到此为止，别在关库后空转。
                NSLog("idle sweep: batch failed, stop this round: \(error)")
                break
            }
            for id in batch {
                attempts[id, default: 0] += 1
            }
            await batchCompletionHook?(batch)
        }
        finishSweep()
    }

    private func finishSweep() {
        stateLock.lock()
        sweepTask = nil
        stateLock.unlock()
    }

    /// 锁只在这一段同步代码里拿：async 上下文直接 lock 在 Swift 6 是编译错误。
    private var batchCompletionHook: (@Sendable ([String]) async -> Void)? {
        batchHookLock.lock()
        defer { batchHookLock.unlock() }
        return batchCompletion
    }

    private var isStoppedState: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return isStopped
    }

    private func hasExternalActivity() -> Bool {
        probeLock.lock()
        let probe = activityProbe
        probeLock.unlock()
        return probe?() ?? false
    }

    /// 导入活动静默期未过 = 导入中，补打让路（导入自己会给新图逐项打标）。
    private func isImportActive() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard let lastImportActivity else { return false }
        return Date().timeIntervalSince(lastImportActivity) < timing.importDebounce
    }
}
