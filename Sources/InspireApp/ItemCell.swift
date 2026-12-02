import AppKit
import Foundation
import InspireCore

/// 网格视觉常量（S2.4 与设计稿实测对齐）。
enum GridAppearance {
    /// 选中/多选态主色：实测 #3297FF。
    static let selectionColor = NSColor(srgbRed: 0.196, green: 0.592, blue: 1, alpha: 1)
    /// 选中填充透明度：足以分辨选中，又不盖住缩略图内容。
    static let selectionFillAlpha: CGFloat = 0.16
    static let cornerRadius: CGFloat = 6
    /// 悬停角标（与 hover 预览并存）。
    static let hoverBadgeSymbol = "plus.magnifyingglass"
    static let hoverBadgeSize: CGFloat = 18
}

/// 网格/列表共用素材单元：缩略图 + 文件名 + 星级。
final class ItemCell: NSCollectionViewItem {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("ItemCell")

    let thumbnailView = NSImageView()
    let titleLabel = NSTextField(labelWithString: "")
    let starLabel = NSTextField(labelWithString: "")
    let selectionRing = NSBox()
    /// 选中浅填充：挂在缩略图之上、文字之下，避免文字被染蓝。
    let selectionFill = NSView()
    let hoverBadge = HoverBadgeView()
    let hoverBadgeIcon = NSImageView()

    var representedID: String?

    /// 悬停回调：进入 350ms 后由内容区弹预览，移出即隐（M8，S2.5）。
    /// 跟踪区挂在根视图（NSView）上；NSCollectionViewItem 不是视图，收不到 tracking。
    var onHoverStart: (() -> Void)?
    var onHoverEnd: (() -> Void)?
    /// 悬停角标（放大镜+）被点击：打开该素材详情窗。
    var onHoverBadgeClick: (() -> Void)?
    private weak var hoverRoot: HoverTrackingView?

    /// 内联重命名提交（已 trim、非空且与原名不同）。
    var onRename: ((String) -> Void)?
    /// 编辑会话结束（提交或取消都会走）：宿主据此清掉「待重命名」标记，
    /// 否则下次 reloadData 重建该格会再次自动进入编辑。
    var onRenameEnd: (() -> Void)?
    private let renameField = InlineRenameField()

    /// 选中态由集合视图设置，必须在这里接住——否则选中色只在复用配置那一刻刷一次。
    override var isSelected: Bool {
        didSet { updateRing(selected: isSelected) }
    }

