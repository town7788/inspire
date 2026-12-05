// swift-tools-version:6.0
import Foundation
import PackageDescription

// ONNX 运行时开关：`INSPIRE_ONNX=1` 拉取 ONNX Runtime 官方 SPM 绑定镜像
// （microsoft/onnxruntime-swift-package-manager 上游已404，用 MIT 自托管镜像，
// 二进制为官方 pod-archive 的 GitHub release 副本）；默认走编译降级
// `INSPIRE_ONNX_DISABLED`（stub 抛 runtimeUnavailable，零网络依赖可构建）。
let onnxEnabled = ProcessInfo.processInfo.environment["INSPIRE_ONNX"] == "1"

var packageDependencies: [Package.Dependency] = []
var inspireCoreDependencies: [Target.Dependency] = []
var inspireCoreSwiftSettings: [SwiftSetting] = []
if onnxEnabled {
    packageDependencies.append(
        .package(
            url: "https://github.com/sseen/onnxruntime-spm",
            exact: "1.24.2"))
    inspireCoreDependencies.append(
        .product(name: "onnxruntime", package: "onnxruntime-spm"))
} else {
    inspireCoreSwiftSettings.append(.define("INSPIRE_ONNX_DISABLED"))
}

let package = Package(
    name: "Inspire",
    // SwiftPM 发现 InspireApp 下的 .lproj 后会要求声明开发语言；
    // 实际加载走 Bundle.main（打包脚本把 .lproj 复制进 Contents/Resources）。
    defaultLocalization: "zh-Hans",
    platforms: [.macOS(.v14)],
    dependencies: packageDependencies,
    targets: [
        .target(
            name: "InspireCore",
            dependencies: inspireCoreDependencies,
            swiftSettings: inspireCoreSwiftSettings,
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .target(
            name: "TestKit"
        ),
        .executableTarget(
            name: "InspireApp",
            dependencies: ["InspireCore"]
        ),
        .executableTarget(
            name: "TestMain",
            dependencies: ["InspireCore", "TestKit"],
            path: "Tests/InspireCoreTests",
            swiftSettings: inspireCoreSwiftSettings
        ),
    ]
)
