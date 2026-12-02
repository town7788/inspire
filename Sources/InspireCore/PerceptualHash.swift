import CoreGraphics
import Foundation
import ImageIO

/// 感知哈希失败：解码/栅格化失败必须显式上报。
/// 不返回 0 兜底——0 是「每行左亮右暗」的合法哈希，当失败值用会让该图和所有图都相似。
public enum PerceptualHashError: Error, Equatable, CustomStringConvertible {
    case invalidSize(Int)
    case decodeFailed(String)
    case rasterizeFailed(String)

    public var description: String {
        switch self {
        case .invalidSize(let size):
            "invalid dHash size \(size) (allowed 1...\(PerceptualHash.maxSide))"
        case .decodeFailed(let what):
            "cannot decode image: \(what)"
        case .rasterizeFailed(let what):
            "cannot rasterize image: \(what)"
        }
    }
}

/// 感知哈希（spec v0.1.5 S2.1）：dHash 64 bit + 汉明距离。
public enum PerceptualHash {
    /// dHash 的位预算上限：`size × size` 个比较位必须装进 64 bit。
    public static let maxSide = 8

    public static func dHash(fileURL: URL, size: Int = 8) throws -> UInt64 {
        try dHash(image: decodeImage(fileURL: fileURL, size: size), size: size)
    }

    /// 返回 `size × size` 个相邻比较位（默认 64 bit，最低位 = 左上第一对）。
    public static func dHash(image: CGImage, size: Int = 8) throws -> UInt64 {
        let rows = try grayscaleRows(image: image, size: size)
        let width = size + 1
        var hash: UInt64 = 0
        for y in 0..<size {
            for x in 0..<size {
                let left = rows[y * width + x]
                let right = rows[y * width + x + 1]
                if left > right {
                    hash |= UInt64(1) << UInt64(y * size + x)
                }
            }
        }
        return hash
    }

    public static func hamming(_ a: UInt64, _ b: UInt64) -> Int {
        (a ^ b).nonzeroBitCount
    }

    // MARK: 解码 / 灰度

    /// EXIF 方向沿用 `LocalTaggerBackend.loadRGBA` 的 ImageIO 选项
    /// （CreateThumbnailFromImageAlways + WithTransform）：竖拍图不先转正，
    /// 宽高就会互换，同一张图的 hash 会随拍摄方向漂移。
    ///
    /// 只解到 `(size + 1) × 8` 见方的缩略图：dHash 最终要缩到 `(size + 1) × size`，
    /// 全尺寸解码（4000px 照片解成 4000×3000）对哈希没有任何增益，是扫描耗时的主项。
    private static func decodeImage(fileURL: URL, size: Int) throws -> CGImage {
        try validate(size: size)
        guard let source = CGImageSourceCreateWithURL(fileURL as CFURL, nil) else {
            throw PerceptualHashError.decodeFailed(fileURL.lastPathComponent)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max((size + 1) * 8, 64),
        ]
        guard
            let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else {
            throw PerceptualHashError.decodeFailed(fileURL.lastPathComponent)
        }
        return image
    }

    /// 拉伸到 `(size + 1) × size` 后按 ITU-R 601 转灰度；不用 deviceGray 是因为它是
    /// 设备相关色彩空间，同一张图换机器可能给出不同哈希。
    private static func grayscaleRows(image: CGImage, size: Int) throws -> [UInt8] {
        try validate(size: size)
        let width = size + 1
        let height = size
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else {
            throw PerceptualHashError.rasterizeFailed("sRGB color space unavailable")
        }
        let rendered = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard
                let ctx = CGContext(
                    data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: width * 4, space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard rendered else {
            throw PerceptualHashError.rasterizeFailed("\(width)x\(height) gray context")
        }
        var gray = [UInt8](repeating: 0, count: width * height)
        for i in 0..<(width * height) {
            let r = Int(pixels[i * 4])
            let g = Int(pixels[i * 4 + 1])
            let b = Int(pixels[i * 4 + 2])
            gray[i] = UInt8((299 * r + 587 * g + 114 * b) / 1000)
        }
        return gray
    }

    private static func validate(size: Int) throws {
        guard size >= 1, size <= maxSide else {
            throw PerceptualHashError.invalidSize(size)
        }
    }
}
