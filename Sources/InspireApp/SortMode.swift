import Foundation
import InspireCore

enum ContentLayoutMode: String, CaseIterable {
    case waterfall
    case grid
    case justified
    case list

    var title: String {
        switch self {
        case .waterfall: L10n.t("瀑布流")
        case .grid: L10n.t("网格")
        // 自适应：行等高，行内宽度按原比例铺满。
        case .justified: L10n.t("自适应")
        case .list: L10n.t("列表")
        }
    }
}

enum SortMode: String, CaseIterable {
    case name
    // rawValue 沿用旧名：`inspire.sort` 里存的是旧字符串，改了就静默丢用户存档。
    case dateAdded = "date"
    case size
    case ext
    case star = "rating"
    case random
    /// 像素尺寸（宽×高）：列表表头「尺寸」列专用，不进制式菜单——
    /// spec S1.3 的排序菜单只要六项，多一项就是没经确认的界面改动。
    case dimension

    /// 显式给出，覆盖 CaseIterable 的自动收集（`dimension` 因此不出现在菜单里）。
    static var allCases: [SortMode] { [.name, .dateAdded, .size, .ext, .star, .random] }

    var title: String {
        switch self {
        case .name: L10n.t("名称")
        case .dateAdded: L10n.t("日期")
        case .size: L10n.t("大小")
        case .ext: L10n.t("扩展名")
        case .star: L10n.t("评分")
        case .random: L10n.t("随机")
        case .dimension: L10n.t("尺寸")
        }
    }

    /// 该排序「第一眼」的自然方向：名字/扩展名从 A 起，其余从最新/最大/最高分起。
    var startsDescending: Bool { self != .name && self != .ext }
}

enum SmartViewKind: String, CaseIterable {
    case all
    case recent
    case uncategorized
    case untagged
    case trash

    var title: String {
        switch self {
        case .all: L10n.t("全部")
        case .recent: L10n.t("最近使用")
        case .uncategorized: L10n.t("未分类")
        case .untagged: L10n.t("未标签")
        case .trash: L10n.t("回收站")
        }
    }

    /// `SidebarCounts` 的计数键；与 rawValue 一致是巧合，显式映射才不会被改名带偏。
    var countsKey: String {
        switch self {
        case .all: SidebarCounts.allKey
        case .recent: SidebarCounts.recentKey
        case .uncategorized: SidebarCounts.uncategorizedKey
        case .untagged: SidebarCounts.untaggedKey
        case .trash: SidebarCounts.trashKey
        }
    }
}
