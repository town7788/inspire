import AppKit
import Foundation
import InspireCore

/// 应用级数据上下文：打开库、持有 Core 服务与内存索引投影。
/// UI 层只依赖这里暴露的 API，业务逻辑留在 InspireCore。
@MainActor
final class AppEnvironment {
    static let shared = AppEnvironment()

    private(set) var store: LibraryStore?
    private(set) var index: IndexStore?
    private(set) var organize: OrganizeService?
    private(set) var search: SearchService?
    private(set) var libraryRoot: URL?

    /// 非密钥设置（UserDefaults）；API key 只进 keychain。
    let settings: SettingsStore
    let keychain: any KeychainStore
    /// 打标服务：随库打开创建；设置保存后 rebuildTaggingService() 立即生效。
    private(set) var tagging: TaggingService?
    /// autoTag 编排：必须长期强持有——importedHook 内是 weak self。
    private(set) var autoTag: AutoTagCoordinator?
    /// 导入取消令牌：closeLibrary 时 cancel，in-flight 导入在源边界停止（M3 残余 m4）。
    private(set) var importCancelToken: OperationCancelToken?
    /// 本地模型清单管理（models.json + 安装目录）；找不到清单为 nil。
    private(set) var modelManager: ModelBundleManager?
    /// Background 型插件的离屏运行器（v0.2.1 S2）。
    private(set) var pluginBackground: PluginBackgroundHost?
    /// 本地 tagger 是否真正可用（清单校验通过 **且** ONNX 运行时已编入）。
    /// 只看文件会把「模型在、运行时降级」误报为可用，故两条件都要。
    private(set) var localTaggerReady = false

    private(set) var items: [ItemMetadata] = []
    private var itemsByID: [String: ItemMetadata] = [:]
    private(set) var inspireByID: [String: InspireMeta] = [:]
    private(set) var indexedByID: [String: IndexedItem] = [:]
    private(set) var folders: [FolderRecord] = []
    /// 最近一次数据刷新中被跳过的可见失败（坏 metadata/inspire 等），供状态栏提示。
    private(set) var lastReloadWarnings: [String] = []
    /// 数据版本：任何事实源变更后递增；FolderQueryCache 据此失效（M3 残余 m6）。
    private(set) var dataVersion: Int = 0
    /// 文件夹成员查询缓存（菜单校验等高频路径共用）。
    let folderQueryCache = FolderQueryCache()

    private func noteDataChanged() {
        dataVersion &+= 1
    }

    private init() {
        self.settings = SettingsStore()
        self.keychain = SecItemKeychainStore()
    }

    var isReady: Bool { store != nil && organize != nil && search != nil }

    /// 打开/创建库并载入全量轻量元数据到内存。
    func openLibrary(at url: URL) throws {
        closeLibrary()
        let store: LibraryStore
        if FileManager.default.fileExists(atPath: url.path) {
            store = try LibraryStore.open(url)
        } else {
            store = try LibraryStore.create(at: url)
        }
        let indexURL = url.appendingPathComponent("inspire/index.sqlite", isDirectory: false)
        let index = try IndexStore(path: indexURL)
        self.store = store
        self.index = index
        self.libraryRoot = url
        let organize = OrganizeService(store: store, index: index)
        self.organize = organize
        self.search = SearchService(store: store, index: index)
        let tagging = makeTaggingService(store: store, index: index, organize: organize)
        self.tagging = tagging
        self.autoTag = makeAutoTagCoordinator(tagging: tagging)
        self.importCancelToken = OperationCancelToken()
        try reloadLibraryData()
        // 空闲补打：数据先载入，循环每批前还要重新取未打标集合。
        autoTag?.startIdleSweep()
        startBackgroundPlugins()
    }

    /// 启动启用的 Background 型插件；清单读取失败只记日志，不影响主界面。
    private func startBackgroundPlugins() {
        let host = pluginBackground ?? PluginBackgroundHost()
        pluginBackground = host
        let store = PluginStore()
        do {
            host.sync(store: store, records: try store.list())
        } catch {
            NSLog("background plugins: list failed: \(error)")
        }
    }

    func closeLibrary() {
        // 先取消 in-flight 打标/导入，再排空在写段，最后**持写门**关索引并断开 store/index——
        // drain 与 close 之间存在窄窗口，只有 close 本身在门内才与写段互斥（M4 C2 严格收口）。
        // 空闲补打也要先停：它的循环持有 TaggingService，库关了还会继续排队。
        pluginBackground?.stopAll()
        pluginBackground = nil
        autoTag?.stopIdleSweep()
        tagging?.cancelAll()
        importCancelToken?.cancel()
        importCancelToken = nil
        StoreWriteGate.shared.drain()
        StoreWriteGate.shared.withLock {
            index?.close()
            store = nil
            index = nil
        }
        organize = nil
        search = nil
        tagging = nil
        autoTag = nil
        libraryRoot = nil
        localTaggerReady = false
        items = []
        itemsByID = [:]
        inspireByID = [:]
        indexedByID = [:]
        folders = []
        lastReloadWarnings = []
        noteDataChanged()
        folderQueryCache.invalidate()
    }

