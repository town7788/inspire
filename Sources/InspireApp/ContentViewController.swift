import AppKit
import Foundation
import InspireCore

/// 内容区 → 侧栏拖拽载荷类型：data 为 JSON 编码的素材 ID 数组。
enum ItemDragType {
    static let pasteboardType = NSPasteboard.PasteboardType("com.inspire.item-ids")

    static func encode(_ ids: [String]) -> Data? {
        try? JSONSerialization.data(withJSONObject: ids)
    }

    static func decode(_ data: Data) -> [String]? {
        guard let arr = try? JSONSerialization.jsonObject(with: data) as? [String] else {
            return nil
        }
        return arr.filter { !$0.isEmpty }
    }
}

/// 空态场景：内容区只拿到条目列表，自己分不清「搜不到」和「文件夹空」，
/// 由宿主在刷新时告知（未接线时退化为 `.library`，不会把词说错）。
enum ContentEmptyContext {
    case library
    case search(String)
    case folder
}

/// 内容区：NSCollectionView + 三布局 + 排序 + 网格数据源。
final class ContentViewController: NSViewController, NSCollectionViewDataSource,
    NSCollectionViewDelegate, NSCollectionViewDelegateFlowLayout
{
    var onSelectionChange: (([String]) -> Void)?
    var onOpenDetail: ((String) -> Void)?
    var onTogglePreview: ((String) -> Void)?
    /// Finder fileURL 拖入内容区 = 导入（侧栏文件夹拖入仍是 M2 加归属）。
    var onExternalFileDrop: (([URL]) -> Void)?
    /// 右键素材动作（打开/入夹/评分/回收站…详见 `ItemContextAction`）。
    var onContextAction: ((ItemContextAction) -> Void)?
    var onContextStar: ((Int) -> Void)?
    /// 内联重命名提交（id, 新名）：落库由主控制器负责，内容区只管交互。
    var onRenameCommit: ((String, String) -> Void)?
    /// 当前视图语义：回收站视图换一套右键动作。
    var menuView: ContextMenuView = .library
    /// 空态文案的场景来源，由宿主在刷新时设置。
    var emptyContext: ContentEmptyContext = .library {
        didSet { updateEmptyState() }
    }

    private let env: AppEnvironment
    private let layout = ContentGridLayout()
    private let collectionView = ItemContextMenuView()
    private let scrollView = NSScrollView()
    private let emptyLabel = NSTextField(labelWithString: "")
    /// 列表模式表头（S1.3）：五列点击排序，当前列显示箭头。
    private let listHeader = ListHeaderBar()
    private var headerHeight: NSLayoutConstraint!

    private(set) var visibleItems: [ItemMetadata] = []
    private(set) var layoutMode: ContentLayoutMode = .grid
    private(set) var sortMode: SortMode = .name
    private(set) var sortDescending = false
    private var selectedIDs: Set<String> = []
    /// 待进入内联编辑的素材：该格可能还没上屏，配置时按此标记补一次 beginRename。
    private var renamingID: String?

    // 外观开关（S1.5）：偏好设置改动后由宿主调 refreshAppearanceFromSettings 即时生效。
    private var showsName = true
    private var showsSize = true
    private var thumbnailBackground: ThumbnailBackground = .black
    private var isHoverPreviewEnabled = true
    private var isBWPreviewEnabled = false

    // 随机的稳定序：只在换视图/用户重新点「随机」时重洗，否则滚动刷新一次就跳一遍。
    private var randomRanks: [String: Int] = [:]
    private var randomSourceIDs: Set<String> = []
    private var randomNeedsReshuffle = true

    // 悬停预览（S2.5）：延迟 350ms 弹无边框面板显示放大静态图，移出即隐。
    private let hoverDelay: TimeInterval = 0.35
    private var hoverTimer: Timer?
    private var hoverPanel: NSPanel?
    private var hoverImageView: NSImageView?
    private var hoverPreviewID: String?
    /// 悬停中的单元：异步缩略图回调只捕获 self，再由这里取宿主——
    /// `any ItemCellHosting` 不是 Sendable，直接捕获进回调会踩并发检查。
    private weak var hoverHost: (any ItemCellHosting)?

    // 缩放滑杆拖动（S2.3）：宽度先落内存，布局失效按 80ms 合并（见 setCellWidth）。
    private static let cellWidthThrottle: TimeInterval = 0.08
    private var pendingCellWidth: CGFloat?
    private var cellWidthApplyTime: TimeInterval = 0
    private var cellWidthFlushTimer: Timer?

    init(env: AppEnvironment) {
        self.env = env
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        let root = ContentDropRootView()
        root.onExternalFileDrop = { [weak self] urls in
            self?.onExternalFileDrop?(urls)
        }
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .noBorder
        scrollView.autohidesScrollers = true

        collectionView.isSelectable = true
        collectionView.allowsMultipleSelection = true
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.backgroundColors = [.windowBackgroundColor]
        collectionView.contextMenuProvider = { [weak self] event in
            self?.makeItemContextMenu(for: event)
        }
        collectionView.register(
            ItemCell.self, forItemWithIdentifier: ItemCell.reuseIdentifier)

        layout.mode = .grid
        layout.preferredItemWidth = 200
        layout.setItemSizeProvider { [weak self] ip in
            self?.aspectSize(at: ip) ?? CGSize(width: 1, height: 1)
        }
        collectionView.collectionViewLayout = layout

        let clip = NSClipView()
        clip.documentView = collectionView
        scrollView.contentView = clip
        scrollView.documentView = collectionView

        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center
        // 两行：第一行说处境，第二行说下一步，单行会被截成「空库或」。
        emptyLabel.maximumNumberOfLines = 0
        emptyLabel.lineBreakMode = .byWordWrapping
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyLabel.isHidden = true

        listHeader.translatesAutoresizingMaskIntoConstraints = false
        listHeader.isHidden = true
        listHeader.onSelectMode = { [weak self] mode in
            self?.toggleSort(mode: mode)
        }

        root.addSubview(listHeader)
        root.addSubview(scrollView)
        root.addSubview(emptyLabel)
        headerHeight = listHeader.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            listHeader.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            listHeader.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            listHeader.topAnchor.constraint(equalTo: root.topAnchor),
            headerHeight,
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: listHeader.bottomAnchor),
            scrollView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            emptyLabel.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: root.centerYAnchor),
            emptyLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 360),
        ])
        applyAppearanceSettings()
        updateHeaderVisibility()
        view = root
    }

    // MARK: - Finder drop（导入）

    /// 主内容区根视图：注册 fileURL 拖入 = 导入。
    /// 子视图（网格/滚动）未注册该类型时，拖拽命中会沿祖先链落到本视图；
    /// 侧栏文件夹行仍单独注册自己的类型，语义不变（M2 加归属）。
    private final class ContentDropRootView: NSView {
        var onExternalFileDrop: (([URL]) -> Void)?

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            registerForDraggedTypes([.fileURL])
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            accepts(sender) ? .copy : []
        }

        override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
            accepts(sender) ? .copy : []
        }

        override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
            accepts(sender)
        }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            let urls = fileURLs(from: sender.draggingPasteboard)
            guard !urls.isEmpty else { return false }
            onExternalFileDrop?(urls)
            return true
        }

        private func accepts(_ info: NSDraggingInfo) -> Bool {
            info.draggingPasteboard.canReadObject(
                forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        }

        private func fileURLs(from pb: NSPasteboard) -> [URL] {
            (pb.readObjects(forClasses: [NSURL.self], options: [
                .urlReadingFileURLsOnly: true
            ]) as? [URL]) ?? []
        }
    }

    // MARK: - 右键菜单（T1）

    /// 命中项才出菜单：空白处/空选返回 nil（`ContextMenuPolicy` 对 0 选中也给空集合）。
    /// 右键未选中项时先落单选，让「作用于全部选中」的语义有所指（与 Finder 一致）。
    private func makeItemContextMenu(for event: NSEvent) -> NSMenu? {
        let point = collectionView.convert(event.locationInWindow, from: nil)
        guard let ip = collectionView.indexPathForItem(at: point),
            ip.item >= 0, ip.item < visibleItems.count
        else { return nil }
        if !collectionView.selectionIndexPaths.contains(ip) {
            select(ids: [visibleItems[ip.item].id])
        }
        let count = selectedIDsArray().count
        let actions = ContextMenuPolicy.actions(for: menuView, selectionCount: count)
        guard !actions.isEmpty else { return nil }
        return ItemContextMenuBuilder.makeMenu(
            actions: actions, selectionCount: count, target: self,
            itemSelector: #selector(itemContextMenuAction(_:)),
            starSelector: #selector(itemContextMenuStar(_:)))
    }

    @objc private func itemContextMenuAction(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
            let action = ItemContextAction(rawValue: raw)
        else { return }
        onContextAction?(action)
    }

    @objc private func itemContextMenuStar(_ sender: NSMenuItem) {
        onContextStar?(sender.tag)
    }

    // MARK: - 数据

    func setLayoutMode(_ mode: ContentLayoutMode) {
        layoutMode = mode
        switch mode {
        case .waterfall:
            layout.mode = .waterfall
        case .grid:
            layout.mode = .grid
        case .justified:
            layout.mode = .justified
        case .list:
            layout.mode = .list
        }
        updateHeaderVisibility()
        collectionView.reloadData()
        updateEmptyState()
    }

    /// 列表表头只在列表模式占高度；其余模式高度归零，滚动区贴回顶部。
    private func updateHeaderVisibility() {
        let isList = layoutMode == .list
        listHeader.isHidden = !isList
        headerHeight.constant = isList ? ListHeaderBar.preferredHeight : 0
        if isList { updateSortIndicators() }
    }

    func setSortMode(_ mode: SortMode) {
        setSortMode(mode, descending: mode.startsDescending)
    }

    func setSortMode(_ mode: SortMode, descending: Bool) {
        if mode == .random {
            randomNeedsReshuffle = true
        }
        sortMode = mode
        // 随机没有方向语义，箭头一律归零，避免表头给出假的升/降序暗示。
        sortDescending = mode == .random ? false : descending
        resort()
        updateSortIndicators()
    }

    /// 表头点击：换列走该列自然方向，同列再点翻转。
    private func toggleSort(mode: SortMode) {
        if mode == .random {
            setSortMode(.random)
            return
        }
        if mode == sortMode {
            setSortMode(mode, descending: !sortDescending)
        } else {
            setSortMode(mode, descending: mode.startsDescending)
        }
    }

    private func updateSortIndicators() {
        listHeader.show(mode: sortMode, descending: sortDescending)
    }

    /// 偏好设置保存后由宿主调用：重读四个外观开关并重刷可见格（S1.5）。
    func refreshAppearanceFromSettings() {
        applyAppearanceSettings()
        collectionView.reloadData()
        layout.invalidateLayout()
    }

    private func applyAppearanceSettings() {
        let settings = env.settings
        showsName = settings.showName
        showsSize = settings.showSize
        thumbnailBackground = settings.thumbnailBackground
        isHoverPreviewEnabled = settings.hoverPreviewEnabled
        isBWPreviewEnabled = settings.bwPreviewEnabled
        if !isHoverPreviewEnabled {
            cancelHoverPreview()
        }
    }

    /// 工具栏缩放滑杆：只改列宽目标，不重建数据（瀑布/网格即时生效，列表忽略）。
    /// 连续拖动时每个鼠标事件都全量重排会让大库掉帧，故失效按 80ms 合并、
    /// 尾随再补一次（否则松手停在最后的宽度不上屏）。
    func setCellWidth(_ width: CGFloat) {
        pendingCellWidth = min(max(width, ContentViewController.minCellWidth),
            ContentViewController.maxCellWidth)
        applyPendingCellWidthIfDue()
    }

    private func applyPendingCellWidthIfDue() {
        guard let pending = pendingCellWidth else { return }
        let elapsed = ProcessInfo.processInfo.systemUptime - cellWidthApplyTime
        guard elapsed >= Self.cellWidthThrottle else {
            scheduleCellWidthFlush(after: Self.cellWidthThrottle - elapsed)
            return
        }
        pendingCellWidth = nil
        cellWidthFlushTimer?.invalidate()
        cellWidthFlushTimer = nil
        cellWidthApplyTime = ProcessInfo.processInfo.systemUptime
        layout.preferredItemWidth = pending
    }

    private func scheduleCellWidthFlush(after delay: TimeInterval) {
        guard cellWidthFlushTimer == nil else { return }
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            // Timer 回调在主线程 runloop，闭包本身 nonisolated——显式断言。
            MainActor.assumeIsolated {
                self?.cellWidthFlushTimer = nil
                self?.applyPendingCellWidthIfDue()
            }
        }
        // common mode：滑杆拖动的 eventTracking 期间也要能补上尾随那一帧。
        RunLoop.current.add(timer, forMode: .common)
        cellWidthFlushTimer = timer
    }

    static let minCellWidth: CGFloat = 80
    static let maxCellWidth: CGFloat = 320

    /// 用当前可见集合刷新（搜索/筛选/智能视图结果）。
    func setItems(_ items: [ItemMetadata], preserveSelection: Bool = true) {
        cancelHoverPreview()
        visibleItems = sorted(items)
        if !preserveSelection {
            selectedIDs = []
        } else {
            let ids = Set(visibleItems.map(\.id))
            selectedIDs = selectedIDs.intersection(ids)
        }
        collectionView.reloadData()
        // reloadData 会清掉 collectionView 的选中描边，但模型里的选中集还在：
        // 不回填就会出现「整理动作后选中态消失、检查器却还显示旧素材」。
        syncSelectionToCollectionView()
        updateEmptyState()
        layout.invalidateLayout()
        notifySelection()
    }

    private func syncSelectionToCollectionView() {
        var paths: Set<IndexPath> = []
        for (i, item) in visibleItems.enumerated() where selectedIDs.contains(item.id) {
            paths.insert(IndexPath(item: i, section: 0))
        }
        collectionView.selectionIndexPaths = paths
    }

    func reloadFromEnvironment(preserveSelection: Bool = true) {
        setItems(env.items, preserveSelection: preserveSelection)
    }

    func selectedIDsArray() -> [String] {
        let rows = collectionView.selectionIndexPaths.map(\.item).sorted()
        return rows.compactMap { idx in
            guard idx >= 0, idx < visibleItems.count else { return nil }
            return visibleItems[idx].id
        }
    }

    /// 颜色筛选等「重排」后回到顶部：否则用户停在旧滚动位置，看不到最相关的匹配。
    func scrollToTop() {
        guard !visibleItems.isEmpty else { return }
        collectionView.scrollToItems(
            at: [IndexPath(item: 0, section: 0)], scrollPosition: .top)
    }

    func select(ids: Set<String>, scroll: Bool = false) {
        selectedIDs = ids
        var paths: Set<IndexPath> = []
        for (i, item) in visibleItems.enumerated() where ids.contains(item.id) {
            paths.insert(IndexPath(item: i, section: 0))
        }
        collectionView.selectionIndexPaths = paths
        if scroll, let first = paths.sorted(by: { $0.item < $1.item }).first {
            collectionView.scrollToItems(
                at: [first], scrollPosition: [.nearestHorizontalEdge, .nearestVerticalEdge])
        }
        notifySelection()
    }

    func item(at index: Int) -> ItemMetadata? {
        guard index >= 0, index < visibleItems.count else { return nil }
        return visibleItems[index]
    }

    func selectedIndex() -> Int? {
        collectionView.selectionIndexPaths.map(\.item).min()
    }

    func moveSelection(by delta: Int) {
        guard !visibleItems.isEmpty else { return }
        let current = selectedIndex() ?? (delta > 0 ? -1 : visibleItems.count)
        let next = min(max(current + delta, 0), visibleItems.count - 1)
        select(ids: [visibleItems[next].id], scroll: true)
    }

    func currentSelection() -> String? {
        selectedIDsArray().first
    }

    // MARK: - 内联重命名

    /// 对首个选中项起内联编辑。格未上屏时只标记，交给 dataSource 配置时补。
    func beginInlineRename() {
        guard let id = selectedIDsArray().first,
            let index = visibleItems.firstIndex(where: { $0.id == id })
        else { return }
        // 列表行没有内联编辑字段（T15 删掉了 ItemListCellView）：重命名转给检查器标题，
        // 聚焦并全选。检查器没在展示这条素材时退化成重命名面板——
        // 点了右键「重命名」却什么都不发生是最糟的结果。
        if layoutMode == .list {
            let meta = visibleItems[index]
            if InspectorRenameBridge.focusTitle(for: meta.name, from: self) { return }
            presentRenamePrompt(for: meta)
            return
        }
        renamingID = id
        let ip = IndexPath(item: index, section: 0)
        collectionView.scrollToItems(
            at: [ip], scrollPosition: [.nearestHorizontalEdge, .nearestVerticalEdge])
        collectionView.layoutSubtreeIfNeeded()
        if let cell = collectionView.item(at: ip) as? ItemCell {
            cell.beginRename()
        } else {
            collectionView.reloadItems(at: [ip])
        }
    }

    /// 列表模式的重命名兜底：就地取一个新名字，提交仍走 `onRenameCommit`（落库路径不变）。
    private func presentRenamePrompt(for meta: ItemMetadata) {
        guard let window = view.window else { return }
        let alert = NSAlert()
        alert.messageText = "重命名"
        alert.addButton(withTitle: "重命名")
        alert.addButton(withTitle: "取消")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.stringValue = meta.name
        alert.accessoryView = field
        alert.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                guard response == .alertFirstButtonReturn else { return }
                let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty, name != meta.name else { return }
                self?.onRenameCommit?(meta.id, name)
            }
        }
    }

    private func commitRename(id: String, name: String) {
        renamingID = nil
        // 落库会 reloadData 并复用正在编辑的格：等编辑会话收尾后再回调。
        DispatchQueue.main.async { [weak self] in
            self?.onRenameCommit?(id, name)
        }
    }

    /// 给新建/复用的格接上重命名回调，并按 `renamingID` 决定是否立刻起编辑。
    private func wireRename(for cell: ItemCell, id: String) {
        cell.onRename = { [weak self] name in
            self?.commitRename(id: id, name: name)
        }
        cell.onRenameEnd = { [weak self] in
            guard let self, self.renamingID == id else { return }
            self.renamingID = nil
        }
        guard renamingID == id else { return }
        // beginRename 要接管第一响应者，必须等这一轮布局把格放上屏。
        DispatchQueue.main.async { [weak cell] in
            cell?.beginRename()
        }
    }

    func resort() {
        visibleItems = sorted(visibleItems)
        collectionView.reloadData()
        select(ids: selectedIDs)
        layout.invalidateLayout()
    }

    private func notifySelection() {
        onSelectionChange?(selectedIDsArray())
    }

    private func updateEmptyState() {
        emptyLabel.isHidden = !visibleItems.isEmpty
        guard visibleItems.isEmpty else { return }
        emptyLabel.stringValue = emptyStateText
    }

    /// 四种空态各有各的下一步：库空要导入、搜不到要换词、文件夹空要归入、
    /// 回收站空是正常状态（它是删完的结果，不是没有素材）。
    private var emptyStateText: String {
        if env.items.isEmpty {
            return "素材库还是空的\n拖文件到这里，或用「导入…」添加素材"
        }
        if menuView == .trash {
            return "回收站是空的\n删除的素材会先放在这里"
        }
        switch emptyContext {
        case let .search(keyword):
            let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty
                ? "没有匹配的素材\n换个关键词试试"
                : "没有匹配「\(trimmed)」的素材\n换个关键词试试"
        case .folder:
            return "这个文件夹还没有素材\n把素材拖到左侧文件夹上即可归入"
        case .library:
            return "当前视图没有素材\n换一个视图或清除筛选条件"
        }
    }

    private func aspectSize(at ip: IndexPath) -> CGSize {
        guard ip.item < visibleItems.count else { return CGSize(width: 1, height: 1) }
        let m = visibleItems[ip.item]
        if m.width > 0, m.height > 0 {
            return CGSize(width: m.width, height: m.height)
        }
        return CGSize(width: 1, height: 1)
    }

    private func sorted(_ items: [ItemMetadata]) -> [ItemMetadata] {
        switch sortMode {
        case .random:
            ensureRandomRanks(for: items)
            return items.sorted { (randomRanks[$0.id] ?? 0) < (randomRanks[$1.id] ?? 0) }
        case .name:
            return items.sorted { a, b in
                let cmp = a.name.localizedCaseInsensitiveCompare(b.name)
                if cmp != .orderedSame {
                    return sortDescending ? cmp == .orderedDescending : cmp == .orderedAscending
                }
                return a.id < b.id
            }
        case .dateAdded:
            return items.sorted {
                Self.ordered($0.btime, $1.btime, descending: sortDescending) ?? ($0.id < $1.id)
            }
        case .size:
            return items.sorted {
                Self.ordered($0.size, $1.size, descending: sortDescending) ?? ($0.id < $1.id)
            }
        case .ext:
            return items.sorted { a, b in
                let cmp = a.ext.localizedCaseInsensitiveCompare(b.ext)
                if cmp != .orderedSame {
                    return sortDescending ? cmp == .orderedDescending : cmp == .orderedAscending
                }
                return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
            }
        case .star:
            return items.sorted {
                Self.ordered($0.star ?? -1, $1.star ?? -1, descending: sortDescending)
                    ?? ($0.id < $1.id)
            }
        case .dimension:
            return items.sorted {
                let a = Int64($0.width) * Int64($0.height)
                let b = Int64($1.width) * Int64($1.height)
                return Self.ordered(a, b, descending: sortDescending) ?? ($0.id < $1.id)
            }
        }
    }

    /// 主键相等返回 nil，交给调用方按 id 兜底：否则等值项的顺序取决于排序实现，重排会抖动。
    private static func ordered<T: Comparable>(_ a: T, _ b: T, descending: Bool) -> Bool? {
        if a == b { return nil }
        return descending ? a > b : a < b
    }

    /// 随机序：可见集没变就沿用上次的排名表，换视图（可见集变了）或用户重点「随机」才重洗。
    private func ensureRandomRanks(for items: [ItemMetadata]) {
        let ids = Set(items.map(\.id))
        guard randomNeedsReshuffle || ids != randomSourceIDs else { return }
        randomNeedsReshuffle = false
        randomSourceIDs = ids
        var ranks: [String: Int] = [:]
        ranks.reserveCapacity(items.count)
        for (offset, item) in items.shuffled().enumerated() {
            ranks[item.id] = offset
        }
        randomRanks = ranks
    }

    // MARK: - Drag source（拖素材到侧栏文件夹）

    /// 实现此 data source 方法即由 NSCollectionView 自行 beginDraggingSession。
    /// 载荷 = 选中集合的 ID（拖拽项在选中内时带全部选中，否则只带该单项）。
    func collectionView(
        _ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath
    ) -> NSPasteboardWriting? {
        guard indexPath.item >= 0, indexPath.item < visibleItems.count else { return nil }
        let draggedID = visibleItems[indexPath.item].id
        let selected = selectedIDsArray()
        let ids = selected.contains(draggedID) ? selected : [draggedID]
        let item = NSPasteboardItem()
        if let data = ItemDragType.encode(ids) {
            item.setData(data, forType: ItemDragType.pasteboardType)
        }
        item.setString(ids.joined(separator: "\n"), forType: .string)
        return item
    }

    // MARK: - NSCollectionViewDataSource

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int)
        -> Int
    {
        visibleItems.count
    }

    func collectionView(
        _ collectionView: NSCollectionView,
        itemForRepresentedObjectAt indexPath: IndexPath
    ) -> NSCollectionViewItem {
        let item: NSCollectionViewItem
        if layoutMode == .list {
            collectionView.register(
                ListRowView.self, forItemWithIdentifier: ListRowView.reuseIdentifier)
            item = collectionView.makeItem(
                withIdentifier: ListRowView.reuseIdentifier, for: indexPath)
        } else {
            collectionView.register(
                ItemCell.self, forItemWithIdentifier: ItemCell.reuseIdentifier)
            item = collectionView.makeItem(
                withIdentifier: ItemCell.reuseIdentifier, for: indexPath)
        }
        guard let host = item as? ItemCellHosting else { return item }
        let meta = visibleItems[indexPath.item]
        host.representedID = meta.id
        wireHover(for: host, id: meta.id)
        applyAppearance(to: host, meta: meta)
        configureThumbnail(for: host, meta: meta)
        if let cell = host as? ItemCell {
            wireRename(for: cell, id: meta.id)
            wireHoverBadge(for: cell, id: meta.id)
        }
        return item
    }

    /// 缩略图：缓存命中直接上屏，未命中发一次异步解码；回调到点前重新校验 `representedID`。
    private func configureThumbnail(for host: ItemCellHosting, meta: ItemMetadata) {
        if let hit = ThumbnailCache.shared.cached(id: meta.id) {
            host.configure(with: meta, thumbnail: displayThumbnail(hit, id: meta.id))
            return
        }
        host.configure(with: meta, thumbnail: nil)
        guard let store = env.store else { return }
        ThumbnailCache.shared.request(id: meta.id, store: store) { [weak self, weak host] image in
            guard let host, host.representedID == meta.id else { return }
            host.setThumbnail(self?.displayThumbnail(image, id: meta.id) ?? image)
        }
    }

    /// 黑白预览只在开关打开时生效：灰度结果由 `ThumbnailGrayscale` 缓存，
    /// 滚动路径命中的是缓存里的灰度图，不重复转。
    private func displayThumbnail(_ image: NSImage?, id: String) -> NSImage? {
        guard let image, isBWPreviewEnabled else { return image }
        return ThumbnailGrayscale.image(image, id: id)
    }

    // MARK: - Selection / double-click

    private var lastIndex: Int?
    private var lastClickTime: TimeInterval = 0

    func collectionViewSelectionDidChange(_ notification: Notification) {
        selectedIDs = Set(selectedIDsArray())
        notifySelection()
    }

    func collectionView(
        _ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>
    ) {
        selectedIDs = Set(selectedIDsArray())
        notifySelection()
        let now = Date().timeIntervalSinceReferenceDate
        if let first = indexPaths.map(\.item).min(),
            now - lastClickTime < 0.35,
            first == lastIndex
        {
            lastIndex = nil
            lastClickTime = 0
            if first < visibleItems.count {
                onOpenDetail?(visibleItems[first].id)
            }
        } else {
            lastIndex = indexPaths.map(\.item).min()
            lastClickTime = now
        }
    }

    func collectionView(
        _ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>
    ) {
        selectedIDs = Set(selectedIDsArray())
        notifySelection()
    }

    func collectionView(
        _ collectionView: NSCollectionView, willDisplay cell: NSCollectionViewItem,
        forItemAt indexPath: IndexPath
    ) {
        guard let host = cell as? ItemCellHosting else { return }
        guard indexPath.item >= 0, indexPath.item < visibleItems.count else { return }
        let meta = visibleItems[indexPath.item]
        host.representedID = meta.id
        wireHover(for: host, id: meta.id)
        if let cell = host as? ItemCell {
            wireHoverBadge(for: cell, id: meta.id)
        }
        applyAppearance(to: host, meta: meta)
        configureThumbnail(for: host, meta: meta)
        guard let store = env.store else { return }
        // 可视区预取（S2.3）：当前项邻域提前解码灌缓存。
        let lo = max(0, indexPath.item - Self.prefetchRadius)
        let hi = min(visibleItems.count - 1, indexPath.item + Self.prefetchRadius)
        if lo <= hi {
            ThumbnailCache.shared.prefetch(
                ids: (lo...hi).map { visibleItems[$0].id }, store: store)
        }
    }

    /// 离屏取消（S2.3）：丢弃该 id 待发回调；未开跑的解码跳过 IO。
    /// 仅当 cell 仍代表该 index path 的素材时才取消，避免复用后错杀新请求。
    func collectionView(
        _ collectionView: NSCollectionView, didEndDisplaying cell: NSCollectionViewItem,
        forItemAt indexPath: IndexPath
    ) {
        guard indexPath.item >= 0, indexPath.item < visibleItems.count,
            let host = cell as? ItemCellHosting,
            host.representedID == visibleItems[indexPath.item].id
        else { return }
        ThumbnailCache.shared.cancel(id: visibleItems[indexPath.item].id)
    }

    /// 预取邻域半径（可视区外一侧提前解码的行数）。
    private static let prefetchRadius = 16

    // MARK: - 外观（S1.5）

    /// 名称/尺寸/缩略图衬底全在配置时同步：这些开关改完要「立刻看到」，不能等下一次滚动。
    /// 列表行只吃「显示名称」与缩略图衬底——尺寸列是列表本身的列，不受「显示尺寸行」开关管。
    private func applyAppearance(to host: ItemCellHosting, meta: ItemMetadata) {
        host.titleLabel.isHidden = !showsName
        // 衬底图要透出衬底色，否则 NSImageView 自身的 windowBackground 会盖住黑/网格。
        host.thumbnailView.layer?.backgroundColor = NSColor.clear.cgColor
        let backdrop = backdropView(for: host)
        backdrop.background = thumbnailBackground
        guard let cell = host as? ItemCell else { return }
        let badge = sizeBadge(for: cell)
        if showsSize, let text = Self.metricText(for: meta) {
            badge.text = text
            badge.isHidden = false
        } else {
            badge.isHidden = true
        }
    }

    private func backdropView(for host: ItemCellHosting) -> ThumbnailBackdropView {
        if let existing = host.view.subviews.first(where: { $0 is ThumbnailBackdropView })
            as? ThumbnailBackdropView
        {
            return existing
        }
        let view = ThumbnailBackdropView()
        view.translatesAutoresizingMaskIntoConstraints = false
        host.view.addSubview(view, positioned: .below, relativeTo: host.thumbnailView)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: host.thumbnailView.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: host.thumbnailView.trailingAnchor),
            view.topAnchor.constraint(equalTo: host.thumbnailView.topAnchor),
            view.bottomAnchor.constraint(equalTo: host.thumbnailView.bottomAnchor),
        ])
        return view
    }

    private func sizeBadge(for cell: ItemCell) -> ThumbnailSizeBadge {
        if let existing = cell.view.subviews.first(where: { $0 is ThumbnailSizeBadge })
            as? ThumbnailSizeBadge
        {
            return existing
        }
        let badge = ThumbnailSizeBadge()
        badge.translatesAutoresizingMaskIntoConstraints = false
        cell.view.addSubview(badge)
        NSLayoutConstraint.activate([
            badge.trailingAnchor.constraint(
                equalTo: cell.thumbnailView.trailingAnchor, constant: -4),
            badge.bottomAnchor.constraint(
                equalTo: cell.thumbnailView.bottomAnchor, constant: -4),
        ])
        return badge
    }

    /// 尺寸行：有像素宽高就报宽高，视频/文档这类没解出尺寸的退回文件大小。
    private static func metricText(for meta: ItemMetadata) -> String? {
        if meta.width > 0, meta.height > 0 {
            return "\(meta.width)×\(meta.height)"
        }
        guard meta.size > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: meta.size, countStyle: .file)
    }

    // MARK: - Hover preview（M8）

    /// 悬停角标（放大镜+）点击 = 打开详情：转成 `onOpenDetail`，与双击走同一条路。
    private func wireHoverBadge(for cell: ItemCell, id: String) {
        cell.onHoverBadgeClick = { [weak self] in
            self?.onOpenDetail?(id)
        }
    }

    private func wireHover(for cell: ItemCellHosting, id: String) {
        cell.onHoverStart = { [weak self, weak cell] in
            self?.scheduleHoverPreview(cell: cell, id: id)
        }
        cell.onHoverEnd = { [weak self] in
            self?.cancelHoverPreview()
        }
    }

    private func scheduleHoverPreview(cell: ItemCellHosting?, id: String) {
        cancelHoverPreview()
        guard isHoverPreviewEnabled, let cell else { return }
        hoverHost = cell
        let timer = Timer(timeInterval: hoverDelay, repeats: false) { [weak self] _ in
            // Timer 回调跑在主线程 runloop，但闭包本身 nonisolated——显式断言。
            MainActor.assumeIsolated {
                self?.showHoverPreview(id: id)
            }
        }
        // common mode：滚动/菜单跟踪期间也能触发。
        RunLoop.current.add(timer, forMode: .common)
        hoverTimer = timer
    }

    private func cancelHoverPreview() {
        hoverTimer?.invalidate()
        hoverTimer = nil
        hoverPreviewID = nil
        hoverHost = nil
        hoverPanel?.orderOut(nil)
    }

    private func showHoverPreview(id: String) {
        hoverTimer = nil
        // 悬停期间 cell 被复用/滚动出屏则放弃。
        guard let cell = hoverHost, cell.representedID == id, view.window != nil else { return }
        guard let image = ThumbnailCache.shared.cached(id: id) else {
            // 缓存未命中（消 M2 残余③竞态）：先记 hover 目标再发请求——
            // 旧序是先 request 后赋值，异步回调若先到会因 hoverPreviewID
            // 尚未就位被丢弃，丢一帧。到达后须仍悬停同一项且 cell 未复用。
            guard let store = env.store else { return }
            hoverPreviewID = id
            hoverHost = cell
            ThumbnailCache.shared.request(id: id, store: store) { [weak self] image in
                guard let self, self.hoverPreviewID == id, let image else { return }
                guard let host = self.hoverHost, host.representedID == id else { return }
                let shown = self.displayThumbnail(image, id: id) ?? image
                self.presentHoverPreview(image: shown, cell: host, id: id)
            }
            return
        }
        // 悬停放大跟随黑白预览：灰网格上弹一张彩图，看着像没生效。
        presentHoverPreview(image: displayThumbnail(image, id: id) ?? image, cell: cell, id: id)
    }

    private func presentHoverPreview(image: NSImage, cell: ItemCellHosting, id: String) {
        // cell 已被复用给别的素材则不展示（防错锚点帧）。
        guard cell.representedID == id, let window = view.window else { return }
        let panel = hoverPanel ?? makeHoverPanel()
        hoverPanel = panel
        let imageView = hoverImageView
        hoverPreviewID = id

        let maxDim: CGFloat = 280
        let size = image.size
        var scale = maxDim
        if size.width > 0, size.height > 0 {
            scale = min(maxDim / size.width, maxDim / size.height, 4)
        }
        let panelSize = CGSize(
            width: max(size.width * scale, 40), height: max(size.height * scale, 40))
        imageView?.image = image

        // 锚在 cell 右侧，越界翻到左侧；不抢焦点（nonactivatingPanel）。
        let cellInWindow = cell.view.convert(cell.view.bounds, to: nil)
        var origin = window.convertToScreen(cellInWindow).origin
        origin.x += cellInWindow.width + 8
        let visible = NSScreen.main?.visibleFrame ?? window.frame
        if origin.x + panelSize.width > visible.maxX {
            origin.x = window.convertToScreen(cellInWindow).origin.x - panelSize.width - 8
        }
        origin.y = min(origin.y, visible.maxY - panelSize.height)
        origin.y = max(origin.y, visible.minY)
        panel.setFrame(
            NSRect(origin: origin, size: panelSize), display: true)
        panel.orderFront(nil)
    }

    private func makeHoverPanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 280, height: 280),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let imageView = NSImageView()
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.frame = NSRect(x: 0, y: 0, width: 280, height: 280)
        panel.contentView = imageView
        hoverImageView = imageView
        return panel
    }
}

