import AppKit
import Foundation
import InspireCore
import UniformTypeIdentifiers

/// 主窗口：NSSplitView 三栏（侧栏 | 内容 | 检查器）+ 工具栏 + 快捷键。
/// 业务逻辑全部委托 InspireCore；本层只做绑定与交互。
final class MainViewController: NSViewController {
    private let env: AppEnvironment

    private let split = NSSplitView()
    private var sidebarPaneView: NSView?
    private var contentPaneView: NSView?
    private var inspectorPaneView: NSView?
    private var didRestorePaneWidths = false
    private var paneWidthSaveWorkItem: DispatchWorkItem?
    private let sidebar: SidebarViewController
    private let content: ContentViewController
    private let inspector: InspectorViewController

    private let toolbarSearch = NSTextField()
    private let colorHexField = NSTextField()
    private let statusLabel = NSTextField(labelWithString: "")
    private let searchField = NSSearchField()

    // 多选批量栏（状态栏左侧）：只在选中 > 1 时出现，动作复用已有实现。
    private let batchCountLabel = NSTextField(labelWithString: "")
    private let batchActionButton = NSButton()

    // 工具栏三件套（ui-p0 S2.3）：面包屑历史 / 缩放滑杆 / 布局下拉。
    private let backButton = NSButton()
    private let forwardButton = NSButton()
    private let breadcrumbLabel = NSTextField(labelWithString: "全部")
    private let zoomSlider = DragTrackingSlider()
    private let layoutButton = NSButton()
    private var history = NavigationHistory<ViewLocation>()
    /// 回放历史时不记录历史（否则前进/后退自己会写栈）。
    private var isReplayingHistory = false
    private var cellWidth = MainViewController.defaultCellWidth
    /// 滑杆拖动中：只在松手时写 UserDefaults/状态栏。
    private var isZoomDragging = false
    private var zoomSettleTimer: Timer?

    private static let defaultCellWidth: CGFloat = 200
    private static let cellWidthKey = "inspire.cellWidth"
    /// 置顶偏好：菜单勾选与窗口 level 的唯一事实源。
    private var isWindowPinned: Bool

    /// 可回放的浏览位置：智能视图与文件夹互斥，folderID 非空即文件夹视图。
    private struct ViewLocation: Equatable {
        var smart: SmartViewKind
        var folderID: String?
    }

    private var activeSmart: SmartViewKind = .all
    private var activeFolderID: String?
    private var activeSearchIDs: [String]?
    private var activeColorIDs: [String]?
    /// 当前颜色筛选的查询色（用于「再点同色取消」）。
    private var activeColorHex: String?
    private var activeFilterIDs: [String]?

    private var previewController: PreviewPanelController?
    private var detailController: DetailWindowController?
    private var quickSwitch: QuickSwitchPanelController?
    private var filterPanel: FilterPanelController?
    private var tagEditor: TagEditorPanelController?
    private var folderPick: FolderPickPanelController?
    private var aiSettings: AISettingsPanelController?
    private var pluginCenter: PluginCenterController?
    private var briefing: BriefingWindowController?
    private var preferences: PreferencesWindowController?
    private var tagManager: TagManagerWindowController?
    private var duplicateWindow: DuplicateWindowController?
    private var formatPluginHost: PluginFormatHost?
    /// 视觉索引进行中：防重入。
    private var visionIndexRunning = false
    private var collectPanel: CollectPanelController?
    /// 导入进行中：防重入 + 状态栏 n/N。
    private var isImporting = false
    /// 打标进行中：菜单禁用 + 重复触发直接忽略。
    private var isTagging = false

    // 会话内记忆布局/排序
    private var layoutMode: ContentLayoutMode {
        didSet {
            UserDefaults.standard.set(layoutMode.rawValue, forKey: "inspire.layout")
            content.setLayoutMode(layoutMode)
        }
    }
    private var sortMode: SortMode {
        didSet {
            UserDefaults.standard.set(sortMode.rawValue, forKey: "inspire.sort")
            content.setSortMode(sortMode)
        }
    }

