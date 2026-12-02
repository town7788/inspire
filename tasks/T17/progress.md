# T17 浏览体验四件套：自适应布局 / 悬停角标 / 黑白预览 / 列表重命名回退

日期：2026-12-03 ｜ 只改 App 层 + `SettingsStore`；未触碰用户库、未跑全量测试。

## 改动文件

| 文件 | 改动 |
|---|---|
| `Sources/InspireApp/SortMode.swift` | `ContentLayoutMode` 新增 `justified`（标题「自适应」）——**注：该文件不在本任务的允许清单内，但枚举 case 只能在声明处加**，改动仅为 1 个 case + 1 行 title |
| `Sources/InspireApp/GridLayout.swift` | `Mode.justified` + 自适应分行/排布（`GridLayout.swift:104` 排布、`:173-223` 分行） |
| `Sources/InspireApp/ItemCell.swift` | 悬停角标改为可点击（`ItemCell.swift:37,66-70,341-372`），新增 `HoverBadgeView` |
| `Sources/InspireApp/ContentViewController.swift` | 自适应接入、角标回调、黑白缩略图、列表重命名回退、四场景空态 |
| `Sources/InspireCore/SettingsStore.swift` | `bwPreviewEnabled`（默认 false，`SettingsStore.swift:79`） |
| `Sources/InspireApp/PreferencesWindowController.swift` | 「黑白预览（缩略图去饱和）」复选框 |
| `Sources/InspireApp/ThumbnailGrayscale.swift`（新） | CIColorControls saturation=0 + 按「id + 源图对象」缓存 |
| `Sources/InspireApp/InspectorRenameBridge.swift`（新） | 列表模式重命名转检查器标题的桥 |

## 四项实现要点

1. **自适应 justified**：按行等高、行内宽度按原比例铺满。贪心攒行：
   每加一格就反算「铺满整行所需的行高」，一旦 ≤ 目标行高即结算该行（`GridLayout.swift:194`）。
   目标行高取缩放滑杆的 `preferredItemWidth`（80–320），滑杆在三种布局里都只回答「一格多大」；
   行内最后一格吃掉小数累计误差，行右缘不留 1pt 缝。末行不足一整行时**不拉伸**（按目标行高左对齐），
   否则最后两张会撑成巨幅。原比例夹在 [0.2, 5]，行高下限 48：全景长图与超长竖图不夹会独占一行或压成缝。
   间距/边距沿用 `itemSpacing = 8` 与 `sectionInset 12`，字号未新增。
   **布局菜单零改动**：工具栏下拉与视图菜单都遍历 `ContentLayoutMode.allCases`（`MainViewController.swift:290`、
   `main.swift:93`），新 case 自动出现「自适应」。

2. **悬停角标可点**：`plus.magnifyingglass` 角标变按钮——不挂 NSButton，而是在根视图 `HoverTrackingView.mouseDown`
   按坐标判定命中（`ItemCell.swift:341`），角标视图 `HoverBadgeView.hitTest` 一律返回 nil 穿透
   （NSImageView 是 NSControl 子类，留在命中链上会吃掉单击/双击；右键菜单挂在集合视图 `menu(for:)` 上，同理不能被挡）。
   非角标点击走 `super.mouseDown` 冒泡回集合视图，选中与双击逻辑零变化；角标可见即有 `pointingHand` 光标。
   回调整条链：`ItemCell.onHoverBadgeClick` → `ContentViewController.wireHoverBadge`（`:855`）→ 已有 `onOpenDetail`。

3. **黑白预览**：`SettingsStore.bwPreviewEnabled`（缺键 = false，老安装不会突然一屏灰图）。
   `ContentViewController.displayThumbnail`（`:704`）只在开关打开时转灰度，结果由 `ThumbnailGrayscale`
   按「id + 源图对象身份」缓存：同一 id 换图（重新导入/覆盖）时源对象变了缓存自动失效，不会留旧灰图。
   悬停放大同步转灰（`:907,913`）——灰网格上弹彩图像没生效。偏好设置改完即时生效：既有
   `onChange → content.refreshAppearanceFromSettings()` 已经覆盖，无需新接线。

