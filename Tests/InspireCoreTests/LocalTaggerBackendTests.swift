import CoreGraphics
import Foundation
import ImageIO
import TestKit
import UniformTypeIdentifiers

@testable import InspireCore

// MARK: - M3 session 缓存 / m3 EXIF 方向

struct LocalTaggerBackendTests {
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var _count = 0
        var count: Int {
            lock.lock()
            defer { lock.unlock() }
            return _count
        }
        func increment() {
            lock.lock()
            _count += 1
            lock.unlock()
        }
    }

    private struct CountingSession: OnnxInferring {
        let outputCount: Int
        func run(input: [Float], shape: [Int]) throws -> [Float] {
            [Float](repeating: 0.9, count: outputCount)
        }
    }

    /// 同实例两次 analyze 只允许调用一次 sessionProvider（session 只建一次）。
    func testAnalyzeBuildsSessionOncePerInstance() async throws {
        let dir = try TestSupport.tempDir("session-cache")
        defer { try? FileManager.default.removeItem(at: dir) }
        let modelURL = dir.appendingPathComponent("model.onnx")
        try Data("fake-model".utf8).write(to: modelURL)
        let image = try TestSupport.makePNG(
            at: dir.appendingPathComponent("probe.png"),
            width: 16, height: 16, r: 200, g: 40, b: 40)
        let counter = Counter()
        let tagger = LocalTaggerBackend(
            modelURL: modelURL, labels: ["cat", "dog"], inputSize: 8,
            sessionProvider: { _ in
                counter.increment()
                return CountingSession(outputCount: 2)
            })

        let first = try await tagger.analyze(imageURL: image)
        let second = try await tagger.analyze(imageURL: image)

        expectEqual(counter.count, 1, "second analyze must reuse cached session")
        expectEqual(first.status, .done)
        expectEqual(second.status, .done)
    }

    /// 安装变更（model.onnx 内容/mtime 变化）→ 旧缓存失效、重建 session。
    func testModelFileChangeRebuildsSession() async throws {
        let dir = try TestSupport.tempDir("session-invalidate")
        defer { try? FileManager.default.removeItem(at: dir) }
        let modelURL = dir.appendingPathComponent("model.onnx")
        try Data("v1".utf8).write(to: modelURL)
        let image = try TestSupport.makePNG(
            at: dir.appendingPathComponent("probe.png"),
            width: 16, height: 16, r: 40, g: 200, b: 40)
        let counter = Counter()
        let tagger = LocalTaggerBackend(
            modelURL: modelURL, labels: ["cat", "dog"], inputSize: 8,
            sessionProvider: { _ in
                counter.increment()
                return CountingSession(outputCount: 2)
            })

        _ = try await tagger.analyze(imageURL: image)
        try Data("v2-reinstalled-bytes".utf8).write(to: modelURL)
        _ = try await tagger.analyze(imageURL: image)

        expectEqual(counter.count, 2, "install change must invalidate cache")
    }

    /// EXIF orientation=6（顺时针转 90° 显示）：40×20 存储 → loadRGBA 须解出 20×40。
    func testLoadRGBAAppliesEXIFOrientation() throws {
        let dir = try TestSupport.tempDir("exif-orient")
        defer { try? FileManager.default.removeItem(at: dir) }
        let storedWidth = 40
        let storedHeight = 20
        let url = dir.appendingPathComponent("orient6.jpg")
        try Self.writeJPEG(
            at: url, width: storedWidth, height: storedHeight, orientation: 6)

        let rgba = try LocalTaggerBackend.loadRGBA(url: url)

        expectEqual(
            rgba.width, storedHeight,
            "orientation=6 must swap stored width/height")
        expectEqual(rgba.height, storedWidth)
        expectEqual(
            rgba.pixels.count, rgba.width * rgba.height * 4, "RGBA8 buffer size")
    }

    /// 写带 EXIF orientation 的 JPEG（ImageIO destination properties 嵌方向标签）。
    private static func writeJPEG(
        at url: URL, width: Int, height: Int, orientation: Int
    ) throws {
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            pixels[i] = 220
            pixels[i + 1] = 30
            pixels[i + 2] = 30
        }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let image: CGImage = try pixels.withUnsafeMutableBytes { raw -> CGImage in
            guard
                let ctx = CGContext(
                    data: raw.baseAddress, width: width, height: height,
                    bitsPerComponent: 8, bytesPerRow: width * 4, space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                let img = ctx.makeImage()
            else { throw TestKitError.unwrapFailed }
            return img
        }
        let out = NSMutableData()
        guard
            let dest = CGImageDestinationCreateWithData(
                out, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw TestKitError.unwrapFailed }
        CGImageDestinationAddImage(
            dest, image, [kCGImagePropertyOrientation: orientation] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw TestKitError.unwrapFailed
        }
        try out.write(to: url)
    }
}
