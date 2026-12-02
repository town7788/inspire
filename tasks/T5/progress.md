# T5 进度：App 层 7 个新右键动作 + 内联重命名

范围：只改 `Sources/InspireApp/`（`MainViewController` / `ContentViewController` / `ItemCell`）。
未改 `Sources/InspireCore/`，未碰用户真实库数据。

## 改动文件

1. `Sources/InspireApp/MainViewController.swift`
2. `Sources/InspireApp/ContentViewController.swift`
3. `Sources/InspireApp/ItemCell.swift`

## 1. 右键动作（`handleItemContextAction(_:)` 全部 17 个 case）

| 动作 | 实现要点 |
| --- | --- |
| `.openInWindow` | `openDetail(id: selectedIDs().first)`，复用现有详情窗（多选时仍以首个为初始选中，窗口内可继续浏览全可见集）。 |
| `.rename` | `content.beginInlineRename()`，进入网格内联编辑。 |
| `.duplicate` | 新 `duplicateSelection()`：`ItemDuplicator(store:index:)` 在 `StoreWriteGate.shared.withLock {}` 内逐条 `duplicate(id:)`；单条失败只记日志并计数，不打断其余。全部失败且无一成功 → `presentOrganizeFailure("创建副本", firstError)`；有成功则 `env.reloadLibraryData()` → `refreshContent()` → `content.select(ids: Set(created), scroll: true)` → 状态栏「已创建 N 个副本」（有失败追加「失败 M 个」）。 |
| `.copyImage` | 新 `copySelectedImages()`：`selectedOriginalURLs()` → `NSImage(contentsOf:)` 过滤解码失败项 → `clearContents()` + `writeObjects(images)`；状态栏「已拷贝 N 张图片」。一张都解不出时**只写状态栏**说明原因（原件缺失/格式无法解码），不弹框。 |
| `.findSimilar` | 新 `findSimilarByDominantColor()`：取 `selectedIDs().first` → `env.inspire(id:)?.palette10` 中 `pct` 最大项 → 复用现有 `applyColorFilter(hex:)`（与色板点击同一条检索/重排路径，含「再点同色取消」语义）。无调色板/空 palette → 状态栏「该素材没有调色板，无法按主色找相似」。 |
| `.tagWithAI` | `aiTagSelected(nil)`（沿用现有 isTagging 防重入与 readiness 拦截）。 |
| `.batchExport` | 新 `presentBatchExport()`：`NSAlert` + `NSPopUpButton` 作 accessoryView 选格式（`ExportFormat.allCases` 的 `title`）→ 校验 index 越界 → `ImageExporter.isFormatSupported` 不支持时 NFAlert 说明并中止 → `NSOpenPanel`（`canChooseFiles=false`、`canChooseDirectories=true`、`prompt="导出到此"`）选目录 → 逐条 `store.originalFileURL(id:)` + `ImageExporter.export(source:to:format:)`，`ImageExportError.fileExists` 计入 skipped、其余错误计入 failed（各自 NSLog），原件 URL 失败也计入 failed。状态栏汇总 exported/skipped/failed。 |

格式枚举一律按 `ExportFormat.allCases[index]` 取，**不用 rawValue 反查、不用下标信任 popup**；index 越界直接 return。
导出不传 `baseName`：原件直拷时 `baseName` 会丢掉扩展名，无 `baseName` 时 `ImageExporter` 用源文件名/源 stem，语义与「导出原件」一致。

## 2. 内联重命名