    init(env: AppEnvironment) {
        self.env = env
        let savedLayout = ContentLayoutMode(
            rawValue: UserDefaults.standard.string(forKey: "inspire.layout") ?? "") ?? .grid
        let savedSort = SortMode(
            rawValue: UserDefaults.standard.string(forKey: "inspire.sort") ?? "") ?? .name
        self.layoutMode = savedLayout
        self.sortMode = savedSort
        // 置顶不持久化：曾被存成 true 后，用户重启即被困在浮动层级、别的程序压不到前面。
        self.isWindowPinned = false
        let storedWidth = UserDefaults.standard.double(forKey: Self.cellWidthKey)
        self.cellWidth = storedWidth > 0
            ? min(max(CGFloat(storedWidth), ContentViewController.minCellWidth),
                ContentViewController.maxCellWidth)
            : Self.defaultCellWidth
        self.sidebar = SidebarViewController(env: env)
        self.content = ContentViewController(env: env)
        self.inspector = InspectorViewController(env: env)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        let root = NSView()
        split.translatesAutoresizingMaskIntoConstraints = false
        split.dividerStyle = .thin
        // NSSplitView 默认竖向堆叠，必须显式横向（三栏并排）；
        // 不用 autosaveName：历史「堆叠态」存档会把窗口布局带毒。
        split.isVertical = true
        split.delegate = self

        // 三栏宽度只用不等式约束：等于号会把分隔线锁死，拖不动。
        // 初始位置由 applyPaneWidths 在布局后落到分隔线上。
        let sidebarView = sidebar.view
        sidebarView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            sidebarView.widthAnchor.constraint(
                greaterThanOrEqualToConstant: PaneWidths.sidebarRange.lowerBound),
            sidebarView.widthAnchor.constraint(
                lessThanOrEqualToConstant: PaneWidths.sidebarRange.upperBound),
        ])
        self.sidebarPaneView = sidebarView

        let contentView = content.view
        contentView.translatesAutoresizingMaskIntoConstraints = false
        contentView.widthAnchor.constraint(
            greaterThanOrEqualToConstant: PaneWidths.contentMin
        ).isActive = true
        self.contentPaneView = contentView

        let inspectorView = inspector.view
        inspectorView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            inspectorView.widthAnchor.constraint(
                greaterThanOrEqualToConstant: PaneWidths.inspectorRange.lowerBound),
            inspectorView.widthAnchor.constraint(
                lessThanOrEqualToConstant: PaneWidths.inspectorRange.upperBound),
        ])
        self.inspectorPaneView = inspectorView

        split.addArrangedSubview(sidebarView)
        split.addArrangedSubview(contentView)
        split.addArrangedSubview(inspectorView)

        // 不再给三栏加「高度 == split 高度」的显式约束：NSSplitView 自己就按 bounds
        // 排布 arrangedSubviews，重复的等高约束会与它的内部尺寸管理形成死锁——表现是
        // 窗口只能左右拉、上下拉不动，全屏时内容不铺满（上下黑边）。

        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        // 状态栏整行宽度归状态文字，批量控件只占左侧固有宽度。
        statusLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        configureBatchControls()

        let statusRow = NSStackView(views: [batchCountLabel, batchActionButton, statusLabel])
        statusRow.orientation = .horizontal
        statusRow.spacing = 8
        statusRow.alignment = .centerY
        statusRow.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(split)
        root.addSubview(statusRow)

        // 自绘顶部动作栏（NSToolbar 弱 delegate 被系统清掉导致 items 永空，弃用）。
        let actionBar = NSView()
        actionBar.translatesAutoresizingMaskIntoConstraints = false
        actionBar.wantsLayer = true
        actionBar.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        let barStack = NSStackView()
        barStack.orientation = .horizontal
        barStack.spacing = 8
        barStack.translatesAutoresizingMaskIntoConstraints = false
        barStack.addArrangedSubview(makeNavigationGroup())
        for (title, symbol, action) in [
            (L10n.t("导入…"), "square.and.arrow.down", #selector(importFilesAction(_:))),
            (L10n.t("AI 打标"), "sparkles", #selector(aiTagSelected(_:))),
            (L10n.t("库巡检"), "checkmark.shield", #selector(runIntegrityCheck(_:))),
            (L10n.t("颜色"), "eyedropper", #selector(colorSearch(_:))),
            (L10n.t("筛选"), "line.3.horizontal.decrease.circle", #selector(showFilter(_:))),
            (L10n.t("AI 设置"), "gearshape", #selector(showAISettings(_:))),
        ] {
            let button = NSButton(title: title, target: self, action: action)
            button.bezelStyle = .texturedRounded
            if let img = SymbolImage.named(symbol) {
                button.image = img
                button.imagePosition = .imageLeading
            }
            button.font = .systemFont(ofSize: 12)
            button.toolTip = title
            barStack.addArrangedSubview(button)
        }
        barStack.addArrangedSubview(makeLayoutButton())
        barStack.addArrangedSubview(makeZoomSlider())
        searchField.placeholderString = "搜索（实时）"
        searchField.target = self
        searchField.action = #selector(searchFieldChanged(_:))
        searchField.widthAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true
        searchField.widthAnchor.constraint(lessThanOrEqualToConstant: 280).isActive = true
        barStack.addArrangedSubview(searchField)
        actionBar.addSubview(barStack)
        NSLayoutConstraint.activate([
            barStack.leadingAnchor.constraint(equalTo: actionBar.leadingAnchor, constant: 10),
            barStack.trailingAnchor.constraint(equalTo: actionBar.trailingAnchor, constant: -10),
            barStack.centerYAnchor.constraint(equalTo: actionBar.centerYAnchor),
        ])
        root.addSubview(actionBar)
        NSLayoutConstraint.activate([
            // 根视图给出实体最小尺寸：contentViewController 会按拟合尺寸重塑窗口，
            // 循环高度约束给不出拟合高度，必须在这里兜底，否则窗口缩成「一点点」。
            root.widthAnchor.constraint(greaterThanOrEqualToConstant: 960),
            root.heightAnchor.constraint(greaterThanOrEqualToConstant: 560),
            // fullSizeContentView 下根视图顶部落在标题栏后面，动作栏必须贴安全区顶部。
            actionBar.topAnchor.constraint(
                equalTo: root.titleBarSafeTop, constant: root.titleBarSafeTopInset),
            actionBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            actionBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            actionBar.heightAnchor.constraint(equalToConstant: 46),
            split.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            split.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            split.topAnchor.constraint(equalTo: actionBar.bottomAnchor),
            split.bottomAnchor.constraint(equalTo: statusRow.topAnchor, constant: -4),
            statusRow.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 8),
            statusRow.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -8),
            statusRow.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -4),
            statusRow.heightAnchor.constraint(equalToConstant: 22),
        ])
        view = root

        wireCallbacks()
        content.setLayoutMode(layoutMode)
        content.setSortMode(sortMode)
        content.setCellWidth(cellWidth)
        sidebar.reload()
        refreshContent()
        history.push(ViewLocation(smart: activeSmart, folderID: activeFolderID))
        updateNavigationState()
        inspector.showEmpty()
    }

    // MARK: - 窗口置顶

    override func viewWillAppear() {
        super.viewWillAppear()
        // 窗口在 init 之后才挂上来，恢复置顶只能等到这里。
        applyWindowLevel()
    }

    private func applyWindowLevel() {
        view.window?.level = isWindowPinned ? .floating : .normal
    }

    @objc func toggleWindowPinned(_ sender: Any?) {
        isWindowPinned.toggle()
        applyWindowLevel()
        statusLabel.stringValue = isWindowPinned ? "窗口置顶：开（视图菜单可关）" : "窗口置顶：关"
    }

    // MARK: - 多选批量栏

    private func configureBatchControls() {
        batchCountLabel.font = .systemFont(ofSize: 11)
        batchCountLabel.textColor = .labelColor
        batchCountLabel.isHidden = true

        batchActionButton.title = "批量操作"
        batchActionButton.bezelStyle = .texturedRounded
        batchActionButton.controlSize = .small
        batchActionButton.font = .systemFont(ofSize: 11)
        batchActionButton.image = SymbolImage.named("ellipsis.circle")
        batchActionButton.imagePosition = .imageLeading
        batchActionButton.target = self
        batchActionButton.action = #selector(showBatchActionMenu(_:))
        batchActionButton.toolTip = "对选中项批量操作"
        batchActionButton.isHidden = true
    }

    /// 批量栏只服务多选：0/1 项时状态栏保持原样（不占宽度、不留空壳）。
    private func updateBatchBar() {
        let count = content.selectedIDsArray().count
        let isBulk = count > 1
        batchCountLabel.stringValue = "已选 \(count) 项"
        batchCountLabel.isHidden = !isBulk
        batchActionButton.isHidden = !isBulk
    }

    @objc func showBatchActionMenu(_ sender: NSButton) {
        let menu = NSMenu()
        for (title, action) in [
            ("加标签…", #selector(editTags(_:))),
            ("加入文件夹…", #selector(quickClassify(_:))),
            ("导出原件…", #selector(exportSelectedOriginals)),
            ("批量导出…", #selector(presentBatchExport)),
            ("移到回收站", #selector(deleteToTrash(_:))),
        ] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        menu.popUp(
            positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 2), in: sender)
    }

    // MARK: - 工具栏三件套（S2.3）

    private func makeNavigationGroup() -> NSStackView {
        for (button, symbol, tooltip, action) in [
            (backButton, "chevron.left", "后退", #selector(navigateBack(_:))),
            (forwardButton, "chevron.right", "前进", #selector(navigateForward(_:))),
        ] {
            button.bezelStyle = .texturedRounded
            if let image = SymbolImage.named(symbol) {
                button.image = image
                button.title = ""
            } else {
                button.title = tooltip
            }
            button.target = self
            button.action = action
            button.toolTip = tooltip
            button.widthAnchor.constraint(
                equalToConstant: button.image == nil ? 52 : 28
            ).isActive = true
        }

        breadcrumbLabel.font = .systemFont(ofSize: 12)
        breadcrumbLabel.textColor = .secondaryLabelColor
        breadcrumbLabel.lineBreakMode = .byTruncatingTail
        breadcrumbLabel.maximumNumberOfLines = 1
        breadcrumbLabel.translatesAutoresizingMaskIntoConstraints = false
        breadcrumbLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
        breadcrumbLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 150).isActive = true
        // 空间紧张时先让面包屑与搜索框收缩，别把功能按钮挤没。
        breadcrumbLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let group = NSStackView(views: [backButton, forwardButton, breadcrumbLabel])
        group.orientation = .horizontal
        group.spacing = 4
        group.alignment = .centerY
        return group
    }

    private func makeZoomSlider() -> NSSlider {
        zoomSlider.minValue = Double(ContentViewController.minCellWidth)
        zoomSlider.maxValue = Double(ContentViewController.maxCellWidth)
        zoomSlider.doubleValue = Double(cellWidth)
        zoomSlider.isContinuous = true
        zoomSlider.target = self
        zoomSlider.action = #selector(zoomChanged(_:))
        zoomSlider.toolTip = "缩略图大小（80–320pt）"
        zoomSlider.onDragStart = { [weak self] in
            self?.isZoomDragging = true
            self?.zoomSettleTimer?.invalidate()
            self?.zoomSettleTimer = nil
        }
        zoomSlider.onDragEnd = { [weak self] in
            guard let self else { return }
            self.isZoomDragging = false
            self.persistCellWidth()
        }
        zoomSlider.translatesAutoresizingMaskIntoConstraints = false
        zoomSlider.widthAnchor.constraint(equalToConstant: 110).isActive = true
        return zoomSlider
    }

    private func makeLayoutButton() -> NSButton {
        layoutButton.title = "布局"
        layoutButton.bezelStyle = .texturedRounded
        layoutButton.image = SymbolImage.named("rectangle.3.group")
        layoutButton.imagePosition = .imageLeading
        layoutButton.font = .systemFont(ofSize: 12)
        layoutButton.target = self
        layoutButton.action = #selector(showLayoutMenu(_:))
        layoutButton.toolTip = "布局与排序"
        return layoutButton
    }

    /// 布局/排序下拉：点击即弹菜单，勾选当前值（替代原来单向循环按钮）。
    @objc func showLayoutMenu(_ sender: NSButton) {
        let menu = NSMenu()
        for mode in ContentLayoutMode.allCases {
            let item = NSMenuItem(
                title: mode.title, action: #selector(selectLayout(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            item.state = mode == layoutMode ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        for mode in SortMode.allCases {
            let item = NSMenuItem(
                title: "排序: \(mode.title)", action: #selector(selectSort(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            item.state = mode == sortMode ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(
            positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 2), in: sender)
    }

    @objc func zoomChanged(_ sender: NSSlider) {
        applyCellWidth(CGFloat(sender.doubleValue), persist: false)
        // 键盘/辅助调节没有 mouseUp：静默 300ms 后定稿；拖动中交给拖动结束。
        if !isZoomDragging { scheduleCellWidthSettle() }
    }

    @objc func zoomGridIn(_ sender: Any?) {
        applyCellWidth(cellWidth + 24)
    }

    @objc func zoomGridOut(_ sender: Any?) {
        applyCellWidth(cellWidth - 24)
    }

    /// 缩放落点唯一：布局即时生效；UserDefaults + 状态栏只在定稿时写
    /// （拖动中每个鼠标事件都落盘既无意义又拖帧）。
    private func applyCellWidth(_ width: CGFloat, persist: Bool = true) {
        cellWidth = min(
            max(width, ContentViewController.minCellWidth), ContentViewController.maxCellWidth)
        content.setCellWidth(cellWidth)
        if abs(zoomSlider.doubleValue - Double(cellWidth)) > 0.5 {
            zoomSlider.doubleValue = Double(cellWidth)
        }
        guard persist else { return }
        persistCellWidth()
    }

    private func persistCellWidth() {
        UserDefaults.standard.set(Double(cellWidth), forKey: Self.cellWidthKey)
        statusLabel.stringValue = String(format: L10n.t("缩略图 %ld pt"), Int(cellWidth.rounded()))
    }

    private func scheduleCellWidthSettle() {
        zoomSettleTimer?.invalidate()
        let timer = Timer(timeInterval: 0.3, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.zoomSettleTimer = nil
                self?.persistCellWidth()
            }
        }
        RunLoop.current.add(timer, forMode: .common)
        zoomSettleTimer = timer
    }

    // MARK: - 视图历史

    private var currentLocation: ViewLocation {
        ViewLocation(smart: activeSmart, folderID: activeFolderID)
    }

    private func recordLocation() {
        guard !isReplayingHistory else { return }
        history.push(currentLocation)
        updateNavigationState()
    }

    private func updateNavigationState() {
        backButton.isEnabled = history.canGoBack
        forwardButton.isEnabled = history.canGoForward
        breadcrumbLabel.stringValue = currentViewName
    }

    private var currentViewName: String {
        if let folderID = activeFolderID {
            return env.folders.first { $0.id == folderID }?.name ?? folderID
        }
        return activeSmart.title
    }

    @objc func navigateBack(_ sender: Any?) {
        guard let location = history.goBack() else { return }
        applyLocation(location)
    }

    @objc func navigateForward(_ sender: Any?) {
        guard let location = history.goForward() else { return }
        applyLocation(location)
    }

    private func applyLocation(_ location: ViewLocation) {
        isReplayingHistory = true
        activeSmart = location.smart
        activeFolderID = location.folderID
        activeSearchIDs = nil
        activeColorIDs = nil
        activeFilterIDs = nil
        refreshContent()
        // 回放不保留搜索词：历史项只记视图，搜索结果是临时筛选。
        searchField.stringValue = ""
        sidebar.select(
            smart: activeFolderID == nil ? location.smart : nil, folderID: activeFolderID)
        isReplayingHistory = false
        updateNavigationState()
        statusLabel.stringValue = String(
            format: L10n.t("%@ · %ld 项"), currentViewName, content.visibleItems.count)
    }

    // MARK: - Wiring

    private func wireCallbacks() {
        content.onSelectionChange = { [weak self] ids in
            guard let self else { return }
            if let first = ids.first {
                self.inspector.show(item: first)
            } else {
                self.inspector.showEmpty()
            }
            self.statusLabel.stringValue = ids.isEmpty
                ? "\(self.content.visibleItems.count) 项"
                : "选中 \(ids.count) / \(self.content.visibleItems.count) 项"
            self.updateBatchBar()
        }

        content.onOpenDetail = { [weak self] id in
            self?.openDetail(id: id)
        }
        content.onExternalFileDrop = { [weak self] urls in
            self?.handleExternalFileDrop(urls)
        }
        content.onContextAction = { [weak self] action in
            self?.handleItemContextAction(action)
        }
        content.onContextStar = { [weak self] star in
            self?.setStar(star)
        }
        content.onRenameCommit = { [weak self] id, name in
            // commitName 内部走 runOrganize，落库后自带 refreshContent。
            self?.commitName(id: id, name: name)
        }

        sidebar.onSelectSmart = { [weak self] kind in
            guard let self else { return }
            self.activeSmart = kind
            self.activeFolderID = nil
            self.activeSearchIDs = nil
            self.activeColorIDs = nil
            self.activeFilterIDs = nil
            self.refreshContent()
            self.recordLocation()
        }
        sidebar.onSelectFolder = { [weak self] id in
            guard let self else { return }
            self.activeFolderID = id
            self.activeSmart = .all
            self.activeSearchIDs = nil
            self.activeColorIDs = nil
            self.activeFilterIDs = nil
            self.refreshContent()
            self.recordLocation()
        }
        sidebar.onSelectLibrary = { [weak self] in
            guard let self else { return }
            self.activeFolderID = nil
            self.activeSmart = .all
            self.activeSearchIDs = nil
            self.activeColorIDs = nil
            self.activeFilterIDs = nil
            self.refreshContent()
            self.recordLocation()
        }
        sidebar.onDropItems = { [weak self] ids, folderID in
            self?.addToFolder(ids: ids, folderID: folderID)
        }
        sidebar.onRenameFolder = { [weak self] folderID in
            self?.promptRenameFolder(id: folderID)
        }
        sidebar.onSelectSmartAlbum = { [weak self] albumID in
            self?.applySmartAlbum(id: albumID)
        }
        sidebar.onSelectTag = { [weak self] tag in
            self?.applyTagFilter(tag)
        }
        sidebar.onRenameSmartAlbum = { [weak self] albumID in
            self?.renameSmartAlbum(id: albumID)
        }
        sidebar.onDeleteSmartAlbum = { [weak self] albumID in
            self?.deleteSmartAlbum(id: albumID)
        }
        sidebar.onMoveSmartAlbum = { [weak self] albumID, offset in
            self?.moveSmartAlbum(id: albumID, by: offset)
        }
        sidebar.onDeleteFolder = { [weak self] folderID in
            self?.deleteFolder(id: folderID)
        }

        wireInspector(inspector)
    }

    // MARK: - Content refresh

    func refreshContent() {
        // 空态文案按入口分场景：搜索无结果 / 文件夹为空 / 库为空。
        let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if activeSearchIDs != nil, !query.isEmpty {
            content.emptyContext = .search(query)
        } else if activeFolderID != nil {
            content.emptyContext = .folder
        } else {
            content.emptyContext = .library
        }
        var base = env.items
        if let folderID = activeFolderID {
            // 侧栏浏览与筛选同语义：选中文件夹含全部后代归属。
            var allowed = Set<String>()
            if let search = env.search, let index = env.index {
                do {
                    allowed = try index.idsInFolders(
                        Array(try search.descendantFolderIDs([folderID])))
                } catch {
                    NSLog("folder browse failed for \(folderID): \(error)")
                }
            }
            base = base.filter { allowed.contains($0.id) }
        }
        switch activeSmart {
        case .recent:
            base = SidebarCounts.recentItems(base)
        case .all:
            base = base.filter { !$0.isDeleted }
        case .uncategorized:
            base = base.filter { !$0.isDeleted && $0.folders.isEmpty }
        case .untagged:
            base = base.filter { !$0.isDeleted && $0.tags.isEmpty }
        case .trash:
            base = base.filter(\.isDeleted)
        }
        // 回收站换一套右键动作（恢复/彻底删除），其余视图是常规动作集。
        content.menuView = activeSmart == .trash ? .trash : .library

        // 关键词 / 颜色是两道独立约束，取交集而非互相覆盖。
        var allowed: Set<String>?
        if let searchIDs = activeSearchIDs {
            allowed = Set(searchIDs)
        }
        if let colorIDs = activeColorIDs {
            let colorSet = Set(colorIDs)
            allowed = allowed.map { $0.intersection(colorSet) } ?? colorSet
        } else {
            activeColorHex = nil
        }
        if let allowed {
            base = base.filter { allowed.contains($0.id) }
        }
        if let filterIDs = activeFilterIDs {
            let set = Set(filterIDs)
            base = base.filter { set.contains($0.id) }
        }
        // 颜色筛选的结果顺序来自占比（越紫越靠前）；不过滤后重排，这个顺序就丢了。
        if let colorIDs = activeColorIDs {
            var rank: [String: Int] = [:]
            for (index, id) in colorIDs.enumerated() { rank[id] = index }
            base.sort { (rank[$0.id] ?? Int.max) < (rank[$1.id] ?? Int.max) }
        }

        content.setItems(base)
        statusLabel.stringValue = String(format: L10n.t("%ld 项"), base.count)
        updateNavigationState()
        updateBatchBar()
    }

    func selectedIDs() -> [String] {
        content.selectedIDsArray()
    }

    // MARK: - Organize actions

    private func organize() -> OrganizeService? { env.organize }

    private func runOrganize(_ label: String, _ body: @escaping (OrganizeService) throws -> Void)
    {
        guard let svc = organize() else { return }
        do {
            try body(svc)
            try env.reloadLibraryData()
            sidebar.reload()
            refreshContent()
            if let first = selectedIDs().first {
                inspector.show(item: first)
            }
            if env.lastReloadWarnings.isEmpty {
                statusLabel.stringValue = label
            } else {
                // 刷新期跳过的坏文件不是静默的：状态栏点名。
                statusLabel.stringValue =
                    "\(label)（\(env.lastReloadWarnings.count) 条数据警告，详见日志）"
            }
        } catch {
            presentOrganizeFailure(label, error)
        }
    }

    func addToFolder(ids: [String], folderID: String) {
        guard !ids.isEmpty else { return }
        runOrganize("已加入文件夹") { svc in
            try svc.addToFolders(ids: ids, folderIDs: [folderID], undoable: true)
            // 撤销唯一来源是 OrganizeService.undoStack；NSUndoManager 只挂入口。
            self.syncUndoManager(with: svc)
        }
    }

    func setStar(_ star: Int) {
        let ids = selectedIDs()
        guard !ids.isEmpty else { return }
        runOrganize("星级 \(star)") { svc in
            try svc.setStar(ids: ids, star: star, undoable: true)
            self.syncUndoManager(with: svc)
        }
    }

    private func syncUndoManager(with svc: OrganizeService) {
        guard let um = view.window?.undoManager else { return }
        um.removeAllActions(withTarget: self)
        if svc.undoStack.canUndo {
            um.registerUndo(withTarget: self) { target in
                target.performOrganizeUndo()
            }
        }
        // redo 入口在 performOrganizeUndo 执行后按 canRedo 再注册。
    }

    @objc private func performOrganizeUndo() {
        guard let svc = organize() else { return }
        do {
            try svc.undoStack.undo()
            try env.reloadLibraryData()
            sidebar.reload()
            refreshContent()
            if let first = selectedIDs().first { inspector.show(item: first) }
            if svc.undoStack.canRedo {
                view.window?.undoManager?.registerUndo(withTarget: self) { t in
                    t.performOrganizeRedo()
                }
            }
        } catch {
            NSLog("undo failed: \(error)")
        }
    }

    @objc private func performOrganizeRedo() {
        guard let svc = organize() else { return }
        do {
            try svc.undoStack.redo()
            try env.reloadLibraryData()
            sidebar.reload()
            refreshContent()
            if let first = selectedIDs().first { inspector.show(item: first) }
            if svc.undoStack.canUndo {
                view.window?.undoManager?.registerUndo(withTarget: self) { t in
                    t.performOrganizeUndo()
                }
            }
        } catch {
            NSLog("redo failed: \(error)")
        }
    }

    // MARK: - 检查器提交（S2.2，落点是「被编辑的那条」而非当前选中集）

    func commitName(id: String, name: String) {
        runOrganize("标题已修改") { svc in
            try svc.setName(id: id, name: name, undoable: true)
            self.syncUndoManager(with: svc)
        }
    }

    func commitAnnotation(id: String, text: String) {
        runOrganize("备注已保存") { svc in
            try svc.setAnnotation(id: id, annotation: text, undoable: true)
            self.syncUndoManager(with: svc)
        }
    }

    func commitURL(id: String, url: String) {
        runOrganize("链接已保存") { svc in
            try svc.setURL(id: id, url: url, undoable: true)
            self.syncUndoManager(with: svc)
        }
    }

    func addTags(id: String, tags: [String]) {
        runOrganize("已添加标签") { svc in
            try svc.addTags(tags, to: [id], undoable: true)
            self.syncUndoManager(with: svc)
        }
    }

    func removeTag(id: String, tag: String) {
        runOrganize("已移除标签") { svc in
            try svc.removeTags([tag], from: [id], undoable: true)
            self.syncUndoManager(with: svc)
        }
    }

    func addFolder(id: String, folderID: String) {
        runOrganize("已加入文件夹") { svc in
            try svc.addToFolders(id: id, folderIDs: [folderID], undoable: true)
            self.syncUndoManager(with: svc)
        }
    }

    func removeFolder(id: String, folderID: String) {
        runOrganize("已移出文件夹") { svc in
            try svc.removeFromFolders(id: id, folderIDs: [folderID], undoable: true)
            self.syncUndoManager(with: svc)
        }
    }

    func softDeleteSelection() {
        let ids = selectedIDs()
        guard !ids.isEmpty else { return }
        runOrganize("已移入回收站") { svc in
            try svc.softDelete(ids: ids, undoable: true)
            self.syncUndoManager(with: svc)
        }
    }

    func restoreSelection() {
        let ids = selectedIDs()
        guard !ids.isEmpty else { return }
        runOrganize("已恢复") { svc in
            try svc.restore(ids: ids, undoable: true)
            self.syncUndoManager(with: svc)
        }
    }

    func purgeSelection() {
        let ids = selectedIDs()
        guard !ids.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = "彻底删除 \(ids.count) 项？"
        alert.informativeText = "不可撤销，将删除 .info 目录。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "彻底删除")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        runOrganize("已彻底删除") { svc in
            for id in ids {
                try svc.purge(id: id)
            }
        }
    }

    func presentTagEditor() {
        guard !selectedIDs().isEmpty else { return }
        if tagEditor == nil {
            tagEditor = TagEditorPanelController()
            tagEditor?.onApply = { [weak self] op, tags in
                self?.applyTagOperation(op, tags: tags)
            }
        }
        tagEditor?.present()
    }

    private func applyTagOperation(_ op: TagEditorPanelController.TagOperation, tags: [String]) {
        let ids = selectedIDs()
        guard !ids.isEmpty else { return }
        switch op {
        case .add:
            runOrganize("已添加标签") { svc in
                try svc.addTags(tags, to: ids, undoable: true)
                self.syncUndoManager(with: svc)
            }
        case .remove:
            runOrganize("已移除标签") { svc in
                try svc.removeTags(tags, from: ids, undoable: true)
                self.syncUndoManager(with: svc)
            }
        case .set:
            runOrganize("标签已替换") { svc in
                try svc.setTags(ids: ids, tags: tags, undoable: true)
                self.syncUndoManager(with: svc)
            }
        }
    }

    func presentFolderPick() {
        guard !selectedIDs().isEmpty else { return }
        if folderPick == nil {
            folderPick = FolderPickPanelController(env: env)
            folderPick?.onPick = { [weak self] folderID in
                guard let self else { return }
                self.addToFolder(ids: self.selectedIDs(), folderID: folderID)
            }
        }
        folderPick?.present()
    }

    // MARK: - 右键菜单动作（T1）

    /// 素材右键统一入口：建哪些项由 `ContextMenuPolicy` 决定，这里只负责执行。
    /// 右键命中时已把该格落成选中，故动作一律读当前选中集（多选即批量）。
    func handleItemContextAction(_ action: ItemContextAction) {
        switch action {
        case .open:
            openSelectedOriginals()
        case .openInWindow:
            openDetail(id: selectedIDs().first)
        case .revealInFinder:
            revealSelectedInFinder()
        case .rename:
            content.beginInlineRename()
        case .duplicate:
            duplicateSelection()
        case .editTags:
            presentTagEditor()
        case .addToFolder:
            presentFolderPick()
        case .copyImage:
            copySelectedImages()
        case .copyFileName:
            copySelectedFileNames()
        case .copyFilePath:
            copySelectedFilePaths()
        case .findSimilar:
            findSimilarByDominantColor()
        case .tagWithAI:
            aiTagSelected(nil)
        case .batchExport:
            presentBatchExport()
        case .exportOriginal:
            exportSelectedOriginals()
        case .moveToTrash:
            softDeleteSelection()
        case .restoreFromTrash:
            restoreSelection()
        case .purgeFromTrash:
            purgeSelection()
        }
    }

    /// 选中项原件 URL：逐条容错——单条缺失不该让整个右键动作失败；失败数进状态栏。
    private func selectedOriginalURLs() -> [URL] {
        let ids = selectedIDs()
        guard let store = env.store, !ids.isEmpty else { return [] }
        var urls: [URL] = []
        var failed = 0
        for id in ids {
            do {
                urls.append(try store.originalFileURL(id: id))
            } catch {
                failed += 1
                NSLog("context menu: original url unavailable for \(id): \(error)")
            }
        }
        if failed > 0 {
            statusLabel.stringValue = String(format: L10n.t("%ld 项原件缺失"), failed)
        }
        return urls
    }

    private func openSelectedOriginals() {
        for url in selectedOriginalURLs() {
            NSWorkspace.shared.open(url)
        }
    }

    private func revealSelectedInFinder() {
        let urls = selectedOriginalURLs()
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    private func copySelectedFileNames() {
        let lines = selectedIDs().compactMap { id -> String? in
            guard let meta = env.item(id: id) else { return nil }
            return meta.ext.isEmpty ? meta.name : "\(meta.name).\(meta.ext)"
        }
        copyToPasteboard(lines, done: "已拷贝 \(lines.count) 个文件名")
    }

    private func copySelectedFilePaths() {
        let lines = selectedOriginalURLs().map(\.path)
        copyToPasteboard(lines, done: "已拷贝 \(lines.count) 条路径")
    }

    private func copyToPasteboard(_ lines: [String], done: String) {
        guard !lines.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(lines.joined(separator: "\n"), forType: .string)
        statusLabel.stringValue = done
    }

    /// 拷贝图片本体（不是路径）。解不出的项跳过——单张坏图不该让整次拷贝失败，
    /// 但全部失败必须说清楚原因，而不是静默一个空剪贴板。
    private func copySelectedImages() {
        let images = selectedOriginalURLs().compactMap { NSImage(contentsOf: $0) }
        guard !images.isEmpty else {
            statusLabel.stringValue = "没有可拷贝的图片（原件缺失或格式无法解码）"
            return
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects(images)
        statusLabel.stringValue = String(format: L10n.t("已拷贝 %ld 张图片"), images.count)
    }

    /// 创建副本：与导入判重相反，用户明确要求复制时不跳过（见 ItemDuplicator）。
    /// 逐条落库，单条失败不影响其余；副本完成后选中新建的那批，方便接着改名/入夹。
    private func duplicateSelection() {
        let ids = selectedIDs()
        guard !ids.isEmpty else { return }
        guard let store = env.store, let index = env.index else { return }
        let duplicator = ItemDuplicator(store: store, index: index)
        var created: [String] = []
        var firstError: Error?
        StoreWriteGate.shared.withLock {
            for id in ids {
                do {
                    created.append(try duplicator.duplicate(id: id))
                } catch {
                    if firstError == nil { firstError = error }
                    NSLog("duplicate \(id) failed: \(error)")
                }
            }
        }
        if created.isEmpty {
            if let firstError { presentOrganizeFailure("创建副本", firstError) }
            return
        }
        do {
            try env.reloadLibraryData()
        } catch {
            presentOrganizeFailure("创建副本", error)
            return
        }
        refreshContent()
        content.select(ids: Set(created), scroll: true)
        let failed = ids.count - created.count
        statusLabel.stringValue = failed == 0
            ? "已创建 \(created.count) 个副本"
            : "已创建 \(created.count) 个副本，失败 \(failed) 个"
    }

    /// 以图找图 = 用该素材调色板里占比最大的颜色走颜色检索，与色板点击同一条路径。
    private func findSimilarByDominantColor() {
        guard let id = selectedIDs().first else { return }
        let palette = env.inspire(id: id)?.palette10 ?? []
        guard let dominant = palette.max(by: { $0.pct < $1.pct }) else {
            statusLabel.stringValue = "该素材没有调色板，无法按主色找相似"
            return
        }
        applyColorFilter(hex: dominant.hex)
    }

    /// 批量导出：先选格式再选目录，逐条独立成败，同名（`.fileExists`）计入跳过。
    @objc private func presentBatchExport() {
        let ids = selectedIDs()
        guard !ids.isEmpty else { return }
        let formats = ExportFormat.allCases
        let popup = NSPopUpButton(
            frame: NSRect(x: 0, y: 0, width: 200, height: 25), pullsDown: false)
        popup.addItems(withTitles: formats.map(\.title))
        let formatAlert = NSAlert()
        formatAlert.messageText = "批量导出 \(ids.count) 项"
        formatAlert.informativeText = "选择导出格式；目标目录中的同名文件跳过，不覆盖。"
        formatAlert.accessoryView = popup
        formatAlert.addButton(withTitle: "选择目录…")
        formatAlert.addButton(withTitle: "取消")
        guard formatAlert.runModal() == .alertFirstButtonReturn else { return }
        let selectedIndex = popup.indexOfSelectedItem
        guard selectedIndex >= 0, selectedIndex < formats.count else { return }
        let format = formats[selectedIndex]
        guard ImageExporter.isFormatSupported(format) else {
            let alert = NSAlert()
            alert.messageText = "不支持 \(format.title) 导出"
            alert.informativeText = "系统 ImageIO 未注册该编码目标，无法保证输出可用。"
            alert.runModal()
            return
        }

        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "导出到此"
        panel.message = "选择导出目录（同名文件跳过，不覆盖）"
        guard panel.runModal() == .OK, let dir = panel.url else { return }
        guard let store = env.store else { return }

        var exported = 0
        var skipped = 0
        var failed = 0
        for id in ids {
            do {
                let source = try store.originalFileURL(id: id)
                do {
                    try ImageExporter.export(source: source, to: dir, format: format)
                    exported += 1
                } catch ImageExportError.fileExists {
                    skipped += 1
                } catch {
                    failed += 1
                    NSLog("batch export \(id) failed: \(error)")
                }
            } catch {
                failed += 1
                NSLog("batch export \(id): original url unavailable: \(error)")
            }
        }
        statusLabel.stringValue = failed == 0
            ? "已导出 \(exported) 项 \(format.title)（跳过 \(skipped) 项同名）"
            : "已导出 \(exported) 项 \(format.title)，失败 \(failed) 项，跳过 \(skipped) 项"
    }

    /// 导出 = 复制原件到目标（原件只读不动）。单选走保存面板（含覆盖确认），
    /// 多选选目录、逐条复制，同名一律跳过而不是静默覆盖已有文件。
    @objc private func exportSelectedOriginals() {
        exportOriginals(selectedOriginalURLs())
    }

    /// 检查器底部「导出原件…」：只导当前素材，与右键菜单共用同一套复制语义。
    func exportOriginal(id: String) {
        guard let store = env.store else { return }
        do {
            exportOriginals([try store.originalFileURL(id: id)])
        } catch {
            presentOrganizeFailure("导出原件", error)
        }
    }

    private func exportOriginals(_ urls: [URL]) {
        guard let first = urls.first else { return }
        if urls.count == 1 {
            let panel = NSSavePanel()
            panel.canCreateDirectories = true
            panel.nameFieldStringValue = first.lastPathComponent
            guard panel.runModal() == .OK, let dest = panel.url else { return }
            do {
                // 目标已存在时走「临时件 + 原子替换」：先删后拷一旦拷失败，用户原有文件也丢了。
                let written = try AtomicFileCopy.replacing(dest, with: first)
                statusLabel.stringValue = String(format: L10n.t("已导出 %@"), written.lastPathComponent)
            } catch {
                presentOrganizeFailure("导出原件", error)
            }
            return
        }

        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "导出到此"
        panel.message = "选择导出目录（同名文件跳过，不覆盖）"
        guard panel.runModal() == .OK, let dir = panel.url else { return }
        var exported = 0
        var skipped = 0
        var failed = 0
        for src in urls {
            let dest = dir.appendingPathComponent(src.lastPathComponent)
            if FileManager.default.fileExists(atPath: dest.path) {
                skipped += 1
                continue
            }
            do {
                try FileManager.default.copyItem(at: src, to: dest)
                exported += 1
            } catch {
                failed += 1
                NSLog("export original \(src.lastPathComponent) failed: \(error)")
            }
        }
        statusLabel.stringValue = failed == 0
            ? "已导出 \(exported) 项（跳过 \(skipped) 项同名）"
            : "已导出 \(exported) 项，失败 \(failed) 项，跳过 \(skipped) 项"
    }

    private func presentOrganizeFailure(_ label: String, _ error: Error) {
        let alert = NSAlert()
        alert.messageText = "操作失败"
        alert.informativeText = "\(label): \(error)"
        alert.runModal()
    }

    // MARK: - 文件夹右键（T1）

    /// 重命名弹输入框：NSAlert + NSTextField，空名与同名直接放弃（无变更不入 undo 栈）。
    func promptRenameFolder(id: String) {
        let current = env.folders.first { $0.id == id }?.name ?? ""
        let alert = NSAlert()
        alert.messageText = "重命名文件夹"
        alert.informativeText = "输入新名称。"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = current
        alert.accessoryView = field
        alert.addButton(withTitle: "重命名")
        alert.addButton(withTitle: "取消")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != current else { return }
        runOrganize("文件夹已重命名") { svc in
            try svc.renameFolder(id: id, name: name)
        }
    }

    /// 删除文件夹：只删树与素材归属，素材本身不进回收站（OrganizeService 语义）。
    func deleteFolder(id: String) {
        let name = env.folders.first { $0.id == id }?.name ?? id
        let alert = NSAlert()
        alert.messageText = "删除文件夹「\(name)」？"
        alert.informativeText = "子文件夹一并删除；素材仍保留在库中，只是不再属于该文件夹。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "删除")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        // 正在浏览被删的文件夹：先退回「全部」，否则刷新后内容区指向已不存在的树。
        if activeFolderID == id {
            activeFolderID = nil
            activeSmart = .all
        }
        runOrganize("文件夹已删除") { svc in
            try svc.deleteFolder(id: id)
        }
        // 删的若是当前视图，面包屑/前进后退要跟着落到「全部」（recordLocation 顺带刷新它们；
        // 删的若是别的文件夹，push 会因位置未变被去重）。
        recordLocation()
    }

    // MARK: - Preview / detail / open

    func togglePreview() {
        if let p = previewController, p.window?.isVisible == true {
            p.closePreview()
            return
        }
        openPreview()
    }

    private func openPreview() {
        let ids = content.visibleItems.map(\.id)
        guard !ids.isEmpty else { return }
        if previewController == nil {
            previewController = PreviewPanelController(env: env)
            previewController?.onClose = { [weak self] in
                _ = self
            }
        }
        previewController?.present(ids: ids, selectedID: content.currentSelection())
        content.view.window?.makeFirstResponder(previewController?.window?.contentView)
    }

    func openDetail(id: String? = nil) {
        let ids = content.visibleItems.map(\.id)
        guard !ids.isEmpty else { return }
        let selected = id ?? content.currentSelection() ?? ids[0]
        // 内置不支持预览的格式：有 Format 型插件认领时交给插件，而不是开详情窗。
        if openWithFormatPluginIfAvailable(id: selected) { return }
        if detailController == nil {
            // 独立检查器实例，避免与主窗口抢 view
            let detailInspector = InspectorViewController(env: env)
            detailController = DetailWindowController(env: env, inspector: detailInspector)
            detailController?.onClose = { [weak self] in
                self?.detailController = nil
            }
            detailController?.onSelectionChange = { [weak self] sid in
                self?.content.select(ids: [sid], scroll: true)
            }
            wireInspector(detailInspector)
        }
        detailController?.present(ids: ids, selectedID: selected)
    }

    /// 有启用的 Format 型插件认领该扩展名时用它打开，返回是否已接管。
    private func openWithFormatPluginIfAvailable(id: String) -> Bool {
        guard let meta = env.item(id: id), let store = env.store else { return false }
        let ext = meta.ext.lowercased()
        guard !ext.isEmpty else { return false }
        let plugins = PluginStore()
        do {
            guard
                let record = try plugins.list().first(where: {
                    $0.enabled && $0.manifest.kind == .format
                        && $0.manifest.formats.contains(ext)
                })
            else { return false }
            let fileURL = try store.originalFileURL(id: id)
            let host = formatPluginHost ?? PluginFormatHost()
            host.permissions = record.manifest.permissions
            host.onLibraryMutated = { [weak self] in self?.refreshContent() }
            host.onClose = { [weak self] in self?.formatPluginHost = nil }
            formatPluginHost = host
            host.open(store: plugins, record: record, fileURL: fileURL)
            statusLabel.stringValue = String(format: L10n.t("用插件打开：%@"), record.manifest.name)
            return true
        } catch {
            NSLog("format plugin open failed for \(id): \(error)")
            return false
        }
    }

    private func wireInspector(_ inspector: InspectorViewController) {
        inspector.onStarChange = { [weak self] star in
            self?.setStar(star)
        }
        inspector.onTitleCommit = { [weak self] id, name in
            self?.commitName(id: id, name: name)
        }
        inspector.onAnnotationCommit = { [weak self] id, text in
            self?.commitAnnotation(id: id, text: text)
        }
        inspector.onURLCommit = { [weak self] id, url in
            self?.commitURL(id: id, url: url)
        }
        inspector.onTagAdd = { [weak self] id, tags in
            self?.addTags(id: id, tags: tags)
        }
        inspector.onTagRemove = { [weak self] id, tag in
            self?.removeTag(id: id, tag: tag)
        }
        inspector.onFolderAdd = { [weak self] id, folderID in
            self?.addFolder(id: id, folderID: folderID)
        }
        inspector.onFolderRemove = { [weak self] id, folderID in
            self?.removeFolder(id: id, folderID: folderID)
        }
        inspector.onExportOriginal = { [weak self] id in
            self?.exportOriginal(id: id)
        }
        inspector.onCopyHex = { hex in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(hex, forType: .string)
        }
        inspector.onColorFilter = { [weak self] hex in
            self?.applyColorFilter(hex: hex)
        }
    }

    func openOriginal() {
        guard let id = content.currentSelection() ?? selectedIDs().first,
            let store = env.store
        else { return }
        do {
            let url = try store.originalFileURL(id: id)
            NSWorkspace.shared.open(url)
        } catch {
            let alert = NSAlert()
            alert.messageText = "无法打开原件"
            alert.informativeText = "\(error)"
            alert.runModal()
        }
    }

    // MARK: - 导入采集

    /// Finder 拖入 / 菜单 / 剪贴板统一入口：先弹收藏分类窗，再后台编排。
    /// `clipboardTemp`：剪贴板产出的临时文件，由本函数接管生命周期（成功路径挂到
    /// finish/cancel 清理；任一早退路径当场删，避免泄漏）。
    func beginImport(sources: [URL], clipboardTemp: URL? = nil) {
        guard !sources.isEmpty else {
            discardClipboardTemp(clipboardTemp)
            return
        }
        guard env.isReady else {
            discardClipboardTemp(clipboardTemp)
            statusLabel.stringValue = "未打开库，无法导入"
            return
        }
        guard !isImporting else {
            discardClipboardTemp(clipboardTemp)
            statusLabel.stringValue = "导入进行中，已忽略重复触发"
            return
        }
        let panel = collectPanel ?? makeCollectPanel()
        if panel.window?.isVisible == true {
            // 分类窗开着时二次触发：取消旧 pending（其 onChoice 即将被本次替换）。
            cleanupImportTempFile()
            statusLabel.stringValue = "已取消上一次导入，重新选择"
        }
        if let clipboardTemp {
            cleanupImportTempFile()  // ① 覆盖前先删旧（上面已清则为 no-op）
            pendingTempURL = clipboardTemp
        }
        panel.present(folders: env.folders)
        panel.onChoice = { [weak self] choice in
            guard let self else { return }
            switch choice {
            case .cancel:
                self.cleanupImportTempFile()
                self.statusLabel.stringValue = "已取消导入"
            case .importOnly:
                self.runImport(sources: sources, category: nil)
            case .importWithCategory(let cat):
                self.runImport(sources: sources, category: cat.isEmpty ? nil : cat)
            }
        }
    }

    private func discardClipboardTemp(_ url: URL?) {
        guard let url else { return }
        try? FileManager.default.removeItem(at: url)
    }

    private func makeCollectPanel() -> CollectPanelController {
        let panel = CollectPanelController()
        collectPanel = panel
        return panel
    }

    /// 后台队列执行导入；进度/完成回主线程刷新。
    private func runImport(sources: [URL], category: ImportCategory?) {
        guard let coordinator = env.makeImportCoordinator() else {
            cleanupImportTempFile()
            statusLabel.stringValue = "导入服务不可用"
            return
        }
        isImporting = true
        statusLabel.stringValue = "导入中…"
        // 进度按 item 计数（M3.5 残余③，与迁移管线统一）；按百分比节流刷状态栏。
        let percentGate = PercentGate()

        // 后台队列：不阻塞 UI；完成后主线程 reload + 状态栏。
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let report = coordinator.run(sources: sources, category: category) { n, total in
                let percent = total > 0 ? n * 100 / total : 100
                guard percentGate.shouldEmit(percent: percent, isFinal: n == total) else {
                    return
                }
                Task { @MainActor in
                    self?.statusLabel.stringValue = String(format: L10n.t("导入中 %ld/%ld"), n, total)
                }
            }
            DispatchQueue.main.async {
                self?.finishImport(report)
            }
        }
    }

    private func finishImport(_ report: ImportBatchReport) {
        isImporting = false
        cleanupImportTempFile()
        for (path, reason) in report.failed {
            NSLog("import failed: \(path): \(reason)")
        }
        for w in report.warnings {
            NSLog("import warning: \(w)")
        }
        do {
            try env.reloadLibraryData()
        } catch {
            NSLog("reload after import failed: \(error)")
        }
        sidebar.reload()
        refreshContent()
        if let first = selectedIDs().first {
            inspector.show(item: first)
        } else {
            inspector.showEmpty()
        }
        var text =
            "导入完成：新增 \(report.imported.count) · 重复 \(report.duplicates.count)"
            + " · 失败 \(report.failed.count)"
        if !report.warnings.isEmpty {
            text += " · 警告 \(report.warnings.count)"
        }
        statusLabel.stringValue = text
    }

    // MARK: - 菜单导入入口

    @objc func importFilesAction(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowsOtherFileTypes = true
        guard panel.runModal() == .OK else { return }
        beginImport(sources: panel.urls)
    }

    @objc func importFoldersAction(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = false
        guard panel.runModal() == .OK else { return }
        beginImport(sources: panel.urls)
    }

    /// ⌘V：剪贴板图片 data → 临时文件 → 编排（导入完成/取消后清理临时文件）。
    @objc func importClipboardAction(_ sender: Any?) {
        guard !isImporting else {
            statusLabel.stringValue = "导入进行中，已忽略粘贴"
            return
        }
        let pb = NSPasteboard.general
        var data = pb.data(forType: .png) ?? pb.data(forType: .tiff)
        if data == nil, let img = NSImage(pasteboard: pb),
            let tiff = img.tiffRepresentation
        {
            data = tiff
        }
        guard let data, let url = PasteboardWriting.tempFileURL(data: data) else {
            statusLabel.stringValue = "剪贴板无图片"
            return
        }
        beginImport(sources: [url], clipboardTemp: url)
    }

    /// 剪贴板临时文件；finish/cancel/早退后删除。
    private var pendingTempURL: URL?

    private func cleanupImportTempFile() {
        guard let url = pendingTempURL else { return }
        pendingTempURL = nil
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: - 素材库迁移（S2.1 双入口：.library 目录 / .librarypack 文件）

    /// 迁移进行中：防重入。
    private var isMigrating = false

    /// 菜单「文件 ▸ 从素材库迁移…」：选 .library 或 .librarypack → 后台跑迁移/导入内核
    /// （进度刷状态栏）→ 完成弹报告（imported/duplicates/failed）→ reloadLibraryData。
    /// 非法源（非素材库目录）由迁移器可见失败；交互留人工验收（S2.5）。
    @objc func migrateLibraryAction(_ sender: Any?) {
        guard env.isReady, let target = env.libraryRoot else {
            statusLabel.stringValue = "未打开库，无法迁移"
            return
        }
        guard !isMigrating, !isImporting else {
            statusLabel.stringValue = "导入/迁移进行中，已忽略重复触发"
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        // .library 是目录（public.folder 放行一切目录，由迁移器校验真伪）；
        // .librarypack 是文件，按扩展名动态 UTI 过滤。
        panel.applyAllowedTypes(fileExtensions: ["librarypack"], includeDirectories: true)
        panel.message = "选择素材库（.library）或素材包（.librarypack / .zip）"
        guard panel.runModal() == .OK, let source = panel.url else { return }

        let packExtensions: Set<String> = ["librarypack", "zip"]
        let isPack = packExtensions.contains(source.pathExtension.lowercased())
        isMigrating = true
        statusLabel.stringValue = "素材库迁移中…"
        let percentGate = PercentGate()

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result: Result<MigrationReport, Error> = Result {
                let progress: (Int, Int) -> Void = { n, total in
                    let percent = total > 0 ? n * 100 / total : 100
                    guard percentGate.shouldEmit(percent: percent, isFinal: n == total)
                    else { return }
                    Task { @MainActor in
                        self?.statusLabel.stringValue = String(format: L10n.t("素材库迁移中 %ld/%ld"), n, total)
                    }
                }
                if isPack {
                    return try LibraryPackImporter().importPack(
                        source, to: target, progress: progress)
                }
                return try LibraryMigrationImporter().migrate(
                    sourceLibrary: source, to: target, progress: progress)
            }
            DispatchQueue.main.async {
                self?.finishMigration(result)
            }
        }
    }

    private func finishMigration(_ result: Result<MigrationReport, Error>) {
        isMigrating = false
        switch result {
        case .failure(let error):
            NSLog("library migration failed: \(error)")
            statusLabel.stringValue = String(
            format: L10n.t("素材库迁移失败: %@"), String(describing: error))
            let alert = NSAlert()
            alert.messageText = "素材库迁移失败"
            alert.informativeText = "\(error)"
            alert.runModal()
        case .success(let report):
            for w in report.warnings {
                NSLog("library migration warning: \(w)")
            }
            for f in report.failed {
                NSLog("library migration item failed: \(f.sourceID): \(f.reason)")
            }
            do {
                try env.reloadLibraryData()
            } catch {
                NSLog("reload after migration failed: \(error)")
            }
            sidebar.reload()
            refreshContent()
            if let first = selectedIDs().first {
                inspector.show(item: first)
            } else {
                inspector.showEmpty()
            }
            var text =
                "素材库迁移完成：新增 \(report.imported.count)"
                + " · 重复 \(report.duplicates.count) · 失败 \(report.failed.count)"
            if !report.warnings.isEmpty {
                text += " · 警告 \(report.warnings.count)"
            }
            statusLabel.stringValue = text

            let alert = NSAlert()
            alert.messageText = "素材库迁移完成"
            var body =
                "导入 \(report.imported.count) · 重复 \(report.duplicates.count)"
                + " · 失败 \(report.failed.count)"
            if !report.warnings.isEmpty {
                body += "\n警告 \(report.warnings.count) 条（详见日志）"
            }
            if !report.failed.isEmpty {
                let lines = report.failed.prefix(20).map { "\($0.sourceID): \($0.reason)" }
                body += "\n失败明细：\n" + lines.joined(separator: "\n")
                if report.failed.count > 20 {
                    body += "\n…（其余 \(report.failed.count - 20) 条见日志）"
                }
            }
            alert.informativeText = body
            alert.runModal()
        }
    }

    // MARK: - Finder 拖入（主窗口/内容区 fileURL → 导入）

    /// 由 ContentViewController 在接受 fileURL drop 时调用；侧栏文件夹拖入仍是加归属语义。
    func handleExternalFileDrop(_ urls: [URL]) {
        let files = urls.filter { url in
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        }
        guard !files.isEmpty else {
            statusLabel.stringValue = "拖入的路径不存在"
            return
        }
        beginImport(sources: files)
    }

    // MARK: - 完整性巡检（S2.2）

    /// 巡检进行中：防重入。
    private var isIntegrityChecking = false

    /// 菜单「库 ▸ 完整性巡检」：后台跑 IntegrityChecker.check（不阻塞 UI），
    /// 完成后状态栏报 ok/损坏/丢失计数、失败清单弹窗、刷新检查器真实结果。
    @objc func runIntegrityCheck(_ sender: Any?) {
        guard let store = env.store else {
            statusLabel.stringValue = "未打开库，无法巡检"
            return
        }
        guard !isIntegrityChecking else {
            statusLabel.stringValue = "巡检进行中，已忽略重复触发"
            return
        }
        isIntegrityChecking = true
        statusLabel.stringValue = "完整性巡检中…"
        let storeRef = LibraryStoreRef(store)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try IntegrityChecker.check(store: storeRef.store) }
            DispatchQueue.main.async {
                self?.finishIntegrityCheck(result)
            }
        }
    }

    private func finishIntegrityCheck(_ result: Result<IntegrityReport, Error>) {
        isIntegrityChecking = false
        switch result {
        case .failure(let error):
            NSLog("integrity check failed: \(error)")
            statusLabel.stringValue = String(format: L10n.t("巡检失败: %@"), String(describing: error))
        case .success(let report):
            let mismatch = report.problems.filter { $0.kind == .mismatch }.count
            let missing = report.problems.filter { $0.kind == .missing }.count
            let unreadable = report.problems.filter { $0.kind == .unreadable }.count
            let ok = max(0, report.checkedCount - report.problems.count)
            statusLabel.stringValue =
                "巡检完成：通过 \(ok) · 损坏 \(mismatch + unreadable) · 丢失 \(missing)"
            inspector.refreshIntegrity()
            guard !report.isClean else { return }
            for p in report.problems {
                NSLog("integrity problem: [\(p.kind.rawValue)] \(p.id): \(p.detail)")
            }
            let alert = NSAlert()
            alert.messageText = "巡检发现 \(report.problems.count) 个问题"
            let lines = report.problems.prefix(50).map {
                "[\($0.kind.rawValue)] \($0.id): \($0.detail)"
            }
            var body = lines.joined(separator: "\n")
            if report.problems.count > 50 {
                body += "\n…（其余 \(report.problems.count - 50) 条见日志）"
            }
            alert.informativeText = body
            alert.runModal()
        }
    }

    // MARK: - Search

    func applySearch(_ query: String) {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            activeSearchIDs = nil
            refreshContent()
            return
        }
        guard let search = env.search else { return }
        // 谓词式查询（`tag:海报 size:>1MB -ext:gif`）优先；解析失败回落全文搜索，
        // 绝不因为语法写错就清空结果。
        if SearchQuery.looksLikeQuery(q), let predicate = try? SearchQuery.parse(q) {
            do {
                var filter = predicate
                filter.includeDeleted = activeSmart == .trash
                let ids = try search.filter(filter)
                activeSearchIDs = ids
                refreshContent()
                statusLabel.stringValue = String(
                    format: L10n.t("谓词「%@」→ %ld 项"), q, ids.count)
                return
            } catch {
                statusLabel.stringValue = String(
                    format: L10n.t("搜索失败: %@"), String(describing: error))
                return
            }
        }
        do {
            let ids = try search.searchKeywords(q, includeDeleted: activeSmart == .trash)
            activeSearchIDs = ids
            refreshContent()
            statusLabel.stringValue = String(
                format: L10n.t("搜索「%@」→ %ld 项"), q, ids.count)
        } catch {
            statusLabel.stringValue = String(format: L10n.t("搜索失败: %@"), String(describing: error))
        }
    }

    func applyColorFilter(hex: String) {
        let h = hex.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !h.isEmpty else {
            activeColorIDs = nil
            activeColorHex = nil
            refreshContent()
            return
        }
        // 同一色再点一次 = 取消：色块既是入口也是出口，不必让用户去找清空按钮。
        if activeColorHex == h {
            activeColorIDs = nil
            activeColorHex = nil
            refreshContent()
            statusLabel.stringValue = String(
                format: L10n.t("已取消颜色筛选 · %ld 项"), content.visibleItems.count)
            return
        }
        guard let search = env.search else { return }
        do {
            let matches = try search.searchByColor(
                hex: h, includeDeleted: activeSmart == .trash)
            activeColorIDs = matches.map(\.id)
            activeColorHex = h
            refreshContent()
            content.scrollToTop()
            statusLabel.stringValue = String(
                format: L10n.t("颜色 %@ → %ld 项（再点同色取消）"), h, matches.count)
        } catch {
            let alert = NSAlert()
            alert.messageText = "颜色筛选失败"
            alert.informativeText = "\(error)"
            alert.runModal()
        }
    }

    func presentFilterPanel() {
        if filterPanel == nil {
            filterPanel = FilterPanelController()
            filterPanel?.onApply = { [weak self] filter in
                self?.applyFilter(filter)
            }
            filterPanel?.onClear = { [weak self] in
                self?.activeFilterIDs = nil
                self?.refreshContent()
            }
            filterPanel?.onSaveSmartAlbum = { [weak self] filter in
                self?.promptSaveSmartAlbum(filter: filter)
            }
        }
        filterPanel?.setFolders(env.folders)
        filterPanel?.present()
    }

    private func applyFilter(_ filter: ItemFilter) {
        guard let search = env.search else { return }
        do {
            let ids = try search.filter(filter)
            activeFilterIDs = ids
            refreshContent()
            statusLabel.stringValue = String(format: L10n.t("筛选 → %ld 项"), ids.count)
        } catch {
            let alert = NSAlert()
            alert.messageText = "筛选失败"
            alert.informativeText = "\(error)"
            alert.runModal()
        }
    }

    func presentQuickSwitch() {
        if quickSwitch == nil {
            quickSwitch = QuickSwitchPanelController(env: env)
            quickSwitch?.onPick = { [weak self] item in
                self?.handleQuickSwitch(item)
            }
        }
        quickSwitch?.present()
    }

    private func handleQuickSwitch(_ item: QuickSwitchItem) {
        switch item.kind {
        case .folder:
            activeFolderID = item.id
            activeSmart = .all
            activeSearchIDs = nil
            activeColorIDs = nil
            activeFilterIDs = nil
            refreshContent()
            statusLabel.stringValue = String(format: L10n.t("文件夹: %@"), item.name)
        case .tag:
            // 按标签过滤：用索引 tags
            guard let search = env.search else {
                statusLabel.stringValue = "未打开库，无法按标签切换"
                return
            }
            var f = ItemFilter()
            f.tagsAll = [item.id]
            do {
                let ids = try search.filter(f)
                activeFilterIDs = ids
                activeSearchIDs = nil
                activeColorIDs = nil
                activeFolderID = nil
                refreshContent()
                statusLabel.stringValue = String(format: L10n.t("标签: %@"), item.name)
            } catch {
                // M2 残余④：筛选失败必须可见（状态栏 + 日志），不再 try? 吞掉。
                NSLog("quick switch tag filter failed for \(item.id): \(error)")
                statusLabel.stringValue = String(
                format: L10n.t("标签筛选失败: %@"), String(describing: error))
            }
        }
    }

    // MARK: - AI 打标

    private enum TaggingScope {
        case ids([String], force: Bool)
        case all
    }

    @objc func aiTagSelected(_ sender: Any?) {
        let ids = selectedIDs()
        guard !ids.isEmpty else { return }
        startTagging(.ids(ids, force: false))
    }

    @objc func aiTagFolder(_ sender: Any?) {
        guard let ids = currentFolderIDs(), !ids.isEmpty else { return }
        startTagging(.ids(ids, force: false))
    }

    @objc func aiTagAll(_ sender: Any?) {
        startTagging(.all)
    }

    /// 只补打未完成项（done 跳过），按 btime 升序，老图先打。
    @objc func aiTagUntagged(_ sender: Any?) {
        let ids = UntaggedSelector.untaggedIDs(
            items: env.items, inspire: env.inspireByID)
        guard !ids.isEmpty else {
            statusLabel.stringValue = "没有需要补打的素材"
            return
        }
        startTagging(.ids(ids, force: false))
    }

    @objc func showAISettings(_ sender: Any?) {
        if aiSettings == nil {
            aiSettings = AISettingsPanelController(
                settings: env.settings, keychain: env.keychain)
            aiSettings?.onSave = { [weak self] in
                guard let self else { return }
                self.env.rebuildTaggingService()
                self.statusLabel.stringValue = "AI 设置已保存并生效"
            }
            aiSettings?.onModelInstalled = { [weak self] in
                guard let self else { return }
                // 本地 tagger 装好 → 重建 CompositeBackend（本地优先 → API 补缺）。
                self.env.rebuildTaggingService()
                self.statusLabel.stringValue = "本地模型已安装，打标已切到本地优先"
            }
        }
        aiSettings?.present()
    }

    // MARK: - 插件（M6）

    @objc func showPluginCenter(_ sender: Any?) {
        pluginCenterController().present()
    }

    @objc func installPluginFromFile(_ sender: Any?) {
        pluginCenterController().presentInstallPanel()
    }

    /// 懒建插件中心；选中态按需向本窗口要，插件窗口不缓存。
    private func pluginCenterController() -> PluginCenterController {
        if let pluginCenter { return pluginCenter }
        let center = PluginCenterController(env: env)
        center.selectedIDsProvider = { [weak self] in self?.selectedIDs() ?? [] }
        // 插件写库后刷新内容区（宿主窗口只负责写，界面同步在这里）。
        center.onLibraryMutated = { [weak self] in self?.refreshContent() }
        pluginCenter = center
        return center
    }

    // MARK: - 简报 / 偏好 / 标签管理（v0.1.2）

    @objc func showBriefingAction(_ sender: Any?) {
        let ids = content.visibleItems.map(\.id)
        guard !ids.isEmpty else { return }
        let controller = briefing ?? BriefingWindowController(env: env)
        controller.onClose = { [weak self] in self?.briefing = nil }
        briefing = controller
        controller.present(ids: ids, start: content.selectedIndex() ?? 0)
    }

    @objc func showPreferencesAction(_ sender: Any?) {
        let controller = preferences ?? PreferencesWindowController(env: env)
        controller.onChange = { [weak self] in
            self?.content.refreshAppearanceFromSettings()
        }
        controller.onPaneWidthsChanged = { [weak self] widths in
            self?.applyPaneWidths(widths)
        }
        preferences = controller
        controller.window?.center()
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
    }

    @objc func showTagManager(_ sender: Any?) {
        tagManagerController().present()
    }

    @objc func showDuplicates(_ sender: Any?) {
        let controller = duplicateWindow ?? DuplicateWindowController(env: env)
        controller.onLibraryChanged = { [weak self] removed in
            guard let self else { return }
            do {
                try self.env.reloadLibraryData()
            } catch {
                NSLog("reload after duplicate merge failed: \(error)")
                self.statusLabel.stringValue = L10n.t("合并后刷新失败，详见日志")
                self.refreshContent()
                return
            }
            self.sidebar.reload()
            self.refreshContent()
            // 撤销入口仍只认 OrganizeService 的栈：主窗 NSUndoManager 得重新挂钩。
            if let svc = self.env.organize { self.syncUndoManager(with: svc) }
            self.statusLabel.stringValue = String(
                format: L10n.t("合并完成：移入回收站 %ld 项（可撤销）"), removed)
        }
        duplicateWindow = controller
        controller.present()
    }

    // MARK: - XMP 互操作（v0.3.0 S2）

    /// 导出选中素材的主色板。ASE 给 Adobe 系，CSS 给前端，HEX 贴哪都能用。
    @objc func exportPaletteAction(_ sender: Any?) {
        guard let id = selectedIDs().first ?? content.currentSelection() else {
            statusLabel.stringValue = L10n.t("先选中一张素材")
            return
        }
        let colors = (env.inspire(id: id)?.palette10 ?? []).map(\.hex)
        guard !colors.isEmpty else {
            statusLabel.stringValue = L10n.t("这张素材还没有色板（等待缩略图管线生成）")
            return
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "palette.ase"
        panel.canCreateDirectories = true
        panel.message = L10n.t("选择配色导出格式与位置")
        let formatPopUp = NSPopUpButton(frame: .zero, pullsDown: false)
        for format in PaletteExportFormat.allCases {
            formatPopUp.addItem(withTitle: format.displayName)
            formatPopUp.lastItem?.representedObject = format.rawValue
        }
        panel.accessoryView = formatPopUp
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let raw = formatPopUp.selectedItem?.representedObject as? String ?? "ase"
        let format = PaletteExportFormat(rawValue: raw) ?? .ase
        let target =
            format == .ase
            ? url : url.deletingPathExtension().appendingPathExtension(format.fileExtension)
        do {
            let data = try PaletteExport.export(colors, format: format, groupName: "Inspire")
            try data.write(to: target, options: .atomic)
            statusLabel.stringValue = String(
                format: L10n.t("已导出配色 %@"), target.lastPathComponent)
        } catch {
            statusLabel.stringValue = String(
                format: L10n.t("配色导出失败: %@"), String(describing: error))
        }
    }

    @objc func exportXMPAction(_ sender: Any?) {
        let ids = selectedIDs()
        guard !ids.isEmpty, let store = env.store else { return }
        var hierarchy: [String: String] = [:]
        do {
            hierarchy = try TagGroupService(store: store).hierarchy().parents
        } catch {
            NSLog("xmp export: hierarchy unavailable: \(error)")
        }
        var exported = 0
        var failed = 0
        for id in ids {
            do {
                let meta = try store.readItemMetadata(id: id)
                let sidecar = try store.originalFileURL(id: id).appendingPathExtension("xmp")
                try XMPMetadata.export(meta: meta, hierarchy: hierarchy, to: sidecar)
                exported += 1
            } catch {
                failed += 1
                NSLog("xmp export failed for \(id): \(error)")
            }
        }
        statusLabel.stringValue =
            failed == 0
            ? "已导出 XMP \(exported) 项"
            : "已导出 XMP \(exported) 项，失败 \(failed) 项"
    }

    @objc func importXMPAction(_ sender: Any?) {
        let ids = selectedIDs()
        guard !ids.isEmpty, let store = env.store, let index = env.index else { return }
        var merged = 0
        var conflicts = 0
        var skipped = 0
        var failed = 0
        for id in ids {
            do {
                let sidecar = try store.originalFileURL(id: id).appendingPathExtension("xmp")
                guard FileManager.default.fileExists(atPath: sidecar.path) else {
                    skipped += 1
                    continue
                }
                let parsed = try XMPMetadata.parse(at: sidecar)
                let meta = try store.readItemMetadata(id: id)
                let result = XMPMerge.merge(parsed: parsed, into: meta)
                conflicts += result.conflicts.count
                guard result.isChanged else { continue }
                try StoreWriteGate.shared.withLock {
                    try store.writeItemMetadata(result.metadata)
                    let inspire = try store.readInspireMeta(id: id)
                    try index.upsert(meta: result.metadata, inspire: inspire)
                }
                merged += 1
            } catch {
                failed += 1
                NSLog("xmp import failed for \(id): \(error)")
            }
        }
        do {
            try env.reloadLibraryData()
        } catch {
            NSLog("reload after xmp import failed: \(error)")
        }
        refreshContent()
        statusLabel.stringValue =
            "XMP 合并 \(merged) 项（冲突 \(conflicts)、无 sidecar \(skipped)、失败 \(failed)）"
    }

    // MARK: - 智能相册（v0.3.0 S3）

    private func applySmartAlbum(id: String) {
        guard let store = env.store, let search = env.search else { return }
        do {
            let album = try SmartAlbumService(store: store).album(id: id)
            let ids = try search.filter(album.filter)
            // 先切视图（select 会触发智能视图回调并清空筛选），再落筛选结果，顺序不能反。
            sidebar.select(smart: .all, folderID: nil)
            activeFolderID = nil
            activeSmart = .all
            activeSearchIDs = nil
            activeColorIDs = nil
            activeFilterIDs = ids
            refreshContent()
            recordLocation()
            statusLabel.stringValue = String(
                format: L10n.t("智能相册「%@」→ %ld 项"), album.name, ids.count)
        } catch {
            NSLog("smart album apply failed for \(id): \(error)")
            statusLabel.stringValue = String(
                format: L10n.t("智能相册应用失败: %@"), String(describing: error))
        }
    }

    /// 智能相册重命名：与新建同样拒绝空名与重名（服务层抛错，这里只负责提示）。
    private func renameSmartAlbum(id: String) {
        guard let store = env.store else { return }
        let service = SmartAlbumService(store: store)
        guard let album = try? service.album(id: id) else { return }
        let alert = NSAlert()
        alert.messageText = "重命名智能相册"
        let field = NSTextField(string: album.name)
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            try service.rename(id: id, name: field.stringValue)
            sidebar.reloadSmartAlbums()
            statusLabel.stringValue = "已重命名智能相册"
        } catch {
            statusLabel.stringValue = String(format: L10n.t("重命名失败：%@"), String(describing: error))
        }
    }

    private func deleteSmartAlbum(id: String) {
        guard let store = env.store else { return }
        let service = SmartAlbumService(store: store)
        guard let album = try? service.album(id: id) else { return }
        let alert = NSAlert()
        alert.messageText = "删除智能相册「\(album.name)」？"
        alert.informativeText = "只删除这组筛选条件，素材本身不受影响。"
        alert.addButton(withTitle: "删除")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            try service.delete(id: id)
            sidebar.reloadSmartAlbums()
            statusLabel.stringValue = String(
                format: L10n.t("已删除智能相册「%@」"), album.name)
        } catch {
            statusLabel.stringValue = String(format: L10n.t("删除失败：%@"), String(describing: error))
        }
    }

    /// 相册顺序即侧栏顺序；到边界时服务层返回 false，这里给一句提示。
    private func moveSmartAlbum(id: String, by offset: Int) {
        guard let store = env.store else { return }
        do {
            let moved = try SmartAlbumService(store: store).move(id: id, by: offset)
            sidebar.reloadSmartAlbums()
            if !moved { statusLabel.stringValue = "已经在边界了" }
        } catch {
            statusLabel.stringValue = String(format: L10n.t("移动失败：%@"), String(describing: error))
        }
    }

    /// 侧栏标签点击：筛出全部带该标签的素材（层级后代一并命中）。
    /// 不走 `sidebar.select(...)`：用户点的就是标签行，把选中态挪到「全部」会让人以为筛错了。
    private func applyTagFilter(_ tag: String) {
        guard let search = env.search else { return }
        var filter = ItemFilter()
        filter.tagsAll = [tag]
        filter.includeTagDescendants = true
        do {
            let ids = try search.filter(filter)
            activeSmart = .all
            activeFolderID = nil
            activeSearchIDs = nil
            activeColorIDs = nil
            activeFilterIDs = ids
            refreshContent()
            recordLocation()
            statusLabel.stringValue = String(
                format: L10n.t("标签「%@」→ %ld 项"), tag, ids.count)
        } catch {
            NSLog("tag filter failed for \(tag): \(error)")
            statusLabel.stringValue = String(
                format: L10n.t("按标签筛选失败: %@"), String(describing: error))
        }
    }

    private func promptSaveSmartAlbum(filter: ItemFilter) {
        guard let store = env.store else { return }
        let alert = NSAlert()
        alert.messageText = "保存为智能相册"
        alert.informativeText = "为当前筛选条件取个名字，以后可从侧栏一键应用。"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = "智能相册名称"
        alert.accessoryView = field
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        do {
            _ = try SmartAlbumService(store: store).save(name: name, filter: filter)
            sidebar.reloadSmartAlbums()
            statusLabel.stringValue = String(format: L10n.t("已保存智能相册「%@」"), name)
        } catch {
            presentOrganizeFailure("保存智能相册", error)
        }
    }

    // MARK: - 视觉相似（v0.3.0 S4.1）

    @objc func findSimilarAction(_ sender: Any?) {
        guard !visionIndexRunning else {
            statusLabel.stringValue = "视觉索引进行中，请稍候"
            return
        }
        guard let target = selectedIDs().first ?? content.currentSelection() else {
            statusLabel.stringValue = "先选中一张素材"
            return
        }
        guard let store = env.store, let index = env.index else {
            statusLabel.stringValue = "未打开库，无法找相似"
            return
        }
        guard let manager = env.ensureModelManager() else {
            statusLabel.stringValue = "模型清单缺失，无法找相似"
            return
        }
        let modelID = VisionEmbedder.defaultModelID
        var isReady = false
        do {
            if case .ok = try manager.verify(modelID: modelID) { isReady = true }
        } catch {
            NSLog("vision model verify failed: \(error)")
        }
        guard isReady else {
            promptVisionModelSetup()
            return
        }
        let modelURL: URL
        do {
            modelURL = try manager.installedFileURL(
                modelID: modelID, fileName: VisionEmbedder.modelFileName)
        } catch {
            NSLog("vision model path resolve failed: \(error)")
            statusLabel.stringValue = "视觉模型文件缺失，请重新下载后重试"
            return
        }
        let embedder = VisionEmbedder(modelURL: modelURL)
        let candidates = env.items.filter { !$0.isDeleted }.map(\.id)

        visionIndexRunning = true
        statusLabel.stringValue = "视觉索引：准备中…"
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                _ = try await SemanticIndex.indexMissing(
                    ids: candidates, store: store, index: index, embedder: embedder,
                    onProgress: { progress in
                        Task { @MainActor in
                            self.statusLabel.stringValue =
                                "视觉索引 \(progress.doneCount)/\(progress.totalCount)"
                                + "（失败 \(progress.failedCount)）"
                        }
                    })
                let matches = try SemanticIndex.similar(
                    to: target, store: store, index: index, limit: 60)
                self.visionIndexRunning = false
                self.activeFilterIDs = matches.map(\.id)
                self.activeSearchIDs = nil
                self.activeColorIDs = nil
                self.activeFolderID = nil
                self.activeSmart = .all
                self.refreshContent()
                let top = matches.first.map { String(format: "%.2f", $0.score) } ?? "—"
                self.statusLabel.stringValue = String(
                        format: L10n.t("视觉相似 → %ld 项（最高 %@）"), matches.count, top)
            } catch {
                self.visionIndexRunning = false
                self.statusLabel.stringValue = String(
                        format: L10n.t("视觉相似失败: %@"), String(describing: error))
                NSLog("find similar failed: \(error)")
            }
        }
    }

    private func promptVisionModelSetup() {
        let alert = NSAlert()
        alert.messageText = "视觉模型未安装"
        alert.informativeText =
            "以图搜图需要下载视觉模型（约 371MB，Apache-2.0）。"
            + "在「AI 设置」里下载后即可使用。"
        alert.addButton(withTitle: "打开 AI 设置")
        alert.addButton(withTitle: "取消")
        if alert.runModal() == .alertFirstButtonReturn {
            showAISettings(nil)
        }
    }

    private func tagManagerController() -> TagManagerWindowController {        if let tagManager { return tagManager }
        let controller = TagManagerWindowController(env: env)
        controller.onTagsChanged = { [weak self] in
            guard let self else { return }
            do {
                try self.env.reloadLibraryData()
            } catch {
                NSLog("reload after tag maintenance failed: \(error)")
            }
            self.refreshContent()
            if let first = self.selectedIDs().first {
                self.inspector.show(item: first)
            } else {
                self.inspector.showEmpty()
            }
        }
        tagManager = controller
        return controller
    }

    /// 当前文件夹（含子树）的素材 ID，排除回收站；无文件夹时返回 nil。
    /// 结果经 FolderQueryCache 复用（消 M3 残余 m6）：env.dataVersion 变更即重算。
    private func currentFolderIDs() -> [String]? {
        guard let folderID = activeFolderID else { return nil }
        return env.folderQueryCache.ids(for: folderID, version: env.dataVersion) {
            guard let search = env.search, let index = env.index else { return [] }
            do {
                let allowed = try index.idsInFolders(
                    Array(try search.descendantFolderIDs([folderID])))
                return env.items.filter { allowed.contains($0.id) && !$0.isDeleted }
                    .map(\.id)
            } catch {
                NSLog("folder ids failed for \(folderID): \(error)")
                return []
            }
        }
    }

    private func startTagging(_ scope: TaggingScope) {
        guard !isTagging else {
            statusLabel.stringValue = "打标进行中，已忽略重复触发"
            return
        }
        guard let tagging = env.tagging else {
            statusLabel.stringValue = "未打开库，无法打标"
            return
        }
        // 本地优先：本地模型可用时**不看 key**；两者都无才拦。
        let readiness = env.taggingReadiness
        guard readiness.canStart else { promptBackendSetup(); return }

        isTagging = true
        // 精确 n/N 由 enqueue 的首个进度回调立刻覆盖。
        statusLabel.stringValue = String(
            format: L10n.t("打标中…（%@）"), readiness.summary)
        let onProgress: TaggingService.ProgressHandler = { [weak self] p in
            Task { @MainActor in
                self?.statusLabel.stringValue = Self.taggingProgressText(p)
            }
        }
        Task { @MainActor [weak self] in
            do {
                let final: TaggingProgress
                switch scope {
                case .ids(let ids, let force):
                    final = try await tagging.enqueue(
                        ids: ids, force: force, onProgress: onProgress)
                case .all:
                    final = try await tagging.tagAll(force: true, onProgress: onProgress)
                }
                self?.finishTagging(final, error: nil)
            } catch {
                self?.finishTagging(nil, error: error)
            }
        }
    }

    private static func taggingProgressText(_ p: TaggingProgress) -> String {
        "打标中 \(p.doneCount)/\(p.totalCount)（失败 \(p.failedCount)）"
    }

    private func finishTagging(_ progress: TaggingProgress?, error: Error?) {
        isTagging = false
        if let error {
            statusLabel.stringValue = String(format: L10n.t("打标失败: %@"), String(describing: error))
            let alert = NSAlert()
            alert.messageText = "打标失败"
            alert.informativeText = "\(error)"
            alert.runModal()
            return
        }
        guard let progress else { return }
        do {
            try env.reloadLibraryData()
        } catch {
            NSLog("reload after tagging failed: \(error)")
        }
        refreshContent()
        if let first = selectedIDs().first {
            inspector.show(item: first)
        } else {
            inspector.showEmpty()
        }
        statusLabel.stringValue =
            "打标完成 \(progress.doneCount)/\(progress.totalCount)（失败 \(progress.failedCount)）"
    }

    private func promptBackendSetup() {
        let alert = NSAlert()
        alert.messageText = "没有可用的打标后端"
        alert.informativeText =
            "在 AI 设置里安装本地模型即可离线打标（无需 API key）；"
            + "也可以配置 API key 作为补缺。"
        alert.addButton(withTitle: "打开 AI 设置")
        alert.addButton(withTitle: "取消")
        if alert.runModal() == .alertFirstButtonReturn {
            showAISettings(nil)
        }
    }

    // MARK: - Toolbar / menu actions

    @objc func searchFieldChanged(_ sender: NSTextField) {
        applySearch(sender.stringValue)
    }

    @objc func colorSearch(_ sender: Any?) {
        applyColorFilter(hex: colorHexField.stringValue)
    }

    @objc func cycleLayout(_ sender: Any?) {
        let all = ContentLayoutMode.allCases
        if let idx = all.firstIndex(of: layoutMode) {
            layoutMode = all[(idx + 1) % all.count]
        }
        statusLabel.stringValue = String(format: L10n.t("布局: %@"), layoutMode.title)
    }

    @objc func selectLayout(_ sender: NSMenuItem) {
        if let mode = ContentLayoutMode(rawValue: sender.representedObject as? String ?? "") {
            layoutMode = mode
            statusLabel.stringValue = String(format: L10n.t("布局: %@"), mode.title)
        }
    }

    @objc func selectSort(_ sender: NSMenuItem) {
        if let mode = SortMode(rawValue: sender.representedObject as? String ?? "") {
            sortMode = mode
            statusLabel.stringValue = String(format: L10n.t("排序: %@"), mode.title)
        }
    }

    @objc func undoAction(_ sender: Any?) {
        performOrganizeUndo()
    }

    @objc func redoAction(_ sender: Any?) {
        performOrganizeRedo()
    }

    @objc func deleteToTrash(_ sender: Any?) {
        softDeleteSelection()
    }

    @objc func restoreAction(_ sender: Any?) {
        restoreSelection()
    }

    @objc func purgeAction(_ sender: Any?) {
        purgeSelection()
    }

    @objc func quickClassify(_ sender: Any?) {
        presentFolderPick()
    }

    @objc func editTags(_ sender: Any?) {
        presentTagEditor()
    }

    @objc func openPreviewAction(_ sender: Any?) {
        togglePreview()
    }

    @objc func openDetailAction(_ sender: Any?) {
        openDetail()
    }

    @objc func openOriginalAction(_ sender: Any?) {
        openOriginal()
    }

    @objc func showFilter(_ sender: Any?) {
        presentFilterPanel()
    }

    @objc func showQuickSwitch(_ sender: Any?) {
        presentQuickSwitch()
    }

    @objc func starFromMenu(_ sender: NSMenuItem) {
        setStar(sender.tag)
    }

    // 数字键 1-5 / 0
    func handleNumberKey(_ characters: String) -> Bool {
        guard let ch = characters.first, ch.isNumber || ch == "0" else { return false }
        let star = Int(String(ch)) ?? -1
        guard (0...5).contains(star) else { return false }
        setStar(star)
        return true
    }

    // MARK: - 分栏宽度（可拖拽 + 持久化）

    override func viewDidLayout() {
        super.viewDidLayout()
        guard !didRestorePaneWidths, split.bounds.width > 0 else { return }
        didRestorePaneWidths = true
        applyPaneWidths(env.settings.paneWidths)
    }

    /// 把宽度落到分隔线：先夹侧栏（保证内容栏不破下限），再定检查器。
    private func applyPaneWidths(_ widths: PaneWidths) {
        let total = split.bounds.width
        guard total > 0 else { return }
        let thickness = split.dividerThickness
        let clamped = widths.clamped()
        let sidebarFloor = CGFloat(PaneWidths.sidebarRange.lowerBound)
        let maxSidebar =
            total - CGFloat(PaneWidths.contentMin) - CGFloat(clamped.inspector) - thickness * 2
        let sidebar = min(
            max(CGFloat(clamped.sidebar), sidebarFloor), max(sidebarFloor, maxSidebar))
        split.setPosition(sidebar, ofDividerAt: 0)
        let minSecond = sidebar + thickness + CGFloat(PaneWidths.contentMin)
        split.setPosition(
            max(minSecond, total - CGFloat(clamped.inspector) - thickness), ofDividerAt: 1)
    }

    /// 拖拽过程中每帧写 UserDefaults 太浪费，静默 0.4s 再落盘。
    private func schedulePaneWidthSave() {
        paneWidthSaveWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, let sidebarPaneView, let inspectorPaneView else { return }
            self.env.settings.paneWidths = PaneWidths(
                sidebar: Double(sidebarPaneView.frame.width),
                inspector: Double(inspectorPaneView.frame.width))
        }
        paneWidthSaveWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: item)
    }

    @objc func resetPaneWidthsAction(_ sender: Any?) {
        applyPaneWidths(.standard)
        env.settings.paneWidths = .standard
    }
}

