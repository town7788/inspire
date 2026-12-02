import Foundation
import TestKit

@testable import InspireCore

struct SettingsAndIntegrationTests {
    private struct Env {
        let store: LibraryStore
        let index: IndexStore
        let organize: OrganizeService
        let defaults: UserDefaults
        let settings: SettingsStore
        let root: URL

        func makeTagging(backend: (any AIVisionBackend)?) -> TaggingService {
            TaggingService(
                store: store, index: index, organize: organize, backend: backend,
                retryLimit: 0, maxBackoffSeconds: 0.001, sleep: { _ in })
        }

        func addItem(id: String) throws {
            let meta = ItemMetadata(
                id: id, name: id, size: 1, btime: 1, mtime: 1, ext: "png")
            try store.addItem(meta, ext: InspireMeta(sha256: "h-\(id)"))
            try index.upsert(meta: meta, inspire: InspireMeta(sha256: "h-\(id)"))
            try Data("img".utf8).write(
                to: store.itemDirURL(id: id).appendingPathComponent("\(id).png"))
        }
    }

    private func makeEnv() throws -> Env {
        let root = try TestSupport.tempDir()
        let store = try LibraryStore.create(at: root.appendingPathComponent("lib.library"))
        let index = try IndexStore(path: root.appendingPathComponent("index.sqlite"))
        let organize = OrganizeService(store: store, index: index)
        let suite = "inspire.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let settings = SettingsStore(defaults: defaults)
        return Env(
            store: store, index: index, organize: organize, defaults: defaults,
            settings: settings, root: root)
    }

    // MARK: SettingsStore

    func testAutoTagOnImportDefaultsTrueAndPersists() throws {
        let env = try makeEnv()
        expect(env.settings.autoTagOnImport, "default true")
        env.settings.autoTagOnImport = false
        let reloaded = SettingsStore(defaults: env.defaults)
        expectFalse(reloaded.autoTagOnImport, "persisted false")
        reloaded.autoTagOnImport = true
        expect(SettingsStore(defaults: env.defaults).autoTagOnImport, "persisted true")
    }

    func testBaseURLAndModelPersist() throws {
        let env = try makeEnv()
        expectEqual(env.settings.baseURL, SettingsStore.defaultBaseURL)
        expectEqual(env.settings.modelName, SettingsStore.defaultModel)
        env.settings.baseURL = "https://mimo.local/v1"
        env.settings.modelName = "mimo-v2.6-flash"
        let reloaded = SettingsStore(defaults: env.defaults)
        expectEqual(reloaded.baseURL, "https://mimo.local/v1")
        expectEqual(reloaded.modelName, "mimo-v2.6-flash")
    }

    func testSettingsNeverStoreAPIKey() throws {
        // key 只进 Keychain：SettingsStore 无 key 字段/键。
        let env = try makeEnv()
        env.settings.baseURL = "https://x"
        let dict = env.defaults.dictionaryRepresentation()
        let keys = dict.keys.filter { $0.contains("inspire.settings.") }
        expectFalse(keys.contains { $0.lowercased().contains("key") },
                    "no settings key for secrets")
        expectFalse(keys.contains { $0.lowercased().contains("apikey") },
                    "no apikey in UserDefaults")
    }

    // MARK: 导入钩子

    func testImportHookFiresOnlyOnImported() throws {
        let env = try makeEnv()
        var importer = Importer(store: env.store, index: env.index)
        let received = LockedBox<String>()
        importer.setOnImported { id in received.append(id) }

        let png = try TestSupport.makePNG(
            at: env.root.appendingPathComponent("a.png"), r: 200, g: 10, b: 10)
        let result = importer.importFile(png)
        guard case .imported = result.outcome else {
            fail("expected imported, got \(result.outcome)")
            return
        }
        expectEqual(received.values.count, 1, "hook once")

        // 重复导入：不触发。
        let dup = importer.importFile(png)
        guard case .skippedDuplicate = dup.outcome else {
            fail("expected duplicate, got \(dup.outcome)")
            return
        }
        expectEqual(received.values.count, 1, "duplicate does not fire hook")
    }

