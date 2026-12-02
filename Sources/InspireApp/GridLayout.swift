import AppKit
import Foundation

/// 四态自定义布局：瀑布流（原比例）/ 网格（等大）/ 自适应（行等高、行内铺满）/ 列表。
final class ContentGridLayout: NSCollectionViewLayout {
    enum Mode {
        case waterfall
        case grid
        case justified
        case list
    }

    var mode: Mode = .grid {
        didSet {
            if oldValue != mode {
                invalidateLayout()
            }
        }
    }

    /// 瀑布流/网格列宽目标（80–320，工具栏缩放滑杆驱动）；列表忽略。
    var preferredItemWidth: CGFloat = 200 {
        didSet {
            if oldValue != preferredItemWidth {
                invalidateLayout()
            }
        }
    }
    /// 单元间隙统一 8pt（S2.4）：网格列距与行距、瀑布流列距与纵向步进同值。
    static let itemSpacing: CGFloat = 8
    var spacing: CGFloat = ContentGridLayout.itemSpacing
    var sectionInset = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)

    private var attributesCache: [NSCollectionViewLayoutAttributes] = []
    private var contentSize: CGSize = .zero
    private var itemSizeProvider: ((IndexPath) -> CGSize)?

    func setItemSizeProvider(_ provider: @escaping (IndexPath) -> CGSize) {
        itemSizeProvider = provider
    }

    override var collectionViewContentSize: CGSize { contentSize }

    override func prepare() {
        super.prepare()
        guard let cv = collectionView else {
            attributesCache = []
            contentSize = .zero
            return
        }
        let dataCount = cv.numberOfSections > 0 ? cv.numberOfItems(inSection: 0) : 0
        guard dataCount > 0 else {
            attributesCache = []
            contentSize = .zero
            return
        }

        let width = max(cv.bounds.width, 1)
        let innerWidth = max(width - sectionInset.left - sectionInset.right, 1)
        var built: [NSCollectionViewLayoutAttributes] = []

        switch mode {
        case .list:
            // 行高与左右留白都取自 `ListColumns`（表头同源）：两处各写一份会立刻错位。
            let inset = ListColumns.horizontalInset
            let rowHeight = ListColumns.rowHeight
            let rowWidth = max(width - inset * 2, 1)
            for i in 0..<dataCount {
                let ip = IndexPath(item: i, section: 0)
                let a = NSCollectionViewLayoutAttributes(forItemWith: ip)
                a.frame = CGRect(
                    x: inset,
                    y: sectionInset.top + CGFloat(i) * rowHeight,
                    width: rowWidth,
                    height: rowHeight - ListColumns.rowGap)
                built.append(a)
            }
            let total = sectionInset.top + CGFloat(dataCount) * rowHeight + sectionInset.bottom
            contentSize = CGSize(width: width, height: total)

        case .grid:
            let columns = max(Int(floor(innerWidth / preferredItemWidth)), 1)
            let cellW = (innerWidth - spacing * CGFloat(columns - 1)) / CGFloat(columns)
            for i in 0..<dataCount {
                let ip = IndexPath(item: i, section: 0)
                let col = i % columns
                let row = i / columns
                let a = NSCollectionViewLayoutAttributes(forItemWith: ip)
                // 网格 = 等大（spec m2 S2.2）：高度取列宽，不跟素材原比例走，
                // 否则竖图按原始像素高算会撑出上千 pt 的行高。
                a.frame = CGRect(
                    x: sectionInset.left + CGFloat(col) * (cellW + spacing),
                    y: sectionInset.top + CGFloat(row) * (cellW + spacing),
                    width: cellW,
                    height: cellW)
                built.append(a)
            }
            var maxY: CGFloat = sectionInset.top
            for a in built {
                maxY = max(maxY, a.frame.maxY)
            }
            contentSize = CGSize(width: width, height: maxY + sectionInset.bottom)

        case .justified:
            var y = sectionInset.top
            for row in justifiedRows(count: dataCount, innerWidth: innerWidth) {
                var x = sectionInset.left
                for (offset, index) in row.indices.enumerated() {
                    let ip = IndexPath(item: index, section: 0)
                    let remaining = max(innerWidth - (x - sectionInset.left), 1)
                    let isLastInRow = offset == row.indices.count - 1
                    // 铺满行的最后一格吃掉累计误差：小数累加后行右缘才不会差出 1pt 缝。
                    let natural = Self.justifiedAspect(itemSizeProvider?(ip)) * row.height
                    let width =
                        isLastInRow && !row.isPartialLast ? remaining : min(natural, remaining)
                    let a = NSCollectionViewLayoutAttributes(forItemWith: ip)
                    a.frame = CGRect(x: x, y: y, width: width, height: row.height)
                    built.append(a)
                    x += width + spacing
                }
                y += row.height + spacing
            }
            // 循环末尾多加了一次行距，减回去才是贴底的真实高度。
            let bottom = y > sectionInset.top ? y - spacing + sectionInset.bottom : sectionInset.top
            contentSize = CGSize(width: width, height: bottom)

        case .waterfall:
            let columns = max(Int(floor(innerWidth / preferredItemWidth)), 1)
            let colW = (innerWidth - spacing * CGFloat(columns - 1)) / CGFloat(columns)
            var heights = [CGFloat](repeating: sectionInset.top, count: columns)
            for i in 0..<dataCount {
                let ip = IndexPath(item: i, section: 0)
                let aspect = itemSizeProvider?(ip) ?? CGSize(width: 1, height: 1)
                let h: CGFloat
                if aspect.width > 0, aspect.height > 0 {
                    h = colW * aspect.height / aspect.width
                } else {
                    h = colW
                }
                let col = heights.enumerated().min { $0.element < $1.element }!.offset
                let a = NSCollectionViewLayoutAttributes(forItemWith: ip)
                a.frame = CGRect(
                    x: sectionInset.left + CGFloat(col) * (colW + spacing),
                    y: heights[col],
                    width: colW,
                    height: h)
                built.append(a)
                heights[col] += h + spacing
            }
            contentSize = CGSize(
                width: width,
                height: (heights.max() ?? sectionInset.top) + sectionInset.bottom)
        }

        attributesCache = built
    }

    override func layoutAttributesForElements(in rect: NSRect) -> [NSCollectionViewLayoutAttributes] {
        attributesCache.filter { $0.frame.intersects(rect) }
    }

    override func layoutAttributesForItem(at indexPath: IndexPath)
        -> NSCollectionViewLayoutAttributes?
    {
        attributesCache.first { $0.indexPath == indexPath }
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool {
        newBounds.size != collectionView?.bounds.size
    }

    // MARK: - 自适应（justified）

    /// 一行：成员下标 + 行高；`isPartialLast` 标记「不足一整行」的末行（宽度不拉伸）。
    private struct JustifiedRow {
        var indices: [Int]
        var height: CGFloat
        var isPartialLast: Bool
    }

    /// 行高下限：一行塞了太多超宽图时，反算出来的行高会把缩略图压成一条缝。
    private static let justifiedMinHeight: CGFloat = 48
    /// 原比例夹到 [0.2, 5]：全景长图与超长竖图不夹的话，一格就能独占一行或撑出巨幅。
    private static let justifiedAspectRange: ClosedRange<CGFloat> = 0.2...5

    private static func justifiedAspect(_ size: CGSize?) -> CGFloat {
        guard let size, size.width > 0, size.height > 0 else { return 1 }
        let ratio = size.width / size.height
        return min(max(ratio, justifiedAspectRange.lowerBound), justifiedAspectRange.upperBound)
    }

    /// 分行：从前往后贪心攒行，攒到「按原比例铺满整行」的行高不大于目标行高为止。
    /// 目标行高取缩放滑杆的列宽值——滑杆在三种布局里都只回答「一格多大」。
    private func justifiedRows(count: Int, innerWidth: CGFloat) -> [JustifiedRow] {
        let targetHeight = max(preferredItemWidth, Self.justifiedMinHeight)
        let minimum = Self.justifiedMinHeight
        var rows: [JustifiedRow] = []
        var indices: [Int] = []
        var sumAspect: CGFloat = 0
        for index in 0..<count {
            let ip = IndexPath(item: index, section: 0)
            sumAspect += Self.justifiedAspect(itemSizeProvider?(ip))
            indices.append(index)
            let gaps = spacing * CGFloat(indices.count - 1)
            let filled = (innerWidth - gaps) / sumAspect
            guard filled <= targetHeight else { continue }
            rows.append(
                JustifiedRow(
                    indices: indices, height: max(filled, minimum), isPartialLast: false))
            indices = []
            sumAspect = 0
        }
        if !indices.isEmpty {
            let gaps = spacing * CGFloat(indices.count - 1)
            let filled = (innerWidth - gaps) / sumAspect
            // 末行不铺满：按目标行高排，仅在自然宽度已经撑破行宽时才退化成铺满宽度。
            let height = max(min(targetHeight, filled), minimum)
            rows.append(
                JustifiedRow(indices: indices, height: height, isPartialLast: true))
        }
        return rows
    }
}
