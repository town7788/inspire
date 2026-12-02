# T10 进度：浏览体验补全（spec v012 S1）

范围：S1.1 侧栏计数 / S1.2 最近与随机 / S1.3 列表表头排序 / S1.4 F5 简报 / S1.5 偏好设置。
只动授权文件；`MainViewController.swift`、`main.swift`、`InspectorViewController.swift`、
`Tests/InspireCoreTests/main.swift`、`AppEnvironment.swift` 一律未改（入口留主会话接）。
未读写用户素材库 `~/Documents/Inspire Library`。

## 1. 文件清单

| 文件 | 状态 | 内容 |
| --- | --- | --- |
| `Sources/InspireCore/SidebarCounts.swift` | 新增 | `SidebarCounts.compute(items:folders:) -> [String: Int]`、`recentItems(_:limit:)`、键常量与 `recentLimit = 200` |
| `Sources/InspireCore/SettingsStore.swift` | 修改 | 新增 `hoverPreviewEnabled`(默认 true)/`showName`(true)/`showSize`(true)/`thumbnailBackground`(默认 black) + `ThumbnailBackground` enum |
| `Sources/InspireApp/SortMode.swift` | 修改 | `SortMode` 增 `dateAdded`(rawValue 仍 `"date"`)/`ext`/`star`(rawValue 仍 `"rating"`)/`random`/`dimension`；`SmartViewKind` 增 `.recent` + `countsKey` |
| `Sources/InspireApp/SidebarViewController.swift` | 修改 | 行右侧计数标签（右对齐/次要色/11pt 等宽数字），`reload()` 里一次 `compute` 建表，行渲染只查表 |
| `Sources/InspireApp/ContentViewController.swift` | 修改 | 列表表头（`ListHeaderBar`）、升降序与随机稳定序、外观四开关（`refreshAppearanceFromSettings()`）、`ThumbnailBackdropView`、`ThumbnailSizeBadge` |
| `Sources/InspireApp/BriefingWindowController.swift` | 新增 | F5 简报：无边框全屏黑底 + `BriefingCanvasView`（contain）+ `present(ids:start:)` |
| `Sources/InspireApp/PreferencesWindowController.swift` | 新增 | 520×420 偏好窗：四个外观开关 + 自动打标，改完即落盘并 `onChange?()` |
| `Tests/InspireCoreTests/SidebarCountsTests.swift` | 新增 | 5 个 headless 测试（计数口径/子树/空文件夹/环/最近 200） |
| `tasks/T10/progress.md` | 新增 | 本文件 |

## 2. 各项实现要点

### S1.1 侧栏计数
- `SidebarCounts.compute`：单次遍历 items 得到 `all/uncategorized/untagged/trash/recent` 与每个文件夹的**直系**计数；
  再对 folders 做一次带 `visiting` 集合的 DFS 把子树计数上卷（`FolderRecord.children` 递归，环守卫防爆栈）。
- 口径：删除项只进 `trash`，不进 `all/uncategorized/untagged/文件夹`；`recent = min(未删除数, 200)`（与视图能显示的上限一致）。
- 侧栏：`reload()` 里 `counts = SidebarCounts.compute(items: env.items, folders: env.folders)` 一次算出，
  `viewFor` 只查字典；`NSTableCellView` 只有 `textField` 一个槽位，计数标签按 `identifier`（`sidebarCount`）找回。
- 每个文件夹行显示的是**含子树**归属数；资源库行/「文件夹」分区标题不显示数字。

### S1.2 最近 / 随机
- 智能视图 `.recent`「最近使用」：数据源 `SidebarCounts.recentItems`（未删除、mtime 降序、前 200）。
  **注意**：`SmartViewKind` 加 case 后 `MainViewController.refreshContent` 的 switch 不再穷尽，
  需要主会话补 1 行（见 §3.1），否则 `swift build` 只剩这一个 error。
- `SortMode.random`：`randomRanks: [String: Int]` 排名表 + `randomNeedsReshuffle` 标记。
  换视图（可见集 ids 变了）或用户重新选「随机」才重洗；滚动/刷新/重排沿用旧排名 → 同一视图内稳定。
- 随机没有方向语义：`sortDescending` 恒为 false，表头也不画箭头（避免假暗示）。

### S1.3 列表表头
- `ListHeaderBar`（高 24）固定在内容区顶部，仅列表模式显示（其余模式高度归零，滚动区贴回顶部）。
- 五列：名称(flex) / 尺寸(100) / 扩展名(90) / 大小(80) / 添加日期(130)；点击 → `toggleSort(mode:)`
  → 换列走该列 `startsDescending` 自然方向，同列再点翻转；当前列标题追加 `▲/▼`；`SortMode.random` 点击=重洗。