// MARK: - 菜单可用性（AI 打标：空选禁用 / 进行中防重入）

/// 导入进度节流：百分比变化（或收尾）才刷状态栏，避免大目录逐文件刷屏。
private final class PercentGate: @unchecked Sendable {
    private let lock = NSLock()
    private var last = -1

    func shouldEmit(percent: Int, isFinal: Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if percent != last || isFinal {
            last = percent
            return true
        }
        return false
    }
}

extension MainViewController: NSMenuItemValidation, NSToolbarItemValidation {
    /// 工具栏按钮与菜单共用同一套可用性规则（S2.4 空选禁用等）。
    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        guard let action = item.action else { return true }
        let probe = NSMenuItem(title: item.label, action: action, keyEquivalent: "")
        return validateMenuItem(probe)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(aiTagSelected(_:)):
            return !isTagging && !selectedIDs().isEmpty
        case #selector(aiTagFolder(_:)):
            return !isTagging && activeFolderID != nil && !(currentFolderIDs()?.isEmpty ?? true)
        case #selector(aiTagAll(_:)):
            return !isTagging && env.tagging != nil && !env.items.isEmpty
        case #selector(importFilesAction(_:)),
            #selector(importFoldersAction(_:)),
            #selector(importClipboardAction(_:)):
            return !isImporting && env.isReady
        case #selector(migrateLibraryAction(_:)):
            return !isImporting && !isMigrating && env.isReady
        case #selector(navigateBack(_:)):
            return history.canGoBack
        case #selector(navigateForward(_:)):
            return history.canGoForward
        case #selector(toggleWindowPinned(_:)):
            menuItem.state = isWindowPinned ? .on : .off
            return true
        default:
            return true
        }
    }
}

