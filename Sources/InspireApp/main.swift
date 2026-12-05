import AppKit
import Foundation
import InspireCore

// M2 AppKit UI 入口：程序化布局，无 xib/storyboard。
let app = NSApplication.shared
app.setActivationPolicy(.regular)

let env = AppEnvironment.shared
// 文案语言一次定终身：设置里改语言需重启（全量界面重建成本高，先不做热切）。
L10n.configure(override: env.settings.interfaceLanguage)
if !env.openDefaultLibrary() {
    NSLog("default library open failed; UI will show empty state")
}
// 卷提示（NTFS 等只警告不阻止）：等 run loop 起来再弹（S2.2）。
DispatchQueue.main.async { env.promptVolumeWarningsIfNeeded() }

let mainVC = MainViewController(env: env)

let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
    styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
    backing: .buffered,
    defer: false
)
window.title = "Inspire \(InspireCoreInfo.version)"
window.contentMinSize = NSSize(width: 960, height: 560)
window.minSize = NSSize(width: 960, height: 600)
window.contentViewController = mainVC
window.setFrameAutosaveName("MainInspireWindow")
// 历史坏帧（布局歧义时代存下的堆叠/贴底尺寸）不恢复：低于基准一律回退 1280×800。
if window.frame.width < 1000 || window.frame.height < 620 {
    window.setContentSize(NSSize(width: 1280, height: 800))
}
window.center()
window.makeKeyAndOrderFront(nil)
NSApp.activate(ignoringOtherApps: true)

// MARK: - 主菜单

let mainMenu = NSMenu()

let appMenuItem = NSMenuItem()
mainMenu.addItem(appMenuItem)
let appMenu = NSMenu()
appMenu.addItem(
    withTitle: L10n.t("关于 Inspire"), action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
    keyEquivalent: "")
appMenu.addItem(.separator())
appMenu.addItem(
    withTitle: L10n.t("偏好设置…"), action: #selector(MainViewController.showPreferencesAction(_:)),
    keyEquivalent: ",")
appMenu.addItem(.separator())
appMenu.addItem(
    withTitle: L10n.t("退出 Inspire"), action: #selector(NSApplication.terminate(_:)),
    keyEquivalent: "q")
appMenuItem.submenu = appMenu

// MARK: - 文件菜单（导入采集入口，M3.5 S2.3）

let fileMenuItem = NSMenuItem()
mainMenu.addItem(fileMenuItem)
let fileMenu = NSMenu(title: L10n.t("文件"))
fileMenu.addItem(
    withTitle: L10n.t("导入文件…"), action: #selector(MainViewController.importFilesAction(_:)),
    keyEquivalent: "")
