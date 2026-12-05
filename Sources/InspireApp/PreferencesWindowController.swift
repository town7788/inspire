import AppKit
import Foundation
import InspireCore

/// 设置窗：左侧分区 + 右侧内容（`NSTabViewController` 的 toolbar 样式，系统偏好设置的形态）。
/// 沿用既有约定：改完立刻落盘并回调宿主，没有「确定/取消」——结果本来就实时可见。
final class PreferencesWindowController: NSWindowController {
    /// 外观/打标类改动：宿主据此刷新网格。
    var onChange: (() -> Void)?
    /// 分栏宽度改动：宿主据此重排分隔线（拖滑杆即时预览）。
    var onPaneWidthsChanged: ((PaneWidths) -> Void)?

    private let env: AppEnvironment
    private let tabs = NSTabViewController()

    // 浏览
    private let hoverPreviewButton = NSButton(
        checkboxWithTitle: "悬停时显示放大预览", target: nil, action: nil)
    private let showNameButton = NSButton(checkboxWithTitle: "显示名称", target: nil, action: nil)
    private let showSizeButton = NSButton(checkboxWithTitle: "显示尺寸行", target: nil, action: nil)
    private let bwPreviewButton = NSButton(
        checkboxWithTitle: "黑白预览（缩略图去饱和）", target: nil, action: nil)
    private let backgroundPopUp = NSPopUpButton(frame: .zero, pullsDown: false)

    // 导入与打标
    private let autoTagButton = NSButton(
        checkboxWithTitle: "导入后自动打标", target: nil, action: nil)
    private let idleAutoTagButton = NSButton(
        checkboxWithTitle: "空闲时自动补打未打标", target: nil, action: nil)

    // 分栏
    private let sidebarSlider = NSSlider(
        value: PaneWidths.standard.sidebar,
        minValue: PaneWidths.sidebarRange.lowerBound,
        maxValue: PaneWidths.sidebarRange.upperBound,
        target: nil, action: nil)
    private let inspectorSlider = NSSlider(
        value: PaneWidths.standard.inspector,
        minValue: PaneWidths.inspectorRange.lowerBound,
        maxValue: PaneWidths.inspectorRange.upperBound,
        target: nil, action: nil)
    private let sidebarValueLabel = NSTextField(labelWithString: "")
    private let inspectorValueLabel = NSTextField(labelWithString: "")

    // 高级
    private let statusLabel = NSTextField(labelWithString: "")

    // 通用 · 界面语言
    private let languagePopUp = NSPopUpButton(frame: .zero, pullsDown: false)

