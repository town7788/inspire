import CoreGraphics
import Foundation
import ImageIO
import TestKit

@testable import InspireCore

/// 批量导出的格式转换层：原件直拷、其余重编码、同名不覆盖。
final class ImageExporterTests {
    private func makeSourcePNG(in dir: URL) throws -> URL {
        try TestSupport.makePNG(
            at: dir.appendingPathComponent("素材.png"), width: 24, height: 16,
            r: 20, g: 120, b: 220)
    }

    private func makeOutputDir(in dir: URL) throws -> URL {
        let out = dir.appendingPathComponent("export", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        return out
    }

    func testExportPNGProducesDecodableFile() throws {
        let dir = try TestSupport.tempDir()
        let src = try makeSourcePNG(in: dir)
        let out = try makeOutputDir(in: dir)

        let dest = try ImageExporter.export(source: src, to: out, format: .png)
        expect(FileManager.default.fileExists(atPath: dest.path))
        expectEqual(dest.pathExtension, "png")

        let decoder = try unwrap(CGImageSourceCreateWithURL(dest as CFURL, nil))
        expectNotNil(CGImageSourceCreateImageAtIndex(decoder, 0, nil))
    }

    func testExportJPEGUsesJPGExtension() throws {
        let dir = try TestSupport.tempDir()
        let src = try makeSourcePNG(in: dir)
        let out = try makeOutputDir(in: dir)

        let dest = try ImageExporter.export(source: src, to: out, format: .jpeg)
        expectEqual(dest.pathExtension, "jpg")
        expect(FileManager.default.fileExists(atPath: dest.path))
    }

    func testExportOriginalCopiesBytes() throws {
        let dir = try TestSupport.tempDir()
        let src = try makeSourcePNG(in: dir)
        let out = try makeOutputDir(in: dir)

        let dest = try ImageExporter.export(source: src, to: out, format: .original)
        expectEqual(dest.lastPathComponent, src.lastPathComponent)
        expectEqual(try Data(contentsOf: dest), try Data(contentsOf: src))
    }

    func testExportRefusesOverwrite() throws {
        let dir = try TestSupport.tempDir()
        let src = try makeSourcePNG(in: dir)
        let out = try makeOutputDir(in: dir)
        let occupied = out.appendingPathComponent("素材.png")
        try Data("occupied".utf8).write(to: occupied)

        expectThrows(try ImageExporter.export(source: src, to: out, format: .png)) { error in
            expectEqual(error as? ImageExportError, .fileExists(occupied.path))
        }
    }

    func testExportNonImageThrowsDecodeFailed() throws {
        let dir = try TestSupport.tempDir()
        let out = try makeOutputDir(in: dir)
        let src = dir.appendingPathComponent("note.txt")
        try Data("definitely not an image".utf8).write(to: src)

        expectThrows(try ImageExporter.export(source: src, to: out, format: .png)) { error in
            expectEqual(error as? ImageExportError, .decodeFailed(src.lastPathComponent))
        }
    }

    // WebP 依赖系统 ImageIO 是否注册该目标类型；两条分支都要能自证，不假设本机支持。
    func testExportWebPFollowsSystemSupport() throws {
        let dir = try TestSupport.tempDir()
        let src = try makeSourcePNG(in: dir)
        let out = try makeOutputDir(in: dir)

        if ImageExporter.isFormatSupported(.webp) {
            let dest = try ImageExporter.export(source: src, to: out, format: .webp)
            expectEqual(dest.pathExtension, "webp")
            expect(FileManager.default.fileExists(atPath: dest.path))
        } else {
            expectThrows(try ImageExporter.export(source: src, to: out, format: .webp)) {
                error in
                expectEqual(
                    error as? ImageExportError, .unsupportedFormat(ExportFormat.webp.title))
            }
        }
    }
}
