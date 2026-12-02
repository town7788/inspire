import Foundation
import TestKit

@testable import InspireCore

/// T23：从 URL 安装 + 更新检查（v0.2.1 spec S3/S4）。网络层全部走
/// `DownloadStubURLProtocol` 桩（ModelDownloadTests 里那份），严禁真网。
struct PluginRemoteTests {
    // MARK: - 夹具

    private func runZip(archive: URL, from parent: URL, entries: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.arguments = ["-r", "-q", archive.path] + entries
        process.currentDirectoryURL = parent
        do {
            try process.run()
        } catch {
            throw PluginRemoteError.io("zip fixture: \(error)")
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw PluginRemoteError.io("zip fixture exit \(process.terminationStatus)")
        }
    }

    /// 造一个 zip 包并返回字节（桩据此回放，包本身不落用户目录）。
    private func packageBytes(
        id: String, version: String,
        files: [String: String] = ["index.html": "<html>hello</html>"]
    ) throws -> Data {
        let parent = try TestSupport.tempDir("plugin-remote-\(UUID().uuidString)")
        let payload = parent.appendingPathComponent("payload", isDirectory: true)
        try FileManager.default.createDirectory(at: payload, withIntermediateDirectories: true)
        let manifest = """
            {"schema": 1, "id": "\(id)", "name": "Remote", "version": "\(version)",
             "entry": "index.html", "type": "window"}
            """
        try manifest.write(
            to: payload.appendingPathComponent("manifest.json"), atomically: true,
            encoding: .utf8)
        for (path, content) in files {
            let url = payload.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try content.write(to: url, atomically: true, encoding: .utf8)
        }
        let archive = parent.appendingPathComponent("pkg.zip")
        try runZip(archive: archive, from: parent, entries: ["payload"])
        return try Data(contentsOf: archive)
    }

