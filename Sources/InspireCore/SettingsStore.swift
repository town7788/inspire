import Foundation

// MARK: - SettingsStore（S2.5/T6）

/// 非密钥设置：UserDefaults 持久化。API key 只进 Keychain，绝不写入本 store。
public final class SettingsStore: @unchecked Sendable {
    public static let defaultBaseURL = MimoRequestBuilder.defaultBaseURL
    public static let defaultModel = MimoRequestBuilder.defaultModel

    private let defaults: UserDefaults
    private let prefix = "inspire.settings."

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// 导入后自动打标；默认 true（有可用后端即开，见 S2.3）。
    public var autoTagOnImport: Bool {
        get {
            if defaults.object(forKey: prefix + "autoTagOnImport") == nil { return true }
            return defaults.bool(forKey: prefix + "autoTagOnImport")
        }
        set { defaults.set(newValue, forKey: prefix + "autoTagOnImport") }
    }

    /// 空闲时自动补打未打标（v0.1.3 S3）；默认 true。
    /// 与 `autoTagOnImport` 是两个开关：导入打标管「新图」，这里管「库里漏掉的」，
    /// 混成一个开关会让用户无法只保留其中一个行为。
    public var idleAutoTagEnabled: Bool {
        get { defaults.object(forKey: prefix + "idleAutoTagEnabled") as? Bool ?? true }
        set { defaults.set(newValue, forKey: prefix + "idleAutoTagEnabled") }
    }

    public var baseURL: String {
        get {
            defaults.string(forKey: prefix + "baseURL") ?? Self.defaultBaseURL
        }
        set { defaults.set(newValue, forKey: prefix + "baseURL") }
    }

    public var modelName: String {
        get {
            defaults.string(forKey: prefix + "model") ?? Self.defaultModel
        }
        set { defaults.set(newValue, forKey: prefix + "model") }
    }

    // MARK: - 浏览外观（spec S1.5）
    //
    // 读取侧一律「缺键 = 默认值」：老安装升级后不该因为没写过这些键就变成不显示名称。

    public var hoverPreviewEnabled: Bool {
        get { defaults.object(forKey: prefix + "hoverPreviewEnabled") as? Bool ?? true }
        set { defaults.set(newValue, forKey: prefix + "hoverPreviewEnabled") }
    }

    public var showName: Bool {
        get { defaults.object(forKey: prefix + "showName") as? Bool ?? true }
        set { defaults.set(newValue, forKey: prefix + "showName") }
    }

    public var showSize: Bool {
        get { defaults.object(forKey: prefix + "showSize") as? Bool ?? true }
        set { defaults.set(newValue, forKey: prefix + "showSize") }
    }

    public var thumbnailBackground: ThumbnailBackground {
        get {
            guard let raw = defaults.string(forKey: prefix + "thumbnailBackground"),
                let value = ThumbnailBackground(rawValue: raw)
            else { return .black }
            return value
        }
        set { defaults.set(newValue.rawValue, forKey: prefix + "thumbnailBackground") }
    }

    /// 黑白预览：开关打开时网格/列表缩略图去饱和。默认 false（关），
    /// 老安装升级不该突然看见一屏灰图。
    public var bwPreviewEnabled: Bool {
        get { defaults.object(forKey: prefix + "bwPreviewEnabled") as? Bool ?? false }
        set { defaults.set(newValue, forKey: prefix + "bwPreviewEnabled") }
    }

    /// 界面语言：空串 = 跟随系统。切换后需重启（全量界面重建成本高，先不热切）。
    public var interfaceLanguage: String {
        get { defaults.string(forKey: prefix + "interfaceLanguage") ?? "" }
        set { defaults.set(newValue, forKey: prefix + "interfaceLanguage") }
    }

    /// 三栏宽度。键名带 v2：历史上有过一次「堆叠态」存档把布局带毒，
    /// 旧键一律不读；读出来还要夹进合法区间，防止外部改坏的存档撑爆窗口。
    public var paneWidths: PaneWidths {
        get {
            guard let data = defaults.data(forKey: prefix + "paneWidths.v2"),
                let decoded = try? JSONDecoder().decode(PaneWidths.self, from: data)
            else { return .standard }
            return decoded.clamped()
        }
        set {
            guard let data = try? JSONEncoder().encode(newValue.clamped()) else { return }
            defaults.set(data, forKey: prefix + "paneWidths.v2")
        }
    }
}

/// 三栏宽度（侧栏 | 内容 | 检查器）。内容栏不持久化：它是「剩下的空間」。
public struct PaneWidths: Codable, Equatable, Sendable {
    public var sidebar: Double
    public var inspector: Double

    public static let standard = PaneWidths(sidebar: 220, inspector: 280)
    public static let sidebarRange: ClosedRange<Double> = 160...420
    public static let inspectorRange: ClosedRange<Double> = 240...520
    /// 内容栏下限：低于这个宽度瀑布流只剩一列，拖拽必须在这里停住。
    public static let contentMin: Double = 420

    public init(sidebar: Double, inspector: Double) {
        self.sidebar = sidebar
        self.inspector = inspector
    }

    public func clamped() -> PaneWidths {
        PaneWidths(
            sidebar: min(max(sidebar, Self.sidebarRange.lowerBound), Self.sidebarRange.upperBound),
            inspector: min(
                max(inspector, Self.inspectorRange.lowerBound), Self.inspectorRange.upperBound))
    }
}

/// 缩略图衬底：透明图（截图/PNG 素材）在不同底色下的可读性差别很大，交给用户选。
public enum ThumbnailBackground: String, CaseIterable, Sendable {
    case black
    case gray
    case grid
    case white
}

// MARK: - 导入钩子

/// 导入成功后回调（拿到 item id）。
public typealias ImportHook = @Sendable (String) -> Void

extension Importer {
    /// 成功导入后的钩子（重复/失败不触发）。用于 autoTagOnImport 排队。
    public mutating func setOnImported(_ hook: ImportHook?) {
        importedHook = hook
    }
}

// MARK: - 手动触发 API

extension TaggingService {
    /// 对一组 id 手动打标（UI 菜单入口）。
    public func tagItems(ids: [String], force: Bool = false, onProgress: ProgressHandler? = nil)
        async throws -> TaggingProgress
    {
        try await enqueue(ids: ids, force: force, onProgress: onProgress)
    }

    /// 全库重跑。
    public func tagAll(force: Bool = true, onProgress: ProgressHandler? = nil) async throws
        -> TaggingProgress
    {
        let ids = try listItemIDs()
        return try await enqueue(ids: ids, force: force, onProgress: onProgress)
    }

    /// 暴露给全库入口的 ID 列表。
    public func listItemIDs() throws -> [String] {
        try store.listItemIDs()
    }
}
