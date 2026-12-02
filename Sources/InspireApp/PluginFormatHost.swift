import AppKit
import Foundation
import InspireCore
import WebKit

/// Format 型插件宿主（spec v021 S1.2）：900×640 可缩放窗口 + WKWebView，
/// 桥与其它宿主共用 `PluginBridge`，待预览文件的绝对路径经 `inspire.file.getCurrent()` 交给插件。
/// 同一实例可重复 `open` 换文件；换插件时销毁旧 WebView 再建。
final class PluginFormatHost: NSWindowController, NSWindowDelegate, WKUIDelegate,
    WKNavigationDelegate
{
    static let windowSize = NSSize(width: 900, height: 640)

    /// 注入桥的权限列表；nil 退回 manifest 声明（spec v012 S2.1 的写 API 门禁靠它）。
    var permissions: [String]? {
        didSet { applyInjection() }
    }
    /// 写库成功后回调；可为 nil（由接线方决定是否刷新主窗口内容区）。
    var onLibraryMutated: (() -> Void)? {
        didSet { applyInjection() }
    }
    /// 关闭回调：接线方据此释放宿主引用。
    var onClose: (() -> Void)?

    private var bridge: PluginBridge?
    private var webView: WKWebView?
    private var currentPluginID: String?
    private var isTearingDown = false

    init(permissions: [String]? = nil, onLibraryMutated: (() -> Void)? = nil) {
        self.permissions = permissions
        self.onLibraryMutated = onLibraryMutated
        super.init(window: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// 加载插件 entry 并展示待预览文件；`fileURL` 为 nil 时插件拿到 `inspire.file.getCurrent() == null`。
    func open(store: PluginStore, record: PluginRecord, fileURL: URL?) {
        if currentPluginID != record.manifest.id {
            teardown()
            buildWindow(store: store, record: record)
        }
        bridge?.currentFilePath = fileURL?.path
        window?.title = fileURL.map { "\(record.manifest.name) — \($0.lastPathComponent)" }
            ?? title(for: record)
        loadEntry()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: - 装配

    private func buildWindow(store: PluginStore, record: PluginRecord) {
        let bridge = PluginBridge(store: store, record: record)
        let configuration = WKWebViewConfiguration()
        let content = WKUserContentController()
        content.addUserScript(PluginBridge.makeUserScript())
        configuration.userContentController = content
        let webView = WKWebView(frame: .zero, configuration: configuration)

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.windowSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 480, height: 360)
        window.contentView = webView
        window.delegate = self
        webView.navigationDelegate = self
        webView.uiDelegate = self
        // handler 是强引用：换插件/关窗时必须 removeScriptMessageHandler 断开（见 releasePlugin）。
        content.add(bridge, name: PluginBridge.messageHandlerName)
        window.center()

        self.bridge = bridge
        self.webView = webView
        self.currentPluginID = record.manifest.id
        self.window = window
        applyInjection()
        window.title = title(for: record)
    }

    private func applyInjection() {
        guard let bridge else { return }
        bridge.permissions = permissions ?? bridge.record.manifest.permissions
        bridge.onLibraryMutated = onLibraryMutated
    }

    private func title(for record: PluginRecord) -> String {
        "\(record.manifest.name) — 预览插件"
    }

    private func loadEntry() {
        guard let bridge, let webView else { return }
        do {
            let entry = try bridge.entryURL()
            webView.loadFileURL(entry, allowingReadAccessTo: bridge.pluginDirectory)
        } catch {
            NSLog("format plugin entry unavailable for \(bridge.record.manifest.id): \(error)")
            window?.title = "\(window?.title ?? "")（入口不可用：\(error)）"
            presentAlert(title: "打开预览插件失败", text: "\(error)")
        }
    }

    // MARK: - 收尾

    /// 断桥、停加载，不动窗口（窗口已由 AppKit 关闭时用这条路径）。
    private func releasePlugin() {
        bridge?.currentFilePath = nil
        let content = webView?.configuration.userContentController
        content?.removeScriptMessageHandler(forName: PluginBridge.messageHandlerName)
        content?.removeAllUserScripts()
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView?.uiDelegate = nil
        bridge = nil
        webView = nil
        currentPluginID = nil
    }

    private func teardown() {
        guard let window else {
            releasePlugin()
            return
        }
        isTearingDown = true
        window.delegate = nil
        releasePlugin()
        window.contentView = nil
        window.close()
        self.window = nil
        isTearingDown = false
    }

    func windowWillClose(_ notification: Notification) {
        guard !isTearingDown else { return }
        releasePlugin()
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

    private func reportLoadFailure(_ error: any Error) {
        guard let detail = PluginBridge.loadFailureDescription(error) else { return }
        NSLog("format plugin load failed for \(currentPluginID ?? "?"): \(error)")
        window?.title = "\(window?.title ?? "")（加载失败：\(detail)）"
    }

    private func presentAlert(title: String, text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }
}
