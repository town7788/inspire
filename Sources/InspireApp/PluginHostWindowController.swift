import AppKit
import Foundation
import InspireCore
import WebKit

/// JS 桥的唯一实现：`window.inspire` 的读/写方法、权限门禁、写库门禁都在这里。
/// Window 宿主（900×640 独立窗）与 Inspector 面板共用同一份 dispatch，宿主只负责窗口壳。
@MainActor
final class PluginBridge: NSObject, WKScriptMessageHandler {
    static let messageHandlerName = "inspireBridge"

    let store: PluginStore
    let record: PluginRecord
    /// manifest.permissions 的运行时副本；宿主在打开插件前注入。
    var permissions: [String]
    /// 选中素材由主窗口提供；桥只读，不反向改选中态。
    var selectedIDsProvider: () -> [String] = { [] }
    /// 待预览文件的绝对路径（Format 宿主打开插件前注入）；只把路径交给插件，不传内容。
    var currentFilePath: String?
    /// 写库成功（含内存投影刷新）后通知宿主；主窗口据此刷新内容区。
    var onLibraryMutated: (() -> Void)?

    init(store: PluginStore, record: PluginRecord, permissions: [String]? = nil) {
        self.store = store
        self.record = record
        self.permissions = permissions ?? record.manifest.permissions
        super.init()
    }

    /// registry 记录的是绝对安装目录；WKWebView 读权限只到这一层（spec v020 §3）。
    var pluginDirectory: URL {
        URL(fileURLWithPath: record.directory, isDirectory: true)
    }

    func entryURL() throws -> URL {
        try store.entryURL(for: record)
    }

    // MARK: - 消息入口

    func userContentController(
        _ controller: WKUserContentController, didReceive message: WKScriptMessage
    ) {
        guard message.name == Self.messageHandlerName else { return }
        guard let body = message.body as? [String: Any],
            let requestID = body["id"] as? String,
            let method = body["method"] as? String
        else {
            NSLog("plugin bridge: malformed message from \(record.manifest.id)")
            return
        }
        guard let webView = message.webView else {
            NSLog("plugin bridge: message without host web view (\(record.manifest.id))")
            return
        }
        let args = body["args"] as? [Any] ?? []
        do {
            let value = try dispatch(method: method, args: args)
            resolve(id: requestID, value: value, in: webView)
        } catch {
            NSLog("plugin bridge \(record.manifest.id) \(method) failed: \(error)")
            reject(id: requestID, error: error, in: webView)
        }
    }

    // MARK: - 分发

    /// 需要 `library.read` 才能调用的方法。写 API 一直有门禁，读侧此前漏了：
    /// 未声明就调 library.get / item.get 等于绕过 manifest 声明的能力范围。
    private static let readMethods: Set<String> = [
        "library.get", "item.getSelected", "item.get",
        "file.getCurrent", "folder.getAll", "tag.getAll",
    ]

    private func dispatch(method: String, args: [Any]) throws -> Any {
        let env = AppEnvironment.shared
        if Self.readMethods.contains(method),
            !PluginPermission.isGranted(record.manifest.permissions, capability: .libraryRead)
        {
            throw PluginBridgeError.permissionDenied(.libraryRead)
        }
        switch method {
        case "app.getVersion":
            return InspireCoreInfo.version
        case "library.get":
            return Self.libraryPayload(env: env)
        case "item.getSelected":
            return try itemPayload(ids: selectedIDsProvider())
        case "file.getCurrent":
            return Self.currentFilePayload(path: currentFilePath)
        case "item.get":
            guard let raw = args.first as? [Any] else {
                throw PluginBridgeError.badArguments("item.get 需要 id 数组")
            }
            let ids = raw.compactMap { $0 as? String }
            return try itemPayload(ids: ids)
        case "folder.getAll":
            return env.folders.map { folder in
                ["id": folder.id, "name": folder.name, "children": folder.children] as [String: Any]
            }
        case "tag.getAll":
            return Self.allTags(env: env)
        case "clipboard.writeText":
            guard let text = args.first as? String else {
                throw PluginBridgeError.badArguments("clipboard.writeText 需要字符串")
            }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            guard pasteboard.setString(text, forType: .string) else {
                throw PluginBridgeError.pasteboardRejected
            }
            return true
        case "notification":
            // 不申请通知权限（会弹系统授权）：只落日志，返回值与 spec 一致。
            let payload = args.first as? [String: Any] ?? [:]
            let title = payload["title"] as? String ?? ""
            let body = payload["body"] as? String ?? ""
            NSLog("plugin notification [\(record.manifest.id)] \(title): \(body)")
            return true
        case "log":
            NSLog("plugin log [\(record.manifest.id)] \(args.first as? String ?? "")")
            return true
        case "item.addTags":
            return try addTags(env: env, args: args)
        case "item.removeTags":
            return try removeTags(env: env, args: args)
        case "item.setAnnotation":
            return try setAnnotation(env: env, args: args)
        case "item.setStar":
            return try setStar(env: env, args: args)
        case "folder.create":
            return try createFolder(args: args)
        default:
            throw PluginBridgeError.unknownMethod(method)
        }
    }

