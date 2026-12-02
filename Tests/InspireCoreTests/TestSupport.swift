import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import TestKit

@testable import InspireCore

enum TestSupport {
    static func tempDir(_ name: String = UUID().uuidString) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("inspire-tests/\(name)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @discardableResult
    static func makePNG(
        at url: URL, width: Int = 32, height: Int = 32, r: UInt8, g: UInt8, b: UInt8
    ) throws -> URL {
        let data = try solidPNGData(width: width, height: height, r: r, g: g, b: b)
        try data.write(to: url)
        return url
    }

    @discardableResult
    static func makeSplitPNG(
        at url: URL, width: Int = 64, height: Int = 32,
        left: (UInt8, UInt8, UInt8), right: (UInt8, UInt8, UInt8)
    ) throws -> URL {
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let c = x < width / 2 ? left : right
                let i = (y * width + x) * 4
                pixels[i] = c.0
                pixels[i + 1] = c.1
                pixels[i + 2] = c.2
            }
        }
        let data = try rgbaPNGData(width: width, height: height, pixels: pixels)
        try data.write(to: url)
        return url
    }

    static func solidPNGData(width: Int, height: Int, r: UInt8, g: UInt8, b: UInt8) throws -> Data {
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            pixels[i] = r
            pixels[i + 1] = g
            pixels[i + 2] = b
        }
        return try rgbaPNGData(width: width, height: height, pixels: pixels)
    }

    static func rgbaPNGData(width: Int, height: Int, pixels: [UInt8]) throws -> Data {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        var pixels = pixels
        return try pixels.withUnsafeMutableBytes { raw -> Data in
            guard
                let ctx = CGContext(
                    data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: width * 4, space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                let image = ctx.makeImage()
            else { throw ThumbnailError.encodeFailed("test png context") }
            let out = NSMutableData()
            let dest = CGImageDestinationCreateWithData(
                out, UTType.png.identifier as CFString, 1, nil)!
            CGImageDestinationAddImage(dest, image, nil)
            guard CGImageDestinationFinalize(dest) else {
                throw ThumbnailError.encodeFailed("test png")
            }
            return out as Data
        }
    }
}
