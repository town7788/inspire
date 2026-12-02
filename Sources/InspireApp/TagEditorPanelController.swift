import AppKit
import Foundation
import InspireCore

/// 标签编辑：加/减/批量（多选素材）。
final class TagEditorPanelController: NSWindowController {
    var onApply: ((TagOperation, [String]) -> Void)?

    enum TagOperation {
        case add
        case remove
        case set
    }

    private let field = NSTextField()
    private var op: TagOperation = .add

    init() {
        let window = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 380, height: 160),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "标签编辑"
        super.init(window: window)
        buildUI()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func buildUI() {
        guard let window else { return }
        let content = NSView()
        field.placeholderString = "tag1, tag2"
        field.translatesAutoresizingMaskIntoConstraints = false

        let add = NSButton(radioButtonWithTitle: "添加", target: self, action: #selector(pickAdd))
        let remove = NSButton(radioButtonWithTitle: "移除", target: self, action: #selector(pickRemove))
        let set = NSButton(radioButtonWithTitle: "整体替换", target: self, action: #selector(pickSet))
        add.state = .on
        let ops = NSStackView(views: [add, remove, set])
        ops.orientation = .horizontal
        ops.spacing = 12

        let apply = NSButton(title: "确定", target: self, action: #selector(apply))
        apply.bezelStyle = .rounded

        content.addSubview(field)
        content.addSubview(ops)
        content.addSubview(apply)
        window.contentView = content

        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            field.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            field.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            ops.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            ops.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 12),
            apply.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            apply.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
            apply.topAnchor.constraint(greaterThanOrEqualTo: ops.bottomAnchor, constant: 16),
        ])
    }

    @objc private func pickAdd() { op = .add }
    @objc private func pickRemove() { op = .remove }
    @objc private func pickSet() { op = .set }

    @objc private func apply() {
        let tags = field.stringValue.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        window?.orderOut(nil)
        onApply?(op, tags)
    }

    func present() {
        field.stringValue = ""
        window?.center()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeFirstResponder(field)
    }
}
