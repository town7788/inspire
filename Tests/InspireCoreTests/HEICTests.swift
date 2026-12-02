import CoreGraphics
import Foundation
import ImageIO
import TestKit
import UniformTypeIdentifiers

@testable import InspireCore

/// T5 macOS 坑位（S2.2）：HEIC 夹具——缩略图方向（EXIF orientation）与尺寸/比例。
/// 夹具自造：PNG → ImageIO 编码 HEIC（可写 orientation），不依赖外部样张。
final class HEICTests {
    private func writeHEIC(from png: URL, to heic: URL, orientation: UInt32? = nil) throws {
        guard
            let src = CGImageSourceCreateWithURL(png as CFURL, nil),
            let image = CGImageSourceCreateImageAtIndex(src, 0, nil)
        else {
            fail("cannot read fixture png \(png.path)")
            return
        }
        guard
            let dest = CGImageDestinationCreateWithURL(
                heic as CFURL, UTType.heic.identifier as CFString, 1, nil)
        else {
            fail("heic encode unavailable on this host")
            return
        }
        var props: [CFString: Any] = [:]
        if let orientation {
            props[kCGImagePropertyOrientation] = orientation
        }
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            fail("heic encode failed")
            return
        }
    }

    // 尺寸：200×100（2:1）HEIC → 最长边 64 的缩略图必须保持比例 64×32。
    func testHeicThumbnailPreservesAspectAndMaxSize() throws {
        let dir = try TestSupport.tempDir()
        let png = try TestSupport.makePNG(
            at: dir.appendingPathComponent("wide.png"),
            width: 200, height: 100, r: 200, g: 40, b: 40)
        let heic = dir.appendingPathComponent("wide.heic")
        try writeHEIC(from: png, to: heic)

        let out = dir.appendingPathComponent("wide_thumb.png")
        try Thumbnailer.generate(from: heic, to: out, maxSize: 64)
        let size = try unwrap(Thumbnailer.pixelSize(of: out))
        expectEqual(size.width, 64)
        expectEqual(size.height, 32)
    }

    // 方向：存储像素 200×100 + EXIF orientation 6 → 显示为 100×200 竖图；
    // 缩略图必须应用方向（WithTransform），输出 32×64。
    func testHeicThumbnailAppliesExifOrientation() throws {
        let dir = try TestSupport.tempDir()
        let png = try TestSupport.makePNG(
            at: dir.appendingPathComponent("rot.png"),
            width: 200, height: 100, r: 40, g: 80, b: 200)
        let heic = dir.appendingPathComponent("rot.heic")
        try writeHEIC(from: png, to: heic, orientation: 6)

        let out = dir.appendingPathComponent("rot_thumb.png")
        try Thumbnailer.generate(from: heic, to: out, maxSize: 64)
        let size = try unwrap(Thumbnailer.pixelSize(of: out))
        expectEqual(size.width, 32, "orientation applied → portrait width")
        expectEqual(size.height, 64, "orientation applied → portrait height")
    }
}
