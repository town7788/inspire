import AppKit
import Foundation
import InspireCore

/// 查找重复窗口（spec v0.1.5 S2.3）：左侧分组、右侧组内成员、后台扫描可取消。
/// 扫描/聚合全在 `DuplicateScanner`（Core）；本层只管展示与「保留最早」的写库动作。
@MainActor
final class DuplicateWindowController: NSWindowController, NSWindowDelegate,
    NSTableViewDataSource, NSTableViewDelegate
{
    /// 成员被移到回收站后通知宿主（主窗口据此刷新库视图与索引投影）。
    var onLibraryChanged: (() -> Void)?

    private struct MemberRow {
        var id: String
        var name: String
        var btime: Int64
    }

    /// 后台扫描失败的回传载荷：`any Error` 不保证 Sendable，先收敛成值类型。
    private struct ScanFailure: Error, Sendable {
        var isCancelled: Bool
        var message: String
    }

    private let env: AppEnvironment
    private var groups: [DuplicateGroup] = []
    private var thumbnails: [String: NSImage] = [:]
    private var pendingThumbnails: Set<String> = []
    private var scanToken: OperationCancelToken?
    private var scanGeneration = 0
    private var isScanning = false
    private var lastProgressAt = Date.distantPast

    private let groupTable = NSTableView()
    private let memberTable = NSTableView()
    private let groupHeader = NSTextField(labelWithString: "重复分组")
    private let memberHeader = NSTextField(labelWithString: "本组没有成员")
    private let deleteButton = NSButton(title: "保留最早、其余移到回收站", target: nil, action: nil)
    private let rescanButton = NSButton(title: "重新扫描", target: nil, action: nil)
    private let progressLabel = NSTextField(labelWithString: "尚未扫描")
    private let summaryLabel = NSTextField(labelWithString: "")

    init(env: AppEnvironment) {
        self.env = env
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 560),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false)
        window.title = "查找重复"
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.minSize = NSSize(width: 640, height: 420)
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

        configureTable(groupTable)
        configureTable(memberTable)
        let groupScroll = scrolled(groupTable)
        let memberScroll = scrolled(memberTable)

        deleteButton.bezelStyle = .rounded
        deleteButton.target = self
        deleteButton.action = #selector(deleteExtras)
        deleteButton.isEnabled = false
        rescanButton.bezelStyle = .rounded
        rescanButton.target = self
        rescanButton.action = #selector(rescan)

        let actionRow = NSStackView(views: [NSView(), deleteButton])
        actionRow.orientation = .horizontal
        actionRow.distribution = .fill
        actionRow.translatesAutoresizingMaskIntoConstraints = false

        let leftColumn = NSStackView(views: [groupHeader, groupScroll])
        leftColumn.orientation = .vertical
        leftColumn.alignment = .leading
        leftColumn.spacing = 6
        leftColumn.translatesAutoresizingMaskIntoConstraints = false

        let rightColumn = NSStackView(views: [memberHeader, memberScroll, actionRow])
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
            actionRow.widthAnchor.constraint(equalTo: rightColumn.widthAnchor),

            bottomBar.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            bottomBar.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            bottomBar.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -10),
        ])
        updateActionState()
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
            view = DuplicateRowView()
            view.identifier = identifier
        }
        if isGroupTable {
            guard row < groups.count else { return view }
            let group = groups[row]
            view.configure(
                image: thumbnail(for: group.ids.first ?? ""),
                primary: "\(group.ids.count) 张相似",
                secondary: "最大距离 \(group.maxDistance)")
        } else {
            let members = currentMembers()
            guard row < members.count else { return view }
            let member = members[row]
            view.configure(
                image: thumbnail(for: member.id),
                primary: member.name.isEmpty ? member.id : member.name,
                secondary: "创建 \(TimeFormat.string(member.btime))")
        }
        return view
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard (notification.object as? NSTableView) === groupTable else { return }
        memberTable.reloadData()
        updateMemberHeader()
        updateActionState()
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
    }

    private func updateMemberHeader() {
        guard let index = selectedGroupIndex(), index < groups.count else {
            memberHeader.stringValue = groups.isEmpty ? "没有重复分组" : "本组没有成员"
            return
        }
        let group = groups[index]
        memberHeader.stringValue = "本组 \(group.ids.count) 项 · 最大距离 \(group.maxDistance)"
    }

    private func updateActionState() {
        let count = selectedGroupIndex().map { groups[$0].ids.count } ?? 0
        deleteButton.isEnabled = count > 1 && !isScanning
        rescanButton.isEnabled = !isScanning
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
            progressLabel.stringValue = "未打开素材库"
            return
        }
        let token = OperationCancelToken()
        scanToken = token
        scanGeneration += 1
        let generation = scanGeneration
        isScanning = true
        let totalCount = env.items.count
        groups = []
        thumbnails.removeAll()
        pendingThumbnails.removeAll()
        progressLabel.stringValue = "扫描中 0/\(totalCount)"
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
        progressLabel.stringValue = "已扫描 \(scanned)/\(total)"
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
            progressLabel.stringValue = "已扫描 \(report.hashedCount)/\(report.total)"
            let groupCount = report.groups.count
            let itemCount = report.groups.reduce(0) { $0 + $1.ids.count }
            let skippedNote =
                report.skipped.isEmpty ? "" : " · 跳过 \(report.skipped.count) 项（无法解码）"
            summaryLabel.stringValue =
                groupCount == 0
                ? "未发现重复素材\(skippedNote)"
                : "共 \(groupCount) 组 · \(itemCount) 项（距离越小越接近原图；阈值 \(DuplicateScanner.defaultThreshold)）\(skippedNote)"
            for skip in report.skipped.prefix(20) {
                NSLog("duplicate window: skip \(skip.id) (\(skip.name)): \(skip.reason)")
            }
        case .failure(let failure):
            progressLabel.stringValue = failure.isCancelled ? "扫描已取消" : "扫描失败"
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

    // MARK: - 保留最早

    @objc private func deleteExtras() {
        guard let index = selectedGroupIndex(), index < groups.count,
            let organize = env.organize
        else { return }
        let group = groups[index]
        let keepName = currentMembers().first?.name ?? ""
        let ids = Array(group.ids.dropFirst())
        guard !ids.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = "保留最早的一张，其余 \(ids.count) 项移到回收站？"
        alert.informativeText = "保留：\(keepName)。移到回收站后可从主窗口恢复。"
        alert.addButton(withTitle: "移到回收站")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            // 与导入/打标同一把写门：写 metadata 不能和它们交错。
            try StoreWriteGate.shared.withLock {
                try organize.softDelete(ids: ids)
            }
        } catch {
            NSLog("duplicate window softDelete failed: \(error)")
            let failure = NSAlert()
            failure.messageText = "移到回收站失败"
            failure.informativeText = "\(error)"
            failure.runModal()
            return
        }
        groups.remove(at: index)
        onLibraryChanged?()
        reloadTables()
        updateActionState()
    }
}

/// 单行：缩略图 + 主标题 + 副标题（分组行/成员行共用）。
private final class DuplicateRowView: NSView {
    private let thumbnailView = NSImageView()
    private let primaryLabel = NSTextField(labelWithString: "")
    private let secondaryLabel = NSTextField(labelWithString: "")

    init() {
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

        let text = NSStackView(views: [primaryLabel, secondaryLabel])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2

        let row = NSStackView(views: [thumbnailView, text])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            thumbnailView.widthAnchor.constraint(equalToConstant: 40),
            thumbnailView.heightAnchor.constraint(equalToConstant: 40),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(image: NSImage?, primary: String, secondary: String) {
        thumbnailView.image = image
        primaryLabel.stringValue = primary
        secondaryLabel.stringValue = secondary
    }
}
