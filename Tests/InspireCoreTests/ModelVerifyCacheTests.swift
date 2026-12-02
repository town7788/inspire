import Foundation
import TestKit

@testable import InspireCore

/// verify 校验缓存（T21）：命中缓存不重算 SHA-256，指纹/钉版签名变化即失效。
/// 探针思路——同尺寸改写文件内容后把 mtime 还原到秒级原值：命中的结论不变，
/// 一旦真的重算哈希必然变成 hashMismatch，无需注入计时器。
struct ModelVerifyCacheTests {
    private static let modelID = "clip-vit"

    private func makeManager(root: URL) throws -> ModelBundleManager {
        let manager = ModelBundleManager(installRoot: root)
        let payload = Data("model-bytes".utf8)
        let json = """
        [
          {
            "id": "clip-vit",
            "repo": "example/clip-vit",
            "revision": "abc123",
            "files": [
              {"path": "model.onnx", "sha256": "\(Integrity.sha256(of: payload))",
               "size": \(payload.count)}
            ],
            "license": "Apache-2.0",
            "task": "embedding"
          }
        ]
        """
        _ = try manager.loadManifest(from: Data(json.utf8))
        return manager
    }

    /// 在安装目录写出与清单一致的正确文件。
    @discardableResult
    private func installModel(_ manager: ModelBundleManager) throws -> URL {
        let dir = manager.installationDirectory(for: Self.modelID)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("model.onnx")
        try Data("model-bytes".utf8).write(to: url)
        return url
    }

    /// 同尺寸改动内容 + 还原 mtime：stat 指纹不变，只有真重算哈希才能发现。
    private func corruptKeepingStamp(_ url: URL) throws {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let mtime = try unwrap(attrs[.modificationDate] as? Date, "source mtime")
        try Data("MODEL-BYTES".utf8).write(to: url)
        try FileManager.default.setAttributes(
            [.modificationDate: mtime], ofItemAtPath: url.path)
    }

    private func cachedRecord(
        _ manager: ModelBundleManager, modelID: String = ModelVerifyCacheTests.modelID
    ) -> VerifyCacheRecord? {
        ModelBundleManager.loadVerifyCache(at: manager.verifyCacheURL)[modelID]
    }

    func testFirstVerifyWritesCacheEntry() throws {
        let root = try TestSupport.tempDir()
        let manager = try makeManager(root: root)
        try installModel(manager)

        expectEqual(manager.verifyCacheURL.lastPathComponent, ".verify-cache.json")
        expectFalse(
            FileManager.default.fileExists(atPath: manager.verifyCacheURL.path),
            "cache file absent before first verify")

        expectEqual(try manager.verify(modelID: Self.modelID), .ok)

        let record = try unwrap(cachedRecord(manager), "cache entry written")
        expectEqual(record.status, "ok")
        expectEqual(record.files.count, 1)
        expectEqual(record.files.first?.path, "model.onnx")
        expectEqual(record.files.first?.size, 11)
        expectGreaterThan(record.pin.count, 0, "pin signature recorded")
    }

    func testSecondVerifyHitsCacheWithoutHashing() throws {
        let root = try TestSupport.tempDir()
        let manager = try makeManager(root: root)
        let url = try installModel(manager)
        expectEqual(try manager.verify(modelID: Self.modelID), .ok)

        // 内容已坏但 size/mtime 不变：命中缓存则仍报 ok，重算哈希必然报 hashMismatch。
        try corruptKeepingStamp(url)
        expectEqual(
            try manager.verify(modelID: Self.modelID), .ok,
            "unchanged stat fingerprint must reuse cached ok")
    }