    // MARK: autoTag 开/关 + 无后端

    func testAutoTagOffDoesNotEnqueue() async throws {
        let env = try makeEnv()
        try env.addItem(id: "ID00000000001")
        env.settings.autoTagOnImport = false

        let backend = MockBackend()
        let tagging = env.makeTagging(backend: backend)
        let coordinator = AutoTagCoordinator(settings: env.settings, tagging: tagging)

        await coordinator.handleImportedAsync(id: "ID00000000001")
        let calls = backend.callCount
        expectEqual(calls, 0, "autoTag off → no analyze")
        let ai = try env.store.readInspireMeta(id: "ID00000000001").ai
        expect(ai == nil, "no ai status written")
    }

    func testAutoTagOnWithoutBackendMarksSkipped() async throws {
        let env = try makeEnv()
        try env.addItem(id: "ID00000000001")
        env.settings.autoTagOnImport = true

        let tagging = env.makeTagging(backend: nil)
        let coordinator = AutoTagCoordinator(settings: env.settings, tagging: tagging)

        await coordinator.handleImportedAsync(id: "ID00000000001")
        let ai = try env.store.readInspireMeta(id: "ID00000000001").ai
        expectEqual(ai?.status, .skipped)
        expectEqual(ai?.error, "no-backend")
    }

    func testAutoTagOnWithBackendRunsMock() async throws {
        let env = try makeEnv()
        try env.addItem(id: "ID00000000001")
        env.settings.autoTagOnImport = true

        let backend = MockBackend(
            defaultAnalysis: AIAnalysis(
                backend: "mock",
                objects: [AIObject(label: "灯笼", confidence: 0.9)]))
        let tagging = env.makeTagging(backend: backend)
        let coordinator = AutoTagCoordinator(settings: env.settings, tagging: tagging)

        await coordinator.handleImportedAsync(id: "ID00000000001")
        expectEqual(backend.callCount, 1)
        expectEqual(
            try env.store.readInspireMeta(id: "ID00000000001").ai?.status, .done)
        let tags = try env.store.readItemMetadata(id: "ID00000000001").tags
        expect(tags.contains("灯笼"), "tags mirrored")
    }

