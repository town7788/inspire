import AppKit
import Foundation
import InspireCore

/// 「从 URL 安装…」输入 sheet。只做直链形状校验（复用它 `PluginRemoteInstaller.validatedURL`
/// 一条规则）；下载与包格式校验交给 RemoteInstaller，本层不复制那套判断。
final class PluginURLInstallSheet: NSWindowController {
    /// AppKit 只 retain window 不 retain controller：不留强引用的话按钮 target 会悬空。
    private static var active: PluginURLInstallSheet?

    private let inputField = NSTextField(string: "")
    private let hintLabel = NSTextField(labelWithString: "")
    private var onConfirm: ((String) -> Void)?

    private init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 148),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.title = "从 URL 安装插件"
        super.init(window: window)
        buildContent()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// 以 sheet 形式挂在插件中心窗口上；确认回调拿到的是已校验的直链原文。
    static func present(over parent: NSWindow?, confirm: @escaping (String) -> Void) {
        guard let parent else { return }
        let sheet = PluginURLInstallSheet()
        sheet.onConfirm = confirm
        active = sheet
        guard let window = sheet.window else { return }
        parent.beginSheet(window) { _ in
            Self.active = nil
        }
        window.makeFirstResponder(sheet.inputField)
    }

    private func buildContent() {
        let title = NSTextField(labelWithString: "粘贴插件包 https 直链")
        title.font = .systemFont(ofSize: 12, weight: .semibold)

        let formatHint = NSTextField(
            labelWithString: ".inspireplugin / .zip，上限 200MB")
        formatHint.font = .systemFont(ofSize: 11)
        formatHint.textColor = .secondaryLabelColor

        inputField.placeholderString = "https://example.com/plugin.inspireplugin"
        inputField.translatesAutoresizingMaskIntoConstraints = false
        inputField.target = self
        inputField.action = #selector(confirmTapped)

        hintLabel.font = .systemFont(ofSize: 11)
        hintLabel.textColor = .systemRed
        hintLabel.maximumNumberOfLines = 2
        hintLabel.lineBreakMode = .byWordWrapping
        hintLabel.isHidden = true

        let cancelButton = NSButton(
            title: "取消", target: self, action: #selector(cancelTapped))
        cancelButton.bezelStyle = .rounded
        cancelButton.keyEquivalent = "\u{1b}"
        let installButton = NSButton(
            title: "安装", target: self, action: #selector(confirmTapped))
        installButton.bezelStyle = .rounded
        installButton.keyEquivalent = "\r"
        let buttons = NSStackView(views: [cancelButton, installButton])
        buttons.orientation = .horizontal
        buttons.spacing = 8

        let stack = NSStackView(views: [title, formatHint, inputField, hintLabel, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        guard let content = window?.contentView else { return }
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -18),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            inputField.widthAnchor.constraint(equalTo: stack.widthAnchor),
            hintLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            buttons.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
        ])
    }

    @objc private func confirmTapped() {
        let raw = inputField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            _ = try PluginRemoteInstaller.validatedURL(raw)
        } catch {
            hintLabel.stringValue = "\(error)"
            hintLabel.isHidden = false
            return
        }
        let confirm = onConfirm
        onConfirm = nil
        dismissSheet()
        confirm?(raw)
    }

    @objc private func cancelTapped() {
        onConfirm = nil
        dismissSheet()
    }

    private func dismissSheet() {
        guard let window else { return }
        if let parent = window.sheetParent {
            parent.endSheet(window)
        } else {
            window.close()
        }
    }
}
