import AppKit
import Foundation
import InspireCore

/// ⌘K 快速切换面板：文件夹/标签直达。
final class QuickSwitchPanelController: NSWindowController, NSTextFieldDelegate,
    NSTableViewDataSource, NSTableViewDelegate
{
    var onPick: ((QuickSwitchItem) -> Void)?

    private let env: AppEnvironment
    private let field = NSTextField()
    private let statusLabel = NSTextField(labelWithString: "")
    private let table = NSTableView()
    private let scroll = NSScrollView()
    private var results: [QuickSwitchItem] = []

    init(env: AppEnvironment) {
        self.env = env
        let window = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 360),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "快速切换 ⌘K"
        window.isFloatingPanel = true
        window.level = .floating
        super.init(window: window)
        buildUI()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func buildUI() {
        guard let window else { return }
        let content = NSView()
        field.placeholderString = "搜索文件夹 / 标签…"
        field.translatesAutoresizingMaskIntoConstraints = false
        field.delegate = self
        field.target = self
        field.action = #selector(enterPressed)

        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .systemRed
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.isHidden = true

        table.headerView = nil
        table.addTableColumn(
            NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name")))
        table.dataSource = self
        table.delegate = self
        table.allowsMultipleSelection = false
        table.usesAlternatingRowBackgroundColors = true
        table.rowHeight = 28

        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.documentView = table
        scroll.borderType = .noBorder

        content.addSubview(field)
        content.addSubview(statusLabel)
        content.addSubview(scroll)
        window.contentView = content

        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            field.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            field.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            field.heightAnchor.constraint(equalToConstant: 28),
            statusLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            statusLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            statusLabel.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 4),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            scroll.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 8),
            scroll.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),
        ])
    }

    func present(query: String = "") {
        field.stringValue = query
        refresh()
        window?.center()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeFirstResponder(field)
    }

    private func refresh() {
        let q = field.stringValue
        guard let search = env.search, !q.isEmpty else {
            results = []
            statusLabel.isHidden = true
            table.reloadData()
            return
        }
        do {
            results = try search.quickSwitch(query: q)
            statusLabel.isHidden = true
        } catch {
            // 可见失败：空态 + 红字提示 + 日志，不静默吞错。
            NSLog("quickSwitch query failed: \(error)")
            results = []
            statusLabel.stringValue = "查询失败: \(error)"
            statusLabel.isHidden = false
        }
        table.reloadData()
        if !results.isEmpty {
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        refresh()
    }

    @objc private func enterPressed() {
        let row = table.selectedRow >= 0 ? table.selectedRow : 0
        guard row >= 0, row < results.count else { return }
        let item = results[row]
        window?.orderOut(nil)
        onPick?(item)
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        results.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int)
        -> NSView?
    {
        guard row < results.count else { return nil }
        let id = NSUserInterfaceItemIdentifier("qs")
        let cell: NSTableCellView
        if let c = tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView {
            cell = c
        } else {
            cell = NSTableCellView()
            cell.identifier = id
            let tf = NSTextField(labelWithString: "")
            tf.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(tf)
            cell.textField = tf
            NSLayoutConstraint.activate([
                tf.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
                tf.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
                tf.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
        }
        let item = results[row]
        let icon = item.kind == .folder ? "📁" : "🏷"
        cell.textField?.stringValue = "\(icon) \(item.name)"
        return cell
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        row < results.count
    }

    override func cancelOperation(_ sender: Any?) {
        window?.orderOut(nil)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            window?.orderOut(nil)
        } else if event.keyCode == 125 {
            let next = min(table.selectedRow + 1, results.count - 1)
            if next >= 0 {
                table.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
            }
        } else if event.keyCode == 126 {
            let prev = max(table.selectedRow - 1, 0)
            table.selectRowIndexes(IndexSet(integer: prev), byExtendingSelection: false)
        } else {
            super.keyDown(with: event)
        }
    }
}
