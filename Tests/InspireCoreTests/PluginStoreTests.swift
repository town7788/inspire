import Foundation
import TestKit

@testable import InspireCore

/// T2：插件 manifest 解析 + 安装事务 + registry（m6-plugin-marketplace 第 1、2 节）。
final class PluginStoreTests {
    // MARK: - 夹具

    /// 用 /usr/bin/zip 打包（禁自写 ZIP 编码器）；`storeSymlinks` 对应 -y：原样存链接。
    private func zip(
        _ payload: URL, as name: String, in parent: URL, storeSymlinks: Bool = false,
        extraEntries: [String] = []
    ) throws -> URL {
        let pack = parent.appendingPathComponent(name)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        var arguments = ["-r", "-q"]
        if storeSymlinks { arguments.append("-y") }
        arguments.append(contentsOf: [pack.path, payload.lastPathComponent])
        arguments.append(contentsOf: extraEntries)
        process.arguments = arguments
        process.currentDirectoryURL = parent
        do {
            try process.run()
        } catch {
            throw PluginStoreError.unzipFailed("zip fixture: \(error)")
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw PluginStoreError.unzipFailed("zip fixture exit \(process.terminationStatus)")
        }
        return pack
    }

    @discardableResult
    private func makePayload(
        _ parent: URL, name: String = "payload", manifest: String,
        files: [String: String] = ["index.html": "<html>hello</html>"]
    ) throws -> URL {
        let dir = parent.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try manifest.write(
            to: dir.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        for (path, content) in files {
            let url = dir.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try content.write(to: url, atomically: true, encoding: .utf8)
        }
        return dir
    }

    private func makePackage(
        named name: String, manifest: String,
        files: [String: String] = ["index.html": "<html>hello</html>"]
    ) throws -> URL {
        let parent = try TestSupport.tempDir("plugin-pack-\(UUID().uuidString)")
        let payload = try makePayload(parent, manifest: manifest, files: files)
        return try zip(payload, as: name, in: parent)
    }

    private func makeStore() throws -> PluginStore {
        PluginStore(root: try TestSupport.tempDir("plugin-store-\(UUID().uuidString)"))
    }

    private var genericManifest: String {
        """
        {
            "schema": 1,
            "id": "com.example.hello",
            "name": "Hello",
            "version": "1.2.3",
            "description": "一句话说明",
            "author": "作者",
            "entry": "index.html",
            "icon": "icon.png",
            "type": "inspector",
            "permissions": ["library.read", "clipboard"],
            "futureField": {"nested": [1, 2, 3]}
        }
        """
    }

    private var thirdPartyManifest: String {
        """
        {
            "id": "thirdparty.hello",
            "name": "Third Party Hello",
            "version": "2.0.0",
            "description": "第三方包",
            "author": "第三方作者",
            "main": "plugin/index.html",
            "logo": "logo.png",
            "platform": "mac",
            "arch": "arm64",
            "dependencies": ["ffmpeg"]
        }
        """
    }

    private var thirdPartyFiles: [String: String] {
        [
            "plugin/index.html": "<html>third-party</html>",
            "logo.png": "not-a-real-png",
        ]
    }

    // MARK: - manifest 解析

    /// spec 1.1：通用格式全字段直取，未知字段忽略。
    func testGenericManifestParsesAllFields() throws {
        let manifest = try PluginManifestParser.parse(
            data: Data(genericManifest.utf8), source: .inspire)
        expectEqual(manifest.schema, 1)
        expectEqual(manifest.id, "com.example.hello")
        expectEqual(manifest.name, "Hello")
        expectEqual(manifest.version, "1.2.3")
        expectEqual(manifest.description, "一句话说明")
        expectEqual(manifest.author, "作者")
        expectEqual(manifest.entry, "index.html")
        expectEqual(manifest.icon, "icon.png")
        expectEqual(manifest.kind, .inspector)
        expectEqual(manifest.permissions, ["library.read", "clipboard"])
        expectEqual(manifest.source, .inspire)
    }

    /// spec 1.1：schema 缺省 1、type 缺省 window、name 缺省 id、version 缺省 0.0.0。
    func testGenericManifestFillsDefaults() throws {
        let data = Data(#"{"id": "min.plugin", "entry": "main.html"}"#.utf8)
        let manifest = try PluginManifestParser.parse(data: data, source: .inspire)
        expectEqual(manifest.schema, 1)
        expectEqual(manifest.kind, .window)
        expectEqual(manifest.name, "min.plugin")
        expectEqual(manifest.version, "0.0.0")
        expectEqual(manifest.permissions, [])
        expect(manifest.icon == nil)
    }

    func testMissingIDThrowsInvalid() throws {
        let data = Data(#"{"entry": "index.html"}"#.utf8)
        expectThrows(try PluginManifestParser.parse(data: data, source: .inspire)) { error in
            guard case PluginManifestError.invalid = error else {
                return fail("wrong error: \(error)")
            }
        }
    }

    func testMissingEntryThrowsInvalid() throws {
        let data = Data(#"{"id": "no.entry"}"#.utf8)
        expectThrows(try PluginManifestParser.parse(data: data, source: .inspire)) { error in
            guard case PluginManifestError.invalid = error else {
                return fail("wrong error: \(error)")
            }
        }
    }

    /// id 里带 `..` 会拼出安装目录外的路径，必须先拒。
    func testIDWithDotDotThrowsInvalid() throws {
        let data = Data(#"{"id": "com..evil", "entry": "index.html"}"#.utf8)
        expectThrows(try PluginManifestParser.parse(data: data, source: .inspire)) { error in
            guard case PluginManifestError.invalid = error else {
                return fail("wrong error: \(error)")
            }
        }
    }

    func testIDWithSlashThrowsInvalid() throws {
        let data = Data(#"{"id": "com/evil", "entry": "index.html"}"#.utf8)
        expectThrows(try PluginManifestParser.parse(data: data, source: .inspire)) { error in
            guard case PluginManifestError.invalid = error else {
                return fail("wrong error: \(error)")
            }
        }
    }

    /// spec 1.2：第三方字段映射（main→entry、logo→icon、type 固定 window、只读权限）。
    func testThirdPartyManifestMapsToWindowWithReadOnlyPermission() throws {
        let manifest = try PluginManifestParser.parse(
            data: Data(thirdPartyManifest.utf8), source: .thirdParty)
        expectEqual(manifest.id, "thirdparty.hello")
        expectEqual(manifest.name, "Third Party Hello")
        expectEqual(manifest.version, "2.0.0")
        expectEqual(manifest.entry, "plugin/index.html")
        expectEqual(manifest.icon, "logo.png")
        expectEqual(manifest.kind, .window)
        expectEqual(manifest.permissions, ["library.read"])
        expectEqual(manifest.source, .thirdParty)
    }

    /// spec 1.2：第三方包缺 main/logo/name/version 时的缺省值。
    func testThirdPartyManifestFillsDefaults() throws {
        let data = Data(#"{"id": "thirdparty.min", "description": "只有描述"}"#.utf8)
        let manifest = try PluginManifestParser.parse(data: data, source: .thirdParty)
        expectEqual(manifest.entry, "index.html")
        expectEqual(manifest.name, "thirdparty.min")
        expectEqual(manifest.version, "0.0.0")
        expectEqual(manifest.description, "只有描述")
        expectEqual(manifest.author, "")
        expect(manifest.icon == nil)
        expectEqual(manifest.kind, .window)
        expectEqual(manifest.permissions, ["library.read"])
    }

    // MARK: - 安装

    /// `.inspireplugin` → 列表出现、默认启用、安装目录与 entry 落地。
    func testInstallGenericPackageRegistersRecord() throws {
        let store = try makeStore()
        let pack = try makePackage(named: "hello.inspireplugin", manifest: genericManifest)
        let record = try store.install(package: pack)

        expectEqual(record.manifest.id, "com.example.hello")
        expect(record.enabled)
        expect(FileManager.default.fileExists(atPath: record.directory))
        let listed = try store.list()
        expectEqual(listed.count, 1)
        expectEqual(listed, [record])
        let entry = try store.entryURL(for: record)
        expectEqual(entry.lastPathComponent, "index.html")
        expect(FileManager.default.fileExists(atPath: entry.path))
        // icon 声明了但包里没有 → 不给 URL（不渲染破图）。
        expect(store.iconURL(for: record) == nil)
    }

    /// 无自有扩展名的 `.zip` 第三方包（`<name>/manifest.json` 一层子目录）→ 正确映射并安装。
    func testInstallThirdPartyPackageMapsFields() throws {
        let store = try makeStore()
        let pack = try makePackage(
            named: "hello.zip", manifest: thirdPartyManifest, files: thirdPartyFiles)
        let record = try store.install(package: pack)

        expectEqual(record.manifest.source, .thirdParty)
        expectEqual(record.manifest.entry, "plugin/index.html")
        expectEqual(record.manifest.kind, .window)
        expectEqual(record.manifest.permissions, ["library.read"])
        let entry = try store.entryURL(for: record)
        expect(FileManager.default.fileExists(atPath: entry.path))
        let icon = try unwrap(store.iconURL(for: record), "icon should resolve")
        expectEqual(icon.lastPathComponent, "logo.png")
    }

    /// 只接受 `.inspireplugin` / `.zip`：其它扩展名按不支持拒绝，不做内容嗅探。
    func testUnsupportedPackageExtensionRejected() throws {
        let store = try makeStore()
        let pack = try makePackage(named: "hello.plugin", manifest: genericManifest)

        expectThrows(try store.install(package: pack)) { error in
            guard case PluginStoreError.unsupportedPackage = error else {
                return fail("wrong error: \(error)")
            }
        }
        expect(try store.list().isEmpty)
    }

    func testInstallWithoutReplaceThrowsAlreadyInstalled() throws {
        let store = try makeStore()
        let pack = try makePackage(named: "hello.inspireplugin", manifest: genericManifest)
        _ = try store.install(package: pack)

        expectThrows(try store.install(package: pack, replace: false)) { error in
            guard case PluginStoreError.alreadyInstalled = error else {
                return fail("wrong error: \(error)")
            }
        }
        expectEqual(try store.list().count, 1)
    }

    /// replace=true：目录内容换成新包，registry 不留重复记录，也不留 staging/backup 残渣。
    func testInstallWithReplaceOverwritesExisting() throws {
        let store = try makeStore()
        let first = try makePackage(
            named: "hello.inspireplugin", manifest: genericManifest,
            files: ["index.html": "<html>v1</html>"])
        let record = try store.install(package: first)

        let second = try makePackage(
            named: "hello.inspireplugin", manifest: genericManifest,
            files: ["index.html": "<html>v2</html>"])
        _ = try store.install(package: second, replace: true)

        expectEqual(try store.list().count, 1)
        let entry = try store.entryURL(for: record)
        let body = try String(contentsOf: entry, encoding: .utf8)
        expectEqual(body, "<html>v2</html>")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: store.root.path)
            .filter { $0.contains(".staging-") || $0.contains(".backup-") }
        expectEqual(leftovers, [])
    }

    // MARK: - 启停与卸载

    /// 启停落 registry：换一个 PluginStore 实例读回来仍生效。
    func testSetEnabledPersistsAcrossStoreInstances() throws {
        let store = try makeStore()
        let pack = try makePackage(named: "hello.inspireplugin", manifest: genericManifest)
        let record = try store.install(package: pack)

        try store.setEnabled(id: record.manifest.id, enabled: false)
        let reloaded = PluginStore(root: store.root)
        let listed = try reloaded.list()
        expectEqual(listed.count, 1)
        expectFalse(listed[0].enabled)

        try reloaded.setEnabled(id: record.manifest.id, enabled: true)
        let again = try PluginStore(root: store.root).list()
        expectEqual(again.count, 1)
        expect(again.first?.enabled == true)
    }

    func testUninstallRemovesDirectoryAndRecord() throws {
        let store = try makeStore()
        let pack = try makePackage(named: "hello.inspireplugin", manifest: genericManifest)
        let record = try store.install(package: pack)

        try store.uninstall(id: record.manifest.id)
        expectEqual(try store.list(), [])
        expectFalse(FileManager.default.fileExists(atPath: record.directory))
    }

    // MARK: - 包边界

    /// spec 2.1④：entry 解析后逃出包根 → 安装失败，registry 不落盘。
    func testEntryEscapeRejected() throws {
        let parent = try TestSupport.tempDir("plugin-escape-\(UUID().uuidString)")
        let manifest = """
            {"id": "escape.plugin", "entry": "../evil.html"}
            """
        let payload = try makePayload(parent, name: "escapepkg", manifest: manifest)
        try "<html>evil</html>".write(
            to: parent.appendingPathComponent("evil.html"), atomically: true, encoding: .utf8)
        let pack = try zip(
            payload, as: "escape.inspireplugin", in: parent, extraEntries: ["evil.html"])
        let store = try makeStore()

        expectThrows(try store.install(package: pack)) { error in
            guard case PluginStoreError.pathEscape = error else {
                return fail("wrong error: \(error)")
            }
        }
        expectEqual(try store.list(), [])
    }

    /// spec 1.2：包内含 symlink 整包拒绝（链接目标解包后在包根外）。
    func testSymlinkPackageRejected() throws {
        let parent = try TestSupport.tempDir("plugin-symlink-\(UUID().uuidString)")
        let payload = try makePayload(parent, name: "linkpkg", manifest: genericManifest)
        try FileManager.default.createSymbolicLink(
            atPath: payload.appendingPathComponent("leak.html").path,
            withDestinationPath: "../secret.html")
        try "<html>secret</html>".write(
            to: parent.appendingPathComponent("secret.html"), atomically: true, encoding: .utf8)
        let pack = try zip(
            payload, as: "link.inspireplugin", in: parent, storeSymlinks: true,
            extraEntries: ["secret.html"])
        let store = try makeStore()

        expectThrows(try store.install(package: pack)) { error in
            guard case PluginStoreError.pathEscape = error else {
                return fail("wrong error: \(error)")
            }
        }
        expectEqual(try store.list(), [])
    }
}