    /// 从事实源全量刷新内存数组（导入/整理变更后调用）。
    /// 单条坏文件不再静默吞掉：跳过该条、计入 `lastReloadWarnings` 并落日志。
    func reloadLibraryData() throws {
        guard let store, let index else { return }
        var warnings: [String] = []
        var metas: [ItemMetadata] = []
        var byID: [String: ItemMetadata] = [:]
        var inspire: [String: InspireMeta] = [:]
        for id in try store.listItemIDs() {
            do {
                let meta = try store.readItemMetadata(id: id)
                metas.append(meta)
                byID[id] = meta
            } catch {
                let message = "skip item \(id): metadata unreadable: \(error)"
                warnings.append(message)
                NSLog(message)
                continue
            }
            do {
                inspire[id] = try store.readInspireMeta(id: id)
            } catch {
                let message = "item \(id): inspire.json unreadable: \(error)"
                warnings.append(message)
                NSLog(message)
            }
        }
        var indexed: [String: IndexedItem] = [:]
        for row in try index.allItems() {
            indexed[row.id] = row
        }
        items = metas
        itemsByID = byID
        inspireByID = inspire
        indexedByID = indexed
        folders = try organize?.listFolders() ?? []
        lastReloadWarnings = warnings
        noteDataChanged()
    }

    func reloadFolders() {
        do {
            folders = try organize?.listFolders() ?? []
        } catch {
            // 可见失败：空态 + 日志；不静默保留旧树。
            NSLog("reload folders failed: \(error)")
            folders = []
            lastReloadWarnings = ["文件夹加载失败: \(error)"]
        }
        noteDataChanged()
    }

    func item(id: String) -> ItemMetadata? { itemsByID[id] }

    func inspire(id: String) -> InspireMeta? { inspireByID[id] }

    func indexed(id: String) -> IndexedItem? { indexedByID[id] }

    /// 后端配置读当前 settings（baseURL/model），key 每次请求时从 keychain 读。
    func hasAPIKey() -> Bool {
        do {
            guard let key = try keychain.getSecret(account: MimoRequestBuilder.apiKeyAccount)
            else { return false }
            return !key.isEmpty
        } catch {
            NSLog("read api key failed: \(error)")
            return false
        }
    }

    /// 当前打标能力（本地优先 → API 补缺）。
    var taggingReadiness: TaggingReadiness {
        TaggingReadiness.resolve(localReady: localTaggerReady, hasAPIKey: hasAPIKey())
    }

    /// 装了本地 tagger（verify 通过）则套 CompositeBackend：本地优先 → API 补缺
    /// （S2.5）；未装时 primary=nil，行为与纯 API 等价。
    private func makeTaggingService(
        store: LibraryStore, index: IndexStore, organize: OrganizeService
    ) -> TaggingService {
        let mimo = MimoBackend(
            config: MimoBackendConfig(baseURL: settings.baseURL, model: settings.modelName),
            keychain: keychain
        )
        // 安装态三分（消 M3b 残余④）：labelsCorrupt 必须与 notInstalled 分开落日志。
        var primary: LocalTaggerBackend?
        if let manager = ensureModelManager() {
            switch LocalTaggerBackend.inspectInstalled(manager: manager) {
            case .ready(let backend):
                primary = backend
                localTaggerReady = OnnxRuntimeAvailability.isCompiledIn
                if localTaggerReady {
                    NSLog("tagging: local tagger installed → CompositeBackend primary active")
                } else {
                    NSLog("tagging: model installed but ONNX runtime compiled out; API required")
                }
            case .labelsCorrupt(let detail):
                primary = nil
                localTaggerReady = false
                NSLog("tagging: local tagger labels corrupt, fallback to API: \(detail)")
            case .notInstalled:
                primary = nil
                localTaggerReady = false
            }
        } else {
            localTaggerReady = false
        }
        let backend: any AIVisionBackend = CompositeBackend(primary: primary, fallback: mimo)
        return TaggingService(
            store: store, index: index, organize: organize, backend: backend,
            maxBackoffSeconds: TaggingService.productionMaxBackoffSeconds)
    }

    /// 首次使用时读 models.json；清单缺失/损坏只落日志并返回 nil（打标回落 API）。
    func ensureModelManager() -> ModelBundleManager? {
        if let modelManager { return modelManager }
        guard let url = Self.locateModelsManifest() else {
            NSLog("models.json not found; local models disabled")
            return nil
        }
        let manager = ModelBundleManager()
        do {
            _ = try manager.loadManifest(at: url)
        } catch {
            NSLog("models.json unusable: \(error)")
            return nil
        }
        modelManager = manager
        return manager
    }

