import Foundation
import TestKit

@testable import InspireCore

/// UI-P0 M2：导出的覆盖语义 = 先落临时件再原子替换，绝不「先删目标」。
final class AtomicFileCopyTests {
    func testReplacingExistingTargetSwapsContent() throws {
        let dir = try TestSupport.tempDir("atomic-copy-swap")
        let source = dir.appendingPathComponent("src.bin")
        let dest = dir.appendingPathComponent("dest.bin")
        try Data("new".utf8).write(to: source)
        try Data("old".utf8).write(to: dest)

        let written = try AtomicFileCopy.replacing(dest, with: source)

        expectEqual(try String(contentsOf: written, encoding: .utf8), "new")
        expectEqual(try String(contentsOf: dest, encoding: .utf8), "new")
        expectEqual(try stagingLeftovers(in: dir).count, 0)
    }

    func testReplacingLeavesTargetIntactWhenCopyFails() throws {
        let dir = try TestSupport.tempDir("atomic-copy-fail")
        let missing = dir.appendingPathComponent("missing.bin")
        let dest = dir.appendingPathComponent("dest.bin")
        try Data("keep".utf8).write(to: dest)

        expectThrows(try AtomicFileCopy.replacing(dest, with: missing))

        expectEqual(try String(contentsOf: dest, encoding: .utf8), "keep")
        expectEqual(try stagingLeftovers(in: dir).count, 0)
    }

    func testReplacingCreatesTargetWhenAbsent() throws {
        let dir = try TestSupport.tempDir("atomic-copy-create")
        let source = dir.appendingPathComponent("src.bin")
        let dest = dir.appendingPathComponent("sub.bin")
        try Data("fresh".utf8).write(to: source)

        try AtomicFileCopy.replacing(dest, with: source)

        expectEqual(try String(contentsOf: dest, encoding: .utf8), "fresh")
        expectEqual(try stagingLeftovers(in: dir).count, 0)
    }

    /// 临时件按设计落在目标同目录（跨卷会失去原子性），收尾必须不留残渣。
    private func stagingLeftovers(in dir: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasPrefix(".inspire-copy-") }
    }
}