    // MARK: - 写方法（spec v012 S2.1）

    private func addTags(env: AppEnvironment, args: [Any]) throws -> Int {
        let method = "item.addTags"
        let payload = try writePayload(args, method: method)
        let ids = try targetIDs(payload["ids"], method: method, env: env)
        let tags = try stringList(payload["tags"], method: method)
        let before = ids.map { env.item(id: $0)?.tags ?? [] }
        try organizeWrite { organize in try organize.addTags(tags, to: ids) }
        return countChanged(ids, before: before) { AppEnvironment.shared.item(id: $0)?.tags ?? [] }
    }

    private func removeTags(env: AppEnvironment, args: [Any]) throws -> Int {
        let method = "item.removeTags"
        let payload = try writePayload(args, method: method)
        let ids = try targetIDs(payload["ids"], method: method, env: env)
        let tags = try stringList(payload["tags"], method: method)
        let before = ids.map { env.item(id: $0)?.tags ?? [] }
        try organizeWrite { organize in try organize.removeTags(tags, from: ids) }
        return countChanged(ids, before: before) { AppEnvironment.shared.item(id: $0)?.tags ?? [] }
    }

    private func setAnnotation(env: AppEnvironment, args: [Any]) throws -> Int {
        let method = "item.setAnnotation"
        let payload = try writePayload(args, method: method)
        let ids = try targetIDs(payload["ids"], method: method, env: env)
        guard let annotation = payload["annotation"] as? String else {
            throw PluginBridgeError.badArguments("\(method) 需要 annotation 字符串")
        }
        let before = ids.map { env.item(id: $0)?.annotation ?? "" }
        try organizeWrite { organize in
            try organize.setAnnotation(ids: ids, annotation: annotation)
        }
        return countChanged(ids, before: before) {
            AppEnvironment.shared.item(id: $0)?.annotation ?? ""
        }
    }

    private func setStar(env: AppEnvironment, args: [Any]) throws -> Int {
        let method = "item.setStar"
        let payload = try writePayload(args, method: method)
        let ids = try targetIDs(payload["ids"], method: method, env: env)
        let star = try starValue(payload["star"], method: method)
        let before = ids.map { env.item(id: $0)?.star }
        try organizeWrite { organize in try organize.setStar(ids: ids, star: star) }
        return countChanged(ids, before: before) { AppEnvironment.shared.item(id: $0)?.star }
    }

    private func createFolder(args: [Any]) throws -> [String: Any] {
        let method = "folder.create"
        let payload = try writePayload(args, method: method)
        guard
            let name = (payload["name"] as? String)?.trimmingCharacters(
                in: .whitespacesAndNewlines),
            !name.isEmpty
        else {
            throw PluginBridgeError.badArguments("\(method) 需要非空 name")
        }
        let parentRaw = payload["parent"] as? String
        let parent = (parentRaw?.isEmpty ?? true) ? nil : parentRaw
        let folder = try organizeWrite { organize in
            try organize.createFolder(name: name, parent: parent)
        }
        return ["id": folder.id, "name": folder.name]
    }

    /// 写方法统一前置：权限门禁（spec v012 S2.1）→ 对象参数。
    private func writePayload(_ args: [Any], method: String) throws -> [String: Any] {
        guard PluginPermission.isGranted(permissions, capability: .libraryWrite) else {
            throw PluginBridgeError.permissionDenied(.libraryWrite)
        }
        guard let payload = args.first as? [String: Any] else {
            throw PluginBridgeError.badArguments("\(method) 需要对象参数")
        }
        return payload
    }

