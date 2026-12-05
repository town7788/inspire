import AppKit
import Foundation
import QuickLookUI
import UniformTypeIdentifiers

enum InspireQLError: LocalizedError {
    case unreadableImage(URL)

    var errorDescription: String? {
        switch self {
        case .unreadableImage(let url):
            return "无法读取图像：\(url.lastPathComponent)"
        }
    }
}

/// 访达里按空格预览素材原图；扩展跑在独立进程里，主 App 不启动。
///
/// 视图式（preparePreviewOfFile）给预览面板一个带 NSImageView 的 controller，
/// 数据式（providePreview）是 macOS 12+ 的另一条入口、直接回原图字节。
/// 宿主按自己的版本选一条，两条都实现才不会被挑中空的那条。
final class InspireQLPreviewController: NSViewController, @MainActor QLPreviewingController {
    private static let defaultPreviewSize = CGSize(width: 900, height: 700)

    private let imageView = NSImageView()

    override func loadView() {
        let container = NSView(frame: NSRect(origin: .zero, size: Self.defaultPreviewSize))
        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.imageScaling = .scaleProportionallyUpOrDown
        container.addSubview(imageView)
        NSLayoutConstraint.activate([
            imageView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            imageView.topAnchor.constraint(equalTo: container.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        view = container
    }

    func preparePreviewOfFile(at url: URL, completionHandler handler: @escaping (Error?) -> Void) {
        guard let image = NSImage(contentsOf: url) else {
            handler(InspireQLError.unreadableImage(url))
            return
        }
        imageView.image = image
        preferredContentSize = Self.previewSize(of: image)
        handler(nil)
    }

    func providePreview(
        for request: QLFilePreviewRequest,
        completionHandler handler: @escaping (QLPreviewReply?, Error?) -> Void
    ) {
        let url = request.fileURL
        do {
            // 原样回传原始字节：HEIC/RAW 二次转码只会丢画质，预览面板自己会解码。
            let data = try Data(contentsOf: url)
            let size = NSImage(contentsOf: url).map(Self.previewSize(of:)) ?? Self.defaultPreviewSize
            let reply = QLPreviewReply(
                dataOfContentType: UTType(filenameExtension: url.pathExtension) ?? .image,
                contentSize: size
            ) { _ in
                data
            }
            handler(reply, nil)
        } catch {
            handler(nil, error)
        }
    }

    private static func previewSize(of image: NSImage) -> CGSize {
        guard image.size.width > 0, image.size.height > 0 else { return defaultPreviewSize }
        return image.size
    }
}
