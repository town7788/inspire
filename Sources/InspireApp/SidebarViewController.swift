import AppKit
import Foundation
import InspireCore

/// 侧栏：资源库 / 智能视图 / 文件夹树（NSOutlineView）。
/// 拖拽素材到文件夹行 = addToFolders。
final class SidebarViewController: NSViewController, NSOutlineViewDataSource,
    NSOutlineViewDelegate
{
    var onSelectSmart: ((SmartViewKind) -> Void)?
    /// 智能相册点击：只发 id，筛选由主会话查 `SmartAlbumService.album(id:)` 后应用。
    var onSelectSmartAlbum: ((String) -> Void)?
    /// 标签点击：只发标签名，筛选由主会话构造（含层级后代）后应用。
    var onSelectTag: ((String) -> Void)?
    var onRenameSmartAlbum: ((String) -> Void)?
    var onDeleteSmartAlbum: ((String) -> Void)?
    /// 相册排序：offset = -1 上移 / +1 下移。
    var onMoveSmartAlbum: ((String, Int) -> Void)?
    var onSelectFolder: ((String) -> Void)?
    var onSelectLibrary: (() -> Void)?
    var onDropItems: (([String], String) -> Void)?
    /// 文件夹行右键：重命名/删除的确认与落库都在 MainViewController（UI 层只发意图）。
    var onRenameFolder: ((String) -> Void)?
    var onDeleteFolder: ((String) -> Void)?

    private let env: AppEnvironment
    private let outline = SidebarOutlineView()
    private let scrollView = NSScrollView()

    private final class NavNode: NSObject {
        enum Kind {
            case library
            case smart(SmartViewKind)
            case foldersHeader
            case folder(id: String)
            case smartAlbumsHeader
            case smartAlbum(id: String)
            case tagsHeader
            case tag(name: String)
        }

        let kind: Kind
        var title: String
        var depth: Int = 0

        init(kind: Kind, title: String) {
            self.kind = kind
            self.title = title
            super.init()
        }
    }

    private var roots: [NavNode] = []
    private var smartNodes: [SmartViewKind: NavNode] = [:]
    private var folderNodes: [String: NavNode] = [:]
    private var childrenMap: [ObjectIdentifier: [NavNode]] = [:]
    private var expandedFolderIDs: Set<String> = []
    private var smartAlbumsHeaderNode: NavNode?
    private var tagsHeaderNode: NavNode?
    private var tagCounts: [String: Int] = [:]
    /// 侧栏最多列出的标签数：标签动辄上千，全铺开既滚不动也没人看。
    static let tagListLimit = 300
    /// 全库口径计数（`SidebarCounts.compute` 一次算出）：行渲染只查表，不逐行过滤。
    private var counts: [String: Int] = [:]
    /// 前进/后退回放时防止「同步选中态」反过来再触发一次视图切换。
    private var isApplyingExternalSelection = false

    init(env: AppEnvironment) {
        self.env = env
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        let root = NSView()
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("main"))
        column.title = "导航"
        column.width = 200

        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.allowsMultipleSelection = false
        outline.dataSource = self
        outline.delegate = self
        outline.usesAlternatingRowBackgroundColors = true
        outline.registerForDraggedTypes([.string, ItemDragType.pasteboardType])
        outline.indentationPerLevel = 14
        outline.contextMenuProvider = { [weak self] event in
            self?.makeFolderContextMenu(for: event)
        }

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .noBorder
        scrollView.documentView = outline

        root.addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: root.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        view = root
    }

    func reload() {
        rebuildTree()
        counts = SidebarCounts.compute(items: env.items, folders: env.folders)
        tagCounts = Dictionary(
            uniqueKeysWithValues: SidebarCounts.tagCounts(items: env.items).map {
                ($0.tag, $0.count)
            })
        outline.reloadData()
        for kind in SmartViewKind.allCases {
            if let n = smartNodes[kind] { outline.expandItem(n) }
        }
        if let header = smartAlbumsHeaderNode { outline.expandItem(header) }
        if let header = tagsHeaderNode { outline.expandItem(header) }
        for id in expandedFolderIDs {
            if let n = folderNodes[id] { outline.expandItem(n) }
        }
    }

    /// 相册增删改后刷新分区（库内容没变，走同一刷新路径，展开态照旧保留）。
    func reloadSmartAlbums() {
        reload()
    }

    /// 侧栏直读库文件（服务层损坏即抛错，这里只记日志并留空分区，绝不回写覆盖）。
    private func loadSmartAlbums() -> [SmartAlbum] {
        guard let store = env.store else { return [] }
        do {
            return try SmartAlbumService(store: store).list()
        } catch {
            NSLog("sidebar: smart albums load failed: \(error)")
            return []
        }
    }

    private func rebuildTree() {
        env.reloadFolders()
        folderNodes = [:]
        childrenMap = [:]
        expandedFolderIDs.formIntersection(Set(env.folders.map(\.id)))

        let library = NavNode(kind: .library, title: L10n.t("资源库"))
        roots = [library]

        smartNodes = [:]
        for kind in SmartViewKind.allCases {
            let n = NavNode(kind: .smart(kind), title: kind.title)
            smartNodes[kind] = n
            roots.append(n)
            childrenMap[ObjectIdentifier(library)] = SmartViewKind.allCases.compactMap {
                smartNodes[$0]
            }
        }

        let header = NavNode(kind: .foldersHeader, title: L10n.t("文件夹"))
        roots.append(header)

        for f in env.folders {
            folderNodes[f.id] = NavNode(kind: .folder(id: f.id), title: f.name)
        }
        var childIDs = Set<String>()
        for f in env.folders { childIDs.formUnion(f.children) }

        var rootFolders: [NavNode] = []
        for f in env.folders {
            guard let node = folderNodes[f.id] else { continue }
            let kids = f.children.compactMap { folderNodes[$0] }
            for (i, kid) in kids.enumerated() {
                kid.depth = 1
                // 仅直接子级 depth 简化；深层在递归时统一 +1
                _ = i
            }
            childrenMap[ObjectIdentifier(node)] = kids
            if !childIDs.contains(f.id) {
                rootFolders.append(node)
            }
        }
        // 深度：从根递归标注
        func markDepth(_ nodes: [NavNode], depth: Int) {
            for n in nodes {
                n.depth = depth
                markDepth(childrenMap[ObjectIdentifier(n)] ?? [], depth: depth + 1)
            }
        }
        markDepth(rootFolders, depth: 0)
        childrenMap[ObjectIdentifier(header)] = rootFolders

        let albumsHeader = NavNode(kind: .smartAlbumsHeader, title: L10n.t("智能相册"))
        smartAlbumsHeaderNode = albumsHeader
        roots.append(albumsHeader)
        let albumNodes = loadSmartAlbums().map { album -> NavNode in
            let node = NavNode(kind: .smartAlbum(id: album.id), title: album.name)
            node.depth = 1
            return node
        }
        childrenMap[ObjectIdentifier(albumsHeader)] = albumNodes

        let tagsHeader = NavNode(kind: .tagsHeader, title: L10n.t("标签"))
        tagsHeaderNode = tagsHeader
        roots.append(tagsHeader)
        let tagNodes = SidebarCounts.tagCounts(items: env.items)
            .prefix(Self.tagListLimit)
            .map { entry -> NavNode in
                // 行上显示中文名，筛选仍按原始标签（存量库里还是英文原文）。
                let node = NavNode(
                    kind: .tag(name: entry.tag),
                    title: TagVocabulary.displayName(for: entry.tag))
                node.depth = 1
                return node
            }
        childrenMap[ObjectIdentifier(tagsHeader)] = tagNodes
    }

    // MARK: - Data source

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let node = item as? NavNode else { return roots.count }
        return (childrenMap[ObjectIdentifier(node)] ?? []).count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let node = item as? NavNode else { return roots[index] }
        return (childrenMap[ObjectIdentifier(node)] ?? [])[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let node = item as? NavNode else { return false }
        switch node.kind {
        case .library:
            return true
        case .foldersHeader, .smartAlbumsHeader, .tagsHeader:
            return !(childrenMap[ObjectIdentifier(node)] ?? []).isEmpty
        case .folder:
            return !(childrenMap[ObjectIdentifier(node)] ?? []).isEmpty
        case .smart, .smartAlbum, .tag:
            return false
        }
    }

    func outlineView(
        _ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any
    ) -> NSView? {
        guard let node = item as? NavNode else { return nil }
        let id = NSUserInterfaceItemIdentifier("sidebarCell")
        let cell: NSTableCellView
        if let reused = outlineView.makeView(withIdentifier: id, owner: self)
            as? NSTableCellView
        {
            cell = reused
        } else {
            cell = NSTableCellView()
            cell.identifier = id
            let tf = NSTextField(labelWithString: "")
            tf.translatesAutoresizingMaskIntoConstraints = false
            tf.lineBreakMode = .byTruncatingTail
            cell.addSubview(tf)
            cell.textField = tf

            let countField = NSTextField(labelWithString: "")
            countField.identifier = Self.countLabelIdentifier
            countField.translatesAutoresizingMaskIntoConstraints = false
            countField.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            countField.textColor = .secondaryLabelColor
            countField.alignment = .right
            countField.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
            cell.addSubview(countField)

            NSLayoutConstraint.activate([
                tf.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                tf.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                countField.leadingAnchor.constraint(
                    greaterThanOrEqualTo: tf.trailingAnchor, constant: 6),
                countField.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
                countField.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
        }
        let prefix: String
        switch node.kind {
        case .library: prefix = "▸ "
        case .smart: prefix = "◈ "
        case .foldersHeader, .smartAlbumsHeader, .tagsHeader: prefix = "▾ "
        case .folder: prefix = "▸ "
        case .smartAlbum: prefix = "◇ "
        case .tag: prefix = "# "
        }
        cell.textField?.stringValue = prefix + node.title
        cell.textField?.font = .systemFont(ofSize: 13)
        let countField = cell.subviews
            .compactMap { $0 as? NSTextField }
            .first { $0.identifier == Self.countLabelIdentifier }
        if let value = count(for: node) {
            countField?.stringValue = String(value)
            countField?.isHidden = false
        } else {
            countField?.stringValue = ""
            countField?.isHidden = true
        }
        return cell
    }

    /// 计数标签没有专用槽位（`NSTableCellView` 只给 textField/imageView），按 identifier 找回。
    private static let countLabelIdentifier = NSUserInterfaceItemIdentifier("sidebarCount")

    /// 计数行：智能视图与文件夹有，资源库/分区标题没有。
    private func count(for node: NavNode) -> Int? {
        switch node.kind {
        case .smart(let kind):
            return counts[kind.countsKey]
        case .folder(let id):
            return counts[id]
        case .tag(let name):
            return tagCounts[name]
        case .library, .foldersHeader, .smartAlbumsHeader, .smartAlbum, .tagsHeader:
            return nil
        }
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !isApplyingExternalSelection else { return }
        guard outline.selectedRow >= 0,
            let node = outline.item(atRow: outline.selectedRow) as? NavNode
        else { return }
        switch node.kind {
        case .library:
            onSelectLibrary?()
        case .smart(let kind):
            onSelectSmart?(kind)
        case .folder(let id):
            onSelectFolder?(id)
        case .smartAlbum(let id):
            onSelectSmartAlbum?(id)
        case .tag(let name):
            onSelectTag?(name)
        case .foldersHeader, .smartAlbumsHeader, .tagsHeader:
            break
        }
    }

    /// 历史回放：把选中态摆到目标视图上，但不回调（回放已自行切视图）。
    func select(smart: SmartViewKind?, folderID: String?) {
        let node: NavNode?
        if let folderID, let folder = folderNodes[folderID] {
            node = folder
            if let parentID = env.folders.first(where: { $0.children.contains(folderID) })?.id,
                let parent = folderNodes[parentID]
            {
                outline.expandItem(parent)
            }
        } else if let smart {
            node = smartNodes[smart]
        } else {
            node = roots.first { if case .library = $0.kind { true } else { false } }
        }
        guard let node else { return }
        let row = outline.row(forItem: node)
        guard row >= 0 else { return }
        isApplyingExternalSelection = true
        outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        isApplyingExternalSelection = false
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        guard let node = notification.userInfo?["NSObject"] as? NavNode,
            case .folder(let id) = node.kind
        else { return }
        expandedFolderIDs.insert(id)
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        guard let node = notification.userInfo?["NSObject"] as? NavNode,
            case .folder(let id) = node.kind
        else { return }
        expandedFolderIDs.remove(id)
    }

    // MARK: - 右键菜单（T1）

    /// 只有文件夹行有菜单：资源库/智能视图/分区标题返回 nil（不弹）。
    /// 命中行由事件坐标裁定，不依赖 `clickedRow`（它在菜单构建阶段之外才稳定）。
    private func makeFolderContextMenu(for event: NSEvent) -> NSMenu? {
        let point = outline.convert(event.locationInWindow, from: nil)
        let row = outline.row(at: point)
        guard row >= 0, let node = outline.item(atRow: row) as? NavNode else { return nil }
        if case .smartAlbum(let albumID) = node.kind {
            return makeSmartAlbumContextMenu(albumID: albumID)
        }
        guard case .folder(let folderID) = node.kind else { return nil }
        let actions = ContextMenuPolicy.folderActions(isFolderRow: true)
        guard !actions.isEmpty else { return nil }

        let menu = NSMenu()
        menu.autoenablesItems = false
        for action in actions {
            let item = NSMenuItem(
                title: Self.title(for: action),
                action: #selector(folderContextAction(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = FolderMenuCommand(action: action, folderID: folderID)
            menu.addItem(item)
        }
        return menu
    }

    /// 智能相册行菜单：重命名 / 上移 / 下移 / 删除。顺序即侧栏顺序，改完立即刷新。
    private func makeSmartAlbumContextMenu(albumID: String) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for (title, selector) in [
            ("重命名…", #selector(smartAlbumRenameAction(_:))),
            ("上移", #selector(smartAlbumMoveUpAction(_:))),
            ("下移", #selector(smartAlbumMoveDownAction(_:))),
            ("删除…", #selector(smartAlbumDeleteAction(_:))),
        ] {
            let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
            item.target = self
            item.representedObject = albumID
            menu.addItem(item)
            if title == "删除…" {
                menu.insertItem(.separator(), at: menu.numberOfItems - 1)
            }
        }
        return menu
    }

    @objc private func smartAlbumRenameAction(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        onRenameSmartAlbum?(id)
    }

    @objc private func smartAlbumMoveUpAction(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        onMoveSmartAlbum?(id, -1)
    }

    @objc private func smartAlbumMoveDownAction(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        onMoveSmartAlbum?(id, 1)
    }

    @objc private func smartAlbumDeleteAction(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        onDeleteSmartAlbum?(id)
    }

    @objc private func folderContextAction(_ sender: NSMenuItem) {
        guard let cmd = sender.representedObject as? FolderMenuCommand else { return }
        switch cmd.action {
        case .rename:
            onRenameFolder?(cmd.folderID)
        case .delete:
            onDeleteFolder?(cmd.folderID)
        }
    }

    private static func title(for action: FolderContextAction) -> String {
        switch action {
        case .rename: "重命名…"
        case .delete: "删除文件夹…"
        }
    }

    // MARK: - Drop targets for item IDs

    func outlineView(
        _ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo,
        proposedItem item: Any?, proposedChildIndex index: Int
    ) -> NSDragOperation {
        guard let node = item as? NavNode, case .folder = node.kind else { return [] }
        let types = info.draggingPasteboard.availableType(
            from: [ItemDragType.pasteboardType, .string])
        return types == nil ? [] : .copy
    }

    func outlineView(
        _ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?,
        childIndex index: Int
    ) -> Bool {
        guard let node = item as? NavNode, case .folder(let folderID) = node.kind else {
            return false
        }
        let pb = info.draggingPasteboard
        var ids: [String] = []
        if let data = pb.data(forType: ItemDragType.pasteboardType),
            let decoded = ItemDragType.decode(data)
        {
            ids = decoded
        } else if let raw = pb.string(forType: .string) {
            ids = raw.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
        }
        guard !ids.isEmpty else { return false }
        onDropItems?(ids, folderID)
        return true
    }
}

/// 菜单项载荷：动作 + 目标文件夹（菜单是一次性的，不需要再走一遍命中查询）。
struct FolderMenuCommand {
    let action: FolderContextAction
    let folderID: String
}

/// 右键菜单按命中行构建：`NSView.menu(for:)` 才带事件坐标，
/// 静态 `menu` 属性拿不到「点的是哪一行」。
final class SidebarOutlineView: NSOutlineView {
    var contextMenuProvider: ((NSEvent) -> NSMenu?)?

    override func menu(for event: NSEvent) -> NSMenu? {
        contextMenuProvider?(event) ?? super.menu(for: event)
    }
}