    /// 清单定位：App 包内 Resources → 当前工作目录 → 可执行文件向上回溯仓库根。
    static func locateModelsManifest() -> URL? {
        var candidates: [URL] = []
        if let bundled = Bundle.main.url(forResource: "models", withExtension: "json") {
            candidates.append(bundled)
        }
        candidates.append(
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("models.json"))
        var dir = Bundle.main.bundleURL
        for _ in 0..<6 {
            dir.deleteLastPathComponent()
            candidates.append(dir.appendingPathComponent("models.json"))
        }
        return candidates.first {
            FileManager.default.fileExists(atPath: $0.path)
        }
    }

    /// 设置保存后重建打标服务，使 baseURL/model 立即生效。
    /// autoTag 依赖新 tagging 实例，一并重建并保持强持有；
    /// 旧协调器的补打循环必须先停（否则它会继续用旧服务打标），新协调器重启补打。
    func rebuildTaggingService() {
        guard let store, let index, let organize else { return }
        autoTag?.stopIdleSweep()
        let tagging = makeTaggingService(store: store, index: index, organize: organize)
        self.tagging = tagging
        let coordinator = makeAutoTagCoordinator(tagging: tagging)
        self.autoTag = coordinator
        coordinator.startIdleSweep()
    }

    /// 未打标集合从内存投影算（UntaggedSelector），不扫库：
    /// 补打每轮都要重算，全库读 inspire.json 会随库规模变成主要开销。
    private func makeAutoTagCoordinator(tagging: TaggingService) -> AutoTagCoordinator {
        let provider: AutoTagCoordinator.UntaggedIDsProvider = { [weak self] in
            guard let self else { return [] }
            return await MainActor.run {
                UntaggedSelector.untaggedIDs(items: self.items, inspire: self.inspireByID)
            }
        }
        let coordinator = AutoTagCoordinator(
            settings: settings, tagging: tagging, untaggedIDs: provider)
        // 补打落库只改库，不改内存投影；不回读这批 ai 状态的话，未打标集合永远是旧快照。
        coordinator.setBatchCompletionHook { [weak self] ids in
            guard let self else { return }
            await MainActor.run { self.refreshAIStatus(ids: ids) }
        }
        return coordinator
    }

    /// 只回读本批的 ai 状态：补打不改 name/btime/标签，重读整库毫无意义。
    private func refreshAIStatus(ids: [String]) {
        for id in ids {
            do {
                inspireByID[id] = try store?.readInspireMeta(id: id)
            } catch {
                NSLog("refresh ai status failed for \(id): \(error)")
            }
        }
    }

    /// 每次导入新建 Importer 并把 importedHook 接到长期持有的 autoTag（weak self 钩子）。
    func makeImporter() -> Importer? {
        guard let store, let index else { return nil }
        var importer = Importer(store: store, index: index)
        autoTag?.bind(to: &importer)
        return importer
    }

    /// 导入编排入口：Importer 已接 autoTag 钩子；携带库级取消令牌。
    func makeImportCoordinator() -> ImportCoordinator? {
        guard let organize, let importer = makeImporter() else { return nil }
        return ImportCoordinator(
            importer: importer, organize: organize, cancelToken: importCancelToken)
    }

    /// 默认库路径：`~/Documents/Inspire Library`（不存在则创建）。
    static func defaultLibraryURL() -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents")
        return docs.appendingPathComponent("Inspire Library", isDirectory: true)
    }

    /// 自动打开默认库；失败时返回 false（UI 显示错误）。
    @discardableResult
    func openDefaultLibrary() -> Bool {
        do {
            try openLibrary(at: Self.defaultLibraryURL())
            return true
        } catch {
            NSLog("open default library failed: \(error)")
            return false
        }
    }

    /// 库卷检查（S2.2 macOS 坑位）：Windows 系卷（NTFS/exFAT）只提示不阻止。
    /// 须在 app.run() 之后调用（NSAlert 依赖 run loop）。
    func promptVolumeWarningsIfNeeded() {
        guard let root = libraryRoot,
            let fs = LibraryVolume.fileSystemType(at: root.path),
            LibraryVolume.isWindowsFileSystem(fs)
        else { return }
        NSLog("library volume is \(fs): \(root.path)")
        let alert = NSAlert()
        alert.messageText = "库位于 \(fs) 卷"
        alert.informativeText =
            "该文件系统不是 APFS/HFS+，元数据性能与可靠性可能受影响。"
            + "Inspire 仍会继续使用该库（不阻止打开）。"
        alert.runModal()
    }
}
