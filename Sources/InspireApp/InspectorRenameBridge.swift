import AppKit
import Foundation

/// 列表模式没有内联编辑字段：重命名请求改为「让检查器标题进入编辑」。
/// 内容区与检查器只是同一个 NSSplitView 的兄弟视图（不是父子 VC），
/// 只能沿窗口视图树找出检查器的视图——`NSViewController` 会把自己接在自身 view 的
/// `nextResponder` 上，这是唯一不需要改检查器就能认出它的方式。
@MainActor
enum InspectorRenameBridge {
    /// 把焦点交给检查器标题并全选。返回 false = 检查器当前没在展示这条素材
    /// （或字段不可编辑），调用方须另给重命名入口。
    static func focusTitle(for name: String, from host: NSViewController?) -> Bool {
        guard let host, let root = host.view.window?.contentView,
            let inspectorView = findInspectorView(in: root)
        else { return false }
        // 字段身份只能靠内容认：检查器的字段是私有的，名字对不上的那个字段
        // 很可能属于别的素材，改它等于改错人。
        guard
            let field = editableFields(in: inspectorView).first(where: { $0.stringValue == name }),
            let window = field.window, window.makeFirstResponder(field)
        else { return false }
        field.currentEditor()?.selectAll(nil)
        return true
    }

    private static func findInspectorView(in root: NSView) -> NSView? {
        var pending: [NSView] = [root]
        while let view = pending.popLast() {
            if view.nextResponder is InspectorViewController { return view }
            pending.append(contentsOf: view.subviews)
        }
        return nil
    }

    private static func editableFields(in root: NSView) -> [NSTextField] {
        var found: [NSTextField] = []
        var pending: [NSView] = [root]
        while let view = pending.popLast() {
            if let field = view as? NSTextField, field.isEditable, !field.isHidden {
                found.append(field)
                continue
            }
            pending.append(contentsOf: view.subviews.reversed())
        }
        return found
    }
}