    override func loadView() {
        let root = HoverTrackingView()
        // 角标显隐与预览触发同源：一次 hover 事件做两件事。
        root.onHoverStart = { [weak self] in
            self?.setHoverBadge(visible: true)
            self?.onHoverStart?()
        }
        root.onHoverEnd = { [weak self] in
            self?.setHoverBadge(visible: false)
            self?.onHoverEnd?()
        }
        // 角标点击在根视图按坐标判定：角标本身不参与命中测试（见 `HoverBadgeView`）。
        root.badgeFrame = { [weak self] in
            guard let self, !self.hoverBadge.isHidden else { return .null }
            return self.hoverBadge.frame
        }
        root.onBadgeClick = { [weak self] in
            self?.onHoverBadgeClick?()
        }
        hoverRoot = root

        selectionFill.wantsLayer = true
        selectionFill.layer?.backgroundColor =
            GridAppearance.selectionColor
            .withAlphaComponent(GridAppearance.selectionFillAlpha).cgColor
        selectionFill.layer?.cornerRadius = GridAppearance.cornerRadius
        selectionFill.isHidden = true
        selectionFill.translatesAutoresizingMaskIntoConstraints = false

        selectionRing.boxType = .custom
        selectionRing.borderColor = GridAppearance.selectionColor
        selectionRing.borderWidth = 2
        selectionRing.cornerRadius = GridAppearance.cornerRadius
        selectionRing.isHidden = true
        selectionRing.wantsLayer = true
        selectionRing.layer?.borderWidth = 2
        selectionRing.layer?.borderColor = GridAppearance.selectionColor.cgColor
        selectionRing.layer?.cornerRadius = GridAppearance.cornerRadius
        selectionRing.translatesAutoresizingMaskIntoConstraints = false

        thumbnailView.imageScaling = .scaleProportionallyUpOrDown
        thumbnailView.wantsLayer = true
        thumbnailView.layer?.cornerRadius = 4
        thumbnailView.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        thumbnailView.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = .systemFont(ofSize: 11)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.textColor = .labelColor
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        renameField.font = .systemFont(ofSize: 11)
        renameField.isHidden = true
        renameField.translatesAutoresizingMaskIntoConstraints = false
        renameField.onCommit = { [weak self] name in
            self?.onRename?(name)
        }
        renameField.onEnd = { [weak self] in
            guard let self else { return }
            self.renameField.isHidden = true
            self.titleLabel.isHidden = false
            self.onRenameEnd?()
        }

        starLabel.font = .systemFont(ofSize: 10)
        starLabel.textColor = .systemOrange
        starLabel.translatesAutoresizingMaskIntoConstraints = false

        hoverBadge.wantsLayer = true
        hoverBadge.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
        hoverBadge.layer?.cornerRadius = GridAppearance.hoverBadgeSize / 2
        hoverBadge.isHidden = true
        hoverBadge.translatesAutoresizingMaskIntoConstraints = false

        let symbolConfig = NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
        hoverBadgeIcon.image =
            NSImage(
                systemSymbolName: GridAppearance.hoverBadgeSymbol,
                accessibilityDescription: "打开详情"
            )?.withSymbolConfiguration(symbolConfig)
        hoverBadgeIcon.contentTintColor = .white
        hoverBadgeIcon.translatesAutoresizingMaskIntoConstraints = false
        hoverBadge.addSubview(hoverBadgeIcon)

        root.addSubview(thumbnailView)
        root.addSubview(selectionFill)
        root.addSubview(titleLabel)
        root.addSubview(renameField)
        root.addSubview(starLabel)
        root.addSubview(selectionRing)
        root.addSubview(hoverBadge)

        let badge = GridAppearance.hoverBadgeSize
        NSLayoutConstraint.activate([
            selectionRing.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            selectionRing.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            selectionRing.topAnchor.constraint(equalTo: root.topAnchor),
            selectionRing.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            selectionFill.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            selectionFill.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            selectionFill.topAnchor.constraint(equalTo: root.topAnchor),
            selectionFill.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            thumbnailView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            thumbnailView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            thumbnailView.topAnchor.constraint(equalTo: root.topAnchor),

            titleLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 2),
            titleLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -2),
            titleLabel.topAnchor.constraint(equalTo: thumbnailView.bottomAnchor, constant: 4),

            renameField.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            renameField.trailingAnchor.constraint(equalTo: titleLabel.trailingAnchor),
            renameField.topAnchor.constraint(equalTo: titleLabel.topAnchor),
            renameField.heightAnchor.constraint(equalToConstant: 16),

            starLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 2),
            starLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -2),
            starLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 1),
            starLabel.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            hoverBadge.widthAnchor.constraint(equalToConstant: badge),
            hoverBadge.heightAnchor.constraint(equalToConstant: badge),
            hoverBadge.trailingAnchor.constraint(
                equalTo: thumbnailView.trailingAnchor, constant: -6),
            hoverBadge.bottomAnchor.constraint(
                equalTo: thumbnailView.bottomAnchor, constant: -6),

            hoverBadgeIcon.centerXAnchor.constraint(equalTo: hoverBadge.centerXAnchor),
            hoverBadgeIcon.centerYAnchor.constraint(equalTo: hoverBadge.centerYAnchor),
        ])
        view = root
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        // 复用不会补发 mouseExited：不重置会把角标留在滚进来的新格上。
        setHoverBadge(visible: false)
        endRename(commit: false)
    }

    func beginRename() {
        titleLabel.isHidden = true
        renameField.begin(titleLabel.stringValue)
    }

    func endRename(commit: Bool) {
        if commit {
            renameField.commit()
        } else {
            renameField.cancel()
        }
    }

    func configure(with meta: ItemMetadata, thumbnail: NSImage?) {
        representedID = meta.id
        titleLabel.stringValue = meta.name
        let star = meta.star ?? 0
        starLabel.stringValue = star > 0 ? String(repeating: "★", count: star) : ""
        thumbnailView.image = thumbnail
        thumbnailView.toolTip = meta.name
        updateRing(selected: isSelected)
    }

    func setThumbnail(_ image: NSImage?) {
        thumbnailView.image = image
    }

    func updateRing(selected: Bool) {
        selectionRing.isHidden = !selected
        selectionFill.isHidden = !selected
    }

    func setHoverBadge(visible: Bool) {
        hoverBadge.isHidden = !visible
    }
}

