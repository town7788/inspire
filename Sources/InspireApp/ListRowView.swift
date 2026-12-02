import AppKit
import Foundation
import InspireCore

/// 列表模式的列定义：表头（`ListHeaderBar`）与行视图（`ListRowView`）共用这一份。
/// 列宽散在两处各写一遍数字，改一列就会错位，故只在这里定义。
enum ListColumns {
    struct Column {
        let mode: SortMode
        let title: String
        /// nil = 吃掉剩余宽度（名称列）。
        let width: CGFloat?
    }

    static let all: [Column] = [
        Column(mode: .name, title: "名称", width: nil),
        Column(mode: .dimension, title: "尺寸", width: 100),
        Column(mode: .ext, title: "扩展名", width: 90),
        Column(mode: .size, title: "大小", width: 80),
        Column(mode: .dateAdded, title: "添加日期", width: 140),
    ]

    /// 内容区左右留白：行 frame 与表头内容都从这条线起步，两边同源才不会错位。
    static let horizontalInset: CGFloat = 12
    static let thumbnailSize: CGFloat = 48
    /// 缩略图与名称、名称列与首个定宽列之间的间距。
    static let columnGap: CGFloat = 8
    /// 名称列文本起点（相对内容区左缘）：表头把「名称」缩进到这里，标题才压在文本正上方。
    static let nameColumnLeading = horizontalInset + thumbnailSize + columnGap
    /// 行高 56 = 48pt 缩略图 + 上下各 4pt 呼吸；布局层再留 2pt 行缝，行内容区仍有 54pt。
    static let rowHeight: CGFloat = 56
    static let rowGap: CGFloat = 2
}

/// 内容区把缩略图/悬停/选中接到单元时只依赖这几项：网格 `ItemCell` 与列表行走同一套逻辑。
@MainActor
protocol ItemCellHosting: AnyObject {
    var representedID: String? { get set }
    var view: NSView { get }
    var titleLabel: NSTextField { get }
    var thumbnailView: NSImageView { get }
    var onHoverStart: (() -> Void)? { get set }
    var onHoverEnd: (() -> Void)? { get set }

    func configure(with meta: ItemMetadata, thumbnail: NSImage?)
    func setThumbnail(_ image: NSImage?)
}

extension ItemCell: ItemCellHosting {}

/// 列表行：48pt 缩略图 + 名称 + 尺寸 + 扩展名 + 大小 + 添加日期。
/// 列宽全部来自 `ListColumns`；行内不做内联重命名（右键重命名走既有入口）。
final class ListRowView: NSCollectionViewItem, ItemCellHosting {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("ListRowView")

    let thumbnailView = NSImageView()
    let titleLabel = NSTextField(labelWithString: "")
    var representedID: String?

    var onHoverStart: (() -> Void)?
    var onHoverEnd: (() -> Void)?

    /// 选中填充与网格同一色（`GridAppearance.selectionColor`），透明度也同值。
    private let highlight = NSView()
    private var valueLabels: [NSTextField] = []

    override var isSelected: Bool {
        didSet { highlight.isHidden = !isSelected }
    }

    override func loadView() {
        let root = HoverTrackingView()
        root.onHoverStart = { [weak self] in self?.onHoverStart?() }
        root.onHoverEnd = { [weak self] in self?.onHoverEnd?() }

        highlight.wantsLayer = true
        highlight.layer?.backgroundColor =
            GridAppearance.selectionColor
            .withAlphaComponent(GridAppearance.selectionFillAlpha).cgColor
        highlight.layer?.borderWidth = 1
        highlight.layer?.borderColor = GridAppearance.selectionColor.cgColor
        highlight.layer?.cornerRadius = GridAppearance.cornerRadius
        highlight.isHidden = !isSelected
        highlight.translatesAutoresizingMaskIntoConstraints = false

        thumbnailView.imageScaling = .scaleProportionallyUpOrDown
        thumbnailView.wantsLayer = true
        thumbnailView.layer?.cornerRadius = 4
        thumbnailView.layer?.backgroundColor = NSColor.clear.cgColor
        thumbnailView.translatesAutoresizingMaskIntoConstraints = false

        for (index, column) in ListColumns.all.enumerated() {
            let label = index == 0 ? titleLabel : NSTextField(labelWithString: "")
            label.font = index == 0
                ? .systemFont(ofSize: 11)
                : .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            label.textColor = index == 0 ? .labelColor : .secondaryLabelColor
            label.lineBreakMode = .byTruncatingTail
            label.maximumNumberOfLines = 1
            label.translatesAutoresizingMaskIntoConstraints = false
            if let width = column.width {
                // 定宽列：压缩阻力拉满，长文本只能截断，不能把列挤歪。
                label.setContentCompressionResistancePriority(.required, for: .horizontal)
                label.widthAnchor.constraint(equalToConstant: width).isActive = true
            } else {
                // 名称列吃掉剩余宽度，只在空间不足时先被压缩。
                label.setContentHuggingPriority(.init(1), for: .horizontal)
                label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            }
            valueLabels.append(label)
        }

        root.addSubview(highlight)
        root.addSubview(thumbnailView)
        for label in valueLabels {
            root.addSubview(label)
        }

        NSLayoutConstraint.activate([
            highlight.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            highlight.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            highlight.topAnchor.constraint(equalTo: root.topAnchor),
            highlight.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            thumbnailView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            thumbnailView.centerYAnchor.constraint(equalTo: root.centerYAnchor),
            thumbnailView.widthAnchor.constraint(equalToConstant: ListColumns.thumbnailSize),
            thumbnailView.heightAnchor.constraint(equalToConstant: ListColumns.thumbnailSize),
        ])

        for (index, label) in valueLabels.enumerated() {
            NSLayoutConstraint.activate([
                label.centerYAnchor.constraint(equalTo: root.centerYAnchor)
            ])
            if index == 0 {
                label.leadingAnchor.constraint(
                    equalTo: thumbnailView.trailingAnchor, constant: ListColumns.columnGap
                ).isActive = true
            } else {
                label.leadingAnchor.constraint(equalTo: valueLabels[index - 1].trailingAnchor)
                    .isActive = true
            }
        }
        if let last = valueLabels.last {
            // 末列右缘与表头末列对齐：行 frame 右缘即表头内容区的右缘。
            last.trailingAnchor.constraint(equalTo: root.trailingAnchor).isActive = true
        }
        view = root
    }

    func configure(with meta: ItemMetadata, thumbnail: NSImage?) {
        representedID = meta.id
        titleLabel.stringValue = meta.name
        titleLabel.toolTip = meta.name
        for (index, column) in ListColumns.all.enumerated() where index > 0 {
            valueLabels[index].stringValue = Self.value(for: column.mode, meta: meta)
        }
        thumbnailView.image = thumbnail
        highlight.isHidden = !isSelected
    }

    func setThumbnail(_ image: NSImage?) {
        thumbnailView.image = image
    }

    private static func value(for mode: SortMode, meta: ItemMetadata) -> String {
        switch mode {
        case .dimension:
            guard meta.width > 0, meta.height > 0 else { return "—" }
            return "\(meta.width)×\(meta.height)"
        case .ext:
            return meta.ext.isEmpty ? "—" : meta.ext.uppercased()
        case .size:
            return meta.size > 0 ? ByteCountFormat.string(meta.size) : "—"
        case .dateAdded:
            return TimeFormat.string(meta.btime)
        case .name, .star, .random:
            return ""
        }
    }
}
