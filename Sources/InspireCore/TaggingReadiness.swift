import Foundation

/// 打标后端可用性判定（M5 S1）：本地优先，API 仅补缺。
/// UI 门槛与测试共用这一份判定，避免「本地已装却仍被 key 拦住」的规则漂移。
public enum TaggingReadiness: Equatable, Sendable {
    /// 本地模型就绪：无需 API key。
    case localReady
    /// 无本地模型但有 API key。
    case apiReady
    /// 两者都没有：打标无法进行。
    case unavailable

    public static func resolve(localReady: Bool, hasAPIKey: Bool) -> TaggingReadiness {
        if localReady { return .localReady }
        return hasAPIKey ? .apiReady : .unavailable
    }

    public var canStart: Bool {
        switch self {
        case .localReady, .apiReady: true
        case .unavailable: false
        }
    }

    /// 设置面板/状态栏的统一文案。
    public var summary: String {
        switch self {
        case .localReady: "本地模型可用（无需 API key）"
        case .apiReady: "使用 API（需要 key）"
        case .unavailable: "无可用后端"
        }
    }
}
