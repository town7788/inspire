import Foundation

/// 素材右键菜单的动作。AppKit 侧只按本枚举建菜单项，行为统一走同一入口。
public enum ItemContextAction: String, CaseIterable, Sendable {
    case open
    case openInWindow
    case revealInFinder
    case rename
    case duplicate
    case editTags
    case addToFolder
    case copyImage
    case copyFileName
    case copyFilePath
    case findSimilar
    case tagWithAI
    case batchExport
    case exportOriginal
    case moveToTrash
    case restoreFromTrash
    case purgeFromTrash
}

/// 右键所处的视图语义：回收站是唯一换了动作集的视图。
public enum ContextMenuView: String, Sendable {
    case library
    case trash
}

/// 侧栏文件夹行的右键动作。
public enum FolderContextAction: String, CaseIterable, Sendable {
    case rename
    case delete
}

/// 右键菜单的动作集合与可用性（纯逻辑，不依赖 AppKit）。
/// 「空选不弹」是硬语义：选中集为空时动作集合也是空，菜单因此不可能被建出来——
/// 建哪些项与哪些可用同源，不会出现「菜单在但全灰」的中间态。
public enum ContextMenuPolicy {
    public static func actions(
        for view: ContextMenuView, selectionCount: Int
    ) -> [ItemContextAction] {
        guard selectionCount > 0 else { return [] }
        switch view {
        case .library:
            return [
                .open, .openInWindow, .revealInFinder,
                .rename, .duplicate,
                .editTags, .addToFolder,
                .copyImage, .copyFileName, .copyFilePath,
                .findSimilar, .tagWithAI, .batchExport, .exportOriginal,
                .moveToTrash,
            ]
        case .trash:
            return [.restoreFromTrash, .purgeFromTrash]
        }
    }

    /// 分组边界：同一组内不插线，组间插线（顺序与 `actions` 一致）。
    /// 放在 policy 里而非 builder，是为了让分组顺序也能被 headless 测试锁定。
    public static let separatorBefore: Set<ItemContextAction> = [
        .rename, .editTags, .findSimilar, .moveToTrash, .purgeFromTrash,
    ]

    /// 评分子菜单取值：1–5 为星级，0 表示清除评分；空选无子菜单。
    public static func starValues(selectionCount: Int) -> [Int] {
        guard selectionCount > 0 else { return [] }
        return [1, 2, 3, 4, 5, 0]
    }

    /// 侧栏只有文件夹行有右键动作（资源库/智能视图/分区标题一律不弹）。
    public static func folderActions(isFolderRow: Bool) -> [FolderContextAction] {
        isFolderRow ? [.rename, .delete] : []
    }
}
