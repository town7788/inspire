import Foundation

// Catalina（10.15）兼容层。
// 需求边界：10.15 上「能运行」优先，AI 相关功能允许整块不支持。
// 因此这里只处理「浏览/导入/整理路径上必须存在」的版本差异，
// 版本独占的功能在各自模块里显式关闭并给出错误，不做降级实现。

/// UTI 是规范字符串，10.15 与 11+ 通用；`UniformTypeIdentifiers` 框架本身要 macOS 11，
/// 所以常量按字符串提供，调用点不再依赖该框架。
public enum TypeIdentifier {
    public static let png = "public.png"
    public static let jpeg = "public.jpeg"
    public static let webP = "org.webmproject.webp"
    public static let zip = "public.zip-archive"
}

public enum PlatformGate {
    /// 仅 macOS 12+ 提供：`URLSession.data(for:)` / `bytes(for:)`。
    /// 命中时相关功能（云端打标、模型下载、URL 装插件）在 10.15 上直接拒绝。
    public static let requiresMacOS12 = "requires macOS 12 or newer"
}