/// 右键菜单必须在命中那一刻知道点的是哪一格，`NSView.menu(for:)` 是唯一带事件位置的入口；
/// 因此菜单按需构建而不是预先挂一个静态 `menu`（静态菜单拿不到被点的项）。
final class ItemContextMenuView: NSCollectionView {
    var contextMenuProvider: ((NSEvent) -> NSMenu?)?

    override func menu(for event: NSEvent) -> NSMenu? {
        contextMenuProvider?(event) ?? super.menu(for: event)
    }
}

/// 缩略图衬底：透明素材（截图/PNG）在纯黑下看不见边缘，故底色可选；网格是通行的透明图提示。
final class ThumbnailBackdropView: NSView {
    var background: ThumbnailBackground = .black {
        didSet {
            if oldValue != background { needsDisplay = true }
        }
    }

    override var isFlipped: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds
        guard rect.width > 0, rect.height > 0 else { return }
        let path = NSBezierPath(
            roundedRect: rect, xRadius: GridAppearance.cornerRadius,
            yRadius: GridAppearance.cornerRadius)
        switch background {
        case .black:
            NSColor.black.setFill()
            path.fill()
        case .white:
            NSColor.white.setFill()
            path.fill()
        case .gray:
            NSColor(white: 0.55, alpha: 1).setFill()
            path.fill()
        case .grid:
            NSColor.white.setFill()
            path.fill()
            path.addClip()
            let step: CGFloat = 8
            NSColor(white: 0.82, alpha: 1).setFill()
            var row = 0
            var y = rect.minY
            while y < rect.maxY {
                var x = rect.minX + (row % 2 == 0 ? 0 : step)
                while x < rect.maxX {
                    NSRect(x: x, y: y, width: step, height: step).fill()
                    x += step * 2
                }
                y += step
                row += 1
            }
        }
    }
}

