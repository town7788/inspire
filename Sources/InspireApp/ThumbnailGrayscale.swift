import AppKit
import CoreImage
import Foundation

/// 黑白预览（偏好设置「黑白预览」）：缩略图上屏前去饱和。
/// 只在开关打开时做——滚动路径每格都转会掉帧；结果按「id + 源图对象」缓存，
/// 同一 id 换了图（重新导入/覆盖）时源图换了对象，缓存自然失效。
@MainActor
enum ThumbnailGrayscale {
    private final class Entry {
        let source: NSImage
        let result: NSImage

        init(source: NSImage, result: NSImage) {
            self.source = source
            self.result = result
        }
    }

    private static let countLimit = 512
    private static let cache: NSCache<NSString, Entry> = {
        let cache = NSCache<NSString, Entry>()
        cache.countLimit = countLimit
        return cache
    }()
    /// 关掉色彩管理：这里只是把饱和度压到 0，不需要额外的工作色彩空间并多一次转换。
    private static let context = CIContext(options: [.workingColorSpace: NSNull()])

    static func image(_ image: NSImage, id: String) -> NSImage {
        let key = id as NSString
        if let hit = cache.object(forKey: key), hit.source === image {
            return hit.result
        }
        guard let result = desaturate(image) else { return image }
        cache.setObject(Entry(source: image, result: result), forKey: key)
        return result
    }

    private static func desaturate(_ image: NSImage) -> NSImage? {
        var proposed = NSRect(origin: .zero, size: image.size)
        guard let cgImage = image.cgImage(forProposedRect: &proposed, context: nil, hints: nil),
            let filter = CIFilter(name: "CIColorControls")
        else { return nil }
        filter.setValue(CIImage(cgImage: cgImage), forKey: kCIInputImageKey)
        filter.setValue(0, forKey: kCIInputSaturationKey)
        guard let output = filter.outputImage,
            let gray = context.createCGImage(output, from: output.extent)
        else { return nil }
        return NSImage(cgImage: gray, size: image.size)
    }
}
