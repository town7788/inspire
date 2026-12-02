import AppKit
import Foundation
import InspireCore
import WebKit

/// 一个后台插件的运行时外壳：离屏窗口 + WKWebView + 桥。
private final class PluginBackgroundRunner {
    let id: String
    let bridge: PluginBridge
    let webView: WKWebView
    let window: NSWindow

    init(id: String, bridge: PluginBridge, webView: WKWebView, window: NSWindow) {
        self.id = id
        self.bridge = bridge
        self.webView = webView
        self.window = window
    }
}

/// Background 型插件运行器（spec v021 S2）：每个插件一个离屏 WKWebView，不显示任何 UI。
/// 生命周期由接线方驱动：`sync` 按 registry 对齐运行集合，库关闭/禁用/卸载时 `stop`/`stopAll`。
@MainActor
final class PluginBackgroundHost: NSObject, WKNavigationDelegate {
    static let maxRunning = 8

    /// 窗口必须在窗口列表里 WebKit 才不挂起插件定时器，故移到任何屏幕之外而非隐藏。
    private static let offscreenOrigin = NSPoint(x: -20_000, y: -20_000)
    private static let offscreenSize = NSSize(width: 320, height: 240)

    /// 写库成功后转发给宿主；可为 nil。
    var onLibraryMutated: (() -> Void)?

    private var runners: [String: PluginBackgroundRunner] = [:]

    var runningIDs: [String] {
        runners.keys.sorted()
    }

    func isRunning(_ id: String) -> Bool {
        runners[id] != nil
    }

    // MARK: - 启停

    /// 按 registry 当前状态对齐运行集合：非 enabled、非 background、已卸载的一律停止，其余启动。
    func sync(store: PluginStore, records: [PluginRecord]) {
        let wanted = records.filter { $0.enabled && $0.manifest.kind == .background }
        let wantedIDs = Set(wanted.map { $0.manifest.id })
        for id in runningIDs where !wantedIDs.contains(id) {
            stop(id)
        }
        for record in wanted {
            start(store: store, record: record)
        }
    }

    func start(store: PluginStore, record: PluginRecord) {
        let id = record.manifest.id
        guard record.enabled, record.manifest.kind == .background else {
            NSLog("plugin background: %@ 不是已启用的 background 插件，跳过", id)
            return
        }
        guard runners[id] == nil else { return }
        guard runners.count < Self.maxRunning else {
            NSLog("plugin background: 已达上限 %d，跳过 %@", Self.maxRunning, id)
            return
        }
        do {
            let entry = try store.entryURL(for: record)
            let runner = makeRunner(store: store, record: record)
            runners[id] = runner
            runner.webView.loadFileURL(entry, allowingReadAccessTo: runner.bridge.pluginDirectory)
            NSLog("plugin background: %@ 启动", id)
        } catch {
            // 单个插件起不来只记日志：不能影响其它插件，更不能挡住主界面。
            NSLog("plugin background: %@ 启动失败: %@", id, "\(error)")
        }
    }

    func stop(_ id: String) {
        guard let runner = runners.removeValue(forKey: id) else { return }
        let content = runner.webView.configuration.userContentController
        content.removeScriptMessageHandler(forName: PluginBridge.messageHandlerName)
        content.removeAllUserScripts()
        runner.webView.stopLoading()
        runner.webView.navigationDelegate = nil
        runner.webView.uiDelegate = nil
        runner.window.contentView = nil
        runner.window.close()
        NSLog("plugin background: %@ 停止", id)
    }

    func stopAll() {
        for id in runningIDs {
            stop(id)
        }
    }

    /// 重载 = 停掉重建：插件的内存状态跟着 WebView 一起丢，与「重启 App」一致。
    func reload(store: PluginStore, record: PluginRecord) {
        stop(record.manifest.id)
        start(store: store, record: record)
    }

    func reloadAll(store: PluginStore, records: [PluginRecord]) {
        stopAll()
        sync(store: store, records: records)
    }

    // MARK: - 装配

    private func makeRunner(store: PluginStore, record: PluginRecord) -> PluginBackgroundRunner {
        let bridge = PluginBridge(store: store, record: record)
        bridge.onLibraryMutated = onLibraryMutated

        let configuration = WKWebViewConfiguration()
        let content = WKUserContentController()
        content.addUserScript(PluginBridge.makeUserScript())
        configuration.userContentController = content
        let webView = WKWebView(
            frame: NSRect(origin: .zero, size: Self.offscreenSize), configuration: configuration)
        webView.navigationDelegate = self
        content.add(bridge, name: PluginBridge.messageHandlerName)

        let window = NSWindow(
            contentRect: NSRect(origin: Self.offscreenOrigin, size: Self.offscreenSize),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        window.hasShadow = false
        window.contentView = webView
        window.orderFrontRegardless()

        return PluginBackgroundRunner(
            id: record.manifest.id, bridge: bridge, webView: webView, window: window)
    }

    // MARK: - WKNavigationDelegate

    func webView(
        _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: any Error
    ) {
        reportLoadFailure(error, in: webView)
    }

    func webView(
        _ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error
    ) {
        reportLoadFailure(error, in: webView)
    }

    /// 加载失败的后台插件直接停掉：留着它只会占名额且永远是「运行中」的假状态。
    private func reportLoadFailure(_ error: any Error, in webView: WKWebView) {
        guard let detail = PluginBridge.loadFailureDescription(error) else { return }
        let id = runners.first { $0.value.webView === webView }?.key ?? "?"
        NSLog("plugin background: %@ 加载失败: %@", id, detail)
        stop(id)
    }
}
