import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum Thumbnailer {
    /// 生成最长边 `maxSize` 的 PNG 缩略图（默认 256px）。
    public static func generate(from source: URL, to destination: URL, maxSize: Int = 256) throws {
        guard
            let src = CGImageSourceCreateWithURL(source as CFURL, nil),
            let cgImage = CGImageSourceCreateThumbnailAtIndex(
                src, 0,
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: maxSize,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                ] as CFDictionary)
        else {
            throw ThumbnailError.decodeFailed(source.lastPathComponent)
        }
        try writePNG(cgImage, to: destination)
    }

    public static func writePNG(_ image: CGImage, to url: URL) throws {
        guard let dest = CGImageDestinationCreateWithURL(
            url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw ThumbnailError.encodeFailed(url.lastPathComponent) }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw ThumbnailError.encodeFailed(url.lastPathComponent)
        }
    }

    /// 读取图片宽高与方向校正后的像素尺寸（不解码全图）。
    public static func pixelSize(of url: URL) -> (width: Int, height: Int)? {
        guard
            let src = CGImageSourceCreateWithURL(url as CFURL, nil),
            let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
            let w = props[kCGImagePropertyPixelWidth] as? Int,
            let h = props[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        return (w, h)
    }
}

public enum ThumbnailError: Error, Equatable, CustomStringConvertible {
    case decodeFailed(String)
    case encodeFailed(String)

    public var description: String {
        switch self {
        case .decodeFailed(let f): "Cannot decode image: \(f)"
        case .encodeFailed(let f): "Cannot encode thumbnail: \(f)"
        }
    }
}
