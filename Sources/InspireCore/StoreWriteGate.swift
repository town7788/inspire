import Foundation

/// 导入/打标写段互斥门：`ImportCoordinator.run` 与 `TaggingService` 单条处理路径
/// 共用一把递归锁，保证分类写库与 `AIResultStore.persist/writeStatus` 不交错。
/// 递归：写段内可能再次进入（分类 → OrganizeService → 索引镜像），非递归会死锁。
/// 生产用 `StoreWriteGate.shared`；测试可自建实例注入两入口，并挂探针观察写段。
public final class StoreWriteGate: @unchecked Sendable {
    public static let shared = StoreWriteGate()

    private let lock = NSRecursiveLock()
    private let probeEnter: (@Sendable () -> Void)?
    private let probeExit: (@Sendable () -> Void)?

    public init(
        probeEnter: (@Sendable () -> Void)? = nil,
        probeExit: (@Sendable () -> Void)? = nil
    ) {
        self.probeEnter = probeEnter
        self.probeExit = probeExit
    }

    public func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        probeEnter?()
        defer {
            probeExit?()
            lock.unlock()
        }
        return try body()
    }

    /// 排空：获取并立即释放，等待当前持锁写段结束。
    /// 库关闭在 `index.close()` 前调用，避免写段落库到已关的索引。
    public func drain() {
        withLock {}
    }
}
