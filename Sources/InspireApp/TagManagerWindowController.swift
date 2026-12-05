import AppKit
import Foundation
import InspireCore

/// 标签管理窗（spec S3.3）：左侧标签组（新建/重命名/删除），右侧标签表
/// （标签 / 使用次数 / 所属组）+ 组操作与全库维护操作。
/// 组只做归类（`inspire/tags.json`）；重命名/合并/删除动的是全库素材标签，
/// 成功后通过 `onTagsChanged` 让宿主重载内存投影并刷新内容区。
final class TagManagerWindowController: NSWindowController, NSWindowDelegate,
    NSTableViewDataSource, NSTableViewDelegate
{
    /// 素材标签被改动后回调宿主（重载库数据 + 刷新网格）。
    var onTagsChanged: (() -> Void)?

    private let env: AppEnvironment

    private struct GroupRow {
        /// nil = 「全部标签」伪行。
        let id: String?
        let name: String
        let tagCount: Int
    }

    private struct TagRow {
        let tag: String
        let count: Int
        let groupNames: [String]
        let parent: String?
        /// 层级缩进深度（0 = 根标签）。
        let depth: Int
    }

    private let groupTable = NSTableView()
    private let tagTable = NSTableView()

    private let createGroupButton = NSButton()
    private let renameGroupButton = NSButton()
    private let deleteGroupButton = NSButton()
    private let joinButton = NSButton()
    private let leaveButton = NSButton()
    private let renameTagButton = NSButton()
    private let mergeButton = NSButton()
    private let deleteTagButton = NSButton()
    private let setParentButton = NSButton()
    private let clearParentButton = NSButton()

    private var tagGroups: [TagGroup] = []
    private var usageRows: [TagUsage] = []
    private var groupRows: [GroupRow] = []
    private var tagRows: [TagRow] = []
    /// 子标签 → 直接父标签（`tags.json` 的 hierarchy）。
    private var parents: [String: String] = [:]
    private var selectedGroupID: String?
    /// 程序化改选中会再触发 selectionDidChange，用它挡住递归重建。
    private var isReloading = false

    init(env: AppEnvironment = .shared) {
        self.env = env
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 520),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "标签管理"
        window.contentMinSize = NSSize(width: 660, height: 420)
        super.init(window: window)
        window.isReleasedWhenClosed = false
        // 辅助窗口不进系统状态恢复：否则退出再开会被自动重新拉起。
        window.isRestorable = false
        window.delegate = self
        buildUI()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: - 入口

    func present() {
        refresh()
        window?.center()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: - 界面

    private func buildUI() {
        guard let window else { return }
        let content = NSView()

        let groupTitle = NSTextField(labelWithString: L10n.t("标签组"))
        groupTitle.font = NSFont.boldSystemFont(ofSize: NSFont.systemFontSize)
        groupTitle.translatesAutoresizingMaskIntoConstraints = false

        let groupScroll = makeScroll(groupTable)
        addColumn(groupTable, id: "groupName", title: "标签组", width: 210)
        groupTable.headerView = nil
        groupTable.allowsMultipleSelection = false

        let tagScroll = makeScroll(tagTable)
        addColumn(tagTable, id: "tagName", title: "标签", width: 220)
        addColumn(tagTable, id: "tagCount", title: "使用次数", width: 80)
        addColumn(tagTable, id: "tagGroups", title: "所属组", width: 190)

        configure(createGroupButton, "新建", #selector(createGroupAction))
        configure(renameGroupButton, "重命名", #selector(renameGroupAction))
        configure(deleteGroupButton, "删除", #selector(deleteGroupAction))
        let groupButtons = NSStackView(views: [
            createGroupButton, renameGroupButton, deleteGroupButton,
        ])
        groupButtons.orientation = .horizontal
        groupButtons.spacing = 6
        groupButtons.translatesAutoresizingMaskIntoConstraints = false

        configure(joinButton, "加入组", #selector(joinGroupAction))
        configure(leaveButton, "移出组", #selector(leaveGroupAction))
        configure(renameTagButton, "重命名…", #selector(renameTagAction))
        configure(mergeButton, "合并到…", #selector(mergeTagAction))
        configure(deleteTagButton, "删除…", #selector(deleteTagAction))
        let tagButtons = NSStackView(views: [
            joinButton, leaveButton, renameTagButton, mergeButton, deleteTagButton,
        ])
        tagButtons.orientation = .horizontal
        tagButtons.spacing = 6
        tagButtons.translatesAutoresizingMaskIntoConstraints = false

        configure(setParentButton, "设父标签…", #selector(setParentAction))
        configure(clearParentButton, "取消父标签", #selector(clearParentAction))
        let hierarchyButtons = NSStackView(views: [setParentButton, clearParentButton])
        hierarchyButtons.orientation = .horizontal
        hierarchyButtons.spacing = 6
        hierarchyButtons.translatesAutoresizingMaskIntoConstraints = false

        for view in [
            groupTitle, groupScroll, groupButtons, tagButtons, hierarchyButtons, tagScroll,
        ] {
            content.addSubview(view)
        }
        window.contentView = content

        NSLayoutConstraint.activate([
            groupTitle.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
            groupTitle.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),

            groupScroll.topAnchor.constraint(equalTo: groupTitle.bottomAnchor, constant: 8),
            groupScroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            groupScroll.widthAnchor.constraint(equalToConstant: 214),
            groupScroll.bottomAnchor.constraint(
                equalTo: groupButtons.topAnchor, constant: -8),

            groupButtons.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            groupButtons.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),

            tagButtons.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
            tagButtons.leadingAnchor.constraint(
                equalTo: groupScroll.trailingAnchor, constant: 14),
            tagButtons.trailingAnchor.constraint(
                lessThanOrEqualTo: content.trailingAnchor, constant: -14),

            hierarchyButtons.topAnchor.constraint(equalTo: tagButtons.bottomAnchor, constant: 6),
            hierarchyButtons.leadingAnchor.constraint(
                equalTo: groupScroll.trailingAnchor, constant: 14),
            hierarchyButtons.trailingAnchor.constraint(
                lessThanOrEqualTo: content.trailingAnchor, constant: -14),

            tagScroll.topAnchor.constraint(equalTo: hierarchyButtons.bottomAnchor, constant: 8),
            tagScroll.leadingAnchor.constraint(
                equalTo: groupScroll.trailingAnchor, constant: 14),
            tagScroll.trailingAnchor.constraint(
                equalTo: content.trailingAnchor, constant: -14),
            tagScroll.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
        ])

        updateButtons()
    }

    private func makeScroll(_ table: NSTableView) -> NSScrollView {
        table.dataSource = self
        table.delegate = self
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = true
        table.rowHeight = 22
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        return scroll
    }

    private func addColumn(
        _ table: NSTableView, id: String, title: String, width: CGFloat
    ) {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
        column.title = title
        column.width = width
        table.addTableColumn(column)
    }

    private func configure(_ button: NSButton, _ title: String, _ action: Selector) {
        button.title = title
        button.bezelStyle = .rounded
        button.target = self
        button.action = action
        button.translatesAutoresizingMaskIntoConstraints = false
    }

    // MARK: - 数据

    private func services() -> (groups: TagGroupService, maintenance: TagMaintenance)? {
        guard let store = env.store, let index = env.index, let organize = env.organize,
            let search = env.search
        else { return nil }
        return (
            TagGroupService(store: store),
            TagMaintenance(
                store: store, index: index, organize: organize, search: search)
        )
    }

    private func refresh() {
        let keepTags = Set(selectedTagRows().map(\.tag))
        guard let services = services() else {
            presentNotReady()
            return
        }
        do {
            tagGroups = try services.groups.listGroups()
            parents = try services.groups.hierarchy().parents
            usageRows = try services.maintenance.usage()
        } catch {
            presentError("读取标签失败", error)
            return
        }
        if let id = selectedGroupID, !tagGroups.contains(where: { $0.id == id }) {
            selectedGroupID = nil
        }
        rebuildGroupRows()
        rebuildTagRows()
        groupTable.reloadData()
        tagTable.reloadData()
        isReloading = true
        let groupRow = groupRows.firstIndex(where: { $0.id == selectedGroupID }) ?? 0
        if groupRows.indices.contains(groupRow) {
            groupTable.selectRowIndexes(IndexSet(integer: groupRow), byExtendingSelection: false)
        }
        let tagIndexes = IndexSet(tagRows.indices.filter { keepTags.contains(tagRows[$0].tag) })
        tagTable.selectRowIndexes(tagIndexes, byExtendingSelection: false)
        isReloading = false
        updateButtons()
    }

    private func rebuildGroupRows() {
        let total = Set(usageRows.map(\.tag)).union(tagGroups.flatMap(\.tags)).count
        groupRows = [GroupRow(id: nil, name: "全部标签", tagCount: total)]
        for group in tagGroups {
            groupRows.append(GroupRow(id: group.id, name: group.name, tagCount: group.tags.count))
        }
    }

    private func rebuildTagRows() {
        var counts: [String: Int] = [:]
        for row in usageRows { counts[row.tag] = row.count }
        for tag in tagGroups.flatMap(\.tags) where counts[tag] == nil { counts[tag] = 0 }
        // 父标签可能只是层级里的分组节点：也要出现在列表里，否则子标签无处可挂。
        for tag in parents.values where counts[tag] == nil { counts[tag] = 0 }
        var namesByTag: [String: [String]] = [:]
        for group in tagGroups {
            for tag in group.tags where !namesByTag[tag, default: []].contains(group.name) {
                namesByTag[tag, default: []].append(group.name)
            }
        }
        let groupTagSet = Set(
            selectedGroupID.flatMap { id in
                tagGroups.first(where: { $0.id == id })?.tags
            } ?? [])
        var members: Set<String> = []
        for (tag, _) in counts {
            // 选中组时：该组成员 + 未归入任何组的标签（spec S3.3）。
            if selectedGroupID != nil {
                guard groupTagSet.contains(tag) || (namesByTag[tag] ?? []).isEmpty else { continue }
            }
            members.insert(tag)
        }
        var childrenByParent: [String: [String]] = [:]
        var roots: [String] = []
        for tag in members {
            if let parent = parents[tag], members.contains(parent) {
                childrenByParent[parent, default: []].append(tag)
            } else {
                roots.append(tag)
            }
        }
        // 计数降序、同数按名称升序；层级只决定「谁挂在谁下面」。
        func ordered(_ tags: [String]) -> [String] {
            tags.sorted { lhs, rhs in
                let l = counts[lhs] ?? 0
                let r = counts[rhs] ?? 0
                return l == r ? lhs < rhs : l > r
            }
        }
        var rows: [TagRow] = []
        var emitted: Set<String> = []
        func appendRows(_ tags: [String], depth: Int) {
            for tag in ordered(tags) where emitted.insert(tag).inserted {
                rows.append(
                    TagRow(
                        tag: tag, count: counts[tag] ?? 0, groupNames: namesByTag[tag] ?? [],
                        parent: parents[tag], depth: depth))
                appendRows(childrenByParent[tag] ?? [], depth: depth + 1)
            }
        }
        appendRows(roots, depth: 0)
        // 手改过的文件可能留下环：环里的标签挂不上任何根，退回平坦展示，别让它们消失。
        let stranded = members.subtracting(emitted)
        if !stranded.isEmpty { appendRows(Array(stranded), depth: 0) }
        tagRows = rows
    }

    private func selectedGroupRow() -> GroupRow? {
        let row = groupTable.selectedRow
        guard groupRows.indices.contains(row) else { return nil }
        return groupRows[row]
    }

    private func selectedTagRows() -> [TagRow] {
        tagTable.selectedRowIndexes.compactMap { tagRows.indices.contains($0) ? tagRows[$0] : nil }
    }

    private func updateButtons() {
        let groupID = selectedGroupRow()?.id
        let tags = selectedTagRows()
        createGroupButton.isEnabled = true
        renameGroupButton.isEnabled = groupID != nil
        deleteGroupButton.isEnabled = groupID != nil
        joinButton.isEnabled = groupID != nil && !tags.isEmpty
        leaveButton.isEnabled = groupID != nil && !tags.isEmpty
        renameTagButton.isEnabled = tags.count == 1
        mergeButton.isEnabled = tags.count == 1
        deleteTagButton.isEnabled = !tags.isEmpty
        setParentButton.isEnabled = tags.count == 1
        clearParentButton.isEnabled = tags.count == 1 && parents[tags[0].tag] != nil
    }

    // MARK: - 组操作

    @objc private func createGroupAction() {
        guard let services = services() else { return presentNotReady() }
        guard
            let name = promptText(
                title: "新建标签组", message: "标签组名（同名组会被拒绝）：", value: "")
        else { return }
        do {
            let group = try services.groups.createGroup(name: name)
            selectedGroupID = group.id
            refresh()
        } catch {
            presentError("新建标签组失败", error)
        }
    }

    @objc private func renameGroupAction() {
        guard let services = services() else { return presentNotReady() }
        guard let row = selectedGroupRow(), let id = row.id else { return }
        guard
            let name = promptText(
                title: "重命名标签组", message: "新名称：", value: row.name)
        else { return }
        do {
            try services.groups.renameGroup(id: id, name: name)
            refresh()
        } catch {
            presentError("重命名标签组失败", error)
        }
    }

    @objc private func deleteGroupAction() {
        guard let services = services() else { return presentNotReady() }
        guard let row = selectedGroupRow(), let id = row.id else { return }
        guard
            confirm(
                "删除标签组「\(row.name)」？",
                "只删组本身，组内标签仍留在素材上（不会改任何素材）。",
                actionTitle: "删除")
        else { return }
        do {
            try services.groups.deleteGroup(id: id)
            selectedGroupID = nil
            refresh()
        } catch {
            presentError("删除标签组失败", error)
        }
    }

    @objc private func joinGroupAction() {
        guard let services = services() else { return presentNotReady() }
        guard let id = selectedGroupRow()?.id else { return }
        let tags = selectedTagRows()
        guard !tags.isEmpty else { return }
        do {
            for row in tags {
                try services.groups.addTag(groupID: id, tag: row.tag)
            }
            refresh()
        } catch {
            presentError("加入组失败", error)
        }
    }

    @objc private func leaveGroupAction() {
        guard let services = services() else { return presentNotReady() }
        guard let id = selectedGroupRow()?.id else { return }
        let tags = selectedTagRows()
        guard !tags.isEmpty else { return }
        do {
            for row in tags {
                try services.groups.removeTag(groupID: id, tag: row.tag)
            }
            refresh()
        } catch {
            presentError("移出组失败", error)
        }
    }

    // MARK: - 层级

    @objc private func setParentAction() {
        guard let services = services() else { return presentNotReady() }
        let rows = selectedTagRows()
        guard rows.count == 1, let row = rows.first else { return }
        guard
            let parent = promptText(
                title: "设父标签",
                message: "把「\(row.tag)」挂到哪个父标签下（父标签不存在则作为层级节点新建）：",
                value: parents[row.tag] ?? "")
        else { return }
        do {
            try services.groups.setParent(tag: row.tag, parent: parent)
            refresh()
            // 层级变了，「选父标签也中后代」的筛选结果跟着变，宿主必须重算。
            onTagsChanged?()
        } catch {
            presentError("设父标签失败", error)
        }
    }

    @objc private func clearParentAction() {
        guard let services = services() else { return presentNotReady() }
        let rows = selectedTagRows()
        guard rows.count == 1, let tag = rows.first?.tag else { return }
        do {
            try services.groups.clearParent(tag: tag)
            refresh()
            onTagsChanged?()
        } catch {
            presentError("取消父标签失败", error)
        }
    }

    // MARK: - 全库标签维护

    @objc private func renameTagAction() {
        guard let services = services() else { return presentNotReady() }
        let rows = selectedTagRows()
        guard rows.count == 1, let old = rows.first?.tag else { return }
        guard let new = promptText(title: "重命名标签", message: "把「\(old)」在全库替换为：", value: old)
        else { return }
        guard new != old else { return }
        do {
            let affected = try services.maintenance.rename(old: old, to: new)
            try syncGroups(renaming: old, to: new)
            refresh()
            onTagsChanged?()
            notify(
                "已重命名为「\(new)」",
                affected == 0 ? "没有素材使用「\(old)」，只改了标签组。" : "影响 \(affected) 个素材。")
        } catch {
            presentError("重命名标签失败", error)
        }
    }

    @objc private func mergeTagAction() {
        guard let services = services() else { return presentNotReady() }
        let rows = selectedTagRows()
        guard rows.count == 1, let source = rows.first?.tag else { return }
        guard
            let target = promptText(
                title: "合并标签", message: "把「\(source)」合并到（不存在则新建）：", value: "")
        else { return }
        guard target != source else { return }
        guard
            confirm(
                "把「\(source)」合并到「\(target)」？",
                "所有素材上的「\(source)」会替换成「\(target)」，「\(source)」将从全库消失。",
                actionTitle: "合并")
        else { return }
        do {
            let affected = try services.maintenance.merge(from: source, into: target)
            try syncGroups(renaming: source, to: target)
            refresh()
            onTagsChanged?()
            notify("已合并到「\(target)」", "影响 \(affected) 个素材。")
        } catch {
            presentError("合并标签失败", error)
        }
    }

    @objc private func deleteTagAction() {
        guard let services = services() else { return presentNotReady() }
        let rows = selectedTagRows()
        guard !rows.isEmpty else { return }
        let names = rows.map(\.tag)
        let detail =
            names.count == 1
            ? "「\(names[0])」将从 \(rows[0].count) 个素材上移除，并从所有标签组里删除。"
            : "这 \(names.count) 个标签将从全库素材与所有标签组里移除。"
        guard confirm("删除标签？", detail, actionTitle: "删除") else { return }
        do {
            var affected = 0
            var promoted: [String] = []
            for name in names {
                affected += try services.maintenance.delete(tag: name)
                try stripFromGroups(tag: name)
                promoted.append(contentsOf: try services.groups.removeFromHierarchy(tag: name))
            }
            refresh()
            onTagsChanged?()
            if !promoted.isEmpty {
                NSLog(
                    "TagManager 删除标签后上提子标签 \(promoted.count) 个: "
                        + promoted.joined(separator: "、"))
            }
            let promotedNote =
                promoted.isEmpty
                ? "" : "子标签已上提一级：\(promoted.joined(separator: "、"))。"
            notify("已删除 \(names.count) 个标签", "共影响 \(affected) 个素材。" + promotedNote)
        } catch {
            presentError("删除标签失败", error)
        }
    }

    /// 标签改名/合并后组里还是旧名：按现有 API 先加新名再移旧名。
    private func syncGroups(renaming old: String, to new: String) throws {
        guard let services = services() else { return }
        for group in try services.groups.listGroups() where group.tags.contains(old) {
            try services.groups.addTag(groupID: group.id, tag: new)
            try services.groups.removeTag(groupID: group.id, tag: old)
        }
    }

    private func stripFromGroups(tag: String) throws {
        guard let services = services() else { return }
        for group in try services.groups.listGroups() where group.tags.contains(tag) {
            try services.groups.removeTag(groupID: group.id, tag: tag)
        }
    }

    // MARK: - 表格

    func numberOfRows(in tableView: NSTableView) -> Int {
        tableView === groupTable ? groupRows.count : tagRows.count
    }

    func tableView(
        _ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int
    ) -> NSView? {
        guard let tableColumn else { return nil }
        if tableView === groupTable {
            guard groupRows.indices.contains(row) else { return nil }
            let item = groupRows[row]
            let text = item.id == nil ? item.name : "\(item.name)（\(item.tagCount)）"
            return cell(tableView, tableColumn, text)
        }
        guard tagRows.indices.contains(row) else { return nil }
        let item = tagRows[row]
        switch tableColumn.identifier.rawValue {
        case "tagName":
            return cell(tableView, tableColumn, Self.displayTag(item))
        case "tagCount":
            return cell(tableView, tableColumn, "\(item.count)")
        case "tagGroups":
            return cell(
                tableView, tableColumn,
                item.groupNames.isEmpty ? "未分组" : item.groupNames.joined(separator: "、"))
        default:
            return nil
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isReloading else { return }
        if let table = notification.object as? NSTableView, table === groupTable {
            selectedGroupID = selectedGroupRow()?.id
            rebuildTagRows()
            tagTable.reloadData()
        }
        updateButtons()
    }

    /// 层级展示：父在上、子按深度缩进（空格缩进不会随列宽漂移，子行再加一个拐角标记）。
    private static func displayTag(_ row: TagRow) -> String {
        let indent = String(repeating: "    ", count: row.depth)
        return row.depth == 0 ? row.tag : indent + "└ " + row.tag
    }

    private func cell(_ table: NSTableView, _ column: NSTableColumn, _ text: String) -> NSView {
        let identifier = column.identifier
        if let reused = table.makeView(withIdentifier: identifier, owner: self)
            as? NSTableCellView
        {
            reused.textField?.stringValue = text
            return reused
        }
        let view = NSTableCellView()
        view.identifier = identifier
        let label = NSTextField(labelWithString: text)
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        view.textField = label
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])
        return view
    }

    // MARK: - 弹窗

    private func promptText(title: String, message: String, value: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = value
        alert.accessoryView = field
        alert.addButton(withTitle: "确定")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let trimmed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func confirm(_ title: String, _ text: String, actionTitle: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.alertStyle = .warning
        alert.addButton(withTitle: actionTitle)
        alert.addButton(withTitle: "取消")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func notify(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.alertStyle = .informational
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    private func presentError(_ title: String, _ error: Error) {
        NSLog("TagManager \(title): \(error)")
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = "\(error)"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    private func presentNotReady() {
        let alert = NSAlert()
        alert.messageText = "还没有打开素材库"
        alert.informativeText = "先在「库」菜单里打开或新建一个库，再来管理标签。"
        alert.alertStyle = .informational
        alert.addButton(withTitle: "好")
        alert.runModal()
    }
}
