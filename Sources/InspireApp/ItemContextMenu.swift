import AppKit
import InspireCore

/// 素材右键菜单的 AppKit 映射层：动作集合与可用性由 `ContextMenuPolicy` 决定，
/// 本层只负责标题/子菜单/分隔线。
///
/// 全部菜单项挂显式 target + 单一 @objc 入口，不走响应链：内容区是 split 的
/// arrangedSubview，响应链要穿过三层容器才到 MainViewController，不是可靠契约。
enum ItemContextMenuBuilder {
    static func makeMenu(
        actions: [ItemContextAction], selectionCount: Int,
        target: AnyObject, itemSelector: Selector, starSelector: Selector
    ) -> NSMenu {
        let menu = NSMenu()
        // 可用性已由 policy 定好：不交给 AppKit 按 target/action 重新判定。
        menu.autoenablesItems = false
        var copySubmenu: NSMenu?
        var hasStar = false

        for action in actions {
            if ContextMenuPolicy.separatorBefore.contains(action) {
                menu.addItem(.separator())
            }
            switch action {
            case .copyImage, .copyFileName, .copyFilePath:
                let submenu: NSMenu
                if let existing = copySubmenu {
                    submenu = existing
                } else {
                    submenu = NSMenu(title: "拷贝")
                    submenu.autoenablesItems = false
                    let holder = NSMenuItem(title: "拷贝", action: nil, keyEquivalent: "")
                    holder.submenu = submenu
                    menu.addItem(holder)
                    copySubmenu = submenu
                }
                submenu.addItem(
                    makeItem(action: action, target: target, selector: itemSelector))

            case .addToFolder:
                // 评分紧跟标签编辑之后，顺序按常用频率排。
                if !hasStar {
                    if let stars = makeStarSubmenu(
                        selectionCount: selectionCount, target: target, selector: starSelector)
                    {
                        menu.addItem(stars)
                    }
                    hasStar = true
                }
                menu.addItem(
                    makeItem(action: action, target: target, selector: itemSelector))

            default:
                menu.addItem(
                    makeItem(action: action, target: target, selector: itemSelector))
            }
        }
        return menu
    }

    private static func makeItem(
        action: ItemContextAction, target: AnyObject, selector: Selector
    ) -> NSMenuItem {
        let item = NSMenuItem(
            title: title(for: action), action: selector, keyEquivalent: "")
        item.target = target
        item.representedObject = action.rawValue
        return item
    }

    private static func makeStarSubmenu(
        selectionCount: Int, target: AnyObject, selector: Selector
    ) -> NSMenuItem? {
        let values = ContextMenuPolicy.starValues(selectionCount: selectionCount)
        guard !values.isEmpty else { return nil }
        let submenu = NSMenu(title: "评分")
        submenu.autoenablesItems = false
        for star in values {
            let title = star > 0 ? String(repeating: "★", count: star) : "清除评分"
            let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
            item.target = target
            // 星级走 tag：0 = 清除，1–5 = 星级。
            item.tag = star
            submenu.addItem(item)
        }
        let holder = NSMenuItem(title: "评分", action: nil, keyEquivalent: "")
        holder.submenu = submenu
        return holder
    }

    private static func title(for action: ItemContextAction) -> String {
        switch action {
        case .open: "打开"
        case .openInWindow: "在新窗口打开"
        case .revealInFinder: "在 Finder 中显示"
        case .rename: "重命名"
        case .duplicate: "创建副本"
        case .editTags: "加标签…"
        case .addToFolder: "加入文件夹…"
        case .copyImage: "图片"
        case .copyFileName: "文件名"
        case .copyFilePath: "路径"
        case .findSimilar: "以图找图（按主色）"
        case .tagWithAI: "AI 打标"
        case .batchExport: "批量导出…"
        case .exportOriginal: "导出原件…"
        case .moveToTrash: "移到回收站"
        case .restoreFromTrash: "恢复"
        case .purgeFromTrash: "彻底删除…"
        }
    }
}