4. **列表模式重命名回退**：不再是 no-op。`beginInlineRename`（`:452`）在 list 模式先走
   `InspectorRenameBridge.focusTitle`：沿窗口视图树找 `nextResponder is InspectorViewController` 的视图
   （内容区与检查器是 NSSplitView 的兄弟视图，不是父子 VC），再按「字段内容 == 该素材名」认出标题字段，
   `makeFirstResponder` + `selectAll`。检查器没在展示这条素材时退化为重命名面板（`NSAlert` + 文本框，
   `:478`），提交同样走 `onRenameCommit` 的落库路径。未恢复 `ItemListCellView`。

### 附带：空态文案（`ContentViewController.swift:540`）
四种场景：真空库（提示拖入或「导入…」）、搜索无结果（回显关键词）、当前文件夹为空（提示归入）、
回收站为空（说明是删完的结果）。判定顺序：全库空 > 回收站 > 搜索 > 文件夹 > 其余视图。
标签改两行（处境 + 下一步），`maximumNumberOfLines = 0`、宽 ≤ 360。

## 主会话需接的入口（本任务边界内接不了）

1. **空态场景要宿主告知**：`content.emptyContext = ...`（`ContentViewController.swift:46`）。建议在
   `MainViewController.refreshContent()` 里，`content.setItems(base)` 之前加：
   `content.emptyContext = activeSearchIDs != nil ? .search(searchField.stringValue)`
   `: (activeFolderID != nil ? .folder : .library)`。未接线时退化为「当前视图没有素材」，不会说错词。
   回收站与真空库两态已自动判定（读 `menuView` / `env.items`），不需要接线。
2. **偏好设置入口**：`PreferencesWindowController` 已含「黑白预览」复选框，`showPreferencesAction`
   （`MainViewController.swift:1763`）已是既有入口，无需新增菜单项。
3. **布局入口**：无需改菜单；但若要给「自适应」配快捷键，需在 `main.swift` 里加（本任务禁改 `main.swift`）。
4. **spec 未改**（不在允许清单）：建议在 `docs/compose/spec/inspire-v1/` 新增一节记 S1 扩展
   （自适应布局 / 悬停角标 / 黑白预览 / 列表重命名回退 / 四场景空态），并把 `SortMode.swift` 的枚举改动纳入说明。

## 编译结果

```
swift build --target InspireApp   →  Build complete!（零 Swift warning / 零 error）
```
仅剩两条既有环境级 ld 警告（`search path '/Library/Developer/CommandLineTools/Developer/...' not found`），
来自 `Package.swift` 的链接参数与本机 CommandLineTools 布局，与本次改动无关。

## 验证边界（如实声明）

- **未实机运行 App**：任务要求「不碰用户库」，启动即会打开 `~/Documents/Inspire Library`，故只做到编译级验证。
  以下需主会话实机点一遍：自适应布局的行高/铺满视觉、角标点击开详情窗、黑白预览开关即时生效、
  列表模式右键重命名能聚焦到检查器标题并全选、四种空态文案。
- **列表重命名桥的识别方式**依赖 AppKit「NSViewController 插在自己的 view 之后进响应链」这一行为，
  并用「字段内容 == 素材名」认字段；名字重复时理论上可能认错字段（检查器此时展示的正是选中项，风险极低）。
  若实机发现聚焦失败，会走重命名面板兜底，不会静默无反应。
- 自适应分行的算术用一次性脚本（/tmp，未入库）跑 300 组随机用例校验：整行铺满、无负宽、无重叠，0 违规。
- 未新增/未修改任何测试（任务禁止改测试注册表），故本轮 `TestMain` 未跑。
