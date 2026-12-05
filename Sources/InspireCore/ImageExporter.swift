import CoreGraphics
import Foundation
import ImageIO

public enum ExportFormat: String, CaseIterable, Sendable {
    case original
    case png
    case jpeg
    case webp

    public var title: String {
        switch self {
        case .original: "原件"
        case .png: "PNG"
        case .jpeg: "JPEG"
        case .webp: "WebP"
        }
    }

    public var fileExtension: String? {
        switch self {
        case .original: nil
        case .png: "png"
        case .jpeg: "jpg"
        case .webp: "webp"
        }
    }

    var typeIdentifier: String? {
        switch self {
        case .original: nil
        case .png: TypeIdentifier.png
        case .jpeg: TypeIdentifier.jpeg
        case .webp: TypeIdentifier.webP
        }
    }
}

public enum ImageExportError: Error, Equatable, CustomStringConvertible {
    case unsupportedFormat(String)
    case decodeFailed(String)
    case encodeFailed(String)
    case fileExists(String)
    case io(String)

    public var description: String {
        switch self {
        case .unsupportedFormat(let f): "Unsupported export format: \(f)"
        case .decodeFailed(let n): "Cannot decode image: \(n)"
        case .encodeFailed(let n): "Cannot encode image: \(n)"
        case .fileExists(let p): "Destination exists: \(p)"
        case .io(let detail): "Export failed: \(detail)"
        }
    }
}

/// 批量导出的格式转换层：原件直拷，其余走 ImageIO 重编码。
/// 同名不覆盖（抛 `.fileExists`），由调用方计数跳过——与「导出原件」语义一致。
public enum ImageExporter {
    /// WebP 编码依赖系统 ImageIO 是否注册了该目标类型；本机不具备时明确报不支持，
    /// 不静默产出损坏文件。
    public static func isFormatSupported(_ format: ExportFormat) -> Bool {
        guard let type = format.typeIdentifier else { return true }
        let identifiers = (CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? []
        return identifiers.contains(type)
    }

    @discardableResult
    public static func export(
        source: URL, to directory: URL, format: ExportFormat,
        quality: Double = 0.9, baseName: String? = nil
    ) throws -> URL {
        let fm = FileManager.default
        if format == .original {
            let dest = directory.appendingPathComponent(
                baseName ?? source.lastPathComponent)
            guard !fm.fileExists(atPath: dest.path) else {
                throw ImageExportError.fileExists(dest.path)
            }
            do {
                try fm.copyItem(at: source, to: dest)
                return dest
            } catch {
                throw ImageExportError.io("\(error)")
            }
        }

        guard let type = format.typeIdentifier, isFormatSupported(format) else {
            throw ImageExportError.unsupportedFormat(format.title)
        }
        guard let imageSource = CGImageSourceCreateWithURL(source as CFURL, nil),
            let image = CGImageSourceCreateImageAtIndex(imageSource, 0, nil)
        else {
            throw ImageExportError.decodeFailed(source.lastPathComponent)
        }

        let stem = baseName.map { ($0 as NSString).deletingPathExtension }
            ?? source.deletingPathExtension().lastPathComponent
        let dest = directory
            .appendingPathComponent(stem)
            .appendingPathExtension(format.fileExtension ?? "png")
        guard !fm.fileExists(atPath: dest.path) else {
            throw ImageExportError.fileExists(dest.path)
        }
        guard
            let destination = CGImageDestinationCreateWithURL(
                dest as CFURL, type as CFString, 1, nil)
        else {
            throw ImageExportError.encodeFailed("destination \(dest.lastPathComponent)")
        }
        var options: [CFString: Any] = [:]
        if format == .jpeg || format == .webp {
            options[kCGImageDestinationLossyCompressionQuality] = quality
        }
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            do {
                try fm.removeItem(at: dest)
            } catch {
                NSLog("export: cleanup partial \(dest.lastPathComponent) failed: \(error)")
            }
            throw ImageExportError.encodeFailed(source.lastPathComponent)
        }
        return dest
    }
}
