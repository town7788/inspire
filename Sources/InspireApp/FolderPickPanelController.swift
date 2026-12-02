import AppKit
import Foundation
import InspireCore

/// 文件夹快速分类（F 键）：选文件夹加入选中素材。
final class FolderPickPanelController: NSWindowController, NSTableViewDataSource,
    NSTableViewDelegate
{
    var onPick: ((String) -> Void)?

    private let env: AppEnvironment
    private let table = NSTableView()
    private let scroll = NSScrollView()
    private var folders: [FolderRecord] = []

    init(env: AppEnvironment) {
        self.env = env
        let window = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 320),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "快速分类到文件夹"
        super.init(window: window)
        buildUI()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func buildUI() {
        guard let window else { return }
        table.headerView = nil
        table.addTableColumn(
            NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name")))
        table.dataSource = self
        table.delegate = self
        table.rowHeight = 28
        table.usesAlternatingRowBackgroundColors = true

        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        scroll.documentView = table

        window.contentView = scroll
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: window.contentView!.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: window.contentView!.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: window.contentView!.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: window.contentView!.bottomAnchor),
        ])
    }

    func present() {
        env.reloadFolders()
        folders = env.folders
        table.reloadData()
        window?.center()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if !folders.isEmpty {
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        folders.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int)
        -> NSView?
    {
        guard row < folders.count else { return nil }
        let id = NSUserInterfaceItemIdentifier("fp")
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
                tf.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
                tf.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
                tf.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
        }
        cell.textField?.stringValue = folders[row].name
        return cell
    }

    func tableView(_ tableView: NSTableView, doubleClick row: Int) {
        pick(row: row)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 {  // Return
            pick(row: table.selectedRow)
        } else if event.keyCode == 53 {
            window?.orderOut(nil)
        } else {
            super.keyDown(with: event)
        }
    }

    private func pick(row: Int) {
        guard row >= 0, row < folders.count else { return }
        let folder = folders[row]
        window?.orderOut(nil)
        onPick?(folder.id)
    }
}
