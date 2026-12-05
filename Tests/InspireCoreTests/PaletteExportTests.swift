import Foundation
import InspireCore
import TestKit

/// v0.3.5 配色导出：HEX / CSS / ASE 三种形态。
final class PaletteExportTests {
    private let palette = ["#FF8800", "00AAFF", "#abc"]

    func testRGBParsingNormalizesShorthandAndCase() throws {
        let short = try PaletteExport.rgb(from: "#abc")
        expectEqual(short.0, 0xAA)
        expectEqual(short.1, 0xBB)
        expectEqual(short.2, 0xCC)
        expectEqual(try PaletteExport.rgb(from: "00aaff").2, 0xFF)
        do {
            _ = try PaletteExport.rgb(from: "#GG0000")
            fail("expected invalidColor")
        } catch PaletteExportError.invalidColor {
        }
    }

    func testHexListIsOnePerLineAndNormalized() throws {
        let text = try PaletteExport.hexList(palette)
        expectEqual(text, "#FF8800\n#00AAFF\n#AABBCC\n")
    }

    func testCSSUsesNumberedCustomProperties() throws {
        let text = try PaletteExport.css(["#FF8800"], prefix: "brand")
        expectEqual(text, ":root {\n    --brand-1: #FF8800;\n}\n")
    }

    func testEmptyPaletteThrows() throws {
        do {
            _ = try PaletteExport.hexList([])
            fail("expected emptyPalette")
        } catch PaletteExportError.emptyPalette {
        }
    }

    func testASEHeaderAndBlockCount() throws {
        let data = try PaletteExport.ase(palette, groupName: "测试")
        expectEqual(String(decoding: data.prefix(4), as: UTF8.self), "ASEF")
        // 版本 1.0
        expectEqual(Array(data[4..<8]), [0x00, 0x01, 0x00, 0x00])
        // 块数 = 分组开始 + N 色 + 分组结束
        let blocks = data[8..<12].reduce(0) { ($0 << 8) | Int($1) }
        expectEqual(blocks, palette.count + 2)
        // 末尾是分组结束块
        expectEqual(Array(data.suffix(6)), [0xC0, 0x02, 0x00, 0x00, 0x00, 0x00])
    }

    func testExportDispatchesByFormat() throws {
        let hex = try PaletteExport.export(["#FFFFFF"], format: .hex)
        expectEqual(String(decoding: hex, as: UTF8.self), "#FFFFFF\n")
        let css = try PaletteExport.export(["#FFFFFF"], format: .css)
        expect(String(decoding: css, as: UTF8.self).contains("--color-1: #FFFFFF;"))
        let ase = try PaletteExport.export(["#FFFFFF"], format: .ase)
        expectEqual(String(decoding: ase.prefix(4), as: UTF8.self), "ASEF")
    }
}