    func testImporterHookWiresToCoordinator() async throws {
        let env = try makeEnv()
        env.settings.autoTagOnImport = true
        let backend = MockBackend()
        let tagging = env.makeTagging(backend: backend)
        let coordinator = AutoTagCoordinator(settings: env.settings, tagging: tagging)

        var importer = Importer(store: env.store, index: env.index)
        coordinator.bind(to: &importer)

        let png = try TestSupport.makePNG(
            at: env.root.appendingPathComponent("hook.png"), r: 1, g: 2, b: 3)
        let result = importer.importFile(png)
        guard case .imported(let id) = result.outcome else {
            fail("expected imported: \(result.outcome)")
            return
        }
        // 钩子 fire-and-forget：轮询等待后台打标完成（等价于原同步桥断言）。
        var done = false
        for _ in 0..<300 {
            if try env.store.readInspireMeta(id: id).ai?.status == .done {
                done = true
                break
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        expect(done, "hook-enqueued tagging completes in background")
        let calls = backend.callCount
        expectEqual(calls, 1)
        expectEqual(try env.store.readInspireMeta(id: id).ai?.status, .done)
    }

    /// M3：handleImported 必须 fire-and-forget——后端挂起时入口立即返回。
    func testHandleImportedReturnsWhileBackendStillBlocked() async throws {
        let env = try makeEnv()
        try env.addItem(id: "ID00000000001")
        env.settings.autoTagOnImport = true

        let backend = HangingBackend()
        let tagging = env.makeTagging(backend: backend)
        let coordinator = AutoTagCoordinator(settings: env.settings, tagging: tagging)

        let returned = LockedBox<Bool>()
        Task {
            coordinator.handleImported(id: "ID00000000001")
            returned.append(true)
        }
        var didReturn = false
        for _ in 0..<100 {
            if returned.values.first == true {
                didReturn = true
                break
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        expect(
            didReturn,
            "handleImported must return without waiting for the blocked backend")

        // 后台任务应已进入 analyze（仍被挂起）。
        var entered = false
        for _ in 0..<200 {
            if backend.enteredCount > 0 {
                entered = true
                break
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        expect(entered, "background enqueue reached backend")

        backend.release()
        var done = false
        for _ in 0..<300 {
            if try env.store.readInspireMeta(id: "ID00000000001").ai?.status == .done {
                done = true
                break
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        expect(done, "tagging completes after release")
    }

    // MARK: 手动触发

    func testManualTagItemsRunsMockBackend() async throws {
        let env = try makeEnv()
        try env.addItem(id: "ID00000000001")
        try env.addItem(id: "ID00000000002")
        let backend = MockBackend(
            defaultAnalysis: AIAnalysis(
                backend: "mock", objects: [AIObject(label: "产品", confidence: 0.7)]))
        let service = env.makeTagging(backend: backend)

        let progress = try await service.tagItems(ids: ["ID00000000001", "ID00000000002"])
        expectEqual(progress.doneCount, 2)
        expectEqual(backend.callCount, 2)
        expectEqual(
            try env.store.readInspireMeta(id: "ID00000000001").ai?.status, .done)
        expectEqual(
            try env.store.readInspireMeta(id: "ID00000000002").ai?.status, .done)
    }

    func testManualTagAllForceReruns() async throws {
        let env = try makeEnv()
        try env.addItem(id: "ID00000000001")
        let backend = MockBackend()
        let service = env.makeTagging(backend: backend)

        _ = try await service.tagAll(force: false)
        expectEqual(backend.callCount, 1)

        let progress = try await service.tagAll(force: true)
        expectEqual(backend.callCount, 2)
        expectEqual(progress.doneCount, 1)
    }

    // MARK: AppEnvironment 接线语义（T2 / S2.2）

    /// 长期持有 coordinator + bind 弱钩子 + 导入触发：on → Mock done。
    func testStrongCoordinatorHookImportOnMarksDone() async throws {
        let env = try makeEnv()
        env.settings.autoTagOnImport = true
        let backend = MockBackend(
            defaultAnalysis: AIAnalysis(
                backend: "mock",
                objects: [AIObject(label: "灯笼", confidence: 0.9)]))
        // 等价 AppEnvironment.autoTag：strong 持有，钩子 weak self。
        let coordinator = AutoTagCoordinator(settings: env.settings, tagging: env.makeTagging(backend: backend))

        var importer = Importer(store: env.store, index: env.index)
        coordinator.bind(to: &importer)

        let png = try TestSupport.makePNG(
            at: env.root.appendingPathComponent("wire-on.png"), r: 9, g: 9, b: 9)
        guard case .imported(let id) = importer.importFile(png).outcome else {
            return fail("expected imported")
        }
        var done = false
        for _ in 0..<300 {
            if try env.store.readInspireMeta(id: id).ai?.status == .done {
                done = true
                break
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        expect(done, "on → MockBackend done")
        expectEqual(backend.callCount, 1)
        expect(
            try env.store.readItemMetadata(id: id).tags.contains("灯笼"),
            "tags mirrored via organize")
    }

    /// 同接线，autoTagOnImport 关：不入队、无 ai 状态。
    func testStrongCoordinatorHookImportOffSkipsEnqueue() async throws {
        let env = try makeEnv()
        env.settings.autoTagOnImport = false
        let backend = MockBackend()
        let coordinator = AutoTagCoordinator(settings: env.settings, tagging: env.makeTagging(backend: backend))

        var importer = Importer(store: env.store, index: env.index)
        coordinator.bind(to: &importer)

        let png = try TestSupport.makePNG(
            at: env.root.appendingPathComponent("wire-off.png"), r: 8, g: 7, b: 6)
        guard case .imported(let id) = importer.importFile(png).outcome else {
            return fail("expected imported")
        }
        // 给 fire-and-forget 留窗口：若误入队会写 ai。
        try await Task.sleep(nanoseconds: 50_000_000)
        expectEqual(backend.callCount, 0, "off → no analyze")
        let ai = try env.store.readInspireMeta(id: id).ai
        expect(ai == nil, "off → no ai status written")
    }

    /// 无后端 + 开关 on：链路仍走通，落 skipped(no-backend)。
    func testStrongCoordinatorHookImportOnWithoutBackendSkips() async throws {
        let env = try makeEnv()
        env.settings.autoTagOnImport = true
        let coordinator = AutoTagCoordinator(settings: env.settings, tagging: env.makeTagging(backend: nil))

        var importer = Importer(store: env.store, index: env.index)
        coordinator.bind(to: &importer)

        let png = try TestSupport.makePNG(
            at: env.root.appendingPathComponent("wire-skip.png"), r: 3, g: 4, b: 5)
        guard case .imported(let id) = importer.importFile(png).outcome else {
            return fail("expected imported")
        }
        var skipped = false
        for _ in 0..<300 {
            if try env.store.readInspireMeta(id: id).ai?.status == .skipped {
                skipped = true
                break
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        expect(skipped, "on + no backend → skipped")
        expectEqual(try env.store.readInspireMeta(id: id).ai?.error, "no-backend")
    }

    /// 重复导入不触发钩子（与 AppEnvironment 接线共用 setOnImported 语义）。
    func testWiredHookDoesNotFireOnDuplicate() throws {
        let env = try makeEnv()
        env.settings.autoTagOnImport = true
        let coordinator = AutoTagCoordinator(settings: env.settings, tagging: env.makeTagging(backend: MockBackend()))
        var importer = Importer(store: env.store, index: env.index)
        let hits = LockedBox<String>()
        coordinator.bind(to: &importer)
        let previous = importer.importedHook
        importer.setOnImported { id in
            hits.append(id)
            previous?(id)
        }

        let png = try TestSupport.makePNG(
            at: env.root.appendingPathComponent("dup-hook.png"), r: 1, g: 1, b: 1)
        guard case .imported = importer.importFile(png).outcome else {
            return fail("first should import")
        }
        let dup = importer.importFile(png)
        guard case .skippedDuplicate = dup.outcome else {
            return fail("second should duplicate, got \(dup.outcome)")
        }
        expectEqual(hits.values.count, 1, "hook only on imported")
    }
}

/// 简单线程安全收集盒。
final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var _values: [T] = []

    var values: [T] {
        lock.lock()
        defer { lock.unlock() }
        return _values
    }

    func append(_ value: T) {
        lock.lock()
        defer { lock.unlock() }
        _values.append(value)
    }
}

/// 挂起后端：analyze 进入后阻塞直到 `release()`，验证 fire-and-forget 语义。
final class HangingBackend: AIVisionBackend, @unchecked Sendable {
    private let queue = DispatchQueue(label: "inspire.hanging-backend")
    private var _entered = 0
    private var _released = false
    private var _waiters: [CheckedContinuation<Void, Never>] = []

    var backendID: String { "hanging" }

    var enteredCount: Int {
        queue.sync { _entered }
    }

    func release() {
        let waiters: [CheckedContinuation<Void, Never>] = queue.sync {
            _released = true
            let w = _waiters
            _waiters = []
            return w
        }
        waiters.forEach { $0.resume() }
    }

    func analyze(imageURL: URL) async throws -> AIAnalysis {
        let shouldWait: Bool = queue.sync {
            _entered += 1
            return !_released
        }
        if shouldWait {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                let resumeNow: Bool = queue.sync {
                    if _released { return true }
                    _waiters.append(cont)
                    return false
                }
                if resumeNow { cont.resume() }
            }
        }
        return AIAnalysis(
            backend: "hanging", status: .done,
            objects: [AIObject(label: "hanging", confidence: 1)])
    }
}
