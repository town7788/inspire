import Foundation
import TestKit

@testable import InspireCore

struct ModelBundleManagerTests {
    private static let validSHA = String(repeating: "a", count: 64)

    private func sampleManifestJSON(
        license: String = "Apache-2.0",
        sha: String = ModelBundleManagerTests.validSHA,
        size: Int = 1024
    ) -> String {
        """
        [
          {
            "id": "clip-vit",
            "repo": "example/clip-vit",
            "revision": "abc123",
            "files": [
              {"path": "model.onnx", "sha256": "\(sha)", "size": \(size)}
            ],
            "license": "\(license)",
            "task": "embedding"
          }
        ]
        """
    }

    func testParseArrayManifest() throws {
        let data = Data(sampleManifestJSON().utf8)
        let manifest = try ModelManifest.parse(data)
        expectEqual(manifest.models.count, 1)
        let m = manifest.models[0]
        expectEqual(m.id, "clip-vit")
        expectEqual(m.repo, "example/clip-vit")
        expectEqual(m.revision, "abc123")
        expectEqual(m.license, "Apache-2.0")
        expectEqual(m.task, "embedding")
        expectEqual(m.files.first?.path, "model.onnx")
        expectEqual(m.files.first?.size, 1024)
    }

    func testParseWrappedManifest() throws {
        let json = #"{"models":[]}"#
        let manifest = try ModelManifest.parse(Data(json.utf8))
        expectEqual(manifest.models.count, 0)
    }

    func testValidateRejectsMissingLicense() {
        let json = sampleManifestJSON(license: "  ")
        do {
            let m = try ModelManifest.parse(Data(json.utf8))
            _ = try ModelManifestValidator.validate(m)
            fail("expected missingLicense")
        } catch let ModelBundleError.missingLicense(id) {
            expectEqual(id, "clip-vit")
        } catch {
            fail("wrong error: \(error)")
        }
    }

    func testValidateRejectsBadSHA256() {
        let json = sampleManifestJSON(sha: "zz-not-hex")
        do {
            let m = try ModelManifest.parse(Data(json.utf8))
            _ = try ModelManifestValidator.validate(m)
            fail("expected invalidSHA256")
        } catch let ModelBundleError.invalidSHA256(id, path) {
            expectEqual(id, "clip-vit")
            expectEqual(path, "model.onnx")
        } catch {
            fail("wrong error: \(error)")
        }
    }

    func testValidateRejectsZeroSize() {
        let json = sampleManifestJSON(size: 0)
        do {
            let m = try ModelManifest.parse(Data(json.utf8))
            _ = try ModelManifestValidator.validate(m)
            fail("expected invalidSize")
        } catch let ModelBundleError.invalidSize(id, _) {
            expectEqual(id, "clip-vit")
        } catch {
            fail("wrong error: \(error)")
        }
    }

    func testValidateRejectsDuplicateIDs() {
        let json = """
        [
          {"id":"x","repo":"r","revision":"1","files":[],"license":"MIT","task":"t"},
          {"id":"x","repo":"r","revision":"1","files":[],"license":"MIT","task":"t"}
        ]
        """
        do {
            let m = try ModelManifest.parse(Data(json.utf8))
            _ = try ModelManifestValidator.validate(m)
            fail("expected duplicateID")
        } catch let ModelBundleError.duplicateID(id) {
            expectEqual(id, "x")
        } catch {
            fail("wrong error: \(error)")
        }
    }

    func testVerifyNotInstalledWhenFileMissing() throws {
        let root = try TestSupport.tempDir()
        let manager = ModelBundleManager(installRoot: root)
        _ = try manager.loadManifest(from: Data(sampleManifestJSON().utf8))
        let installation = try manager.installation(for: "clip-vit")
        let status = manager.verify(installation: installation)
        guard case .notInstalled(let missing) = status else {
            fail("expected notInstalled, got \(status)")
            return
        }
        expectEqual(missing, ["model.onnx"])
    }

    func testVerifyOKWhenHashMatches() throws {
        let root = try TestSupport.tempDir()
        let manager = ModelBundleManager(installRoot: root)
        let payload = Data("model-bytes".utf8)
        let sha = Integrity.sha256(of: payload)
        let json = sampleManifestJSON(sha: sha, size: payload.count)
        _ = try manager.loadManifest(from: Data(json.utf8))

        let installDir = manager.installationDirectory(for: "clip-vit")
        try FileManager.default.createDirectory(
            at: installDir, withIntermediateDirectories: true)
        try payload.write(to: installDir.appendingPathComponent("model.onnx"))

        let status = try manager.verify(modelID: "clip-vit")
        expectEqual(status, .ok)
    }

    func testVerifyDetectsHashMismatch() throws {
        let root = try TestSupport.tempDir()
        let manager = ModelBundleManager(installRoot: root)
        let payload = Data("model-bytes".utf8)
        let wrongSHA = String(repeating: "b", count: 64)
        let json = sampleManifestJSON(sha: wrongSHA, size: payload.count)
        _ = try manager.loadManifest(from: Data(json.utf8))

        let installDir = manager.installationDirectory(for: "clip-vit")
        try FileManager.default.createDirectory(
            at: installDir, withIntermediateDirectories: true)
        try payload.write(to: installDir.appendingPathComponent("model.onnx"))

        let status = try manager.verify(modelID: "clip-vit")
        guard case .hashMismatch(let mismatches) = status else {
            fail("expected hashMismatch, got \(status)")
            return
        }
        expectEqual(mismatches.count, 1)
        expectEqual(mismatches.first?.path, "model.onnx")
        expectEqual(mismatches.first?.expected, wrongSHA)
        expectEqual(
            mismatches.first?.actual, Integrity.sha256(of: payload).lowercased())
    }

