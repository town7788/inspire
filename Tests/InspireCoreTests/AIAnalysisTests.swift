import Foundation
import TestKit

@testable import InspireCore

struct AIAnalysisTests {
    func testAnalysisRoundTripPreservesFields() throws {
        let analysis = AIAnalysis(
            backend: "mimo-v2.6-flash",
            analyzedAt: 1_795_950_000_000,
            status: .done,
            objects: [AIObject(label: "灯笼", confidence: 0.9)],
            style: AIStyle(labels: ["国潮", "扁平插画"], mood: "喜庆"),
            holiday: AIHoliday(
                isHoliday: true, name: "春节", evidence: ["灯笼", "春联"]),
            fonts: [AIFont(name: "思源宋体", confidence: 0.6, note: "相似推荐")])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(analysis)
        let decoded = try JSONDecoder().decode(AIAnalysis.self, from: data)
        expectEqual(decoded, analysis)
    }

    func testPartialJSONDecodesWithDefaults() throws {
        let json = Data(#"{"backend":"mock","status":"done"}"#.utf8)
        let decoded = try JSONDecoder().decode(AIAnalysis.self, from: json)
        expectEqual(decoded.schema, 1)
        expectEqual(decoded.objects.count, 0)
        expect(decoded.style == nil, "style default nil")
        expect(decoded.holiday == nil, "holiday default nil")
        expectEqual(decoded.fonts.count, 0)
    }

    func testMirrorTagsIncludesObjectsStyleHoliday() throws {
        let analysis = AIAnalysis(
            backend: "mock",
            objects: [AIObject(label: "灯笼", confidence: 0.9)],
            style: AIStyle(labels: ["国潮"], mood: nil),
            holiday: AIHoliday(isHoliday: true, name: "春节", evidence: []))
        let tags = aiMirroredTags(from: analysis)
        expect(tags.contains("灯笼"), "objects label mirrored")
        expect(tags.contains("国潮"), "style label mirrored")
        expect(tags.contains("春节"), "holiday name mirrored")
    }

    func testMirrorTagsExcludesFontsAndNonHoliday() throws {
        let analysis = AIAnalysis(
            backend: "mock",
            objects: [],
            style: nil,
            holiday: AIHoliday(isHoliday: false, name: "春节", evidence: []),
            fonts: [AIFont(name: "思源宋体", confidence: 0.6, note: "相似推荐")])
        let tags = aiMirroredTags(from: analysis)
        expectFalse(tags.contains("思源宋体"), "fonts never enter tags")
        expectFalse(tags.contains("春节"), "non-holiday name not mirrored")
    }

    func testMirrorTagsDeduplicatesPreservingOrder() throws {
        let analysis = AIAnalysis(
            backend: "mock",
            objects: [AIObject(label: "灯笼", confidence: 1), AIObject(label: "灯笼", confidence: 1)],
            style: AIStyle(labels: ["灯笼", "国潮"], mood: nil))
        let tags = aiMirroredTags(from: analysis)
        expectEqual(tags.filter { $0 == "灯笼" }.count, 1, "dedup labels")
        expectEqual(tags, ["灯笼", "国潮"], "order preserved")
    }

    func testPersistWritesAIThenMirrorsTagsThenIndex() throws {
        let root = try TestSupport.tempDir()
        let store = try LibraryStore.create(at: root.appendingPathComponent("lib.library"))
        let index = try IndexStore(path: root.appendingPathComponent("index.sqlite"))
        let organize = OrganizeService(store: store, index: index)
        let aiStore = AIResultStore(store: store, index: index, organize: organize)

        let meta = ItemMetadata(
            id: "ID00000000001", name: "lantern", size: 10, btime: 1, mtime: 1,
            ext: "png", tags: ["existing"])
        try store.addItem(
            meta,
            ext: InspireMeta(sha256: "abc"))
        try index.upsert(meta: meta, inspire: InspireMeta(sha256: "abc"))

        let analysis = AIAnalysis(
            backend: "mock",
            objects: [AIObject(label: "灯笼", confidence: 0.9)],
            style: AIStyle(labels: ["国潮"], mood: nil),
            holiday: AIHoliday(isHoliday: true, name: "春节", evidence: []),
            fonts: [AIFont(name: "思源宋体", confidence: 0.5, note: "相似推荐")])
        try aiStore.persist(id: meta.id, analysis: analysis)

        let inspire = try store.readInspireMeta(id: meta.id)
        expectEqual(inspire.ai, analysis, "ai written to inspire.json")
        let tags = try store.readItemMetadata(id: meta.id).tags
        expect(tags.contains("existing"), "existing tags kept")
        expect(tags.contains("灯笼") && tags.contains("国潮") && tags.contains("春节"),
               "mirrored tags merged")
        expectFalse(tags.contains("思源宋体"), "fonts not mirrored")
        let hit = try index.idsByTags(["灯笼"], mode: .all)
        expect(hit.contains(meta.id), "index synced with mirrored tags")
        expectFalse(
            try index.idsByTags(["思源宋体"], mode: .all).contains(meta.id),
            "font name not in index tags")
    }

    func testLegacyJSONValueAIDecodesAsNil() throws {
        // 旧数据 ai 为任意 JSON（非 AIAnalysis）；decode 容错为 nil，其余字段保留。
        let legacy = Data(
            """
            {"schema":1,"sha256":"deadbeef","ai":{"foo":1},"palette10":[]}
            """.utf8)
        let decoded = try JSONDecoder().decode(InspireMeta.self, from: legacy)
        expect(decoded.ai == nil, "legacy non-AIAnalysis ai → nil")
        expectEqual(decoded.sha256, "deadbeef")
    }

    func testInspireMetaRoundTripWithAI() throws {
        let analysis = AIAnalysis(backend: "mock", status: .done)
        let meta = InspireMeta(sha256: "cafe", ai: analysis)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let decoded = try JSONDecoder().decode(
            InspireMeta.self, from: encoder.encode(meta))
        expectEqual(decoded.ai, analysis)
        expectEqual(decoded.sha256, "cafe")
    }
}