/// 内联重命名字段：回车/失焦提交、Esc 取消。
/// 做成独立子类而不是让两种 cell 各自实现 delegate，是为了让「什么算有效改名」只有一处定义。
final class InlineRenameField: NSTextField {
    /// 提交：值已 trim，非空且与进入编辑时的文本不同。
    var onCommit: ((String) -> Void)?
    /// 编辑会话结束（提交或取消都触发）；宿主要在这里复位自己的显示状态。
    var onEnd: (() -> Void)?

    private var originalText = ""
    private var isEnding = false

    init() {
        super.init(frame: .zero)
        delegate = self
        isBordered = true
        isBezeled = true
        drawsBackground = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func begin(_ text: String) {
        originalText = text
        stringValue = text
        isHidden = false
        window?.makeFirstResponder(self)
        currentEditor()?.selectAll(nil)
    }

    func commit() {
        finish(commit: true)
    }

    func cancel() {
        finish(commit: false)
    }

    private func finish(commit: Bool) {
        guard !isEnding, !isHidden else { return }
        isEnding = true
        defer { isEnding = false }
        let value = stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        // 先置隐藏再放走第一响应者：resign 会回灌 controlTextDidEndEditing，
        // 递归回到这里时 isHidden 已为真，保证一次编辑只结算一次。
        isHidden = true
        if currentEditor() != nil {
            window?.makeFirstResponder(nil)
        }
        if commit, !value.isEmpty, value != originalText {
            onCommit?(value)
        }
        onEnd?()
    }
}

extension InlineRenameField: NSTextFieldDelegate {
    func control(
        _ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector
    ) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.cancelOperation(_:)):
            cancel()
            return true
        case #selector(NSResponder.insertNewline(_:)):
            commit()
            return true
        default:
            return false
        }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        commit()
    }
}

/// 承载悬停跟踪区的根视图：`.inVisibleRect` 自动跟随 cell 位置，无需手工更新 rect。
final class HoverTrackingView: NSView {
    var onHoverStart: (() -> Void)?
    var onHoverEnd: (() -> Void)?
    /// 悬停角标的当前命中矩形（nil / `.null` = 不可点）。命中在根视图上按坐标判定：
    /// 真挂一个 NSButton 当角标会吃掉双击与右键（右键菜单挂在集合视图的 `menu(for:)` 上）。
    var badgeFrame: (() -> CGRect)?
    var onBadgeClick: (() -> Void)?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas {
            removeTrackingArea(area)
        }
        addTrackingArea(
            NSTrackingArea(
                rect: .zero,
                options: [
                    .mouseEnteredAndExited, .cursorUpdate, .inVisibleRect, .activeInKeyWindow,
                ],
                owner: self,
                userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverStart?()
    }

    override func mouseExited(with event: NSEvent) {
        onHoverEnd?()
    }

    override func mouseDown(with event: NSEvent) {
        if isOverBadge(event) {
            onBadgeClick?()
            return
        }
        // 交给响应链继续冒泡：单击选中与双击打开详情都由集合视图自己处理。
        super.mouseDown(with: event)
    }

    override func cursorUpdate(with event: NSEvent) {
        if isOverBadge(event) {
            NSCursor.pointingHand.set()
        } else {
            super.cursorUpdate(with: event)
        }
    }

    private func isOverBadge(_ event: NSEvent) -> Bool {
        guard let badgeFrame else { return false }
        let rect = badgeFrame()
        guard !rect.isNull else { return false }
        return rect.contains(convert(event.locationInWindow, from: nil))
    }
}

/// 悬停角标：只负责「长得像个按钮」，命中测试一律穿透给根视图。
/// NSImageView 是 NSControl 子类，留在命中链上会把单击/双击吃掉。
final class HoverBadgeView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
