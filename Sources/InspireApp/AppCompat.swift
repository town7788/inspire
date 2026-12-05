import AppKit
import UniformTypeIdentifiers

// App 层的 Catalina 兼容封装：SF Symbols、面板类型过滤、安全区锚点。
// 原则同 Core：版本差异只出现在这里，调用点表达意图。

/// SF Symbols 要 macOS 11。Catalina 上返回 nil，调用点必须提供文字回落，
/// 不允许出现「图标没有、标题也没有」的空按钮。
enum SymbolImage {
    static func named(_ name: String) -> NSImage? {
        if #available(macOS 11.0, *) {
            return NSImage(systemSymbolName: name, accessibilityDescription: nil)
        }
        return nil
    }

    static func named(
        _ name: String, pointSize: CGFloat, weight: NSFont.Weight
    ) -> NSImage? {
        guard let base = named(name) else { return nil }
        if #available(macOS 11.0, *) {
            return base.withSymbolConfiguration(
                NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight))
        }
        return base
    }
}

extension NSSavePanel {
    /// 类型过滤：11+ 走 UTI，Catalina 走扩展名。
    /// 目录是否可选由 `canChooseDirectories` 决定，这里只约束文件类型。
    /// 旧接口在 12.0 被弃用且无法用运行期判断兜住（废弃 API 不能出现在新目标的构建里），
    /// 所以这条回落只在 legacy 构建中编译。
    func applyAllowedTypes(fileExtensions: [String], includeDirectories: Bool) {
        #if INSPIRE_LEGACY
            if #available(macOS 11.0, *) {
                applyContentTypeFilter(
                    fileExtensions: fileExtensions, includeDirectories: includeDirectories)
            } else {
                allowedFileTypes = fileExtensions
            }
        #else
            applyContentTypeFilter(
                fileExtensions: fileExtensions, includeDirectories: includeDirectories)
        #endif
    }

    @available(macOS 11.0, *)
    private func applyContentTypeFilter(fileExtensions: [String], includeDirectories: Bool) {
        var types: [UTType] = []
        if includeDirectories {
            types.append(.folder)
        }
        for ext in fileExtensions {
            if let type = UTType(filenameExtension: ext) {
                types.append(type)
            }
        }
        allowedContentTypes = types
    }
}

extension NSView {
    /// 动作栏要贴在标题栏下沿（fullSizeContentView 会让根视图顶边落到标题栏后面）。
    /// `safeAreaLayoutGuide` 要 macOS 11；Catalina 上没有安全区，用标准标题栏高度补偿。
    var titleBarSafeTop: NSLayoutYAxisAnchor {
        if #available(macOS 11.0, *) {
            return safeAreaLayoutGuide.topAnchor
        }
        return topAnchor
    }

    var titleBarSafeTopInset: CGFloat {
        if #available(macOS 11.0, *) {
            return 0
        }
        return 28
    }
}

/// `NSImage` 的 `Sendable` 一致性是 macOS 14 才有的。低目标下用它承载跨队列载荷，
/// 线程安全由 `ThumbnailScheduler`「仅在主线程读、后台只写新对象」的约定保证。
final class ImageBox: @unchecked Sendable {
    let image: NSImage

    init(_ image: NSImage) {
        self.image = image
    }
}
