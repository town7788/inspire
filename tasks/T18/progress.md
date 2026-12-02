# T18 进度：窗口置顶 + 多选批量操作栏

## 1. 窗口置顶 pin

| 位置 | 内容 |
| --- | --- |
| `Sources/InspireApp/main.swift:112-114` | 「窗口置顶」菜单项，插在「简报模式」之后（视图菜单） |
| `Sources/InspireApp/MainViewController.swift:41` | 持久化键常量 `windowPinnedKey` |
| `MainViewController.swift:43` | `private var isWindowPinned: Bool`（唯一事实源） |
| `MainViewController.swift:98` | init 从 UserDefaults 恢复偏好 |
| `MainViewController.swift:235-252` | `viewWillAppear` → `applyWindowLevel()`；`toggleWindowPinned(_:)` |
| `MainViewController.swift:243-245` | `applyWindowLevel()`：`.floating` / `.normal` |
| `MainViewController.swift:2119-2121` | `validateMenuItem` 中按 `isWindowPinned` 设 `.on`/`.off` |

- 持久化键：**`inspire.windowPinned`**（UserDefaults，Bool）。
- 启动恢复：窗口在 init 之后才挂到 VC 上，故在 `viewWillAppear` 里落 `window.level`。
- 勾选态：菜单打开时由 `NSMenuItemValidation` 同步 state，不额外持有菜单引用。
- 无快捷键（按要求）。

## 2. 多选批量操作栏

| 位置 | 内容 |
| --- | --- |
| `MainViewController.swift:22-23` | `batchCountLabel` / `batchActionButton` |
| `MainViewController.swift:144-157` | 状态栏改为一行的 `NSStackView`：`[已选 N 项, 批量操作, statusLabel]` |
| `MainViewController.swift:216-220` | 行约束（leading/trailing 8pt、底部 -4、高 22）替换原 statusLabel 独立约束 |
| `MainViewController.swift:254-300` | `configureBatchControls` / `updateBatchBar` / `showBatchActionMenu` |
| `MainViewController.swift:502` | `content.onSelectionChange` 里刷新批量栏 |
| `MainViewController.swift:619` | `refreshContent()` 收尾刷新（列表重载后同步） |
| `MainViewController.swift:1008`、`:1069` | `presentBatchExport` / `exportSelectedOriginals` 加 `@objc`，供菜单直接复用 |
| `MainViewController.swift:283-299` | 下拉菜单 5 项，全部复用现有动作 |

- **显示条件**：`content.selectedIDsArray().count > 1`（严格大于 1）。选中 0 或 1 项时 `batchCountLabel` 与 `batchActionButton` 都 `isHidden = true`，NSStackView 默认 `detachesHiddenViews`，不占宽度。
- 位置：状态栏 `statusLabel` 左侧（未塞进 actionBar 尾部，960pt 最小宽度下顶栏已满）。
- 菜单项 → 复用实现：
  - 加标签… → `editTags(_:)` → `presentTagEditor()`
  - 加入文件夹… → `quickClassify(_:)` → `presentFolderPick()`
  - 导出原件… → `exportSelectedOriginals()`
  - 批量导出… → `presentBatchExport()`
  - 移到回收站 → `deleteToTrash(_:)` → `softDeleteSelection()`
- 没有新增任何写库逻辑。

## 3. 编译结果

```
swift build --target InspireApp
Build complete! (4.19秒)
```

0 error / 0 source warning（仅剩 Package.swift 的 CommandLineTools 链接搜索路径告警，与本次改动无关）。

## 4. 验证边界（如实声明）

- 未跑全量测试（按要求），未触发用户库。
- GUI 行为未做运行时手测（不启窗口、不开库）：置顶层级切换、菜单勾选、批量栏隐藏/显示三条路径仅经静态实现与编译验证。
