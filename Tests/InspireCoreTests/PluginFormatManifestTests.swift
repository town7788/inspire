import Foundation
import TestKit

@testable import InspireCore

/// v0.2.1 S1.1：manifest 的 formats 扩展（通用 formats / 第三方 extensions 映射 / 缺省空 /
/// type=format 判定）与旧 registry 解码兼容。
final class PluginFormatManifestTests {
    // MARK: - formats 解析

    /// 通用规范：formats 归一化成小写、不带点、去重；非空即视为 format 型。
    func testGenericFormatsNormalizedAndTreatPluginAsFormat() throws {
        let data = Data(
            #"""
            {
                "schema": 1,
                "id": "com.example.fooviewer",
                "name": "Foo Viewer",
                "entry": "index.html",
                "type": "window",
                "formats": [".Foo", "BAR", " foo ", "foo"]
            }
            """#.utf8)
        let manifest = try PluginManifestParser.parse(data: data, source: .inspire)
        expectEqual(manifest.formats, ["foo", "bar"])
        expectEqual(manifest.kind, .format)
    }

    /// 第三方包没有 formats，`extensions` 映射到同一份列表。
    func testThirdPartyExtensionsMappedToFormats() throws {
        let data = Data(
            #"""
            {
                "id": "thirdparty.fbxviewer",
                "name": "FBX Viewer",
                "main": "plugin/index.html",
                "extensions": ["fbx", "OBJ"]
            }
            """#.utf8)
        let manifest = try PluginManifestParser.parse(data: data, source: .thirdParty)
        expectEqual(manifest.formats, ["fbx", "obj"])
        expectEqual(manifest.kind, .format)
    }

    /// 未声明扩展名时 formats 为空，且不因为缺字段被误判成 format 型。
    func testManifestWithoutFormatsDefaultsToEmpty() throws {
        let generic = try PluginManifestParser.parse(
            data: Data(#"{"id": "min.plugin", "entry": "main.html"}"#.utf8), source: .inspire)
        expectEqual(generic.formats, [])
        expectEqual(generic.kind, .window)

        let thirdParty = try PluginManifestParser.parse(
            data: Data(#"{"id": "thirdparty.plain", "main": "index.html"}"#.utf8), source: .thirdParty)
        expectEqual(thirdParty.formats, [])
        expectEqual(thirdParty.kind, .window)
    }

    /// type 显式声明 format 时即使没有 formats 也算 format 型。
    func testTypeFormatTreatedAsFormatWithoutFormats() throws {
        let data = Data(
            #"{"id": "com.example.format", "entry": "index.html", "type": "format"}"#.utf8)
        let manifest = try PluginManifestParser.parse(data: data, source: .inspire)
        expectEqual(manifest.kind, .format)
        expectEqual(manifest.formats, [])
    }

    // MARK: - 旧数据兼容

    /// 旧 registry.json 的 manifest 没有 formats 字段：解码不抛，按空数组补齐。
    func testManifestDecodedFromLegacyJSONHasEmptyFormats() throws {
        let legacy = Data(
            #"""
            {
                "schema": 1,
                "id": "com.example.legacy",
                "name": "Legacy",
                "version": "0.1.0",
                "description": "",
                "author": "",
                "entry": "index.html",
                "kind": "inspector",
                "permissions": ["library.read"],
                "source": "inspire"
            }
            """#.utf8)
        let manifest = try JSONDecoder().decode(PluginManifest.self, from: legacy)
        expectEqual(manifest.formats, [])
        expectEqual(manifest.kind, .inspector)
    }

    /// formats 参与编码/解码往返：registry 落盘再读回不能丢扩展名。
    func testFormatsRoundTripThroughCodable() throws {
        let manifest = PluginManifest(
            id: "com.example.roundtrip", name: "Roundtrip", entry: "index.html",
            kind: .format, formats: ["foo", "bar"])
        let encoded = try JSONEncoder().encode(manifest)
        let decoded = try JSONDecoder().decode(PluginManifest.self, from: encoded)
        expectEqual(decoded, manifest)
    }
}