    init(env: AppEnvironment) {
        self.env = env
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 620, height: 460),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false)
        window.title = L10n.t("设置")
        window.isRestorable = false
        super.init(window: window)
        tabs.tabStyle = .toolbar
        tabs.addTabViewItem(item(title: L10n.t("通用"), symbol: "gearshape", view: makeGeneralPane()))
        tabs.addTabViewItem(item(title: L10n.t("浏览"), symbol: "square.grid.2x2", view: makeBrowsePane()))
        tabs.addTabViewItem(
            item(title: L10n.t("导入与打标"), symbol: "tray.and.arrow.down", view: makeImportPane()))
        tabs.addTabViewItem(item(title: L10n.t("分栏"), symbol: "rectangle.split.3x1", view: makePanePane()))
        tabs.addTabViewItem(item(title: L10n.t("插件"), symbol: "puzzlepiece", view: makePluginPane()))
        tabs.addTabViewItem(item(title: L10n.t("高级"), symbol: "wrench.and.screwdriver", view: makeAdvancedPane()))
        window.contentViewController = tabs
        loadSettings()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: - 分区装配

    private func item(title: String, symbol: String, view: NSView) -> NSTabViewItem {
        let controller = NSViewController()
        controller.title = title
        controller.view = view
        if let image = SymbolImage.named(symbol) {
            controller.view.window?.title = title
            let item = NSTabViewItem(viewController: controller)
            item.label = title
            item.image = image
            return item
        }
        let item = NSTabViewItem(viewController: controller)
        item.label = title
        return item
    }

    private func pane(_ rows: [NSView]) -> NSView {
        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        let container = NSView()
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -24),
            stack.topAnchor.constraint(equalTo: container.topAnchor, constant: 24),
        ])
        return container
    }

    private func header(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .boldSystemFont(ofSize: 12)
        label.textColor = .secondaryLabelColor
        return label
    }

    private func note(_ text: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: 11)
        label.textColor = .secondaryLabelColor
        label.preferredMaxLayoutWidth = 540
        return label
    }

    private func button(_ title: String, _ action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        return button
    }

    private func labelledRow(_ label: String, _ control: NSView) -> NSView {
        let title = NSTextField(labelWithString: label)
        title.font = .systemFont(ofSize: 12)
        let row = NSStackView(views: [title, control])
        row.orientation = .horizontal
        row.spacing = 10
        row.alignment = .centerY
        return row
    }

    private func makeGeneralPane() -> NSView {
        let version = NSTextField(labelWithString: "Inspire \(InspireCoreInfo.version)")
        version.font = .systemFont(ofSize: 13, weight: .medium)
        return pane([
            version,
            note(L10n.t("本地优先的设计师素材库：原件只读、SHA-256 锚定、索引可重建。")),
            header(L10n.t("界面语言")),
            labelledRow(L10n.t("语言"), languagePopUp),
            note(L10n.t("切换后需要重启 Inspire 生效。")),
            header(L10n.t("数据")),
            button(L10n.t("打开仓库主页"), #selector(openRepositoryAction(_:))),
            header(L10n.t("重置")),
            note(L10n.t("恢复默认只影响界面设置（外观开关、缩略图背景、分栏宽度），不动素材与标签。")),
            button(L10n.t("恢复默认设置"), #selector(resetAllSettingsAction(_:))),
        ])
    }

    private func makeBrowsePane() -> NSView {
        for button in [hoverPreviewButton, showNameButton, showSizeButton, bwPreviewButton] {
            button.target = self
            button.action = #selector(controlChanged(_:))
        }
        for background in ThumbnailBackground.allCases {
            backgroundPopUp.addItem(withTitle: background.title)
            backgroundPopUp.lastItem?.representedObject = background.rawValue
        }
        backgroundPopUp.target = self
        backgroundPopUp.action = #selector(controlChanged(_:))
        return pane([
            header(L10n.t("网格")),
            hoverPreviewButton,
            showNameButton,
            showSizeButton,
            labelledRow(L10n.t("缩略图背景"), backgroundPopUp),
            header(L10n.t("显示")),
            bwPreviewButton,
        ])
    }

    private func makeImportPane() -> NSView {
        for button in [autoTagButton, idleAutoTagButton] {
            button.target = self
            button.action = #selector(controlChanged(_:))
        }
        return pane([
            header(L10n.t("打标")),
            autoTagButton,
            idleAutoTagButton,
            note(L10n.t("两个开关互不替代：前者管新导入的素材，后者管库里漏打的旧素材。")),
            header(L10n.t("模型与密钥")),
            button(L10n.t("打开 AI 设置…"), #selector(openAISettingsAction(_:))),
        ])
    }

    // swift-format-ignore
    private func makePanePane() -> NSView {
        for slider in [sidebarSlider, inspectorSlider] {
            slider.isContinuous = true
            slider.target = self
            slider.action = #selector(paneSliderChanged(_:))
            slider.widthAnchor.constraint(equalToConstant: 240).isActive = true
        }
        for label in [sidebarValueLabel, inspectorValueLabel] {
            label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            label.textColor = .secondaryLabelColor
        }
        return pane([
            header(L10n.t("三栏宽度")),
            note(L10n.t("拖分隔线或拖这里都能调；宽度会自动记住。内容栏保底 420pt，再窄瀑布流只剩一列。")),
            labelledRow(L10n.t("侧栏"), sidebarSlider),
            sidebarValueLabel,
            labelledRow(L10n.t("检查器"), inspectorSlider),
            inspectorValueLabel,
            button(L10n.t("恢复默认分栏"), #selector(resetPaneWidthsAction(_:))),
        ])
    }

    private func makePluginPane() -> NSView {
        return pane([
            header(L10n.t("插件目录")),
            note(L10n.t("插件解包后安装在「应用支持」目录下；从文件安装请用「插件 → 从文件安装…」。")),
            button(L10n.t("在访达中显示插件目录"), #selector(revealPluginDirectoryAction(_:))),
        ])
    }

    private func makeAdvancedPane() -> NSView {
        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        return pane([
            header(L10n.t("索引")),
            note(L10n.t("索引只是缓存，可随时从素材库重建；重建不改动任何原始文件。")),
            button(L10n.t("重建索引"), #selector(rebuildIndexAction(_:))),
            header(L10n.t("位置")),
            button(L10n.t("在访达中显示素材库"), #selector(revealLibraryAction(_:))),
            header(L10n.t("缓存")),
            button(L10n.t("清空缩略图内存缓存"), #selector(clearThumbnailCacheAction(_:))),
            statusLabel,
        ])
    }

    // MARK: - 读写

    private func loadSettings() {
        let settings = env.settings
        hoverPreviewButton.state = settings.hoverPreviewEnabled ? .on : .off
        showNameButton.state = settings.showName ? .on : .off
        showSizeButton.state = settings.showSize ? .on : .off
        bwPreviewButton.state = settings.bwPreviewEnabled ? .on : .off
        autoTagButton.state = settings.autoTagOnImport ? .on : .off
        idleAutoTagButton.state = settings.idleAutoTagEnabled ? .on : .off
        let current = settings.thumbnailBackground.rawValue
        let index = backgroundPopUp.itemArray.firstIndex {
            ($0.representedObject as? String) == current
        }
        backgroundPopUp.selectItem(at: index ?? 0)

        languagePopUp.removeAllItems()
        languagePopUp.addItem(withTitle: L10n.t("跟随系统"))
        languagePopUp.lastItem?.representedObject = ""
        for language in L10n.supported {
            languagePopUp.addItem(withTitle: L10n.displayName(for: language))
            languagePopUp.lastItem?.representedObject = language
        }
        let chosen = settings.interfaceLanguage
        let languageIndex = languagePopUp.itemArray.firstIndex {
            ($0.representedObject as? String) == chosen
        }
        languagePopUp.selectItem(at: languageIndex ?? 0)
        languagePopUp.target = self
        languagePopUp.action = #selector(languageChanged(_:))

        let widths = settings.paneWidths
        sidebarSlider.doubleValue = widths.sidebar
        inspectorSlider.doubleValue = widths.inspector
        updatePaneValueLabels()
    }

    private func updatePaneValueLabels() {
        sidebarValueLabel.stringValue = "\(Int(sidebarSlider.doubleValue))pt"
        inspectorValueLabel.stringValue = "\(Int(inspectorSlider.doubleValue))pt"
    }

    private func currentPaneWidths() -> PaneWidths {
        PaneWidths(
            sidebar: sidebarSlider.doubleValue, inspector: inspectorSlider.doubleValue
        ).clamped()
    }

    @objc private func controlChanged(_ sender: Any?) {
        let settings = env.settings
        settings.hoverPreviewEnabled = hoverPreviewButton.state == .on
        settings.showName = showNameButton.state == .on
        settings.showSize = showSizeButton.state == .on
        settings.bwPreviewEnabled = bwPreviewButton.state == .on
        settings.autoTagOnImport = autoTagButton.state == .on
        settings.idleAutoTagEnabled = idleAutoTagButton.state == .on
        if let raw = backgroundPopUp.selectedItem?.representedObject as? String,
            let background = ThumbnailBackground(rawValue: raw)
        {
            settings.thumbnailBackground = background
        }
        onChange?()
    }

    @objc private func languageChanged(_ sender: Any?) {
        let value = languagePopUp.selectedItem?.representedObject as? String ?? ""
        env.settings.interfaceLanguage = value
        L10n.invalidateCache()
        statusLabel.stringValue = L10n.t("界面语言已保存，重启后生效")
    }

    @objc private func paneSliderChanged(_ sender: Any?) {
        updatePaneValueLabels()
        let widths = currentPaneWidths()
        env.settings.paneWidths = widths
        onPaneWidthsChanged?(widths)
    }

    @objc private func resetPaneWidthsAction(_ sender: Any?) {
        env.settings.paneWidths = .standard
        sidebarSlider.doubleValue = PaneWidths.standard.sidebar
        inspectorSlider.doubleValue = PaneWidths.standard.inspector
        updatePaneValueLabels()
        onPaneWidthsChanged?(.standard)
    }

    @objc private func resetAllSettingsAction(_ sender: Any?) {
        let alert = NSAlert()
        alert.messageText = L10n.t("恢复默认设置？")
        alert.informativeText = L10n.t("只重置界面设置，素材、标签与打标结果不受影响。")
        alert.addButton(withTitle: L10n.t("恢复"))
        alert.addButton(withTitle: L10n.t("取消"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let settings = env.settings
        settings.hoverPreviewEnabled = true
        settings.showName = true
        settings.showSize = true
        settings.bwPreviewEnabled = false
        settings.thumbnailBackground = .black
        settings.autoTagOnImport = true
        settings.idleAutoTagEnabled = true
        settings.paneWidths = .standard
        loadSettings()
        onChange?()
        onPaneWidthsChanged?(.standard)
        statusLabel.stringValue = L10n.t("已恢复默认设置")
    }

    @objc private func openRepositoryAction(_ sender: Any?) {
        guard let url = URL(string: "https://github.com/town7788/inspire") else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func openAISettingsAction(_ sender: Any?) {
        window?.orderOut(nil)
        NSApp.sendAction(#selector(MainViewController.showAISettings(_:)), to: nil, from: sender)
    }

    @objc private func revealPluginDirectoryAction(_ sender: Any?) {
        let root = PluginStore.defaultRoot
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([root])
    }

    @objc private func revealLibraryAction(_ sender: Any?) {
        guard let root = env.libraryRoot else {
            statusLabel.stringValue = L10n.t("尚未打开素材库")
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([root])
    }

    @objc private func rebuildIndexAction(_ sender: Any?) {
        guard let store = env.store, let index = env.index else {
            statusLabel.stringValue = L10n.t("尚未打开素材库")
            return
        }
        do {
            try StoreWriteGate.shared.withLock {
                try index.rebuild(store: store)
            }
            try env.reloadLibraryData()
            statusLabel.stringValue = String(format: L10n.t("索引已重建（%d 项）"), env.items.count)
        } catch {
            statusLabel.stringValue = String(format: L10n.t("重建失败：%@"), "\(error)")
            NSLog("settings rebuild index failed: \(error)")
        }
    }

    @objc private func clearThumbnailCacheAction(_ sender: Any?) {
        ThumbnailCache.shared.invalidateAll()
        statusLabel.stringValue = L10n.t("缩略图内存缓存已清空（下次滚动重新解码）")
    }

    @objc func closeAction(_ sender: Any?) {
        window?.orderOut(nil)
    }
}

extension ThumbnailBackground {
    /// 界面用中文名；映射留在 App 层，Core 只管取值合法性。
    var title: String {
        switch self {
        case .black: L10n.t("黑")
        case .gray: L10n.t("灰")
        case .grid: L10n.t("网格")
        case .white: L10n.t("白")
        }
    }
}
