import Foundation

/// 界面文案本地化。
///
/// 键 = 简体中文原文（开发语言）：调用点保持可读，不用维护一套 `menu.file.import` 键名。
/// 代价是中文原文一改，译文即失效——改文案必须同步 `Resources/<lang>.lproj/Localizable.strings`。
///
/// 语言来源：设置里的手动覆盖（启动时 `configure()` 注入）→ 系统首选语言 → 简体中文。
/// 找不到译文一律回落原文，绝不显示空白，因为键名本身就是中文。
enum L10n {
    static let supported = ["zh-Hans", "zh-Hant", "en", "ja", "ko"]

    /// 设置里的展示名用各自语言写，方便用户在列表里认出自己的语言。
    static func displayName(for language: String) -> String {
        switch language {
        case "zh-Hans": "简体中文"
        case "zh-Hant": "繁體中文"
        case "en", "system": "English"
        case "ja": "日本語"
        case "ko": "한국어"
        default: language
        }
    }

    /// 启动时由主线程注入一次（设置项要重启才生效，所以不需要运行期变更）。
    static func configure(override: String) {
        state.setOverride(override)
    }

    static var current: String {
        state.language
    }

    static func t(_ key: String) -> String {
        state.table[key] ?? key
    }

    static func invalidateCache() {
        state.reset()
    }

    // MARK: - 状态（锁保护，可跨线程读）

    /// 文案查表会被任意线程读（排序标题、日志旁路），所以用锁而不是 @MainActor：
    /// 给全局只读查表强行加隔离只会把 @MainActor 传染给一串纯计算类型。
    private final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var override: String = ""
        private var cachedLanguage: String?
        private var cachedTable: [String: String] = [:]

        func setOverride(_ value: String) {
            lock.lock()
            override = value
            cachedLanguage = nil
            cachedTable = [:]
            lock.unlock()
        }

        func reset() {
            lock.lock()
            cachedLanguage = nil
            cachedTable = [:]
            lock.unlock()
        }

        var language: String {
            lock.lock()
            defer { lock.unlock() }
            return resolveLanguage(override: override)
        }

        var table: [String: String] {
            let language = self.language
            lock.lock()
            defer { lock.unlock() }
            if cachedLanguage == language { return cachedTable }
            let loaded = L10n.load(language)
            cachedLanguage = language
            cachedTable = loaded
            return loaded
        }
    }

    private static let state = State()

    private static func resolveLanguage(override: String) -> String {
        if !override.isEmpty, override != "system" { return override }
        let preferred = Locale.preferredLanguages.first ?? "zh-Hans"
        if preferred.hasPrefix("zh-Hant") || preferred.hasPrefix("zh-TW")
            || preferred.hasPrefix("zh-HK")
        {
            return "zh-Hant"
        }
        if preferred.hasPrefix("zh") { return "zh-Hans" }
        if preferred.hasPrefix("ja") { return "ja" }
        if preferred.hasPrefix("ko") { return "ko" }
        if preferred.hasPrefix("en") { return "en" }
        return "zh-Hans"
    }

    fileprivate static func load(_ language: String) -> [String: String] {
        guard language != "zh-Hans" else { return [:] }
        guard
            let url = Bundle.main.url(
                forResource: "Localizable", withExtension: "strings",
                subdirectory: nil, localization: language),
            let dict = NSDictionary(contentsOf: url) as? [String: String]
        else { return [:] }
        return dict
    }
}
