import Foundation

/// 库关闭时取消 in-flight 任务的令牌（M3 残余 m4）。
/// 与 `TaggingService.cancelAll()` 同语义：调用 `cancel()` 后，
/// 进行中的编排在下一个边界（源/素材）停止，不再写库。
public final class OperationCancelToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    public init() {}

    public var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    public func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }
}
