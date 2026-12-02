import AppKit
import Foundation
import InspireCore

/// 偏好设置（spec S1.5）：改完立刻落 UserDefaults 并回调宿主刷新网格，没有「确定/取消」——
/// 网格本就实时可见，让用户再点一次「应用」只会多一次猜疑。
final class PreferencesWindowController: NSWindowController {
    /// 任一开关落盘后触发：宿主据此调 `ContentViewController.refreshAppearanceFromSettings()`。
    var onChange: (() -> Void)?

    private let settings: SettingsStore

    private let hoverPreviewButton = NSButton(
        checkboxWithTitle: "悬停时显示放大预览", target: nil, action: nil)
    private let showNameButton = NSButton(checkboxWithTitle: "显示名称", target: nil, action: nil)
    private let showSizeButton = NSButton(checkboxWithTitle: "显示尺寸行", target: nil, action: nil)
    private let bwPreviewButton = NSButton(
        checkboxWithTitle: "黑白预览（缩略图去饱和）", target: nil, action: nil)
    private let backgroundPopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    private let autoTagButton = NSButton(
        checkboxWithTitle: "导入后自动打标", target: nil, action: nil)
    private let idleAutoTagButton = NSButton(
        checkboxWithTitle: "空闲时自动补打未打标", target: nil, action: nil)

    init(settings: SettingsStore) {
        self.settings = settings
        let window = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 450),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "偏好设置"
        window.isRestorable = false
        super.init(window: window)
        buildUI()
        loadSettings()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func buildUI() {
        guard let window else { return }
        let content = NSView()

        let browseHeader = NSTextField(labelWithString: "浏览")
        browseHeader.font = .boldSystemFont(ofSize: 12)
        browseHeader.textColor = .secondaryLabelColor

        for button in [
            hoverPreviewButton, showNameButton, showSizeButton, bwPreviewButton,
            autoTagButton, idleAutoTagButton,
        ] {
            button.target = self
            button.action = #selector(controlChanged(_:))
            button.translatesAutoresizingMaskIntoConstraints = false
        }

        let backgroundLabel = NSTextField(labelWithString: "缩略图背景")
        backgroundLabel.font = .systemFont(ofSize: 12)
        for background in ThumbnailBackground.allCases {
            backgroundPopUp.addItem(withTitle: background.title)
            backgroundPopUp.lastItem?.representedObject = background.rawValue
        }
        backgroundPopUp.target = self
        backgroundPopUp.action = #selector(controlChanged(_:))

        let importHeader = NSTextField(labelWithString: "导入与打标")
        importHeader.font = .boldSystemFont(ofSize: 12)
        importHeader.textColor = .secondaryLabelColor

        let stack = NSStackView(views: [
            browseHeader, hoverPreviewButton, showNameButton, showSizeButton, bwPreviewButton,
            labelledRow(backgroundLabel, backgroundPopUp),
            importHeader, autoTagButton, idleAutoTagButton,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)

        let closeButton = NSButton(
            title: "关闭", target: self, action: #selector(closeAction(_:)))
        closeButton.bezelStyle = .rounded
        closeButton.keyEquivalent = "\r"
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(closeButton)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 24),
            closeButton.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            closeButton.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),
        ])

        window.contentView = content
    }

    private func labelledRow(_ label: NSTextField, _ control: NSView) -> NSView {
        let row = NSStackView(views: [label, control])
        row.orientation = .horizontal
        row.spacing = 10
        row.alignment = .centerY
        return row
    }

    private func loadSettings() {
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
    }

    @objc private func controlChanged(_ sender: Any?) {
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

    @objc private func closeAction(_ sender: Any?) {
        window?.orderOut(nil)
    }
}

extension ThumbnailBackground {
    /// 界面用中文名；映射留在 App 层，Core 只管取值合法性。
    var title: String {
        switch self {
        case .black: "黑"
        case .gray: "灰"
        case .grid: "网格"
        case .white: "白"
        }
    }
}
