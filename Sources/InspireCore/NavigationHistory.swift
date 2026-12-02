import Foundation

/// 视图导航历史（浏览器式）：push 截断「前进侧」，back/forward 只移动游标。
/// 纯逻辑、无 UI 依赖——面包屑前进/后退按钮的正确性靠它而不是按钮状态。
public struct NavigationHistory<Location: Equatable> {
    private(set) var entries: [Location] = []
    private(set) var index: Int = -1

    public init() {}

    public var current: Location? {
        entries.indices.contains(index) ? entries[index] : nil
    }

    public var canGoBack: Bool { index > 0 }
    public var canGoForward: Bool { index >= 0 && index < entries.count - 1 }

    /// 与当前项相同的目标不重复入栈（同一视图被反复点选不该堆历史）。
    public mutating func push(_ location: Location) {
        if let current, current == location { return }
        if index < entries.count - 1 {
            entries.removeSubrange((index + 1)...)
        }
        entries.append(location)
        index = entries.count - 1
    }

    public mutating func goBack() -> Location? {
        guard canGoBack else { return nil }
        index -= 1
        return entries[index]
    }

    public mutating func goForward() -> Location? {
        guard canGoForward else { return nil }
        index += 1
        return entries[index]
    }
}
