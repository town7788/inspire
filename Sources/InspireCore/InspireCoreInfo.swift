import Foundation

public enum InspireCoreInfo {
    /// 版本号以打包写入的 Info.plist 为准（scripts/make-*.sh 的 VERSION）；
    /// 非 App 场景（测试二进制、命令行）拿不到 bundle 字段，回落源码版本。
    public static let version: String = {
        if let bundled = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
            !bundled.isEmpty
        {
            return bundled
        }
        return "0.3.0"
    }()
}
