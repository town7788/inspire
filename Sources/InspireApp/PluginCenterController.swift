import AppKit
import Foundation
import InspireCore
import UniformTypeIdentifiers

/// 插件中心（spec §4）：左侧已装插件（启停开关）、右侧详情、底部精选市场清单。
/// 所有失败走 NSAlert + 日志，不静默；本层只读插件目录，不碰素材库。
final class PluginCenterController: NSWindowController, NSWindowDelegate,
    NSTableViewDataSource, NSTableViewDelegate
{
    /// 选中态由主窗口提供，供 window/inspector 型插件的 `inspire.item.getSelected()` 使用。
    var selectedIDsProvider: () -> [String] = { [] }
    /// 插件写库成功（宿主已刷新内存投影）后回调：主窗口据此刷新内容区。
    var onLibraryMutated: (() -> Void)?

    private let env: AppEnvironment
    private let store: PluginStore
    /// lazy：RemoteInstaller 要用 store.root 构造，而 root 来自 init 参数。
    private lazy var remoteInstaller = PluginRemoteInstaller(root: store.root)

    private var records: [PluginRecord] = []
    /// 更新检查结果（spec S4 三态），按插件 id 缓存供详情区显示。
    private var updateStatuses: [String: PluginUpdateStatus] = [:]
    /// 网络任务互斥：下载中禁止再点安装/检查，避免并发写 registry。
    private var isRemoteBusy = false
    /// 打开的 window 型插件窗口：宿主强持有，关闭时移除（PluginHostWindowController.onClose）。
    private var hostWindows: [String: PluginHostWindowController] = [:]
    /// 打开的 inspector 型插件面板：同上。
    private var inspectorPanels: [String: PluginInspectorPanelController] = [:]
    private var currentPluginID: String?

    private let pluginTable = NSTableView()
    private let emptyLabel = NSTextField(labelWithString: "还没有装插件，可从文件或 URL 安装")

    private let iconView = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "未选择插件")
    private let metaLabel = NSTextField(labelWithString: "")
    private let descLabel = NSTextField(labelWithString: "")
    private let permissionLabel = NSTextField(labelWithString: "")
    private let pathLabel = NSTextField(labelWithString: "")
    private let runHintLabel = NSTextField(labelWithString: "")
    private let updateStatusLabel = NSTextField(labelWithString: "")
    private let openButton = NSButton()
    private let uninstallButton = NSButton()
    private let urlInstallButton = NSButton()
    private let checkUpdatesButton = NSButton()
    private let applyUpdateButton = NSButton()

    init(env: AppEnvironment = .shared, store: PluginStore = PluginStore()) {
        self.env = env
        self.store = store
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 580),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "插件中心"
        window.contentMinSize = NSSize(width: 700, height: 520)
        super.init(window: window)
        window.isReleasedWhenClosed = false
        // 辅助窗口不进系统状态恢复：否则退出再开会被自动重新拉起。
        window.isRestorable = false
        window.delegate = self
        buildUI()
        refreshList(selecting: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: - 入口

    func present() {
        refreshList(selecting: currentPluginID)
        window?.center()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// 菜单「从文件安装…」：先亮出列表，再弹选择面板（装完能立刻看到结果）。
    func presentInstallPanel() {
        present()
        choosePackage()
    }

    /// 安装入口（菜单与顶部按钮共用）：失败弹错并保持列表原状。
    func install(package url: URL) {
        do {
            let record = try store.install(package: url)
            refreshList(selecting: record.manifest.id)
            NSLog("plugin installed: \(record.manifest.id) → \(record.directory)")
        } catch {
            NSLog("plugin install failed for \(url.path): \(error)")
            presentAlert(title: "安装插件失败", text: "\(error)")
        }
    }

    // MARK: - 构建 UI

    private func buildUI() {
        guard let window else { return }
        let content = NSView()

        let installButton = NSButton(
            title: "从文件安装…", target: self, action: #selector(installTapped))
        installButton.bezelStyle = .rounded
        urlInstallButton.title = "从 URL 安装…"
        urlInstallButton.bezelStyle = .rounded
        urlInstallButton.target = self
        urlInstallButton.action = #selector(installFromURLTapped)
        let topBar = NSStackView(views: [installButton, urlInstallButton])
        topBar.orientation = .horizontal
        topBar.spacing = 8
        topBar.translatesAutoresizingMaskIntoConstraints = false

        let listPane = makePluginListPane()
        let detailPane = makeDetailPane()

        content.addSubview(topBar)
        content.addSubview(listPane)
        content.addSubview(detailPane)
        window.contentView = content

        NSLayoutConstraint.activate([
            topBar.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            topBar.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),

            listPane.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            listPane.topAnchor.constraint(equalTo: topBar.bottomAnchor, constant: 12),
            listPane.widthAnchor.constraint(equalToConstant: 260),

            detailPane.leadingAnchor.constraint(equalTo: listPane.trailingAnchor, constant: 12),
            detailPane.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            detailPane.topAnchor.constraint(equalTo: listPane.topAnchor),
            detailPane.bottomAnchor.constraint(equalTo: listPane.bottomAnchor),
            listPane.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
        ])
    }

    private func makePluginListPane() -> NSView {
        let pane = NSView()
        pane.translatesAutoresizingMaskIntoConstraints = false

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("pluginColumn"))
        column.title = "已安装"
        column.width = 240
        pluginTable.addTableColumn(column)
        pluginTable.headerView = nil
        pluginTable.rowHeight = 30
        pluginTable.usesAlternatingRowBackgroundColors = true
        pluginTable.allowsMultipleSelection = false
        pluginTable.dataSource = self
        pluginTable.delegate = self

        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = pluginTable
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder

        emptyLabel.font = .systemFont(ofSize: 11)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center
        emptyLabel.maximumNumberOfLines = 3
        emptyLabel.lineBreakMode = .byWordWrapping
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false

        pane.addSubview(scroll)
        pane.addSubview(emptyLabel)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: pane.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: pane.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: pane.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: pane.bottomAnchor),
            emptyLabel.centerXAnchor.constraint(equalTo: pane.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: pane.centerYAnchor),
            emptyLabel.widthAnchor.constraint(equalToConstant: 220),
        ])
        return pane
    }

    private func makeDetailPane() -> NSView {
        let pane = NSView()
        pane.translatesAutoresizingMaskIntoConstraints = false

        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.widthAnchor.constraint(equalToConstant: 64).isActive = true
        iconView.heightAnchor.constraint(equalToConstant: 64).isActive = true

        nameLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        nameLabel.lineBreakMode = .byTruncatingTail
        metaLabel.font = .systemFont(ofSize: 11)
        metaLabel.textColor = .secondaryLabelColor
        metaLabel.lineBreakMode = .byTruncatingTail

        let titleStack = NSStackView(views: [nameLabel, metaLabel])
        titleStack.orientation = .vertical
        titleStack.alignment = .leading
        titleStack.spacing = 4

        let header = NSStackView(views: [iconView, titleStack])
        header.orientation = .horizontal
        header.alignment = .top
        header.spacing = 12

        for label in [descLabel, permissionLabel, pathLabel] {
            label.font = .systemFont(ofSize: 11)
            label.maximumNumberOfLines = 0
            label.lineBreakMode = .byWordWrapping
        }
        descLabel.textColor = .labelColor
        permissionLabel.textColor = .secondaryLabelColor
        pathLabel.textColor = .secondaryLabelColor
        pathLabel.isSelectable = true

        runHintLabel.font = .systemFont(ofSize: 11)
        runHintLabel.textColor = .systemOrange
        runHintLabel.maximumNumberOfLines = 0
        runHintLabel.lineBreakMode = .byWordWrapping
        runHintLabel.isHidden = true

        openButton.title = "打开"
        openButton.bezelStyle = .rounded
        openButton.target = self
        openButton.action = #selector(openTapped)
        uninstallButton.title = "卸载"
        uninstallButton.bezelStyle = .rounded
        uninstallButton.target = self
        uninstallButton.action = #selector(uninstallTapped)
        let actions = NSStackView(views: [openButton, uninstallButton])
        actions.orientation = .horizontal
        actions.spacing = 8

        updateStatusLabel.font = .systemFont(ofSize: 11)
        updateStatusLabel.textColor = .secondaryLabelColor
        updateStatusLabel.maximumNumberOfLines = 2
        updateStatusLabel.lineBreakMode = .byWordWrapping
        updateStatusLabel.stringValue = "尚未检查更新"
        checkUpdatesButton.title = "检查更新"
        checkUpdatesButton.bezelStyle = .rounded
        checkUpdatesButton.target = self
        checkUpdatesButton.action = #selector(checkUpdatesTapped)
        applyUpdateButton.title = "更新"
        applyUpdateButton.bezelStyle = .rounded
        applyUpdateButton.target = self
        applyUpdateButton.action = #selector(applyUpdateTapped)
        applyUpdateButton.isHidden = true
        let updateRow = NSStackView(views: [checkUpdatesButton, applyUpdateButton, updateStatusLabel])
        updateRow.orientation = .horizontal
        updateRow.spacing = 8

        let stack = NSStackView(views: [
            header, descLabel, runHintLabel, permissionLabel, pathLabel, actions, updateRow,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        pane.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: pane.leadingAnchor, constant: 4),
            stack.trailingAnchor.constraint(equalTo: pane.trailingAnchor, constant: -4),
            stack.topAnchor.constraint(equalTo: pane.topAnchor, constant: 4),
        ])
        // 换行标签不跟随内容撑宽，统一跟随栈宽（否则窗口拉窄时不换行）。
        for label in [descLabel, runHintLabel, permissionLabel, pathLabel, updateStatusLabel] {
            label.translatesAutoresizingMaskIntoConstraints = false
            label.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        return pane
    }

    // MARK: - 列表与详情

    private func refreshList(selecting id: String?) {
        do {
            records = try store.list().sorted { lhs, rhs in
                lhs.manifest.name.localizedStandardCompare(rhs.manifest.name) == .orderedAscending
            }
        } catch {
            records = []
            NSLog("plugin list failed: \(error)")
            presentAlert(title: "读取插件列表失败", text: "\(error)")
        }
        pluginTable.reloadData()
        emptyLabel.isHidden = !records.isEmpty
        pluginTable.isHidden = records.isEmpty
        select(id: id)
    }

    private func select(id: String?) {
        guard let id, let index = records.firstIndex(where: { $0.manifest.id == id }) else {
            pluginTable.deselectAll(nil)
            currentPluginID = nil
            showDetail(nil)
            return
        }
        pluginTable.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        pluginTable.scrollRowToVisible(index)
        currentPluginID = id
        showDetail(records[index])
    }

    private func showDetail(_ record: PluginRecord?) {
        guard let record else {
            iconView.image = Self.fallbackIcon()
            nameLabel.stringValue = "未选择插件"
            metaLabel.stringValue = records.isEmpty ? "还没有安装任何插件" : "从左侧选择插件查看详情"
            descLabel.stringValue = ""
            permissionLabel.stringValue = ""
            pathLabel.stringValue = ""
            runHintLabel.isHidden = true
            updateStatusLabel.stringValue = "尚未检查更新"
            // 检查更新是全局动作（扫所有带 sourceURL 的插件），无选中时也应可点。
            checkUpdatesButton.isEnabled = !isRemoteBusy && !records.isEmpty
            applyUpdateButton.isHidden = true
            openButton.isEnabled = false
            uninstallButton.isEnabled = false
            return
        }
        let manifest = record.manifest
        nameLabel.stringValue = "\(manifest.name) · \(manifest.version)"
        metaLabel.stringValue = [
            manifest.author.isEmpty ? "作者未知" : "作者 \(manifest.author)",
            "类型 \(Self.kindTitle(manifest.kind))",
            manifest.source == .thirdParty ? "第三方插件" : "Inspire 插件",
            record.enabled ? "已启用" : "已禁用",
        ].joined(separator: "  ·  ")
        descLabel.stringValue = manifest.description.isEmpty ? "（无说明）" : manifest.description
        permissionLabel.stringValue =
            manifest.permissions.isEmpty
            ? "权限：未声明（只读库能力默认关闭）"
            : "权限：\(manifest.permissions.joined(separator: "、"))"
        pathLabel.stringValue = "安装路径：\(record.directory)"
        if let source = record.sourceURL, !source.isEmpty {
            pathLabel.stringValue += "\n更新源：\(source)"
        }
        iconView.image = loadIcon(record)
        if !Self.isRunnableKind(manifest.kind) {
            runHintLabel.stringValue = "\(Self.kindTitle(manifest.kind)) 型插件本轮暂不支持运行"
            runHintLabel.isHidden = false
        } else if !record.enabled {
            runHintLabel.stringValue = "插件已禁用，启用后可打开"
            runHintLabel.isHidden = false
        } else if manifest.kind == .inspector {
            runHintLabel.stringValue = "在右侧浮动面板打开"
            runHintLabel.isHidden = false
        } else {
            runHintLabel.isHidden = true
        }
        openButton.isEnabled = canRun(record)
        uninstallButton.isEnabled = true
        updateStatusLabel.stringValue = Self.updateText(
            status: updateStatuses[manifest.id], record: record)
        checkUpdatesButton.isEnabled = !isRemoteBusy && !records.isEmpty
        if case .updateAvailable(let version)? = updateStatuses[manifest.id] {
            applyUpdateButton.title = "更新到 v\(version)"
            applyUpdateButton.isHidden = false
            applyUpdateButton.isEnabled = !isRemoteBusy
        } else {
            applyUpdateButton.isHidden = true
        }
    }

    /// 详情区更新态文案（spec S4 三态 + 无更新源）。
    private static func updateText(status: PluginUpdateStatus?, record: PluginRecord) -> String {
        guard let source = record.sourceURL, !source.isEmpty else {
            return "本地安装，无更新源"
        }
        switch status {
        case .updateAvailable(let version): return "有更新 v\(version)"
        case .upToDate(let version): return "已是最新（v\(version)）"
        case .cannotCheck(let reason): return "无法检查（\(reason)）"
        case nil: return "尚未检查更新"
        }
    }

    private static func isRunnableKind(_ kind: PluginManifest.Kind) -> Bool {
        kind == .window || kind == .inspector
    }

    private func canRun(_ record: PluginRecord) -> Bool {
        Self.isRunnableKind(record.manifest.kind) && record.enabled
    }

    private func loadIcon(_ record: PluginRecord) -> NSImage {
        guard let url = store.iconURL(for: record), let image = NSImage(contentsOf: url) else {
            return Self.fallbackIcon()
        }
        return image
    }

    private static func fallbackIcon() -> NSImage {
        NSImage(systemSymbolName: "puzzlepiece.extension", accessibilityDescription: "插件")
            ?? NSImage(size: NSSize(width: 64, height: 64))
    }

    private static func kindTitle(_ kind: PluginManifest.Kind) -> String {
        switch kind {
        case .window:
            return "窗口"
        case .inspector:
            return "检查器"
        case .format:
            return "格式"
        case .background:
            return "后台"
        }
    }

    // MARK: - 动作

    private func choosePackage() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        // 两种包扩展名没有注册的 UTI，靠动态类型匹配（与 .librarypack 同款做法）。
        var allowed: [UTType] = []
        for ext in ["inspireplugin"] {
            if let type = UTType(filenameExtension: ext) { allowed.append(type) }
        }
        allowed.append(.zip)
        panel.allowedContentTypes = allowed
        panel.message = "选择插件包（.inspireplugin / .zip）"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        install(package: url)
    }

    @objc private func installTapped() {
        choosePackage()
    }

    @objc private func installFromURLTapped() {
        guard !isRemoteBusy else { return }
        PluginURLInstallSheet.present(over: window) { [weak self] urlString in
            self?.installFromURL(urlString)
        }
    }

    private func installFromURL(_ urlString: String) {
        guard !isRemoteBusy else { return }
        beginRemoteWork(status: "正在下载插件包…")
        Task { [weak self] in
            guard let self else { return }
            do {
                let record = try await remoteInstaller.install(from: urlString)
                endRemoteWork()
                refreshList(selecting: record.manifest.id)
                NSLog("plugin installed from url: \(record.manifest.id) ← \(urlString)")
            } catch {
                endRemoteWork()
                NSLog("plugin url install failed for \(urlString): \(error)")
                presentAlert(title: "从 URL 安装失败", text: "\(error)")
            }
        }
    }

    @objc private func checkUpdatesTapped() {
        guard !isRemoteBusy, !records.isEmpty else { return }
        let targets = records
        beginRemoteWork(status: "正在检查更新…")
        Task { [weak self] in
            guard let self else { return }
            let results = await remoteInstaller.checkUpdates(for: targets)
            updateStatuses = results
            endRemoteWork()
            showDetail(currentRecord())
            let available = results.values.reduce(0) { count, status in
                if case .updateAvailable = status { return count + 1 }
                return count
            }
            NSLog("plugin update check: %d source(s), %d update(s)", results.count, available)
        }
    }

    @objc private func applyUpdateTapped() {
        guard !isRemoteBusy, let record = currentRecord() else { return }
        guard case .updateAvailable(let version)? = updateStatuses[record.manifest.id] else {
            return
        }
        let id = record.manifest.id
        beginRemoteWork(status: "正在更新到 v\(version)…")
        Task { [weak self] in
            guard let self else { return }
            do {
                let updated = try await remoteInstaller.update(record)
                updateStatuses[id] = .upToDate(version: updated.manifest.version)
                endRemoteWork()
                refreshList(selecting: id)
                NSLog("plugin updated: \(id) → \(updated.manifest.version)")
            } catch {
                // 失败落到详情区（「无法检查」）而不是静默回滚，用户能看见原因。
                updateStatuses[id] = .cannotCheck(reason: "\(error)")
                endRemoteWork()
                showDetail(currentRecord())
                NSLog("plugin update failed for \(id): \(error)")
                presentAlert(title: "更新插件失败", text: "\(error)")
            }
        }
    }

    private func beginRemoteWork(status: String) {
        isRemoteBusy = true
        urlInstallButton.isEnabled = false
        checkUpdatesButton.isEnabled = false
        applyUpdateButton.isEnabled = false
        updateStatusLabel.stringValue = status
    }

    private func endRemoteWork() {
        isRemoteBusy = false
        urlInstallButton.isEnabled = true
        checkUpdatesButton.isEnabled = !records.isEmpty
        applyUpdateButton.isEnabled = true
    }

    @objc private func toggleEnabled(_ sender: NSSwitch) {
        guard let rawID = sender.identifier?.rawValue,
            let record = records.first(where: { $0.manifest.id == rawID })
        else { return }
        let wanted = sender.state == .on
        do {
            try store.setEnabled(id: rawID, enabled: wanted)
        } catch {
            NSLog("plugin setEnabled \(rawID)=\(wanted) failed: \(error)")
            // 失败回滚开关，别让 UI 与 registry 长期不一致。
            sender.state = record.enabled ? .on : .off
            presentAlert(title: "切换插件启用状态失败", text: "\(error)")
            return
        }
        refreshList(selecting: rawID)
    }

    @objc private func openTapped() {
        guard let record = currentRecord(), canRun(record) else { return }
        switch record.manifest.kind {
        case .window:
            openWindowHost(record)
        case .inspector:
            openInspectorPanel(record)
        case .format, .background:
            return
        }
    }

    /// window 型：独立 900×640 窗口。权限列表随 manifest 注入宿主（写 API 门禁用）。
    private func openWindowHost(_ record: PluginRecord) {
        let id = record.manifest.id
        if let existing = hostWindows[id] {
            existing.window?.makeKeyAndOrderFront(nil)
            return
        }
        let host = PluginHostWindowController(
            store: store, record: record, permissions: record.manifest.permissions)
        host.selectedIDsProvider = { [weak self] in self?.selectedIDsProvider() ?? [] }
        host.onLibraryMutated = { [weak self] in self?.onLibraryMutated?() }
        host.onClose = { [weak self] in self?.hostWindows.removeValue(forKey: id) }
        hostWindows[id] = host
        host.present()
    }

    /// inspector 型：右侧 320 宽浮动面板（spec v012 S2.2），桥与 window 宿主共用。
    private func openInspectorPanel(_ record: PluginRecord) {
        let id = record.manifest.id
        if let existing = inspectorPanels[id] {
            existing.present(relativeTo: window)
            return
        }
        let panel = PluginInspectorPanelController(
            store: store, record: record, permissions: record.manifest.permissions)
        panel.selectedIDsProvider = { [weak self] in self?.selectedIDsProvider() ?? [] }
        panel.onLibraryMutated = { [weak self] in self?.onLibraryMutated?() }
        panel.onClose = { [weak self] in self?.inspectorPanels.removeValue(forKey: id) }
        inspectorPanels[id] = panel
        panel.present(relativeTo: window)
    }

    @objc private func uninstallTapped() {
        guard let record = currentRecord() else { return }
        let alert = NSAlert()
        alert.messageText = "卸载「\(record.manifest.name)」？"
        alert.informativeText = "将删除安装目录：\(record.directory)"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "卸载")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let id = record.manifest.id
        do {
            try store.uninstall(id: id)
        } catch {
            NSLog("plugin uninstall \(id) failed: \(error)")
            presentAlert(title: "卸载插件失败", text: "\(error)")
            return
        }
        hostWindows[id]?.close()
        hostWindows.removeValue(forKey: id)
        inspectorPanels[id]?.close()
        inspectorPanels.removeValue(forKey: id)
        updateStatuses.removeValue(forKey: id)
        if currentPluginID == id { currentPluginID = nil }
        refreshList(selecting: nil)
    }

    private func currentRecord() -> PluginRecord? {
        guard let id = currentPluginID else { return nil }
        return records.first { $0.manifest.id == id }
    }

    // MARK: - NSTableViewDataSource / Delegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        records.count
    }

    func tableView(
        _ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int
    ) -> NSView? {
        pluginCell(row: row, table: tableView)
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard let table = notification.object as? NSTableView, table === pluginTable else {
            return
        }
        let row = table.selectedRow
        guard row >= 0, row < records.count else {
            currentPluginID = nil
            showDetail(nil)
            return
        }
        currentPluginID = records[row].manifest.id
        showDetail(records[row])
    }

    private func pluginCell(row: Int, table: NSTableView) -> NSView {
        let identifier = NSUserInterfaceItemIdentifier("pluginRow")
        let cell: PluginCellView
        if let reused = table.makeView(withIdentifier: identifier, owner: self)
            as? PluginCellView
        {
            cell = reused
        } else {
            cell = makePluginCell(identifier: identifier)
        }
        let record = records[row]
        cell.titleLabel.stringValue = "\(record.manifest.name) · \(record.manifest.version)"
        cell.toggle.identifier = NSUserInterfaceItemIdentifier(record.manifest.id)
        cell.toggle.state = record.enabled ? .on : .off
        return cell
    }

    private func makePluginCell(identifier: NSUserInterfaceItemIdentifier) -> PluginCellView {
        let cell = PluginCellView()
        cell.identifier = identifier
        cell.titleLabel.font = .systemFont(ofSize: 12)
        cell.titleLabel.lineBreakMode = .byTruncatingTail
        cell.titleLabel.translatesAutoresizingMaskIntoConstraints = false
        cell.toggle.target = self
        cell.toggle.action = #selector(toggleEnabled(_:))
        cell.toggle.controlSize = .small
        cell.toggle.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(cell.titleLabel)
        cell.addSubview(cell.toggle)
        NSLayoutConstraint.activate([
            cell.titleLabel.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
            cell.titleLabel.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            cell.titleLabel.trailingAnchor.constraint(
                lessThanOrEqualTo: cell.toggle.leadingAnchor, constant: -6),
            cell.toggle.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
            cell.toggle.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    // MARK: - 提示

    private func presentAlert(title: String, text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }

    /// 左列表行：插件名 · 版本 + 启用开关。
    private final class PluginCellView: NSTableCellView {
        let titleLabel = NSTextField(labelWithString: "")
        let toggle = NSSwitch()
    }
}
