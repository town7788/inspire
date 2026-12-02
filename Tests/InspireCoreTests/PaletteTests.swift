import Foundation
import TestKit

@testable import InspireCore

final class PaletteTests {
    func testTwoColorImageSplitsNearFiftyFifty() throws {
        let dir = try TestSupport.tempDir()
        let src = dir.appendingPathComponent("split.png")
        try TestSupport.makeSplitPNG(at: src, left: (255, 0, 0), right: (0, 0, 255))

        let result = try PaletteExtractor.extract(from: src)
        expectEqual(result.colors.count, 2)

        let first = result.colors[0]
        let second = result.colors[1]
        expectLessThan(abs(first.pct - 50), 2)
        expectLessThan(abs(second.pct - 50), 2)

        let hexes = Set(result.colors.map(\.hex))
        expect(hexes.contains("#FF0000"))
        expect(hexes.contains("#0000FF"))
        expect(Set(result.colors.map(\.name)).isSubset(of: ["红", "蓝", "深红", "深蓝"]))
    }

    func testSolidColorDominates() throws {
        let dir = try TestSupport.tempDir()
        let src = dir.appendingPathComponent("solid.png")
        try TestSupport.makePNG(at: src, width: 32, height: 32, r: 0, g: 128, b: 0)

        let result = try PaletteExtractor.extract(from: src)
        expectEqual(result.colors.count, 1)
        expectLessThan(abs(result.colors[0].pct - 100), 0.5)
        expectEqual(result.colors[0].hex, "#008000")
    }

    func testTenColorCap() throws {
        let dir = try TestSupport.tempDir()
        let src = dir.appendingPathComponent("noise.png")
        var pixels = [UInt8](repeating: 255, count: 64 * 64 * 4)
        for y in 0..<64 {
            for x in 0..<64 {
                let i = (y * 64 + x) * 4
                pixels[i] = UInt8(x * 4)
                pixels[i + 1] = UInt8(y * 4)
                pixels[i + 2] = UInt8((x + y) * 2)
            }
        }
        let data = try TestSupport.rgbaPNGData(width: 64, height: 64, pixels: pixels)
        try data.write(to: src)

        let result = try PaletteExtractor.extract(from: src)
        expectEqual(result.colors.count, 10)
        let sum = result.colors.map(\.pct).reduce(0, +)
        expectLessThan(abs(sum - 100), 1)
    }

    func testForegroundBackgroundDistinct() throws {
        let dir = try TestSupport.tempDir()
        let src = dir.appendingPathComponent("split.png")
        try TestSupport.makeSplitPNG(at: src, left: (255, 255, 255), right: (255, 0, 0))
        let result = try PaletteExtractor.extract(from: src)
        expectNotEqual(result.foregroundHex, result.backgroundHex)
        // 角落采样应判定白为背景。
        expectEqual(result.backgroundHex, "#FFFFFF")
        expectEqual(result.foregroundHex, "#FF0000")
    }

    func testHexRoundTrip() {
        let color = NamedColor(hex: "#FF8000", pct: 1, name: "橙")
        expectEqual(color.rgb, [255, 128, 0])
    }
}
