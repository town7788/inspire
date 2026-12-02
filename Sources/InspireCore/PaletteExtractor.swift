import CoreGraphics
import Foundation
import ImageIO

/// 10 主色提取：像素量化（OKLab 中位切分），零模型、纯本地。
public enum PaletteExtractor {
    public struct Result: Equatable, Sendable {
        public var colors: [NamedColor]
        public var foregroundHex: String
        public var backgroundHex: String
    }

    public static func extract(from url: URL, colorCount: Int = 10) throws -> Result {
        guard
            let src = CGImageSourceCreateWithURL(url as CFURL, nil),
            let image = CGImageSourceCreateThumbnailAtIndex(
                src, 0,
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: 256,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                ] as CFDictionary)
        else { throw ThumbnailError.decodeFailed(url.lastPathComponent) }
        return extract(from: image, colorCount: colorCount)
    }

    public static func extract(from image: CGImage, colorCount: Int = 10) -> Result {
        let pixels = RGBA8Pixels(image)
        let total = max(pixels.count, 1)

        // 像素 → OKLab 点云（跳过全透明）。
        var points: [OKLab] = []
        points.reserveCapacity(total)
        var cornerSum = (l: 0.0, a: 0.0, b: 0.0)
        var cornerN = 0
        let w = pixels.width
        let h = pixels.height
        for y in 0..<h {
            for x in 0..<w {
                let px = pixels[x, y]
                guard px.a > 8 else { continue }
                let lab = OKLab(r: Double(px.r) / 255, g: Double(px.g) / 255, b: Double(px.b) / 255)
                points.append(lab)
                if (x < 4 || x >= w - 4) && (y < 4 || y >= h - 4) {
                    cornerSum.l += lab.l
                    cornerSum.a += lab.a
                    cornerSum.b += lab.b
                    cornerN += 1
                }
            }
        }
        guard !points.isEmpty else {
            return Result(
                colors: [], foregroundHex: "#000000", backgroundHex: "#000000")
        }

        var boxes = [MedianBox(points: points)]
        while boxes.count < colorCount {
            // 优先切分「像素多且跨度大」的盒。
            let idx = boxes.indices.max { i, j in
                let a = boxes[i].priority
                let b = boxes[j].priority
                return a == b ? boxes[i].points.count < boxes[j].points.count : a < b
            }!
            guard boxes[idx].canSplit else { break }
            let (left, right) = boxes[idx].split()
            boxes.remove(at: idx)
            boxes.append(left)
            boxes.append(right)
        }

        let named: [(NamedColor, OKLab)] = boxes
            .filter { !$0.points.isEmpty }
            .map { box in
                let avg = box.average
                let rgb = avg.sRGB
                return (
                    NamedColor(
                        hex: RGBHex.string(r: rgb.r, g: rgb.g, b: rgb.b),
                        pct: Double(box.points.count) / Double(points.count) * 100,
                        name: ColorNaming.name(r: rgb.r, g: rgb.g, b: rgb.b)
                    ),
                    avg
                )
            }
        let sorted = named.sorted { $0.0.pct > $1.0.pct }

        let bgLab: OKLab
        if cornerN > 0 {
            bgLab = OKLab(
                l: cornerSum.l / Double(cornerN), a: cornerSum.a / Double(cornerN),
                b: cornerSum.b / Double(cornerN))
        } else {
            bgLab = sorted.last?.1 ?? OKLab(l: 0, a: 0, b: 0)
        }
        // 距离平局（如左右各占两角的均分图）时结果依赖浮点噪声，需确定性裁决：
        // min 取到背景 → 更亮者优先；max 取到前景 → 更暗者优先。
        func isDistant(_ x: (NamedColor, OKLab), _ y: (NamedColor, OKLab)) -> Bool {
            let dx = x.1.distance(to: bgLab)
            let dy = y.1.distance(to: bgLab)
            if abs(dx - dy) < 1e-6 { return x.1.l > y.1.l }
            return dx < dy
        }
        let fgPair = sorted.max(by: isDistant)
        let bgPair = sorted.min(by: isDistant)

        return Result(
            colors: sorted.map(\.0),
            foregroundHex: fgPair?.0.hex ?? "#000000",
            backgroundHex: bgPair?.0.hex ?? "#FFFFFF"
        )
    }
}

// MARK: - OKLab

struct OKLab: Equatable {
    var l: Double
    var a: Double
    var b: Double

    init(l: Double, a: Double, b: Double) {
        self.l = l
        self.a = a
        self.b = b
    }

    init(r: Double, g: Double, b: Double) {
        let lr = Self.linearize(r)
        let lg = Self.linearize(g)
        let lb = Self.linearize(b)
        let l = 0.4122214708 * lr + 0.5363325363 * lg + 0.0514459929 * lb
        let m = 0.2119034982 * lr + 0.6806995451 * lg + 0.1073969566 * lb
        let s = 0.0883024619 * lr + 0.2817188376 * lg + 0.6299787005 * lb
        let l3 = cbrt(l)
        let m3 = cbrt(m)
        let s3 = cbrt(s)
        self.l = 0.2104542553 * l3 + 0.7936177850 * m3 - 0.0040720468 * s3
        self.a = 1.9779984951 * l3 - 2.4285922050 * m3 + 0.4505937099 * s3
        self.b = 0.0259040371 * l3 + 0.7827717662 * m3 - 0.8086757660 * s3
    }