fileMenu.addItem(
    withTitle: L10n.t("导入文件夹…"),
    action: #selector(MainViewController.importFoldersAction(_:)), keyEquivalent: "")
fileMenu.addItem(
    withTitle: L10n.t("导入剪贴板"),
    action: #selector(MainViewController.importClipboardAction(_:)), keyEquivalent: "v")
fileMenu.addItem(.separator())
fileMenu.addItem(
    withTitle: L10n.t("从素材库迁移…"),
    action: #selector(MainViewController.migrateLibraryAction(_:)), keyEquivalent: "")
fileMenuItem.submenu = fileMenu

let editMenuItem = NSMenuItem()
mainMenu.addItem(editMenuItem)
let editMenu = NSMenu(title: L10n.t("编辑"))
editMenu.addItem(
    withTitle: L10n.t("撤销"), action: #selector(MainViewController.undoAction(_:)), keyEquivalent: "z")
editMenu.addItem(
    withTitle: L10n.t("重做"), action: #selector(MainViewController.redoAction(_:)),
    keyEquivalent: "Z")
editMenu.addItem(.separator())
editMenu.addItem(
    withTitle: L10n.t("全选"), action: #selector(NSResponder.selectAll(_:)), keyEquivalent: "a")
editMenuItem.submenu = editMenu

let viewMenuItem = NSMenuItem()
mainMenu.addItem(viewMenuItem)
let viewMenu = NSMenu(title: L10n.t("视图"))
for mode in ContentLayoutMode.allCases {
    let item = NSMenuItem(
        title: mode.title, action: #selector(MainViewController.selectLayout(_:)),
        keyEquivalent: "")
    item.representedObject = mode.rawValue
    viewMenu.addItem(item)
}
viewMenu.addItem(.separator())
for mode in SortMode.allCases {
    let item = NSMenuItem(
        title: String(format: L10n.t("排序: %@"), mode.title), action: #selector(MainViewController.selectSort(_:)),
        keyEquivalent: "")
    item.representedObject = mode.rawValue
    viewMenu.addItem(item)
}
viewMenu.addItem(.separator())
viewMenu.addItem(
    withTitle: L10n.t("简报模式"), action: #selector(MainViewController.showBriefingAction(_:)),
    keyEquivalent: "")
viewMenu.addItem(
    withTitle: L10n.t("窗口置顶"), action: #selector(MainViewController.toggleWindowPinned(_:)),
    keyEquivalent: "")
viewMenu.addItem(
    withTitle: L10n.t("后退"), action: #selector(MainViewController.navigateBack(_:)),
    keyEquivalent: "[")
viewMenu.addItem(
    withTitle: L10n.t("前进"), action: #selector(MainViewController.navigateForward(_:)),
    keyEquivalent: "]")
viewMenu.addItem(
    withTitle: L10n.t("放大缩略图"), action: #selector(MainViewController.zoomGridIn(_:)),
    keyEquivalent: "=")
viewMenu.addItem(
    withTitle: L10n.t("缩小缩略图"), action: #selector(MainViewController.zoomGridOut(_:)),
    keyEquivalent: "-")
viewMenu.addItem(
    withTitle: L10n.t("恢复默认分栏"), action: #selector(MainViewController.resetPaneWidthsAction(_:)),
    keyEquivalent: "")
viewMenu.addItem(.separator())
viewMenu.addItem(
    withTitle: L10n.t("切换布局"), action: #selector(MainViewController.cycleLayout(_:)),
    keyEquivalent: "l")
viewMenuItem.submenu = viewMenu

let itemMenuItem = NSMenuItem()
mainMenu.addItem(itemMenuItem)
let itemMenu = NSMenu(title: L10n.t("素材"))
itemMenu.addItem(
    withTitle: L10n.t("打开详情"), action: #selector(MainViewController.openDetailAction(_:)),
    keyEquivalent: "i")
itemMenu.addItem(
    withTitle: L10n.t("空格预览"), action: #selector(MainViewController.openPreviewAction(_:)),
    keyEquivalent: " ")
itemMenu.addItem(
    withTitle: L10n.t("打开原件"), action: #selector(MainViewController.openOriginalAction(_:)),
    keyEquivalent: "o")
itemMenu.addItem(.separator())
itemMenu.addItem(
    withTitle: L10n.t("移入回收站"), action: #selector(MainViewController.deleteToTrash(_:)),
    keyEquivalent: "\u{08}")
itemMenu.addItem(
    withTitle: L10n.t("恢复"), action: #selector(MainViewController.restoreAction(_:)),
    keyEquivalent: "")
itemMenu.addItem(
    withTitle: L10n.t("彻底删除…"), action: #selector(MainViewController.purgeAction(_:)),
    keyEquivalent: "")
itemMenu.addItem(.separator())
itemMenu.addItem(
    withTitle: L10n.t("标签编辑…"), action: #selector(MainViewController.editTags(_:)),
    keyEquivalent: "t")
itemMenu.addItem(
    withTitle: L10n.t("标签管理…"), action: #selector(MainViewController.showTagManager(_:)),
    keyEquivalent: "")
itemMenu.addItem(
    withTitle: L10n.t("查找重复…"), action: #selector(MainViewController.showDuplicates(_:)),
    keyEquivalent: "")
itemMenu.addItem(
    withTitle: L10n.t("导出 XMP"), action: #selector(MainViewController.exportXMPAction(_:)),
    keyEquivalent: "")
itemMenu.addItem(
    withTitle: L10n.t("导出配色…"),
    action: #selector(MainViewController.exportPaletteAction(_:)),
    keyEquivalent: "")
itemMenu.addItem(
    withTitle: L10n.t("从 XMP 导入…"), action: #selector(MainViewController.importXMPAction(_:)),
    keyEquivalent: "")
itemMenu.addItem(
    withTitle: L10n.t("找相似（视觉）…"), action: #selector(MainViewController.findSimilarAction(_:)),
    keyEquivalent: "")
itemMenu.addItem(
    withTitle: L10n.t("快速分类到文件夹…"), action: #selector(MainViewController.quickClassify(_:)),
    keyEquivalent: "f")
for star in 0...5 {
    let item = NSMenuItem(
        title: String(format: L10n.t("星级 %d"), star), action: #selector(MainViewController.starFromMenu(_:)),
        keyEquivalent: "")
    item.tag = star
    itemMenu.addItem(item)
}
itemMenuItem.submenu = itemMenu

let libraryMenuItem = NSMenuItem()
mainMenu.addItem(libraryMenuItem)
let libraryMenu = NSMenu(title: L10n.t("库"))
libraryMenu.addItem(
    withTitle: L10n.t("完整性巡检"),
    action: #selector(MainViewController.runIntegrityCheck(_:)), keyEquivalent: "")
libraryMenuItem.submenu = libraryMenu

let aiMenuItem = NSMenuItem()
mainMenu.addItem(aiMenuItem)
let aiMenu = NSMenu(title: L10n.t("AI"))
aiMenu.addItem(
    withTitle: L10n.t("对选中打标"), action: #selector(MainViewController.aiTagSelected(_:)),
    keyEquivalent: "")
aiMenu.addItem(
    withTitle: L10n.t("对当前文件夹打标"), action: #selector(MainViewController.aiTagFolder(_:)),
    keyEquivalent: "")
aiMenu.addItem(
    withTitle: L10n.t("重跑全部"), action: #selector(MainViewController.aiTagAll(_:)),
    keyEquivalent: "")
aiMenu.addItem(
    withTitle: L10n.t("补打未打标"), action: #selector(MainViewController.aiTagUntagged(_:)),
    keyEquivalent: "")
aiMenu.addItem(.separator())
aiMenu.addItem(
    withTitle: L10n.t("AI 设置…"), action: #selector(MainViewController.showAISettings(_:)),
    keyEquivalent: "")
aiMenuItem.submenu = aiMenu

let searchMenuItem = NSMenuItem()
mainMenu.addItem(searchMenuItem)
let searchMenu = NSMenu(title: L10n.t("搜索"))
searchMenu.addItem(
    withTitle: L10n.t("筛选…"), action: #selector(MainViewController.showFilter(_:)),
    keyEquivalent: "")
searchMenu.addItem(
    withTitle: L10n.t("快速切换…"), action: #selector(MainViewController.showQuickSwitch(_:)),
    keyEquivalent: "k")
searchMenuItem.submenu = searchMenu

let pluginMenuItem = NSMenuItem()
mainMenu.addItem(pluginMenuItem)
let pluginMenu = NSMenu(title: L10n.t("插件"))
pluginMenu.addItem(
    withTitle: L10n.t("插件中心…"), action: #selector(MainViewController.showPluginCenter(_:)),
    keyEquivalent: "")
pluginMenu.addItem(
    withTitle: L10n.t("从文件安装…"), action: #selector(MainViewController.installPluginFromFile(_:)),
    keyEquivalent: "")
pluginMenuItem.submenu = pluginMenu

app.mainMenu = mainMenu

let keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
    if let first = NSApp.keyWindow?.firstResponder, first is NSTextView || first is NSText {
        return event
    }
    if event.keyCode == 49, !event.modifierFlags.contains(.command) {
        mainVC.togglePreview()
        return nil
    }
    if event.keyCode == 96, !event.modifierFlags.contains(.command) {  // F5
        mainVC.showBriefingAction(nil)
        return nil
    }
    if event.charactersIgnoringModifiers == "f",
        !event.modifierFlags.contains(.command),
        !event.modifierFlags.contains(.option)
    {
        mainVC.presentFolderPick()
        return nil
    }
    if let chars = event.charactersIgnoringModifiers,
        mainVC.handleNumberKey(chars),
        event.modifierFlags.intersection([.command, .control, .option]).isEmpty
    {
        return nil
    }
    return event
}
_ = keyMonitor

app.activate(ignoringOtherApps: true)
app.run()
