import Foundation
import TestKit

@testable import InspireCore

struct ImportCoordinatorTests {
    private struct Env {
        let store: LibraryStore
        let index: IndexStore
        let organize: OrganizeService
        let root: URL

        func makeCoordinator() throws -> ImportCoordinator {
            let importer = Importer(store: store, index: index)
            return ImportCoordinator(importer: importer, organize: organize)
        }
    }

    private func makeEnv() throws -> Env {
        let root = try TestSupport.tempDir()
        let store = try LibraryStore.create(at: root.appendingPathComponent("lib.library"))
        let index = try IndexStore(path: root.appendingPathComponent("index.sqlite"))
        let organize = OrganizeService(store: store, index: index)
        return Env(store: store, index: index, organize: organize, root: root)
    }

    private func png(_ env: Env, _ name: String, r: UInt8, g: UInt8, b: UInt8) throws -> URL {
        let url = env.root.appendingPathComponent(name)
        try TestSupport.makePNG(at: url, r: r, g: g, b: b)
        return url
    }

    // MARK: 混合编排

    func testMixedSourcesCountsImportedDuplicateFailed() throws {
        let env = try makeEnv()
        let a = try png(env, "a.png", r: 10, g: 10, b: 10)
        let b = try png(env, "b.png", r: 20, g: 20, b: 20)
        let bCopy = try png(env, "b-copy.png", r: 20, g: 20, b: 20)
        let folder = env.root.appendingPathComponent("batch", isDirectory: true)
        let sub = folder.appendingPathComponent("sub", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try TestSupport.makePNG(at: folder.appendingPathComponent("one.png"), r: 30, g: 30, b: 30)
        try TestSupport.makePNG(at: sub.appendingPathComponent("two.png"), r: 40, g: 40, b: 40)
        let missing = env.root.appendingPathComponent("nope.png")

        let report = try env.makeCoordinator().run(
            sources: [a, b, bCopy, folder, missing], category: nil)

        expectEqual(report.imported.count, 4, "a + folder(2) + first b")
        expectEqual(report.duplicates.count, 1, "b-copy is duplicate of b")
        expectEqual(report.failed.count, 1, "missing path fails")
        expectEqual(report.failed[0].path, missing.path)
        expectEqual(report.totalCount, 6)
        expectEqual(try env.store.listItemIDs().count, 4)
    }

    func testCategoryAppliesOnlyToNewlyImported() throws {
        let env = try makeEnv()
        let folderRec = try env.organize.createFolder(name: "灵感")
        let a = try png(env, "a.png", r: 50, g: 50, b: 50)
        let aCopy = try png(env, "a2.png", r: 50, g: 50, b: 50)
        let category = ImportCategory(folderIDs: [folderRec.id], tags: ["海报"])

        let first = try env.makeCoordinator().run(sources: [a], category: category)
        expectEqual(first.imported.count, 1)
        let firstID = first.imported[0]
        expect(
            try env.store.readItemMetadata(id: firstID).folders.contains(folderRec.id),
            "new import categorized")
        expect(
            try env.store.readItemMetadata(id: firstID).tags.contains("海报"),
            "new import tagged")

        // 同内容再导：duplicate，不应再被分类操作影响已有状态（仍只有 1 项）。
        let second = try env.makeCoordinator().run(sources: [aCopy], category: category)
        expectEqual(second.imported.count, 0)
        expectEqual(second.duplicates.count, 1)
        expect(second.appliedCategory == nil, "nothing imported → category not applied")
        expectEqual(try env.store.listItemIDs().count, 1)
        let meta = try env.store.readItemMetadata(id: firstID)
        expectEqual(meta.folders.filter { $0 == folderRec.id }.count, 1)
        expectEqual(meta.tags.filter { $0 == "海报" }.count, 1)
    }

    func testAllDuplicatesLeavesUncategorizedBatchEmpty() throws {
        let env = try makeEnv()
        let a = try png(env, "dup.png", r: 7, g: 8, b: 9)
        _ = try env.makeCoordinator().run(sources: [a], category: nil)

        let folderRec = try env.organize.createFolder(name: "X")
        let report = try env.makeCoordinator().run(
            sources: [a],
            category: ImportCategory(folderIDs: [folderRec.id], tags: ["t"]))
        expectEqual(report.imported.count, 0)
        expectEqual(report.duplicates.count, 1)
        expect(report.failed.isEmpty, "no failures")
        // 分类只对 imported：重复项的现有归属不因本批 category 被改写（原本无文件夹）。
        let id = report.duplicates[0]
        expectFalse(
            try env.store.readItemMetadata(id: id).folders.contains(folderRec.id),
            "duplicate not categorized")
        expectFalse(
            try env.store.readItemMetadata(id: id).tags.contains("t"),
            "duplicate not tagged")
    }

    func testEmptySourcesReturnsEmptyReport() throws {
        let env = try makeEnv()
        let report = try env.makeCoordinator().run(
            sources: [],
            category: ImportCategory(folderIDs: ["F"], tags: ["t"]))
        expect(report.imported.isEmpty)
        expect(report.duplicates.isEmpty)
        expect(report.failed.isEmpty)
        expect(report.warnings.isEmpty)
        expectEqual(report.totalCount, 0)
    }

    func testNilCategorySkipsOrganizeButStillImports() throws {
        let env = try makeEnv()
        let a = try png(env, "plain.png", r: 11, g: 22, b: 33)
        let report = try env.makeCoordinator().run(sources: [a], category: nil)
        expectEqual(report.imported.count, 1)
        expect(report.appliedCategory == nil, "nil category not echoed as applied")
        let meta = try env.store.readItemMetadata(id: report.imported[0])
        expect(meta.folders.isEmpty, "no folder without category")
        expect(meta.tags.isEmpty, "no tags without category")
    }

    func testFolderOnlyBatchAppliesCategoryToAllChildren() throws {
        let env = try makeEnv()
        let folderRec = try env.organize.createFolder(name: "批量")
        let batch = env.root.appendingPathComponent("batch2", isDirectory: true)
        try FileManager.default.createDirectory(at: batch, withIntermediateDirectories: true)
        try TestSupport.makePNG(at: batch.appendingPathComponent("x.png"), r: 1, g: 2, b: 3)
        try TestSupport.makePNG(at: batch.appendingPathComponent("y.png"), r: 4, g: 5, b: 6)

        let report = try env.makeCoordinator().run(
            sources: [batch],
            category: ImportCategory(folderIDs: [folderRec.id], tags: nil))
        expectEqual(report.imported.count, 2)
        for id in report.imported {
            expect(
                try env.store.readItemMetadata(id: id).folders.contains(folderRec.id),
                "child \(id) in folder")
        }
    }

    func testInvalidFolderCategoryWarnsButKeepsImports() throws {
        let env = try makeEnv()
        let a = try png(env, "w.png", r: 60, g: 61, b: 62)
        let report = try env.makeCoordinator().run(
            sources: [a],
            category: ImportCategory(folderIDs: ["MISSINGFOLDER"]))
        expectEqual(report.imported.count, 1, "import still succeeds")
        expect(
            report.warnings.contains { $0.contains("分类文件夹失败") },
            "folder failure surfaces as warning")
    }

    // M3.5 残余③：进度按 item 计数（与迁移管线统一），不再按 source 计。
    func testOnProgressReportsPerItemCounts() throws {
        let env = try makeEnv()
        let a = try png(env, "p1.png", r: 70, g: 71, b: 72)  // 1 item
        let folder = env.root.appendingPathComponent("batch", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try TestSupport.makePNG(
            at: folder.appendingPathComponent("one.png"), r: 30, g: 30, b: 30)
        try TestSupport.makePNG(
            at: folder.appendingPathComponent("two.png"), r: 40, g: 40, b: 40)  // 2 items
        let b = try png(env, "p2.png", r: 73, g: 74, b: 75)  // 1 item

        var ticks: [(Int, Int)] = []
        _ = try env.makeCoordinator().run(sources: [a, folder, b], category: nil) { n, total in
            ticks.append((n, total))
        }

        expectEqual(ticks.count, 5, "0/4 initial + one tick per item")
        expectEqual(ticks[0].0, 0)
        expect(ticks.allSatisfy { $0.1 == 4 }, "total = item count, stable")
        expectEqual(ticks.last?.0, 4, "ends at all items processed")
        let ns = ticks.map(\.0)
        expectEqual(ns, ns.sorted(), "monotonic non-decreasing")
    }

    // MARK: appliedCategory（S2.1 合同字段）

    func testReportCarriesAppliedCategory() throws {
        let env = try makeEnv()
        let folderRec = try env.organize.createFolder(name: "分类报告夹")
        let a = try png(env, "applied.png", r: 80, g: 81, b: 82)
        let category = ImportCategory(folderIDs: [folderRec.id], tags: ["海报"])

        let report = try env.makeCoordinator().run(sources: [a], category: category)
        expectEqual(report.imported.count, 1)
        expectEqual(report.appliedCategory, category, "applied category echoed")

        let none = ImportBatchReport()
        expect(none.appliedCategory == nil, "default report has no category")
    }

    // MARK: M3 残余 m4 — 库关闭取消 in-flight 导入

    func testCancelTokenStopsAfterCurrentSource() throws {
        let env = try makeEnv()
        let a = try png(env, "cancel-a.png", r: 90, g: 91, b: 92)
        let b = try png(env, "cancel-b.png", r: 93, g: 94, b: 95)
        let token = OperationCancelToken()
        let coordinator = ImportCoordinator(
            importer: Importer(store: env.store, index: env.index),
            organize: env.organize, cancelToken: token)

        // 第 1 个源完成后取消（模拟 closeLibrary）：第 2 个源不再导入。
        let report = coordinator.run(sources: [a, b], category: nil) { done, _ in
            if done >= 1 { token.cancel() }
        }

        expectEqual(report.imported.count, 1, "first source imported before cancel")
        expect(
            report.warnings.contains { $0.contains("取消") },
            "cancellation surfaced as warning")
        expectEqual(try env.store.listItemIDs().count, 1, "second source untouched")
    }

    func testPreCancelledTokenImportsNothing() throws {
        let env = try makeEnv()
        let a = try png(env, "pre-cancel.png", r: 96, g: 97, b: 98)
        let token = OperationCancelToken()
        token.cancel()
        let coordinator = ImportCoordinator(
            importer: Importer(store: env.store, index: env.index),
            organize: env.organize, cancelToken: token)

        let report = coordinator.run(sources: [a], category: nil)
        expectEqual(report.imported.count, 0)
        expect(report.warnings.contains { $0.contains("取消") })
        expectEqual(try env.store.listItemIDs().count, 0)
    }

    /// M4 C2：导入完成后、分类写库前取消（TOCTOU 窗口）→ category 不落库。
    func testCancelAfterImportSkipsCategoryApplication() throws {
        let env = try makeEnv()
        let folderRec = try env.organize.createFolder(name: "取消分类夹")
        let a = try png(env, "cancel-cat.png", r: 55, g: 56, b: 57)
        let token = OperationCancelToken()
        var importer = Importer(store: env.store, index: env.index)
        // 导入成功的瞬间取消：位于循环边界检查之后、apply 写库之前。
        importer.importedHook = { _ in token.cancel() }
        let coordinator = ImportCoordinator(
            importer: importer, organize: env.organize, cancelToken: token)
        let category = ImportCategory(folderIDs: [folderRec.id], tags: ["t"])

        let report = coordinator.run(sources: [a], category: category)

        expectEqual(report.imported.count, 1, "import itself completes before cancel")
        expect(report.appliedCategory == nil, "category not echoed after cancel")
        expect(report.warnings.contains { $0.contains("取消") })
        let meta = try env.store.readItemMetadata(id: report.imported[0])
        expectFalse(meta.folders.contains(folderRec.id), "folder must not be applied")
        expectFalse(meta.tags.contains("t"), "tags must not be applied")
    }
}