    /// ids 里不存在的条目先剔除：OrganizeService 对未知 id 会整批抛错，
    /// 而插件侧传过期 id 不应让其余素材的写入失败；全空则视为参数错误（不静默返回 0）。
    private func targetIDs(_ raw: Any?, method: String, env: AppEnvironment) throws -> [String] {
        guard let array = raw as? [Any] else {
            throw PluginBridgeError.badArguments("\(method) 需要 ids 数组")
        }
        let ids = array.compactMap { $0 as? String }.filter { !$0.isEmpty }
        let known = ids.filter { env.item(id: $0) != nil }
        guard !known.isEmpty else {
            throw PluginBridgeError.badArguments("\(method) 的 ids 为空或全部不存在")
        }
        return known
    }

    private func stringList(_ raw: Any?, method: String) throws -> [String] {
        guard let array = raw as? [Any] else {
            throw PluginBridgeError.badArguments("\(method) 需要 tags 数组")
        }
        let values = array.compactMap { $0 as? String }.filter { !$0.isEmpty }
        guard !values.isEmpty else {
            throw PluginBridgeError.badArguments("\(method) 的 tags 为空")
        }
        return values
    }

    private func starValue(_ raw: Any?, method: String) throws -> Int {
        guard let number = raw as? NSNumber else {
            throw PluginBridgeError.badArguments("\(method) 需要 0-5 的整数 star")
        }
        let value = number.doubleValue
        guard value == value.rounded(), (0...5).contains(value) else {
            throw PluginBridgeError.badArguments("\(method) 的 star 超出 0-5：\(value)")
        }
        return Int(value)
    }

    /// 写库一律在 StoreWriteGate 内完成，成功后刷新 AppEnvironment 内存投影并回调宿主。
    @discardableResult
    private func organizeWrite<T>(_ body: (OrganizeService) throws -> T) throws -> T {
        guard let organize = AppEnvironment.shared.organize else {
            throw PluginBridgeError.libraryClosed
        }
        let result = try StoreWriteGate.shared.withLock { try body(organize) }
        do {
            try AppEnvironment.shared.reloadLibraryData()
        } catch {
            // 写已经落库：刷新失败只影响内存投影，不能让插件误判写失败。
            NSLog("plugin bridge: reload after write failed: \(error)")
        }
        onLibraryMutated?()
        return result
    }

    private func countChanged<T: Equatable>(
        _ ids: [String], before: [T], current: (String) -> T
    ) -> Int {
        var changed = 0
        for (id, old) in zip(ids, before) where current(id) != old {
            changed += 1
        }
        return changed
    }

    // MARK: - 只读投影

    private static func libraryPayload(env: AppEnvironment) -> [String: Any] {
        let root = env.libraryRoot
        return [
            "name": root?.lastPathComponent ?? "",
            "path": root?.path ?? "",
            "itemCount": env.items.filter { !$0.isDeleted }.count,
        ]
    }

    private func itemPayload(ids: [String]) throws -> [[String: Any]] {
        let env = AppEnvironment.shared
        // 不存在的 id 静默跳过（spec v020 §3），其余错误（无库）显式上抛。
        guard env.store != nil else { throw PluginBridgeError.libraryClosed }
        return ids.compactMap { id in
            guard let item = env.item(id: id) else { return nil }
            return Self.itemDictionary(item)
        }
    }

    private static func itemDictionary(_ item: ItemMetadata) -> [String: Any] {
        [
            "id": item.id,
            "name": item.name,
            "ext": item.ext,
            "width": item.width,
            "height": item.height,
            "size": item.size,
            "tags": item.tags,
            "folders": item.folders,
            "url": item.url,
            "annotation": item.annotation,
            "star": item.star ?? 0,
        ]
    }

    private static func allTags(env: AppEnvironment) -> [String] {
        var tags = Set<String>()
        for item in env.items where !item.isDeleted {
            tags.formUnion(item.tags)
        }
        return tags.sorted()
    }