    func testInstallRootConvention() {
        let manager = ModelBundleManager(
            installRoot: URL(fileURLWithPath: "/tmp/models"))
        expectEqual(
            manager.installationDirectory(for: "clip-vit").path,
            "/tmp/models/clip-vit")
    }

    // MARK: M4 防路径穿越

    private func makeInstallation(rootPath: String) -> ModelInstallation {
        ModelInstallation(
            bundle: ModelBundleEntry(
                id: "clip-vit", repo: "r", revision: "rev", files: [],
                license: "MIT", task: "t"),
            rootURL: URL(fileURLWithPath: rootPath, isDirectory: true))
    }

    func testFileURLRejectsDotDotTraversal() {
        let installation = makeInstallation(rootPath: "/tmp/models/clip-vit")
        do {
            _ = try installation.fileURL(relativePath: "../../etc/passwd")
            fail("expected pathTraversal")
        } catch let ModelBundleError.pathTraversal(path) {
            expectEqual(path, "../../etc/passwd")
        } catch {
            fail("wrong error: \(error)")
        }
    }

    func testFileURLAcceptsPathInsideRoot() throws {
        let installation = makeInstallation(rootPath: "/tmp/models/clip-vit")
        let url = try installation.fileURL(relativePath: "sub/model.onnx")
        expectEqual(url.path, "/tmp/models/clip-vit/sub/model.onnx")
        expect(
            url.path.hasPrefix("/tmp/models/clip-vit/"),
            "resolved path stays under root")
    }

    // MARK: M3b 仓库实条目清单（审计通过的下载清单）

    func testRepoModelsJSONSkeletonParses() throws {
        let thisFile = URL(fileURLWithPath: "\(#filePath)")
        let repoRoot = thisFile
            .deletingLastPathComponent()  // Tests/InspireCoreTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // repo root
        let data = try Data(contentsOf: repoRoot.appendingPathComponent("models.json"))
        let manifest = try ModelManifest.parse(data)
        try ModelManifestValidator.validate(manifest)
        expectEqual(manifest.models.count, 4, "audit-approved entries")
        expectEqual(
            manifest.models.map(\.id).sorted(),
            ["pp-ocrv6-det-small", "pp-ocrv6-rec-small", "siglip2-vision-b16-224", "wd-convnext-tagger-v3"])
        for model in manifest.models {
            expect(!model.license.isEmpty, "\(model.id) carries SPDX license")
            expect(!model.files.isEmpty, "\(model.id) pins at least one file")
        }
    }

    /// 仓库清单必须含 LocalTaggerBackend 接线的 tagger 实条目。
    func testRepoModelsJSONContainsTaggerEntry() throws {
        let thisFile = URL(fileURLWithPath: "\(#filePath)")
        let repoRoot = thisFile
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let data = try Data(contentsOf: repoRoot.appendingPathComponent("models.json"))
        let manifest = try ModelManifest.parse(data)
        let tagger = manifest.models.first { $0.id == LocalTaggerBackend.defaultModelID }
        let entry = try unwrap(tagger, "tagger entry present in models.json")
        expectEqual(entry.task, "tagging")
        expectEqual(entry.license, "Apache-2.0")
    }

    func testInstalledFileURLResolvesNestedManifestPath() throws {
        // 清单里的模型可能落在子目录（真实条目 siglip2 就是 onnx/vision_model.onnx）。
        let json = """
        [
          {
            "id": "siglip",
            "repo": "example/siglip",
            "revision": "rev1",
            "files": [
              {"path": "onnx/vision_model.onnx", "sha256": "\(Self.validSHA)", "size": 8}
            ],
            "license": "Apache-2.0",
            "task": "embedding"
          }
        ]
        """
        let root = try TestSupport.tempDir()
        let manager = ModelBundleManager(installRoot: root)
        _ = try manager.loadManifest(from: Data(json.utf8))
        let nested = manager.installationDirectory(for: "siglip")
            .appendingPathComponent("onnx/vision_model.onnx")
        try FileManager.default.createDirectory(
            at: nested.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("weights".utf8).write(to: nested)

        let resolved = try manager.installedFileURL(
            modelID: "siglip", fileName: "vision_model.onnx")
        expectEqual(resolved.path, nested.path)
    }

    func testInstalledFileURLRejectsUnknownFileName() throws {
        let root = try TestSupport.tempDir()
        let manager = ModelBundleManager(installRoot: root)
        _ = try manager.loadManifest(from: Data(sampleManifestJSON().utf8))
        do {
            _ = try manager.installedFileURL(modelID: "clip-vit", fileName: "nope.onnx")
            fail("expected malformedManifest for unknown file name")
        } catch let ModelBundleError.malformedManifest(detail) {
            expect(detail.contains("nope.onnx"), "error should name the missing file")
        } catch {
            fail("wrong error: \(error)")
        }
    }
}