- 表头只调内容区内部方法，最终仍走 `resort()`，与 `setSortMode` 同一条路径。
- 「尺寸」列排序用 `SortMode.dimension`（像素宽×高）。该 case 只服务表头：`SortMode.allCases` 显式返回
  spec 六项，排序菜单/`main.swift` 菜单循环都不会多出「尺寸」一项。
- 兼容：`dateAdded` 保留 rawValue `"date"`、`star` 保留 `"rating"`，老用户的 `inspire.sort` 存档不失效。

### S1.4 F5 简报
- `BriefingWindowController(env:)`，`NSWindow(.borderless)` + `.screenSaver` level + 黑底，
  `present(ids:start:)` 按屏幕 `frame` 全屏（盖菜单栏/Dock），越界 start 夹到合法区间。
- 键盘：`←/→` 与空格 = 上一张/下一张（首尾环绕），`Esc` = `closeBriefing()`；`ids.count <= 1` 时方向键/空格无副作用。
- 取图：`ThumbnailCache.loadOriginal` 优先，失败回退内存缓存；底部一行 12pt 半透明白字 `序号/总数  名称`。
- 键盘收口在 `BriefingKeyView`（无边框窗口默认不进响应链，必须显式 `makeFirstResponder`）。

### S1.5 偏好设置
- `PreferencesWindowController(settings:)`：悬停预览 / 显示名称 / 显示尺寸行 / 缩略图背景（黑·灰·网格·白）/ 导入后自动打标。
  改一个控件立刻写 `SettingsStore` 并 `onChange?()`，没有「确定/取消」。
- `ContentViewController.refreshAppearanceFromSettings()`：重读四键 + `reloadData()`，网格立即重绘；
  悬停开关关闭时同时 `cancelHoverPreview()` 收掉正在显示的预览面板。
- 衬底：`ThumbnailBackdropView` 插在 `thumbnailView` 之下画黑/灰/白/棋盘格，并把 `thumbnailView` 自身
  layer 背景置透明，否则 NSImageView 的 `windowBackgroundColor` 会盖住衬底。
- ⚠ 偏差说明：**「显示尺寸行」做成了缩略图右下角的尺寸角标**（`ThumbnailSizeBadge`，如 `1920×1080`，
  无像素尺寸时退回文件大小），不是名称下方新增一行文字——`ItemCell.swift` 不在本次可改文件内，
  在它的约束链（titleLabel→starLabel→root.bottom）里插第三行会与星级行重叠。
  关闭名称只隐藏 `titleLabel`，Auto Layout 里那一段高度不回收（会留白）；若主会话认为需要更紧的排版，
  需要把 `ItemCell` 的布局改成可折叠。

## 3. 主会话需要接的入口

### 3.1 必须先补（否则 InspireApp 编译不过）

`Sources/InspireApp/MainViewController.swift` 的 `refreshContent()`（当前第 496 行起）：

```swift
        switch activeSmart {
        case .recent:
            base = SidebarCounts.recentItems(base)
        case .all:
            base = base.filter { !$0.isDeleted }
```

（`recentItems` 已是 Core 公开 API，一行即可；`.recent` 的标题/面包屑/历史/badge 走 `SmartViewKind.title`，无需其它改动。）

### 3.2 菜单项（`main.swift`）

「视图」菜单（建议放在排序项之后、`后退` 之前）：

```swift
viewMenu.addItem(.separator())
viewMenu.addItem(
    withTitle: "简报模式",
    action: #selector(MainViewController.showBriefingAction(_:)), keyEquivalent: "")
```

「应用」菜单或现有任意顶层菜单新增：

```swift
appMenu.addItem(.separator())
appMenu.addItem(
    withTitle: "偏好设置…",
    action: #selector(MainViewController.showPreferencesAction(_:)), keyEquivalent: ",")
```

### 3.3 F5 键位（`main.swift` 的 `keyMonitor` 内，空格分支之后）

```swift
    if event.keyCode == 96, !event.modifierFlags.contains(.command) {  // F5
        mainVC.showBriefingAction(nil)
        return nil
    }
```

### 3.4 MainViewController 内新增的控制器与动作（建议实现）