    /// 无待预览文件时返回 JSON null；有则只回路径与文件属性，不读内容（spec v021 S1.2）。
    private static func currentFilePayload(path: String?) -> Any {
        guard let path, !path.isEmpty else { return NSNull() }
        let url = URL(fileURLWithPath: path)
        return [
            "path": url.path,
            "name": url.lastPathComponent,
            "ext": url.pathExtension.lowercased(),
            "size": fileSize(at: url),
        ] as [String: Any]
    }

    /// 文件已被移走时体积取 0：插件仍能拿到路径，不会因为拿不到体积而整次调用失败。
    private static func fileSize(at url: URL) -> Int64 {
        do {
            let values = try url.resourceValues(forKeys: [.fileSizeKey])
            return Int64(values.fileSize ?? 0)
        } catch {
            NSLog("plugin bridge: file size unavailable for %@: %@", url.path, "\(error)")
            return 0
        }
    }

    // MARK: - 回调与脚本

    private func resolve(id: String, value: Any, in webView: WKWebView) {
        let payload = Self.jsonLiteral(value) ?? "null"
        evaluate(id: id, function: "__inspireResolve", argument: payload, in: webView)
    }

    /// 失败一律 reject（Promise 语义）：插件能区分「写成功返回 0 条」与「被拒绝」。
    private func reject(id: String, error: any Error, in webView: WKWebView) {
        let text = (error as? PluginBridgeError)?.description ?? "\(error)"
        guard let literal = Self.jsonLiteral(text) else {
            NSLog("plugin bridge: cannot encode reject message")
            return
        }
        evaluate(id: id, function: "__inspireReject", argument: literal, in: webView)
    }

    private func evaluate(
        id: String, function: String, argument: String, in webView: WKWebView
    ) {
        guard let idLiteral = Self.jsonLiteral(id) else {
            NSLog("plugin bridge: cannot encode request id")
            return
        }
        let script = "window.\(function)(\(idLiteral), \(argument));"
        webView.evaluateJavaScript(script) { _, error in
            if let error {
                NSLog("plugin bridge: \(function) failed (request \(id)): \(error)")
            }
        }
    }