- `ItemCell`：新增 `onRename: ((String) -> Void)?`、`onRenameEnd: (() -> Void)?`、私有 `renameField = InlineRenameField()`、`beginRename()`、`endRename(commit:)`。字段约束与 `titleLabel` 同 leading/trailing/top，高 16、字号 11、`isBordered = true`、默认隐藏；`beginRename()` 隐藏 titleLabel → 灌入当前名 → `makeFirstResponder` + 全选。`prepareForReuse()` 调 `endRename(commit: false)`。
- **新增 `InlineRenameField: NSTextField`**（同文件）：回车/失焦提交、Esc 取消。两种 cell 共用它，避免把「什么算有效改名」的判定（trim 后非空且与进入编辑时的文本不同）与 delegate 逻辑写两遍。
- `ItemListCellView`：同样接口（`onRename` / `onRenameEnd` / `private renameField` / `beginRename()` / `endRename(commit:)`），字段与 titleLabel 同 leading、trailing 到 starLabel 左侧 -8、centerY 相同、高 18。
- `ContentViewController`：新增 `private var renamingID: String?`、`var onRenameCommit: ((String, String) -> Void)?`、`func beginInlineRename()`、私有 `commitRename(id:name:)` / `wireRename(for:id:)`。`beginInlineRename()` 取 `selectedIDsArray().first`（空则 return）→ 记 `renamingID` → `scrollToItems` + `layoutSubtreeIfNeeded()` → 已上屏则直接 `cell.beginRename()`，未上屏则 `reloadItems(at:)` 交给 dataSource 补。
- dataSource（`itemForRepresentedObjectAt`）配置完 cell 后 `wireRename(for:id:)`：接 `onRename`（→ `commitRename`）、`onRenameEnd`（清 `renamingID`），并在 `renamingID == id` 时 `DispatchQueue.main.async { cell.beginRename() }` 保证格已上屏。
- `commitRename` 先清 `renamingID`，再 `DispatchQueue.main.async { onRenameCommit?(id, name) }`——落库会 `reloadData` 并复用正在编辑的格，必须等编辑会话收尾后再回调。
- `MainViewController.wireCallbacks()`：`content.onRenameCommit` → 现有 `commitName(id:name:)`（内部走 `runOrganize`，落库后自带 `refreshContent()` + `reloadLibraryData()`，故不再重复刷新）。
- 列表模式说明：`ContentViewController` 的数据源只 `register`/`makeItem` 了 `ItemCell`（列表布局只是把同一 cell 放进 64pt 行高），所以列表模式的内联重命名走的就是 `ItemCell` 这条已接通的路径；`ItemListCellView` 目前**未被数据源使用**，按任务书要求补了同款接口备用。

## 3. 编译结果

- `swift build --target InspireApp`（仓库内）：**被另一处已存在的编译错误挡住**，与本次改动无关：
  `Sources/InspireApp/AISettingsPanelController.swift:244:17: invalid redeclaration of 'text'`
  （`let text` 与 `var text = text` 同作用域重名；该文件不在本任务范围，未改动，留给主会话/对应子代理修）。
- 为验证本次改动的类型检查与 warning，把 `Package.swift` + `Sources` + `Tests` 复制到 `/tmp/inspire-verify`，**仅在该副本里**把上述重名改名为 `label`，再执行
  `swift build --target InspireApp` → **Build 成功，零 Swift warning / 零 error**。
  留存 warning 仅 `Package.swift` 的 `ld: warning: search path ... not found`（仓库原有环境性链接告警，与代码无关）。
- 未运行 `swift run TestMain`（按任务约束由主会话统一跑）。

## 4. 未解决项 / 风险

1. **`AISettingsPanelController.swift` 重名错误仍在仓库里**：`swift build --target InspireApp` 在修复前无法通过，`make-app.sh` 同理。本任务未越界修改。
2. **UI 未实机验收**：内联编辑/批量导出/副本属于 AppKit 交互，本轮只做了编译层验证；需要真机走一遍：网格内联改名（Enter / 失焦 / Esc）、列表与瀑布模式、副本后选中态与状态栏、批量导出 4 种格式（含 WebP 不支持分支）、图片拷贝到其他 App、以图找图与色板点击结果一致。
3. `InlineRenameField` 的 16pt 高度沿用任务书取值，网格里比 titleLabel（11pt 字号 ≈13pt 行高）略高，靠底部会与星级行轻微重叠（字段在上层，编辑态可接受）；若视觉验收不通过，改成与 titleLabel 等高即可。
4. `findSimilar` 复用 `applyColorFilter`，因此继承其「同色再点即取消筛选」的行为：对已是当前颜色筛选的素材再次「以图找图」会关掉筛选。
5. `ItemListCellView` 仍是死代码（见 2 末尾）；若后续列表模式要换成专门的列表行视图，`wireRename` 需扩到该类型（当前 `wireRename` 只接受 `ItemCell`）。
6. 批量导出用源文件名（不传 `baseName`），因此「改名后的素材导出后仍用原文件名」。若产品要求导出名 = 素材名，需要在非原件格式传 `baseName: meta.name`，并对 `.original` 保持不传。