    private func makeInstaller(
        root: URL, tempRoot: URL, maxBytes: Int64 = PluginRemoteInstaller.maxPackageBytes
    ) -> PluginRemoteInstaller {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DownloadStubURLProtocol.self]
        return PluginRemoteInstaller(
            root: root, tempRoot: tempRoot, sessionConfiguration: config,
            maxPackageBytes: maxBytes)
    }

    private var packageURL: String { "https://example.com/plugin.zip" }

    private func tempEntries(_ tempRoot: URL) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: tempRoot.path).sorted()) ?? []
    }

    private func record(id: String, version: String, sourceURL: String?) -> PluginRecord {
        PluginRecord(
            manifest: PluginManifest(id: id, name: id, version: version, entry: "index.html"),
            installedAt: 0,
            directory: "/tmp/\(id)",
            sourceURL: sourceURL)
    }

    // MARK: - 版本比较

    func testVersionComparePatchBumpIsNewer() {
        expectEqual(PluginRemoteInstaller.compareVersion("1.0.0", "1.0.1"), .older)
        expectEqual(PluginRemoteInstaller.compareVersion("1.0.1", "1.0.0"), .newer)
    }

    /// 次版本必须按数值比：1.10 > 1.9，字符串比较会得出相反结论。
    func testVersionCompareMinorIsNumericNotLexical() {
        expectEqual(PluginRemoteInstaller.compareVersion("1.2", "1.10"), .older)
        expectEqual(PluginRemoteInstaller.compareVersion("1.10", "1.2"), .newer)
    }

    func testVersionCompareEqualAndMissingSegmentsAreSame() {
        expectEqual(PluginRemoteInstaller.compareVersion("1.2.3", "1.2.3"), .same)
        expectEqual(PluginRemoteInstaller.compareVersion("1.2", "1.2.0"), .same)
        expectEqual(PluginRemoteInstaller.compareVersion("2", "2.0.0"), .same)
    }

    func testVersionCompareNonNumericSegmentsCompareAsStrings() {
        expectEqual(PluginRemoteInstaller.compareVersion("1.0.alpha", "1.0.beta"), .older)
        expectEqual(PluginRemoteInstaller.compareVersion("1.0.beta", "1.0.alpha"), .newer)
    }

    // MARK: - 直链校验

    func testNonHTTPSURLRejectedWithoutNetworkRequest() async throws {
        let root = try TestSupport.tempDir("plugin-remote-store-\(UUID().uuidString)")
        let tempRoot = try TestSupport.tempDir("plugin-remote-tmp-\(UUID().uuidString)")
        DownloadStubURLProtocol.reset(action: .respond(status: 200, chunks: []))
        let installer = makeInstaller(root: root, tempRoot: tempRoot)

        do {
            _ = try await installer.install(from: "http://example.com/plugin.zip")
            fail("http should be rejected")
        } catch let error as PluginRemoteError {
            guard case .notHTTPS = error else { return fail("wrong error: \(error)") }
        }
        expectEqual(DownloadStubURLProtocol.requestCount, 0)
        expectEqual(try PluginStore(root: root).list(), [])
    }

    // MARK: - 下载限制与清理

    /// 单块 128KB 已越过 64KB 刷盘线：超限必须在下载中途抛错，而不是收完再判。
    func testOversizeDownloadAbortsAndLeavesNoTempFiles() async throws {
        let root = try TestSupport.tempDir("plugin-remote-store-\(UUID().uuidString)")
        let tempRoot = try TestSupport.tempDir("plugin-remote-tmp-\(UUID().uuidString)")
        let chunk = Data(repeating: 0x41, count: 128 * 1024)
        DownloadStubURLProtocol.reset(action: .respond(status: 200, chunks: [chunk, chunk]))
        let installer = makeInstaller(root: root, tempRoot: tempRoot, maxBytes: 1024)

        do {
            _ = try await installer.install(from: packageURL)
            fail("oversize package should be rejected")
        } catch let error as PluginRemoteError {
            guard case .tooLarge(let limit) = error else { return fail("wrong error: \(error)") }
            expectEqual(limit, 1024)
        }
        expectEqual(tempEntries(tempRoot), [])
        expectEqual(try PluginStore(root: root).list(), [])
    }

    func testDownloadFailureCleansTempFiles() async throws {
        let root = try TestSupport.tempDir("plugin-remote-store-\(UUID().uuidString)")
        let tempRoot = try TestSupport.tempDir("plugin-remote-tmp-\(UUID().uuidString)")
        DownloadStubURLProtocol.reset(action: .respond(status: 500, chunks: []))
        let installer = makeInstaller(root: root, tempRoot: tempRoot)

        do {
            _ = try await installer.install(from: packageURL)
            fail("http 500 should fail")
        } catch let error as PluginRemoteError {
            guard case .httpStatus(_, let status) = error else {
                return fail("wrong error: \(error)")
            }
            expectEqual(status, 500)
        }
        expectEqual(tempEntries(tempRoot), [])
    }

    // MARK: - 安装

    func testInstallFromURLRecordsSourceURL() async throws {
        let root = try TestSupport.tempDir("plugin-remote-store-\(UUID().uuidString)")
        let tempRoot = try TestSupport.tempDir("plugin-remote-tmp-\(UUID().uuidString)")
        let payload = try packageBytes(id: "com.example.remote", version: "1.0.0")
        DownloadStubURLProtocol.reset(action: .respond(status: 200, chunks: [payload]))
        let installer = makeInstaller(root: root, tempRoot: tempRoot)

        let record = try await installer.install(from: packageURL)
        expectEqual(record.manifest.id, "com.example.remote")
        expectEqual(record.sourceURL, packageURL)
        expect(FileManager.default.fileExists(atPath: try PluginStore(root: root).entryURL(for: record).path))
        // 换一个 store 实例读 registry：sourceURL 必须真落盘。
        let reloaded = try PluginStore(root: root).list()
        expectEqual(reloaded.count, 1)
        expectEqual(reloaded.first?.sourceURL, packageURL)
        expectEqual(tempEntries(tempRoot), [])
    }

    /// spec S3：旧 registry.json 没有 sourceURL 字段也要能解（nil）。
    func testRegistryWithoutSourceURLDecodes() throws {
        let root = try TestSupport.tempDir("plugin-remote-store-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("legacy.plugin", isDirectory: true),
            withIntermediateDirectories: true)
        let legacy = """
            {
              "plugins" : [
                {
                  "directory" : "\(root.path)/legacy.plugin",
                  "enabled" : true,
                  "installedAt" : 1700000000000,
                  "manifest" : {
                    "author" : "",
                    "description" : "",
                    "entry" : "index.html",
                    "id" : "legacy.plugin",
                    "kind" : "window",
                    "name" : "Legacy",
                    "permissions" : [],
                    "schema" : 1,
                    "source" : "inspire",
                    "version" : "0.9.0"
                  }
                }
              ],
              "schema" : 1
            }
            """
        try legacy.write(
            to: root.appendingPathComponent("registry.json"), atomically: true, encoding: .utf8)

        let listed = try PluginStore(root: root).list()
        expectEqual(listed.count, 1)
        expectEqual(listed.first?.manifest.version, "0.9.0")
        expect(listed.first?.sourceURL == nil)
    }

    // MARK: - 更新检查三态

    func testCheckUpdateReportsNewerVersionAvailable() async throws {
        let root = try TestSupport.tempDir("plugin-remote-store-\(UUID().uuidString)")
        let tempRoot = try TestSupport.tempDir("plugin-remote-tmp-\(UUID().uuidString)")
        let first = try packageBytes(id: "com.example.remote", version: "1.0.0")
        DownloadStubURLProtocol.reset(action: .respond(status: 200, chunks: [first]))
        let installer = makeInstaller(root: root, tempRoot: tempRoot)
        let installed = try await installer.install(from: packageURL)

        let second = try packageBytes(id: "com.example.remote", version: "1.0.1")
        DownloadStubURLProtocol.reset(action: .respond(status: 200, chunks: [second]))
        let status = await installer.checkUpdate(for: installed)

        expectEqual(status, .updateAvailable(version: "1.0.1"))
        expectEqual(tempEntries(tempRoot), [])
    }

    func testCheckUpdateReportsUpToDate() async throws {
        let root = try TestSupport.tempDir("plugin-remote-store-\(UUID().uuidString)")
        let tempRoot = try TestSupport.tempDir("plugin-remote-tmp-\(UUID().uuidString)")
        let payload = try packageBytes(id: "com.example.remote", version: "2.1.0")
        DownloadStubURLProtocol.reset(action: .respond(status: 200, chunks: [payload]))
        let installer = makeInstaller(root: root, tempRoot: tempRoot)
        let installed = try await installer.install(from: packageURL)

        DownloadStubURLProtocol.reset(action: .respond(status: 200, chunks: [payload]))
        let status = await installer.checkUpdate(for: installed)
        expectEqual(status, .upToDate(version: "2.1.0"))
    }

    func testCheckUpdateReportsCannotCheckWithReason() async throws {
        let root = try TestSupport.tempDir("plugin-remote-store-\(UUID().uuidString)")
        let tempRoot = try TestSupport.tempDir("plugin-remote-tmp-\(UUID().uuidString)")
        let payload = try packageBytes(id: "com.example.remote", version: "1.0.0")
        DownloadStubURLProtocol.reset(action: .respond(status: 200, chunks: [payload]))
        let installer = makeInstaller(root: root, tempRoot: tempRoot)
        let installed = try await installer.install(from: packageURL)

        DownloadStubURLProtocol.reset(action: .respond(status: 503, chunks: []))
        let status = await installer.checkUpdate(for: installed)
        guard case .cannotCheck(let reason) = status else {
            return fail("expected cannotCheck, got \(status)")
        }
        expect(reason.contains("503"), "reason should carry the http status: \(reason)")
        expectEqual(tempEntries(tempRoot), [])
    }

    func testCheckUpdateWithoutSourceURLReportsLocalInstall() async {
        let installer = PluginRemoteInstaller(root: URL(fileURLWithPath: "/tmp/unused-plugin-root"))
        DownloadStubURLProtocol.reset(action: .respond(status: 200, chunks: []))
        let status = await installer.checkUpdate(
            for: record(id: "local.plugin", version: "1.0.0", sourceURL: nil))
        expectEqual(status, .cannotCheck(reason: "本地安装，无更新源"))
        expectEqual(DownloadStubURLProtocol.requestCount, 0)
    }

    // MARK: - 一键更新

    func testUpdateReplacesInstalledPackageAndKeepsSourceURL() async throws {
        let root = try TestSupport.tempDir("plugin-remote-store-\(UUID().uuidString)")
        let tempRoot = try TestSupport.tempDir("plugin-remote-tmp-\(UUID().uuidString)")
        let first = try packageBytes(
            id: "com.example.remote", version: "1.0.0", files: ["index.html": "<html>v1</html>"])
        DownloadStubURLProtocol.reset(action: .respond(status: 200, chunks: [first]))
        let installer = makeInstaller(root: root, tempRoot: tempRoot)
        let installed = try await installer.install(from: packageURL)

        let second = try packageBytes(
            id: "com.example.remote", version: "1.0.1", files: ["index.html": "<html>v2</html>"])
        DownloadStubURLProtocol.reset(action: .respond(status: 200, chunks: [second]))
        let updated = try await installer.update(installed)

        expectEqual(updated.manifest.version, "1.0.1")
        expectEqual(updated.sourceURL, packageURL)
        let entry = try PluginStore(root: root).entryURL(for: updated)
        expectEqual(try String(contentsOf: entry, encoding: .utf8), "<html>v2</html>")
        expectEqual(try PluginStore(root: root).list().count, 1)
    }
}