    func testVerifyRecomputesAfterMtimeChange() throws {
        let root = try TestSupport.tempDir()
        let manager = try makeManager(root: root)
        let url = try installModel(manager)
        expectEqual(try manager.verify(modelID: Self.modelID), .ok)

        // mtime 是秒级指纹：同秒内改写不改变指纹，故显式把 mtime 推后 5 秒。
        let before = try FileManager.default.attributesOfItem(atPath: url.path)
        let oldMtime = try unwrap(before[.modificationDate] as? Date, "mtime before")
        try Data("MODEL-BYTES".utf8).write(to: url)
        try FileManager.default.setAttributes(
            [.modificationDate: oldMtime.addingTimeInterval(5)], ofItemAtPath: url.path)

        let status = try manager.verify(modelID: Self.modelID)
        guard case .hashMismatch(let mismatches) = status else {
            fail("mtime change must invalidate cache, got \(status)")
            return
        }
        expectEqual(mismatches.first?.path, "model.onnx")

        // 结论也要回写：坏文件的 hashMismatch 再次命中缓存（同样不改 stat）。
        expectEqual(cachedRecord(manager)?.status, "hashMismatch")
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let mtime = try unwrap(attrs[.modificationDate] as? Date, "mtime")
        try FileManager.default.setAttributes(
            [.modificationDate: mtime], ofItemAtPath: url.path)
        guard case .hashMismatch = try manager.verify(modelID: Self.modelID) else {
            fail("cached hashMismatch must be reused")
            return
        }
    }

    func testCorruptCacheFileFallsBackToRealHash() throws {
        let root = try TestSupport.tempDir()
        let manager = try makeManager(root: root)
        try installModel(manager)
        try Data("{ not json".utf8).write(to: manager.verifyCacheURL)

        expectEqual(
            try manager.verify(modelID: Self.modelID), .ok,
            "corrupt cache must not turn an installed model into notInstalled")
        expectEqual(cachedRecord(manager)?.status, "ok", "corrupt cache rewritten")
    }

    func testUnwritableCacheDoesNotBlockVerify() throws {
        let root = try TestSupport.tempDir()
        let manager = try makeManager(root: root)
        try installModel(manager)
        // 缓存位被同名目录占住：读失败、写失败都不许影响结论。
        try FileManager.default.createDirectory(
            at: manager.verifyCacheURL, withIntermediateDirectories: true)

        expectEqual(try manager.verify(modelID: Self.modelID), .ok)
    }

    func testInvalidateCacheEntryForcesRehash() throws {
        let root = try TestSupport.tempDir()
        let manager = try makeManager(root: root)
        let url = try installModel(manager)
        expectEqual(try manager.verify(modelID: Self.modelID), .ok)
        try corruptKeepingStamp(url)

        manager.invalidateVerifyCache(modelID: Self.modelID)
        expect(cachedRecord(manager) == nil, "entry cleared after invalidate")

        guard case .hashMismatch = try manager.verify(modelID: Self.modelID) else {
            fail("invalidate must force a real hash pass")
            return
        }
    }

    func testDeletedInstallInvalidatesCachedOk() throws {
        let root = try TestSupport.tempDir()
        let manager = try makeManager(root: root)
        let url = try installModel(manager)
        expectEqual(try manager.verify(modelID: Self.modelID), .ok)

        try FileManager.default.removeItem(at: url.deletingLastPathComponent())

        let status = try manager.verify(modelID: Self.modelID)
        guard case .notInstalled(let missing) = status else {
            fail("deleted install must invalidate cached ok, got \(status)")
            return
        }
        expectEqual(missing, ["model.onnx"])
        expectEqual(cachedRecord(manager)?.status, "notInstalled")
    }

    func testManifestPinChangeInvalidatesCache() throws {
        let root = try TestSupport.tempDir()
        let manager = try makeManager(root: root)
        try installModel(manager)
        expectEqual(try manager.verify(modelID: Self.modelID), .ok)

        // 同一份字节、清单却钉了别的 sha256（换模型版本）：文件 stat 未变也必须重算。
        let otherSHA = String(repeating: "c", count: 64)
        let json = """
        [
          {
            "id": "clip-vit",
            "repo": "example/clip-vit",
            "revision": "def456",
            "files": [
              {"path": "model.onnx", "sha256": "\(otherSHA)", "size": 11}
            ],
            "license": "Apache-2.0",
            "task": "embedding"
          }
        ]
        """
        _ = try manager.loadManifest(from: Data(json.utf8))
        guard case .hashMismatch = try manager.verify(modelID: Self.modelID) else {
            fail("pin change must invalidate cache")
            return
        }
    }
}
