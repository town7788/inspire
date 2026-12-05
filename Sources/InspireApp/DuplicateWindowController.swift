import AppKit
import Foundation
import InspireCore

/// 查找重复窗口（spec v0.1.5 S2.3）：左侧分组、右侧组内成员 + 三态角色（保留/真重复/误报）。
/// 扫描/聚合在 `DuplicateScanner`，合并语义在 `DuplicateResolver`；本层只管展示、角色分配与写库调用。
@MainActor
final class DuplicateWindowController: NSWindowController, NSWindowDelegate,
    NSTableViewDataSource, NSTableViewDelegate
{
    /// 合并完成回传已移入回收站的条数（0 = 没有删除，仅刷新）：宿主据此刷新网格与状态栏。
    var onLibraryChanged: ((Int) -> Void)?

    private struct MemberRow {
        var id: String
        var name: String
        var btime: Int64
    }

    /// 当前组的合并预览：出错也要能显示原因（例如用户把 king 全改走），不能只禁用按钮。
    private enum PlanState {
        case none
        case ready(DuplicateMergePlan)
        case failed(String)
    }

    /// 后台扫描失败的回传载荷：`any Error` 不保证 Sendable，先收敛成值类型。
    private struct ScanFailure: Error, Sendable {
        var isCancelled: Bool
        var message: String
    }

    private let env: AppEnvironment
    private var groups: [DuplicateGroup] = []
    /// 角色按组隔离：同一素材可能出现在多个组里，不能只按素材 id 存。
    /// 键是组内 id 拼串（扫描结果的稳定身份），重新扫描即失效清空。
    private var roles: [String: [String: DuplicateRole]] = [:]
    private var currentPlanIsActionable = false
    private var thumbnails: [String: NSImage] = [:]
    private var pendingThumbnails: Set<String> = []
    private var scanToken: OperationCancelToken?
    private var scanGeneration = 0
    private var isScanning = false
    private var lastProgressAt = Date.distantPast

    private let groupTable = NSTableView()
    private let memberTable = NSTableView()
    private let groupHeader = NSTextField(labelWithString: L10n.t("重复分组"))
    private let memberHeader = NSTextField(labelWithString: L10n.t("本组没有成员"))
    private let previewLabel = NSTextField(labelWithString: "")
    private let mergeButton = NSButton(
        title: L10n.t("合并并移入回收站"), target: nil, action: nil)
    private let rescanButton = NSButton(title: L10n.t("重新扫描"), target: nil, action: nil)
    private let progressLabel = NSTextField(labelWithString: L10n.t("尚未扫描"))
    private let summaryLabel = NSTextField(labelWithString: "")

    init(env: AppEnvironment) {
        self.env = env
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 620),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false)
        window.title = L10n.t("查找重复")
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.minSize = NSSize(width: 720, height: 520)
        super.init(window: window)
        window.delegate = self
        buildUI()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: - 展示

    func present() {
        guard let window else { return }
        if !window.isVisible { window.center() }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if !isScanning && groups.isEmpty { startScan() }
    }

    func windowWillClose(_ notification: Notification) {
        cancelScan()
    }

    // MARK: - UI

    private func buildUI() {
        guard let window, let content = window.contentView else { return }

        for header in [groupHeader, memberHeader] {
            header.font = .systemFont(ofSize: 12, weight: .semibold)
            header.textColor = .secondaryLabelColor
        }
        for label in [progressLabel, summaryLabel] {
            label.font = .systemFont(ofSize: 12)
            label.textColor = .secondaryLabelColor
            label.lineBreakMode = .byTruncatingTail
        }
        previewLabel.font = .systemFont(ofSize: 11)
        previewLabel.textColor = .secondaryLabelColor
        previewLabel.maximumNumberOfLines = 6
        previewLabel.lineBreakMode = .byWordWrapping
        previewLabel.cell?.wraps = true
        previewLabel.translatesAutoresizingMaskIntoConstraints = false

        configureTable(groupTable)
        configureTable(memberTable)
        let groupScroll = scrolled(groupTable)
        let memberScroll = scrolled(memberTable)

        mergeButton.bezelStyle = .rounded
        mergeButton.target = self
        mergeButton.action = #selector(mergeAndTrash)
        mergeButton.isEnabled = false
        rescanButton.bezelStyle = .rounded
        rescanButton.target = self
        rescanButton.action = #selector(rescan)

        let actionRow = NSStackView(views: [NSView(), mergeButton])
        actionRow.orientation = .horizontal
        actionRow.distribution = .fill
        actionRow.translatesAutoresizingMaskIntoConstraints = false

        let leftColumn = NSStackView(views: [groupHeader, groupScroll])
        leftColumn.orientation = .vertical
        leftColumn.alignment = .leading
        leftColumn.spacing = 6
        leftColumn.translatesAutoresizingMaskIntoConstraints = false

        let rightColumn = NSStackView(views: [memberHeader, memberScroll, previewLabel, actionRow])
        rightColumn.orientation = .vertical
        rightColumn.alignment = .leading
        rightColumn.spacing = 6
        rightColumn.translatesAutoresizingMaskIntoConstraints = false

        progressLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let bottomBar = NSStackView(views: [
            rescanButton, progressLabel, NSView(), summaryLabel,
        ])
        bottomBar.orientation = .horizontal
        bottomBar.spacing = 10
        bottomBar.translatesAutoresizingMaskIntoConstraints = false

        content.addSubview(leftColumn)
        content.addSubview(rightColumn)
        content.addSubview(bottomBar)
        NSLayoutConstraint.activate([
            leftColumn.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            leftColumn.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            leftColumn.bottomAnchor.constraint(equalTo: bottomBar.topAnchor, constant: -10),
            leftColumn.widthAnchor.constraint(equalToConstant: 260),

            rightColumn.leadingAnchor.constraint(equalTo: leftColumn.trailingAnchor, constant: 12),
            rightColumn.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            rightColumn.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            rightColumn.bottomAnchor.constraint(equalTo: bottomBar.topAnchor, constant: -10),

            groupScroll.widthAnchor.constraint(equalTo: leftColumn.widthAnchor),
            memberScroll.widthAnchor.constraint(equalTo: rightColumn.widthAnchor),
            // 预览是定高多行：宽度跟着列宽，行数由文字自己折行消化。
            previewLabel.widthAnchor.constraint(equalTo: rightColumn.widthAnchor),
            previewLabel.heightAnchor.constraint(equalToConstant: 92),
            actionRow.widthAnchor.constraint(equalTo: rightColumn.widthAnchor),

            bottomBar.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            bottomBar.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            bottomBar.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -10),
        ])
        updatePreview()
    }

    private func configureTable(_ table: NSTableView) {
        table.headerView = nil
        table.rowHeight = 56
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = false
        table.delegate = self
        table.dataSource = self
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("main"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
    }

    private func scrolled(_ table: NSTableView) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        scroll.documentView = table
        scroll.translatesAutoresizingMaskIntoConstraints = false
        return scroll
    }

    // MARK: - 表格

    func numberOfRows(in tableView: NSTableView) -> Int {
        tableView === groupTable ? groups.count : currentMembers().count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int)
        -> NSView?
    {
        let isGroupTable = tableView === groupTable
        let identifier = NSUserInterfaceItemIdentifier(isGroupTable ? "group" : "member")
        let view: DuplicateRowView
        if let reused = tableView.makeView(withIdentifier: identifier, owner: self)
            as? DuplicateRowView
        {
            view = reused
        } else {
            view = DuplicateRowView(target: self, action: #selector(roleChanged(_:)))
            view.identifier = identifier
        }
        if isGroupTable {
            guard row < groups.count else { return view }
            let group = groups[row]
            view.configure(
                image: thumbnail(for: group.ids.first ?? ""),
                primary: String(format: L10n.t("%ld 张相似"), group.ids.count),
                secondary: String(format: L10n.t("最大距离 %ld"), group.maxDistance),
                role: nil, row: -1)
        } else {
            let members = currentMembers()
            guard row < members.count else { return view }
            let member = members[row]
            let role =
                selectedGroupIndex().map { ensureRoles(for: $0)[member.id] } ?? nil
            view.configure(
                image: thumbnail(for: member.id),
                primary: member.name.isEmpty ? member.id : member.name,
                secondary: String(
                    format: L10n.t("创建 %@"), TimeFormat.string(member.btime)),
                role: role ?? .alternate, row: row)
        }
        return view
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard (notification.object as? NSTableView) === groupTable else { return }
        memberTable.reloadData()
        updateMemberHeader()
        updatePreview()
    }

    private func currentMembers() -> [MemberRow] {
        guard let index = selectedGroupIndex(), index < groups.count else { return [] }
        return groups[index].ids.map { id in
            let meta = env.item(id: id)
            return MemberRow(id: id, name: meta?.name ?? id, btime: meta?.btime ?? 0)
        }
    }

    private func selectedGroupIndex() -> Int? {
        let row = groupTable.selectedRow
        guard row >= 0, row < groups.count else { return nil }
        return row
    }

    private func reloadTables() {
        groupTable.reloadData()
        if !groups.isEmpty, selectedGroupIndex() == nil {
            groupTable.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        }
        memberTable.reloadData()
        updateMemberHeader()
        updatePreview()
    }

    private func updateMemberHeader() {
        guard let index = selectedGroupIndex(), index < groups.count else {
            memberHeader.stringValue = groups.isEmpty ? L10n.t("没有重复分组") : L10n.t("本组没有成员")
            return
        }
        let group = groups[index]
        memberHeader.stringValue = String(
            format: L10n.t("本组 %ld 项 · 最大距离 %ld"), group.ids.count, group.maxDistance)
    }

    private func updateActionState() {
        mergeButton.isEnabled = currentPlanIsActionable && !isScanning
        rescanButton.isEnabled = !isScanning
    }

    // MARK: - 角色与合并预览

    /// 组内 id 拼串：扫描结果里同一组成员固定，用它当角色表的键最省事。
    private func groupKey(_ group: DuplicateGroup) -> String {
        group.ids.joined(separator: "|")
    }

    /// 首次访问某组时按 btime 升序给默认角色：最早那张留、其余视为真重复。
    private func ensureRoles(for index: Int) -> [String: DuplicateRole] {
        let group = groups[index]
        let key = groupKey(group)
        if let existing = roles[key] { return existing }
        var fresh: [String: DuplicateRole] = [:]
        for (offset, id) in group.ids.enumerated() {
            fresh[id] = offset == 0 ? .king : .alternate
        }
        roles[key] = fresh
        return fresh
    }

    @objc private func roleChanged(_ sender: NSPopUpButton) {
        guard let index = selectedGroupIndex(), index < groups.count else { return }
        let members = currentMembers()
        guard sender.tag >= 0, sender.tag < members.count else { return }
        let picked = sender.selectedTag()
        guard picked >= 0, picked < DuplicateRole.allCases.count else { return }
        assign(role: DuplicateRole.allCases[picked], to: members[sender.tag].id, inGroup: index)
        memberTable.reloadData()
        updatePreview()
    }

    private func assign(role: DuplicateRole, to id: String, inGroup index: Int) {
        let group = groups[index]
        var map = ensureRoles(for: index)
        if role == .king {
            // 保留项唯一（单选语义）：旧 king 自动降为真重复。
            for member in group.ids where member != id && map[member] == .king {
                map[member] = .alternate
            }
        } else if map[id] == .king {
            // 保留项被改走时顺手把下一张未标误报的顶上去，避免整组陷入「无保留项」死局。
            if let heir = group.ids.first(where: { $0 != id && map[$0] != .ignored }) {
                map[heir] = .king
            }
        }
        map[id] = role
        roles[groupKey(group)] = map
    }

    private func currentPlanState() -> PlanState {
        guard let index = selectedGroupIndex(), index < groups.count else { return .none }
        let group = groups[index]
        do {
            let plan = try DuplicateResolver.plan(
                group: group.ids, roles: ensureRoles(for: index),
                read: { [env] id in env.item(id: id) })
            return .ready(plan)
        } catch {
            return .failed("\(error)")
        }
    }

    private func updatePreview() {
        switch currentPlanState() {
        case .none:
            previewLabel.stringValue = groups.isEmpty
                ? L10n.t("没有重复分组") : L10n.t("选中一组查看合并预览")
            currentPlanIsActionable = false
        case .failed(let message):
            previewLabel.stringValue = String(format: L10n.t("无法合并：%@"), message)
            currentPlanIsActionable = false
        case .ready(let plan):
            previewLabel.stringValue = previewText(for: plan)
            currentPlanIsActionable = !plan.removals.isEmpty
        }
        updateActionState()
    }

    private func previewText(for plan: DuplicateMergePlan) -> String {
        var lines = [String(format: L10n.t("保留：%@"), itemLabel(plan.king))]
        lines.append(
            plan.removals.isEmpty
                ? L10n.t("没有需要移入回收站的项")
                : String(format: L10n.t("将移入回收站 %ld 项"), plan.removals.count))
        lines.append(
            plan.tagsToAdd.isEmpty
                ? L10n.t("没有新标签需要并入")
                : String(format: L10n.t("并入标签：%@"), plan.tagsToAdd.joined(separator: "、")))
        if let star = plan.star {
            lines.append(String(format: L10n.t("星级提升为 %ld 星"), star))
        } else {
            lines.append(L10n.t("星级不变"))
        }
        if let annotation = plan.annotation {
            lines.append(String(format: L10n.t("备注继承：%@"), annotation))
        }
        if !plan.conflicts.isEmpty {
            lines.append(
                String(
                    format: L10n.t("备注冲突 %ld 项（不会覆盖）：%@"), plan.conflicts.count,
                    plan.conflicts.map(itemLabel).joined(separator: "、")))
        }
        return lines.joined(separator: "\n")
    }

    private func itemLabel(_ id: String) -> String {
        let name = env.item(id: id)?.name ?? ""
        return name.isEmpty ? id : name
    }

    // MARK: - 缩略图

    /// 缓存命中直接给；未命中发请求（同一 id 只发一次），回填后只刷那一行。
    private func thumbnail(for id: String) -> NSImage? {
        guard !id.isEmpty else { return nil }
        if let hit = thumbnails[id] { return hit }
        if let hit = ThumbnailCache.shared.cached(id: id) {
            thumbnails[id] = hit
            return hit
        }
        guard let store = env.store, !pendingThumbnails.contains(id) else { return nil }
        pendingThumbnails.insert(id)
        ThumbnailCache.shared.request(id: id, store: store) { [weak self] image in
            guard let self else { return }
            self.pendingThumbnails.remove(id)
            guard let image else { return }
            self.thumbnails[id] = image
            self.reloadRow(for: id)
        }
        return nil
    }

    private func reloadRow(for id: String) {
        let columns = IndexSet(integer: 0)
        if let row = groups.firstIndex(where: { $0.ids.contains(id) }) {
            groupTable.reloadData(forRowIndexes: IndexSet(integer: row), columnIndexes: columns)
        }
        if let row = currentMembers().firstIndex(where: { $0.id == id }) {
            memberTable.reloadData(forRowIndexes: IndexSet(integer: row), columnIndexes: columns)
        }
    }

    // MARK: - 扫描

    @objc private func rescan() {
        startScan()
    }

    private func startScan() {
        guard !isScanning else { return }
        guard let store = env.store else {
            progressLabel.stringValue = L10n.t("未打开素材库")
            return
        }
        let token = OperationCancelToken()
        scanToken = token
        scanGeneration += 1
        let generation = scanGeneration
        isScanning = true
        let totalCount = env.items.count
        groups = []
        // 角色跟着分组走：重扫后 id 顺序可能变，旧分配一律作废。
        roles.removeAll()
        thumbnails.removeAll()
        pendingThumbnails.removeAll()
        progressLabel.stringValue = String(format: L10n.t("扫描中 %ld/%ld"), 0, totalCount)
        summaryLabel.stringValue = ""
        reloadTables()
        updateActionState()

        let items = env.items
        let ref = LibraryStoreRef(store)
        let progress: @Sendable (Int, Int) -> Void = { [weak self] scanned, total in
            Task { @MainActor in
                self?.applyProgress(scanned: scanned, total: total)
            }
        }
        Task.detached(priority: .userInitiated) {
            let outcome: Result<DuplicateScanReport, ScanFailure>
            do {
                outcome = .success(
                    try DuplicateScanner.scanDetailed(
                        items: items, store: ref.store,
                        threshold: DuplicateScanner.defaultThreshold,
                        cancelToken: token, progress: progress))
            } catch {
                let isCancelled: Bool
                if let scanError = error as? DuplicateScanError, case .cancelled = scanError {
                    isCancelled = true
                } else {
                    isCancelled = false
                }
                outcome = .failure(ScanFailure(isCancelled: isCancelled, message: "\(error)"))
            }
            await MainActor.run { [weak self] in
                self?.finishScan(generation: generation, outcome: outcome)
            }
        }
    }

    private func applyProgress(scanned: Int, total: Int) {
        guard scanned < total else { return }
        let now = Date()
        // 逐张回主线程会把 UI 线程打满：进度文本按 10Hz 节流，末次由 finishScan 补。
        guard now.timeIntervalSince(lastProgressAt) >= 0.1 else { return }
        lastProgressAt = now
        progressLabel.stringValue = String(format: L10n.t("已扫描 %ld/%ld"), scanned, total)
    }

    private func finishScan(
        generation: Int, outcome: Result<DuplicateScanReport, ScanFailure>
    ) {
        guard generation == scanGeneration else { return }
        isScanning = false
        scanToken = nil
        switch outcome {
        case .success(let report):
            groups = report.groups
            roles.removeAll()
            progressLabel.stringValue = String(
                format: L10n.t("已扫描 %ld/%ld"), report.hashedCount, report.total)
            let groupCount = report.groups.count
            let itemCount = report.groups.reduce(0) { $0 + $1.ids.count }
            let skippedNote =
                report.skipped.isEmpty
                ? ""
                : " · "
                    + String(
                        format: L10n.t("跳过 %ld 项（无法解码）"), report.skipped.count)
            summaryLabel.stringValue =
                groupCount == 0
                ? L10n.t("未发现重复素材") + skippedNote
                : String(
                    format: L10n.t("共 %ld 组 · %ld 项（距离越小越接近原图；阈值 %ld）"),
                    groupCount, itemCount, DuplicateScanner.defaultThreshold) + skippedNote
            for skip in report.skipped.prefix(20) {
                NSLog("duplicate window: skip \(skip.id) (\(skip.name)): \(skip.reason)")
            }
        case .failure(let failure):
            progressLabel.stringValue =
                failure.isCancelled ? L10n.t("扫描已取消") : L10n.t("扫描失败")
            summaryLabel.stringValue = failure.isCancelled ? "" : failure.message
            if !failure.isCancelled { NSLog("duplicate scan failed: \(failure.message)") }
        }
        reloadTables()
        updateActionState()
    }

    private func cancelScan() {
        scanToken?.cancel()
        scanToken = nil
        // 递增代数：已经跑完的旧结果回来时被丢弃，不会刷到已关闭的窗口上。
        scanGeneration += 1
        isScanning = false
        updateActionState()
    }

    // MARK: - 合并并移入回收站

    @objc private func mergeAndTrash() {
        guard let index = selectedGroupIndex(), index < groups.count,
            let store = env.store, let indexStore = env.index, let organize = env.organize
        else { return }
        guard case .ready(let plan) = currentPlanState(), !plan.removals.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = L10n.t("合并并移入回收站？")
        alert.informativeText = String(
            format: L10n.t("保留：%@；移入回收站 %ld 项（可在主窗口撤销）。"),
            itemLabel(plan.king), plan.removals.count)
        alert.addButton(withTitle: L10n.t("合并并移入回收站"))
        alert.addButton(withTitle: L10n.t("取消"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            // 与导入/打标同一把写门：并元数据和写 isDeleted 不能和它们交错。
            try StoreWriteGate.shared.withLock {
                // 顺序不能反：先并元数据再删，删完再并就丢了待删项的标签。
                try DuplicateResolver.apply(
                    plan, store: store, index: indexStore, organize: organize)
                try organize.softDelete(ids: plan.removals, undoable: true)
            }
        } catch {
            NSLog("duplicate merge failed: \(error)")
            let failure = NSAlert()
            failure.messageText = L10n.t("合并失败")
            failure.informativeText = "\(error)"
            failure.runModal()
            return
        }
        roles[groupKey(groups[index])] = nil
        groups.remove(at: index)
        onLibraryChanged?(plan.removals.count)
        reloadTables()
        updateActionState()
    }
}

/// 单行：缩略图 + 主标题 + 副标题（分组行/成员行共用），成员行右侧带角色下拉。
private final class DuplicateRowView: NSView {
    private let thumbnailView = NSImageView()
    private let primaryLabel = NSTextField(labelWithString: "")
    private let secondaryLabel = NSTextField(labelWithString: "")
    private let roleButton = NSPopUpButton(frame: .zero, pullsDown: false)

    init(target: AnyObject?, action: Selector?) {
        super.init(frame: .zero)
        thumbnailView.wantsLayer = true
        thumbnailView.layer?.cornerRadius = 4
        thumbnailView.layer?.masksToBounds = true
        thumbnailView.imageScaling = .scaleProportionallyUpOrDown
        thumbnailView.translatesAutoresizingMaskIntoConstraints = false
        primaryLabel.font = .systemFont(ofSize: 12)
        primaryLabel.lineBreakMode = .byTruncatingTail
        secondaryLabel.font = .systemFont(ofSize: 11)
        secondaryLabel.textColor = .secondaryLabelColor
        secondaryLabel.lineBreakMode = .byTruncatingTail

        roleButton.controlSize = .small
        roleButton.font = .systemFont(ofSize: 11)
        roleButton.target = target
        roleButton.action = action
        roleButton.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        for (offset, role) in DuplicateRole.allCases.enumerated() {
            roleButton.addItem(withTitle: roleTitle(role))
            roleButton.lastItem?.tag = offset
        }

        let text = NSStackView(views: [primaryLabel, secondaryLabel])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        // 文字列先让位：窄窗口下截断标题，也不把角色下拉挤没。
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let row = NSStackView(views: [thumbnailView, text, roleButton])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            thumbnailView.widthAnchor.constraint(equalToConstant: 40),
            thumbnailView.heightAnchor.constraint(equalToConstant: 40),
            roleButton.widthAnchor.constraint(equalToConstant: 92),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(
        image: NSImage?, primary: String, secondary: String, role: DuplicateRole?, row: Int
    ) {
        thumbnailView.image = image
        primaryLabel.stringValue = primary
        secondaryLabel.stringValue = secondary
        roleButton.tag = row
        roleButton.isHidden = role == nil
        guard let role, let offset = DuplicateRole.allCases.firstIndex(of: role) else { return }
        roleButton.selectItem(withTag: offset)
    }
}

/// 角色菜单文案：键即简体中文原文，必须走 L10n 才能被审计脚本扫到。
private func roleTitle(_ role: DuplicateRole) -> String {
    switch role {
    case .king: L10n.t("保留")
    case .alternate: L10n.t("真重复")
    case .ignored: L10n.t("误报")
    }
}