/// 缩略图右下角的尺寸角标（S1.5 的「显示尺寸行」）：贴在缩略图上，不占名称/星级那一行。
final class ThumbnailSizeBadge: NSView {
    private let label = NSTextField(labelWithString: "")

    var text: String {
        get { label.stringValue }
        set { label.stringValue = newValue }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
        layer?.cornerRadius = 3

        label.font = .monospacedDigitSystemFont(ofSize: 9, weight: .medium)
        label.textColor = .white
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 1),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

/// 列表模式表头：五列点击排序，当前列右侧显示 ▲/▼。
final class ListHeaderBar: NSView {
    static let preferredHeight: CGFloat = 24

    var onSelectMode: ((SortMode) -> Void)?

    /// 列宽与行视图共用 `ListColumns`：两处各写一份数字，改一列就会错位。
    private static let columns = ListColumns.all

    private var buttons: [NSButton] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor

        var previous: NSView?
        for (index, column) in Self.columns.enumerated() {
            let button = NSButton(title: column.title, target: self, action: #selector(click(_:)))
            button.tag = index
            button.isBordered = false
            button.setButtonType(.momentaryChange)
            button.font = .systemFont(ofSize: 11)
            button.alignment = .left
            button.contentTintColor = .secondaryLabelColor
            button.translatesAutoresizingMaskIntoConstraints = false
            addSubview(button)
            buttons.append(button)

            NSLayoutConstraint.activate([
                button.topAnchor.constraint(equalTo: topAnchor, constant: 3),
                button.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
            ])
            if let width = column.width {
                button.widthAnchor.constraint(equalToConstant: width).isActive = true
            } else {
                // 名称列吃掉剩余宽度：它若按标题固有宽度收着，后面几列会随标题长度漂移。
                button.setContentHuggingPriority(.init(1), for: .horizontal)
                button.setContentCompressionResistancePriority(.init(1), for: .horizontal)
            }
            if let previous {
                button.leadingAnchor.constraint(equalTo: previous.trailingAnchor).isActive = true
            } else {
                // 缩进到行内名称文本起点（缩略图之后），标题才压在名称正上方。
                button.leadingAnchor.constraint(
                    equalTo: leadingAnchor, constant: ListColumns.nameColumnLeading
                ).isActive = true
            }
            previous = button
        }
        if let last = buttons.last {
            last.trailingAnchor.constraint(
                equalTo: trailingAnchor, constant: -ListColumns.horizontalInset
            ).isActive = true
        }

        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        addSubview(separator)
        NSLayoutConstraint.activate([
            separator.leadingAnchor.constraint(equalTo: leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(mode: SortMode, descending: Bool) {
        for (index, button) in buttons.enumerated() {
            let column = Self.columns[index]
            guard column.mode == mode, mode != .random else {
                button.title = column.title
                continue
            }
            button.title = column.title + (descending ? " ▼" : " ▲")
        }
    }

    @objc private func click(_ sender: NSButton) {
        guard sender.tag >= 0, sender.tag < Self.columns.count else { return }
        onSelectMode?(Self.columns[sender.tag].mode)
    }
}