    var sRGB: (r: Int, g: Int, b: Int) {
        let l3 = l + 0.3963377774 * a + 0.2158037573 * b
        let m3 = l - 0.1055613458 * a - 0.0638541728 * b
        let s3 = l - 0.0894841775 * a - 1.2914855480 * b
        let l = l3 * l3 * l3
        let m = m3 * m3 * m3
        let s = s3 * s3 * s3
        let r = +4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s
        let g = -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s
        let b = -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
        return (
            Self.clamp255(Self.delinearize(r)),
            Self.clamp255(Self.delinearize(g)),
            Self.clamp255(Self.delinearize(b))
        )
    }

    func distance(to other: OKLab) -> Double {
        let dl = l - other.l
        let da = a - other.a
        let db = b - other.b
        return (dl * dl + da * da + db * db).squareRoot()
    }

    private static func linearize(_ c: Double) -> Double {
        c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }

    private static func delinearize(_ c: Double) -> Double {
        c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055
    }

    private static func clamp255(_ c: Double) -> Int {
        min(255, max(0, Int((c * 255).rounded())))
    }
}

// MARK: - 中位切分

private struct MedianBox {
    var points: [OKLab]

    var canSplit: Bool {
        points.count >= 2 && {
            let ext = extents
            return max(ext.l, max(ext.a, ext.b)) > 0.002
        }()
    }

    var priority: Double {
        let ext = extents
        let span = max(ext.l, max(ext.a, ext.b))
        return span * Double(points.count)
    }

    private var extents: (l: Double, a: Double, b: Double) {
        var minL = Double.greatestFiniteMagnitude
        var maxL = -Double.greatestFiniteMagnitude
        var minA = Double.greatestFiniteMagnitude
        var maxA = -Double.greatestFiniteMagnitude
        var minB = Double.greatestFiniteMagnitude
        var maxB = -Double.greatestFiniteMagnitude
        for p in points {
            minL = Swift.min(minL, p.l)
            maxL = Swift.max(maxL, p.l)
            minA = Swift.min(minA, p.a)
            maxA = Swift.max(maxA, p.a)
            minB = Swift.min(minB, p.b)
            maxB = Swift.max(maxB, p.b)
        }
        return (maxL - minL, maxA - minA, maxB - minB)
    }

    var average: OKLab {
        var l = 0.0
        var a = 0.0
        var b = 0.0
        for p in points {
            l += p.l
            a += p.a
            b += p.b
        }
        let n = Double(points.count)
        return OKLab(l: l / n, a: a / n, b: b / n)
    }

    func split() -> (MedianBox, MedianBox) {
        let ext = extents
        let axis: KeyPath<OKLab, Double> =
            (ext.l >= ext.a && ext.l >= ext.b) ? \.l : (ext.a >= ext.b ? \.a : \.b)
        let sorted = points.sorted { $0[keyPath: axis] < $1[keyPath: axis] }
        let mid = sorted.count / 2
        return (
            MedianBox(points: Array(sorted[..<mid])),
            MedianBox(points: Array(sorted[mid...]))
        )
    }
}

// MARK: - 像素读取

private struct RGBA8Pixels {
    let width: Int
    let height: Int
    private var data: [UInt8]

    init(_ image: CGImage) {
        let w = image.width
        let h = image.height
        width = w
        height = h
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        buf.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(
                data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8,
                bytesPerRow: w * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        data = buf
    }

    var count: Int { width * height }

    subscript(x: Int, y: Int) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        let i = (y * width + x) * 4
        return (data[i], data[i + 1], data[i + 2], data[i + 3])
    }
}

// MARK: - 命名

enum RGBHex {
    static func string(r: Int, g: Int, b: Int) -> String {
        String(format: "#%02X%02X%02X", r, g, b)
    }
}

enum ColorNaming {
    private static let anchors: [(name: String, r: Int, g: Int, b: Int)] = [
        ("黑", 10, 10, 10), ("深灰", 70, 70, 70), ("灰", 128, 128, 128), ("浅灰", 200, 200, 200),
        ("白", 250, 250, 250), ("米白", 245, 238, 220), ("米色", 232, 220, 195), ("卡其", 195, 175, 130),
        ("红", 220, 45, 45), ("深红", 140, 25, 30), ("橙红", 235, 90, 45), ("粉", 242, 158, 185),
        ("橙", 240, 145, 45), ("棕", 145, 95, 55), ("深棕", 95, 60, 35), ("金", 205, 165, 45),
        ("黄", 240, 212, 70), ("浅黄", 248, 232, 150), ("绿", 65, 170, 85), ("深绿", 35, 115, 65),
        ("墨绿", 30, 85, 65), ("浅绿", 160, 212, 155), ("青", 65, 180, 180), ("蓝", 55, 115, 220),
        ("深蓝", 30, 55, 135), ("天蓝", 115, 190, 240), ("浅蓝", 165, 205, 240), ("紫", 145, 85, 205),
        ("深紫", 95, 50, 145), ("薰衣草", 195, 165, 225), ("玫红", 215, 60, 130), ("青绿", 45, 150, 140),
    ]

    static func name(r: Int, g: Int, b: Int) -> String {
        var best = ("灰", Int.max)
        for anchor in anchors {
            let dr = r - anchor.r
            let dg = g - anchor.g
            let db = b - anchor.b
            let d = dr * dr + dg * dg + db * db
            if d < best.1 { best = (anchor.name, d) }
        }
        return best.0
    }
}
