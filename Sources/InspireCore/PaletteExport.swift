import Foundation

/// 配色板导出：把素材的主色列表导出成设计工具能直接用的格式。
///
/// 背景：检查器里现在只能逐个点色块复制 HEX，要拿一整组配色去做设计稿得手敲。
/// 这里提供三种落地形态：
/// - `hex`：一行一个 `#RRGGBB`，贴哪都能用；
/// - `css`：`:root` 自定义属性，前端项目直接落盘；
/// - `ase`：Adobe Swatch Exchange，Photoshop / Illustrator / Sketch 可导入。
public enum PaletteExportFormat: String, CaseIterable, Sendable {
    case hex
    case css
    case ase

    public var fileExtension: String {
        switch self {
        case .hex: "txt"
        case .css: "css"
        case .ase: "ase"
        }
    }

    public var displayName: String {
        switch self {
        case .hex: "HEX 列表"
        case .css: "CSS 变量"
        case .ase: "Adobe ASE"
        }
    }
}

public enum PaletteExportError: Error, Equatable, CustomStringConvertible {
    case emptyPalette
    case invalidColor(String)

    public var description: String {
        switch self {
        case .emptyPalette: "没有可导出的颜色"
        case .invalidColor(let raw): "颜色格式非法: \(raw)"
        }
    }
}

public enum PaletteExport {
    /// 统一解析 `#RRGGBB` / `RRGGBB` / `#RGB`，输出 (r,g,b) 0–255。
    public static func rgb(from raw: String) throws -> (Int, Int, Int) {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if text.hasPrefix("#") { text.removeFirst() }
        if text.count == 3 {
            // #abc → #aabbcc
            text = text.map { "\($0)\($0)" }.joined()
        }
        guard text.count == 6, let value = Int(text, radix: 16) else {
            throw PaletteExportError.invalidColor(raw)
        }
        return ((value >> 16) & 0xFF, (value >> 8) & 0xFF, value & 0xFF)
    }

    public static func hexList(_ palette: [String]) throws -> String {
        guard !palette.isEmpty else { throw PaletteExportError.emptyPalette }
        let normalized = try palette.map { raw -> String in
            let (r, g, b) = try rgb(from: raw)
            return String(format: "#%02X%02X%02X", r, g, b)
        }
        return normalized.joined(separator: "\n") + "\n"
    }

    /// `--color-1: #RRGGBB;` 形式；序号从 1 起，与检查器展示顺序一致。
    public static func css(_ palette: [String], prefix: String = "color") throws -> String {
        guard !palette.isEmpty else { throw PaletteExportError.emptyPalette }
        var lines = [":root {"]
        for (index, raw) in palette.enumerated() {
            let (r, g, b) = try rgb(from: raw)
            let hex = String(format: "#%02X%02X%02X", r, g, b)
            lines.append("    --\(prefix)-\(index + 1): \(hex);")
        }
        lines.append("}")
        return lines.joined(separator: "\n") + "\n"
    }

    /// Adobe Swatch Exchange（ASEF）。结构刻意最小：一个分组 + N 个 RGB 色块。
    /// 参考：signature "ASEF"、大端 uint16 版本、uint32 块数；
    /// 每个色块 = type(0x0001) + 长度 + UTF-16BE 名称 + "RGB " + 3×float32。
    public static func ase(_ palette: [String], groupName: String = "Inspire") throws -> Data {
        guard !palette.isEmpty else { throw PaletteExportError.emptyPalette }

        var body = Data()
        // 分组开始块：type 0xC001
        var group = Data()
        group.append(uint16: 0x0001)  // 组内色块数（回填）
        var groupNameData = utf16BE(groupName)
        group.append(uint16: UInt16(groupNameData.count / 2))
        group.append(groupNameData)
        // 组名以 0x0000 结尾
        group.append(uint16: 0x0000)
        groupNameData = Data()
        body.append(uint16: 0xC001)
        body.append(uint32: UInt32(group.count))
        body.append(group)

        for raw in palette {
            let (r, g, b) = try rgb(from: raw)
            var block = Data()
            var name = utf16BE(String(format: "#%02X%02X%02X", r, g, b))
            block.append(uint16: UInt16(name.count / 2))
            block.append(name)
            name = Data()
            block.append(uint16: 0x0000)  // 名称结束
            block.append("RGB ".data(using: .ascii) ?? Data())
            block.append(float32: Float(r) / 255.0)
            block.append(float32: Float(g) / 255.0)
            block.append(float32: Float(b) / 255.0)
            block.append(uint16: 0x0002)  // 0=global, 1=spot, 2=normal
            body.append(uint16: 0x0001)
            body.append(uint32: UInt32(block.count))
            body.append(block)
        }
        // 分组结束块：type 0xC002，长度 0
        body.append(uint16: 0xC002)
        body.append(uint32: 0)

        var out = Data("ASEF".utf8)
        out.append(uint16: 0x0001)
        out.append(uint16: 0x0000)
        out.append(uint32: UInt32(palette.count + 2))  // 分组开始 + N 色块 + 分组结束
        out.append(body)
        return out
    }

    public static func export(
        _ palette: [String], format: PaletteExportFormat, groupName: String = "Inspire"
    ) throws -> Data {
        switch format {
        case .hex: return Data(try hexList(palette).utf8)
        case .css: return Data(try css(palette).utf8)
        case .ase: return try ase(palette, groupName: groupName)
        }
    }

    // MARK: - 二进制小工具（大端）

    private static func utf16BE(_ text: String) -> Data {
        var data = Data()
        for unit in text.utf16 {
            data.append(UInt8(unit >> 8))
            data.append(UInt8(unit & 0xFF))
        }
        return data
    }
}

extension Data {
    fileprivate mutating func append(uint16 value: UInt16) {
        append(UInt8(value >> 8))
        append(UInt8(value & 0xFF))
    }

    fileprivate mutating func append(uint32 value: UInt32) {
        append(UInt8((value >> 24) & 0xFF))
        append(UInt8((value >> 16) & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
        append(UInt8(value & 0xFF))
    }

    fileprivate mutating func append(float32 value: Float) {
        append(uint32: value.bitPattern)
    }
}