```swift
    private var briefing: BriefingWindowController?
    private var preferences: PreferencesWindowController?

    @objc func showBriefingAction(_ sender: Any?) {
        let ids = content.visibleItems.map(\.id)
        guard !ids.isEmpty else { return }
        let controller = briefing ?? BriefingWindowController(env: env)
        controller.onClose = { [weak self] in self?.briefing = nil }
        briefing = controller
        controller.present(ids: ids, start: content.selectedIndex() ?? 0)
    }

    @objc func showPreferencesAction(_ sender: Any?) {
        let controller = preferences ?? PreferencesWindowController(settings: env.settings)
        controller.onChange = { [weak self] in
            self?.content.refreshAppearanceFromSettings()
        }
        preferences = controller
        controller.window?.center()
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
    }
```

- `content.selectedIndex()` 已存在（返回最小选中序号），简报用它决定起始张。
- 简报控制器必须被强持有（`briefing` 字段），否则窗口被释放即消失。

### 3.5 可直接用、无需改动的既有接线

- 侧栏计数：`sidebar.reload()` 已在导入/整理/打开库后调用，计数自动跟着刷新，无需额外调用点。
- 排序菜单：`SortMode.allCases` 已含 `random`/`ext`/`star`，`main.swift` 的 `for mode in SortMode.allCases` 自动出现；
  `dateAdded`/`star` 的 rawValue 仍是旧值，`inspire.sort` 存档不受影响。
- 表头排序：`ContentViewController.setSortMode(_:)` 保持不变（继续给 `MainViewController` 用），
  新增 `setSortMode(_:descending:)` 只服务表头。

## 4. 需要主会话注册的测试行（`Tests/InspireCoreTests/main.swift`，共 5 行）

```swift
    // SidebarCountsTests（v012 S1.1 / S1.2）
    RegisteredTest("SidebarCountsTests.testCountsSplitSmartViewsAndIgnoreDeleted") {
        try SidebarCountsTests().testCountsSplitSmartViewsAndIgnoreDeleted()
    },
    RegisteredTest("SidebarCountsTests.testFolderCountIncludesDescendantsButNotDeleted") {
        try SidebarCountsTests().testFolderCountIncludesDescendantsButNotDeleted()
    },
    RegisteredTest("SidebarCountsTests.testEmptyFolderCountsAsZeroInsteadOfMissing") {
        try SidebarCountsTests().testEmptyFolderCountsAsZeroInsteadOfMissing()
    },
    RegisteredTest("SidebarCountsTests.testCyclicFolderTreeTerminatesWithoutDoubleCounting") {
        try SidebarCountsTests().testCyclicFolderTreeTerminatesWithoutDoubleCounting()
    },
    RegisteredTest("SidebarCountsTests.testRecentViewCapsAtLimitAndSortsByMtimeDescending") {
        try SidebarCountsTests().testRecentViewCapsAtLimitAndSortsByMtimeDescending()
    },
```

## 5. 编译与测试结果

- 本仓库内 `swift build --target InspireApp`：**仅 1 个 error**，
  `MainViewController.swift:496:9: error: switch must be exhaustive（add missing case: '.recent'）`——
  即 §3.1 那一行，属主会话接线范围；除此之外零 error、零 Swift warning
  （仅剩 CLT 既有的 `ld: warning: search path ... not found`）。
- 为证明「除该行外全部通过」，把整棵树复制到 `/tmp/inspire-s1-verify`（不含 `.build`/`.git`），
  只在副本里补上 §3.1 的那 3 行后构建：`Build complete!`，零 error / 零 Swift warning。
- 同一副本里把 `Tests/InspireCoreTests/main.swift` 临时缩到只注册本任务 5 条测试并 `swift run TestMain`：
  `5 passed, 0 failed, 5 total`。真实仓库的 `main.swift` 未动（注册行见 §4）。
- UI 侧（表头箭头、衬底、尺寸角标、简报全屏与键位、偏好设置即时生效）**未做实机验证**，
  本机只能编译；S5 实机项留给主会话。

## 6. 已知边界/风险

1. `.recent` 引入的编译中断是**暂时性且必须由主会话补**的；在补上之前其它并行子代理无法构建 InspireApp。
2. 「显示名称」关闭后名称段高度留白（见 §2 S1.5 ⚠），需要 `ItemCell` 配合才能真正收紧。
3. 随机序只在「可见集 ids 变化」时重洗；只改排序再切回随机不算换视图，会沿用上次排名（符合 spec「切走再重洗」的字面语义）。
4. 侧栏计数依赖 `env.items` 为全量（含回收站项）：`AppEnvironment.reloadLibraryData` 现状满足此前提。
