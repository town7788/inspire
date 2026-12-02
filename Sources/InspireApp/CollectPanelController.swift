import AppKit
import Foundation
import InspireCore

/// 收藏分类窗：导入执行前弹出——文件夹多选 + 标签输入 +
/// 「导入并分类 / 仅导入 / 取消」。上次选择记忆 UserDefaults。
final class CollectPanelController: NSWindowController, NSWindowDelegate,
    NSOutlineViewDataSource, NSOutlineViewDelegate
{
    enum Choice {
        case importWithCategory(ImportCategory)
        case importOnly
        case cancel
    }

    var onChoice: ((Choice) -> Void)?

    private static let defaultsKeyFolders = "inspire.collect.folderIDs"
    private static let defaultsKeyTags = "inspire.collect.tags"

    private let outline = NSOutlineView()
    private let scroll = NSScrollView()
    private let tagField = NSTextField()

    private final class Node: NSObject {
        let folder: FolderRecord
        var depth: Int = 0
        init(folder: FolderRecord, depth: Int = 0) {
            self.folder = folder
            self.depth = depth
            super.init()
        }
    }

    private var roots: [Node] = []
    private var childrenMap: [ObjectIdentifier: [Node]] = [:]
    private var checked = Set<String>()

    init() {
        let window = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 420),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "导入收藏分类"
        // 红钮 close 后窗口对象须存活，下次 present 才能重新打开。
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        buildUI()
    }

    /// 红钮关闭与「取消」同路：走 onChoice(.cancel)，由宿主清理 pending 临时文件。
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        onChoice?(.cancel)
        return true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func buildUI() {
        guard let window, let content = window.contentView else { return }

        let columnsHint = NSTextField(labelWithString: "目标文件夹（可多选）")
        columnsHint.font = .systemFont(ofSize: 11)
        columnsHint.textColor = .secondaryLabelColor
        columnsHint.translatesAutoresizingMaskIntoConstraints = false

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        column.title = "文件夹"
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.allowsMultipleSelection = false
        outline.indentationPerLevel = 14
        outline.dataSource = self
        outline.delegate = self
        outline.usesAlternatingRowBackgroundColors = true

        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.documentView = outline

        let tagLabel = NSTextField(labelWithString: "标签（逗号分隔）")
        tagLabel.font = .systemFont(ofSize: 11)
        tagLabel.textColor = .secondaryLabelColor
        tagLabel.translatesAutoresizingMaskIntoConstraints = false

        tagField.placeholderString = "海报, 灵感"
        tagField.translatesAutoresizingMaskIntoConstraints = false

        let withCat = NSButton(title: "导入并分类", target: self, action: #selector(importWithCategory))
        withCat.bezelStyle = .rounded
        let only = NSButton(title: "仅导入", target: self, action: #selector(importOnly))
        only.bezelStyle = .rounded
        let cancel = NSButton(title: "取消", target: self, action: #selector(cancelImport))
        cancel.bezelStyle = .rounded
        cancel.keyEquivalent = "\u{1b}"
        withCat.keyEquivalent = "\r"

        let buttons = NSStackView(views: [withCat, only, cancel])
        buttons.orientation = .horizontal
        buttons.spacing = 10
        buttons.alignment = .centerY
        buttons.translatesAutoresizingMaskIntoConstraints = false

        content.addSubview(columnsHint)
        content.addSubview(scroll)
        content.addSubview(tagLabel)
        content.addSubview(tagField)
        content.addSubview(buttons)

        NSLayoutConstraint.activate([
            columnsHint.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            columnsHint.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            scroll.topAnchor.constraint(equalTo: columnsHint.bottomAnchor, constant: 6),
            scroll.heightAnchor.constraint(equalToConstant: 240),
            tagLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            tagLabel.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 12),
            tagField.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            tagField.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            tagField.topAnchor.constraint(equalTo: tagLabel.bottomAnchor, constant: 4),
            buttons.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            buttons.topAnchor.constraint(equalTo: tagField.bottomAnchor, constant: 16),
            buttons.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),
        ])
    }

    /// present 前传入当前文件夹树；从 UserDefaults 恢复上次勾选/标签。
    /// 恢复必须先于 reloadData/expand：单元格在展开绘制时读 checked，晚了不回显。
    func present(folders: [FolderRecord]) {
        rebuildTree(folders)
        restoreMemory()
        tagField.stringValue = UserDefaults.standard.string(
            forKey: Self.defaultsKeyTags) ?? ""
        outline.reloadData()
        for n in roots { outline.expandItem(n) }
        window?.center()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func rebuildTree(_ folders: [FolderRecord]) {
        roots = []
        childrenMap = [:]
        var byID: [String: Node] = [:]
        for f in folders {
            byID[f.id] = Node(folder: f, depth: 0)
        }
        var childIDs = Set<String>()
        for f in folders { childIDs.formUnion(f.children) }
        for f in folders {
            guard let node = byID[f.id] else { continue }
            let kids = f.children.compactMap { byID[$0] }
            childrenMap[ObjectIdentifier(node)] = kids
            if !childIDs.contains(f.id) {
                roots.append(node)
            }
        }
        func mark(_ nodes: [Node], depth: Int) {
            for n in nodes {
                n.depth = depth
                mark(childrenMap[ObjectIdentifier(n)] ?? [], depth: depth + 1)
            }
        }
        mark(roots, depth: 0)
    }

    private func restoreMemory() {
        let saved = UserDefaults.standard.stringArray(forKey: Self.defaultsKeyFolders) ?? []
        checked = Set(saved)
    }

    private func persistMemory() {
        UserDefaults.standard.set(Array(checked), forKey: Self.defaultsKeyFolders)
        UserDefaults.standard.set(tagField.stringValue, forKey: Self.defaultsKeyTags)
    }

    private func currentCategory() -> ImportCategory {
        let tags = tagField.stringValue.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return ImportCategory(folderIDs: Array(checked), tags: tags.isEmpty ? nil : tags)
    }

    @objc private func importWithCategory() {
        let cat = currentCategory()
        persistMemory()
        window?.orderOut(nil)
        onChoice?(.importWithCategory(cat))
    }

    @objc private func importOnly() {
        persistMemory()
        window?.orderOut(nil)
        onChoice?(.importOnly)
    }

    @objc private func cancelImport() {
        window?.orderOut(nil)
        onChoice?(.cancel)
    }

    // MARK: - Outline

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let node = item as? Node else { return roots.count }
        return (childrenMap[ObjectIdentifier(node)] ?? []).count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let node = item as? Node else { return roots[index] }
        return (childrenMap[ObjectIdentifier(node)] ?? [])[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let node = item as? Node else { return false }
        return !(childrenMap[ObjectIdentifier(node)] ?? []).isEmpty
    }

    func outlineView(
        _ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any
    ) -> NSView? {
        guard let node = item as? Node else { return nil }
        let id = NSUserInterfaceItemIdentifier("collectCell")
        let cell: NSTableCellView
        if let reused = outlineView.makeView(withIdentifier: id, owner: self)
            as? NSTableCellView
        {
            cell = reused
        } else {
            cell = NSTableCellView()
            cell.identifier = id
            let box = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggleCheck(_:)))
            box.translatesAutoresizingMaskIntoConstraints = false
            let tf = NSTextField(labelWithString: "")
            tf.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(box)
            cell.addSubview(tf)
            NSLayoutConstraint.activate([
                box.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                box.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                tf.leadingAnchor.constraint(equalTo: box.trailingAnchor, constant: 4),
                tf.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                tf.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
            cell.textField = tf
        }
        cell.textField?.stringValue = node.folder.name
        cell.textField?.font = .systemFont(ofSize: 13)
        if let box = cell.subviews.first as? NSButton {
            box.state = checked.contains(node.folder.id) ? .on : .off
            box.tag = 0
            box.identifier = NSUserInterfaceItemIdentifier(node.folder.id)
        }
        return cell
    }

    @objc private func toggleCheck(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue else { return }
        if sender.state == .on {
            checked.insert(raw)
        } else {
            checked.remove(raw)
        }
    }
}
