import AppKit
import Foundation
import InspireCore
import WebKit

/// Inspector 型插件面板（spec v012 S2.2）：宽 320 的浮动 NSPanel + WKWebView，
/// 加载插件 entry；桥与 Window 宿主共用 `PluginBridge`（同一份 dispatch 与权限门禁）。
/// 本轮只提供独立面板入口，不改写检查器原生内容。
final class PluginInspectorPanelController: NSWindowController, NSWindowDelegate,
    WKUIDelegate, WKNavigationDelegate
{
    static let panelWidth: CGFloat = 320

    /// 选中素材由主窗口提供；插件只读，不反向改选中态。
    var selectedIDsProvider: () -> [String] {
        get { bridge.selectedIDsProvider }
        set { bridge.selectedIDsProvider = newValue }
    }
    /// 插件声明的权限列表（插件中心打开前注入，缺省取 manifest）。
    var permissions: [String] {
        get { bridge.permissions }
        set { bridge.permissions = newValue }
    }
    /// 写库成功后回调（主窗口据此刷新内容区）。
    var onLibraryMutated: (() -> Void)? {
        get { bridge.onLibraryMutated }
        set { bridge.onLibraryMutated = newValue }
    }
    /// 关闭回调：插件中心据此释放面板引用。
    var onClose: (() -> Void)?

    private let bridge: PluginBridge
    private let webView: WKWebView
    private let baseTitle: String

    init(store: PluginStore, record: PluginRecord, permissions: [String]? = nil) {
        let bridge = PluginBridge(store: store, record: record, permissions: permissions)
        self.bridge = bridge
        self.baseTitle = "\(record.manifest.name) — 检查器插件"

        let configuration = WKWebViewConfiguration()
        let content = WKUserContentController()
        content.addUserScript(PluginBridge.makeUserScript())
        configuration.userContentController = content
        self.webView = WKWebView(frame: .zero, configuration: configuration)

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.panelWidth, height: 560),
            styleMask: [.titled, .closable, .resizable, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        panel.title = baseTitle
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        // 宽度锁 320：只允许纵向拉伸。
        panel.contentMinSize = NSSize(width: Self.panelWidth, height: 240)
        panel.contentMaxSize = NSSize(width: Self.panelWidth, height: 100_000)
        super.init(window: panel)
        panel.delegate = self
        webView.navigationDelegate = self
        webView.uiDelegate = self
        // handler 是强引用：面板关闭时必须 removeScriptMessageHandler 断开（见 windowWillClose）。
        content.add(bridge, name: PluginBridge.messageHandlerName)
        panel.contentView = webView
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// `parent` 是主窗口：面板停靠在它所在屏幕的右侧，纵向对齐主窗口。
    func present(relativeTo parent: NSWindow? = nil) {
        loadEntry()
        position(relativeTo: parent)
        window?.makeKeyAndOrderFront(nil)
    }

    private func position(relativeTo parent: NSWindow?) {
        guard let window else { return }
        let size = window.frame.size
        let screen =
            (parent?.screen ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let x = screen.maxX - size.width - 20
        let anchorY = parent?.frame.midY ?? screen.midY
        let bottomLimit = screen.maxY - size.height - 20
        let y = min(max(screen.minY + 20, anchorY - size.height / 2), bottomLimit)
        window.setFrameOrigin(NSPoint(x: x, y: y))
    }

    private func loadEntry() {
        do {
            let entry = try bridge.entryURL()
            webView.loadFileURL(entry, allowingReadAccessTo: bridge.pluginDirectory)
        } catch {
            NSLog("plugin entry unavailable for \(bridge.record.manifest.id): \(error)")
            window?.title = "\(baseTitle)（入口不可用：\(error)）"
            let alert = NSAlert()
            alert.messageText = "打开插件失败"
            alert.informativeText = "\(error)"
            alert.runModal()
        }
    }

    func windowWillClose(_ notification: Notification) {
        let content = webView.configuration.userContentController
        content.removeScriptMessageHandler(forName: PluginBridge.messageHandlerName)
        content.removeAllUserScripts()
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        onClose?()
    }

    // MARK: - WKUIDelegate / WKNavigationDelegate

    func webView(
        _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if let url = navigationAction.request.url {
            PluginBridge.openExternally(url)
        }
        return nil
    }

    func webView(
        _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: any Error
    ) {
        reportLoadFailure(error)
    }

    func webView(
        _ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error
    ) {
        reportLoadFailure(error)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        window?.title = baseTitle
    }

    private func reportLoadFailure(_ error: any Error) {
        guard let detail = PluginBridge.loadFailureDescription(error) else { return }
        NSLog("inspector plugin load failed for \(bridge.record.manifest.id): \(error)")
        window?.title = "\(baseTitle)（加载失败：\(detail)）"
    }
}
