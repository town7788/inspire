import Foundation

/// 插件能力（manifest `permissions` 串，spec v020 §1.1）。
/// `rawValue` 是对外契约：插件作者按它声明，改动等于破坏既有插件，故由测试锁定取值。
public enum PluginCapability: String, Sendable {
    case libraryRead = "library.read"
    case libraryWrite = "library.write"
    case clipboard
    case notification
}

/// 权限判定（spec v012 S2.1）：只有 manifest 显式声明的能力才算授予。
/// 比较大小写不敏感（第三方包与手写 manifest 都可能写成 `Library.Write`），未知串忽略。
public enum PluginPermission {
    public static func isGranted(
        _ permissions: [String], capability: PluginCapability
    ) -> Bool {
        let wanted = capability.rawValue.lowercased()
        return permissions.contains {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == wanted
        }
    }
}