    private static func jsonLiteral(_ value: Any) -> String? {
        // fragmentsAllowed：允许 "true"/"null"/数字等非容器顶层值。
        guard
            let data = try? JSONSerialization.data(
                withJSONObject: value, options: .fragmentsAllowed)
        else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    /// 插件里的 target=_blank / window.open 不新开 WebView，交给系统浏览器。
    static func openExternally(_ url: URL) {
        let scheme = url.scheme?.lowercased() ?? ""
        guard ["http", "https", "mailto"].contains(scheme) else {
            NSLog("plugin window.open blocked (scheme \(scheme)): \(url.absoluteString)")
            return
        }
        NSWorkspace.shared.open(url)
    }

    /// 返回 nil 表示不是真失败：stopLoading / 关窗会以 cancelled 收尾。
    nonisolated static func loadFailureDescription(_ error: any Error) -> String? {
        let nsError = error as NSError
        guard nsError.code != NSURLErrorCancelled else { return nil }
        return error.localizedDescription
    }

    static func makeUserScript() -> WKUserScript {
        // 每个 API 返回 Promise：JS 侧登记 id，原生处理完调 window.__inspireResolve / __inspireReject。
        // 用户脚本在 atDocumentStart 注入，插件页面任何脚本都能直接用 window.inspire。
        let source = #"""
            (function () {
                if (window.inspire) { return; }
                var pending = {};
                var seq = 0;
                function settle(id, fn, value) {
                    var entry = pending[id];
                    if (!entry) { return; }
                    delete pending[id];
                    entry[fn](value);
                }
                window.__inspireResolve = function (id, value) { settle(id, 'resolve', value); };
                window.__inspireReject = function (id, message) {
                    settle(id, 'reject', new Error(message));
                };
                function call(method, args) {
                    return new Promise(function (resolve, reject) {
                        var id = String(++seq);
                        pending[id] = { resolve: resolve, reject: reject };
                        window.webkit.messageHandlers.\#(messageHandlerName).postMessage({
                            id: id,
                            method: method,
                            args: args || []
                        });
                    });
                }
                function callObject(method, payload) {
                    return call(method, [payload || {}]);
                }
                window.inspire = {
                    app: {
                        getVersion: function () { return call('app.getVersion'); }
                    },
                    library: {
                        get: function () { return call('library.get'); }
                    },
                    file: {
                        getCurrent: function () { return call('file.getCurrent'); }
                    },
                    item: {
                        getSelected: function () { return call('item.getSelected'); },
                        get: function (ids) { return call('item.get', [ids || []]); },
                        addTags: function (payload) { return callObject('item.addTags', payload); },
                        removeTags: function (payload) {
                            return callObject('item.removeTags', payload);
                        },
                        setAnnotation: function (payload) {
                            return callObject('item.setAnnotation', payload);
                        },
                        setStar: function (payload) { return callObject('item.setStar', payload); }
                    },
                    folder: {
                        getAll: function () { return call('folder.getAll'); },
                        create: function (payload) { return callObject('folder.create', payload); }
                    },
                    tag: {
                        getAll: function () { return call('tag.getAll'); }
                    },
                    clipboard: {
                        writeText: function (text) {
                            return call('clipboard.writeText',
                                        [text === null || text === undefined ? '' : String(text)]);
                        }
                    },
                    notification: function (payload) {
                        return call('notification', [payload || {}]);
                    },
                    log: function (message) {
                        return call('log',
                                    [message === null || message === undefined
                                        ? '' : String(message)]);
                    }
                };
            })();
            """#
        return WKUserScript(
            source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true)
    }
}

/// Window 型插件宿主（spec v020 §3）：NSWindow + WKWebView，读权限只授予插件自身目录；
/// 桥（含读写方法）在 `PluginBridge`，与 Inspector 面板共用。
final class PluginHostWindowController: NSWindowController, NSWindowDelegate,
    WKUIDelegate, WKNavigationDelegate
{
    /// 选中素材由主窗口提供；宿主只读，不反向改选中态。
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
    /// 关闭回调：插件中心据此释放宿主引用。
    var onClose: (() -> Void)?

    private let bridge: PluginBridge
    private let webView: WKWebView
    private let baseTitle: String

    init(store: PluginStore, record: PluginRecord, permissions: [String]? = nil) {
        let bridge = PluginBridge(store: store, record: record, permissions: permissions)
        self.bridge = bridge
        self.baseTitle = "插件 — \(record.manifest.name)"

        let configuration = WKWebViewConfiguration()
        let content = WKUserContentController()
        content.addUserScript(PluginBridge.makeUserScript())
        configuration.userContentController = content
        self.webView = WKWebView(frame: .zero, configuration: configuration)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = baseTitle
        super.init(window: window)
        window.delegate = self
        webView.navigationDelegate = self
        webView.uiDelegate = self
        // handler 是强引用：窗口关闭时必须 removeScriptMessageHandler 断开（见 windowWillClose）。
        content.add(bridge, name: PluginBridge.messageHandlerName)
        window.contentView = webView
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func present() {
        loadEntry()
        window?.center()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func loadEntry() {
        do {
            let entry = try bridge.entryURL()
            webView.loadFileURL(entry, allowingReadAccessTo: bridge.pluginDirectory)
        } catch {
            NSLog("plugin entry unavailable for \(bridge.record.manifest.id): \(error)")
            window?.title = "\(baseTitle)（入口不可用：\(error)）"
            presentAlert(title: "打开插件失败", text: "\(error)")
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
        NSLog("plugin load failed for \(bridge.record.manifest.id): \(error)")
        window?.title = "\(baseTitle)（加载失败：\(detail)）"
    }

    private func presentAlert(title: String, text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }
}

/// 桥方法参数/能力错误（未定义的请求一律显式上抛，由宿主落日志并 reject）。
enum PluginBridgeError: Error, CustomStringConvertible {
    case unknownMethod(String)
    case badArguments(String)
    case libraryClosed
    case pasteboardRejected
    case permissionDenied(PluginCapability)

    var description: String {
        switch self {
        case .unknownMethod(let method):
            return "未知的桥方法: \(method)"
        case .badArguments(let detail):
            return "桥参数不合法: \(detail)"
        case .libraryClosed:
            return "库未打开"
        case .pasteboardRejected:
            return "剪贴板写入被拒绝"
        case .permissionDenied(let capability):
            // 文本是对外契约（插件侧 catch 后直接展示），不要本地化。
            return "permission denied: \(capability.rawValue)"
        }
    }
}