/// 连续滑杆的 tracking loop 在 `mouseDown` 内部跑完（mouseUp 不会再派发给控件），
/// 所以「拖动开始/结束」只能在 super.mouseDown 前后取。
private final class DragTrackingSlider: NSSlider {
    var onDragStart: (() -> Void)?
    var onDragEnd: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        onDragStart?()
        super.mouseDown(with: event)
        onDragEnd?()
    }
}

extension MainViewController: NSSplitViewDelegate {
    func splitView(
        _ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat,
        ofSubviewAt dividerIndex: Int
    ) -> CGFloat {
        if dividerIndex == 0 {
            return CGFloat(PaneWidths.sidebarRange.lowerBound)
        }
        let sidebar = splitView.arrangedSubviews.first?.frame.width ?? 0
        return sidebar + splitView.dividerThickness + CGFloat(PaneWidths.contentMin)
    }

    func splitView(
        _ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat,
        ofSubviewAt dividerIndex: Int
    ) -> CGFloat {
        let thickness = splitView.dividerThickness
        let total = splitView.bounds.width
        if dividerIndex == 0 {
            let inspector = splitView.arrangedSubviews.last?.frame.width ?? 0
            return total - inspector - thickness * 2 - CGFloat(PaneWidths.contentMin)
        }
        return total - CGFloat(PaneWidths.inspectorRange.lowerBound) - thickness
    }

    /// 只有内容栏吸收窗口尺寸变化：侧栏与检查器是用户定的宽度，别被窗口拉扯改掉。
    func splitView(_ splitView: NSSplitView, shouldAdjustSizeOfSubview view: NSView) -> Bool {
        view === contentPaneView
    }

    func splitViewDidResizeSubviews(_ notification: Notification) {
        guard didRestorePaneWidths else { return }
        schedulePaneWidthSave()
    }
}
