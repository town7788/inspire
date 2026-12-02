# T8 进度：插件中心 + WKWebView 宿主 + JS 桥（App 层）

范围：只改 `Sources/InspireApp/`，另加 `main.swift` 菜单项。
未改 `Sources/InspireCore/`（另一子代理负责，按 spec §2 实际签名对接）。
未读写用户素材库 `~/Documents/Inspire Library`，未往真实插件目录 `~/Library/Application Support/Inspire/plugins` 装任何东西。

## 1. 文件清单

| 文件 | 状态 | 内容 |
| --- | --- | --- |
| `Sources/InspireApp/PluginHostWindowController.swift` | 新增 | Window 型插件宿主：NSWindow 900×640 + WKWebView + `window.inspire` 只读桥（spec §3） |
| `Sources/InspireApp/PluginCenterController.swift` | 新增 | 插件中心 760×580：已装列表 + 详情 + 精选市场清单（spec §4） |
| `Sources/InspireApp/main.swift` | 修改 | 新增顶级菜单「插件」（spec §5，插在「搜索」之后） |
| `Sources/InspireApp/MainViewController.swift` | 修改 | `pluginCenter` 懒建字段 + `showPluginCenter` / `installPluginFromFile` / `openPluginMarketplace` 三个 `@objc` |

Core 侧消费的符号（均为实际签名，未做任何改动）：
`PluginStore`（`init()` / `list()` / `install(package:replace:)` / `setEnabled(id:enabled:)` / `uninstall(id:)` / `entryURL(for:)` / `iconURL(for:)` / `root`）、
`PluginRecord.manifest/enabled/directory`、`PluginManifest.Kind/Source`、`PluginCatalog.marketplaceURL`（**String**，非 URL）、`PluginCatalog.featured: [PluginMarketEntry]`、`InspireCoreInfo.version`。

## 2. 9 个 JS API 的实现位置

JS 侧（`WKUserScript`，`atDocumentStart`、仅主 frame）全部在
`PluginHostWindowController.makeBridgeScript()`（第 224 行起）：

| API | JS 定义行 | 原生实现行（`dispatch`） | 数据来源 / 行为 |
| --- | --- | --- | --- |
| `inspire.app.getVersion()` | 250 | 113 | `InspireCoreInfo.version`（`"0.1.0"`） |
| `inspire.library.get()` | 253 | 115 | `libraryPayload`：`{name, path, itemCount}`；`itemCount` 排除回收站 |
| `inspire.item.getSelected()` | 257 | 117 | `selectedIDsProvider()`（由 MainViewController 注入 `selectedIDs()`）→ `itemDictionary` |
| `inspire.item.get(ids)` | 258 | 119 | 同上，不存在 id 跳过；库未打开抛 `libraryClosed` |
| `inspire.folder.getAll()` | 261 | 125 | `env.folders` → `{id,name,children}` |
| `inspire.tag.getAll()` | 264 | 129 | `env.items`（非回收站）标签并集，`sorted()` |
| `inspire.clipboard.writeText(text)` | 267 | 131 | `NSPasteboard.general`；写失败抛 `pasteboardRejected`（不假报 true） |
| `inspire.notification({title, body})` | 272 | 141 | 只落 NSLog（不申请通知权限、不弹授权），返回 `true` |
| `inspire.log(message)` | 275 | 148 | `NSLog("plugin log [<id>] …")`，返回 `true` |

桥机制：JS 侧 `pending{}` + 自增 `id`，`postMessage({id, method, args})`；
原生 `userContentController(_:didReceive:)`（第 88 行）取 `id/method/args` → `dispatch`（第 110 行）
→ `respond(id:value:)`（第 199 行）用 `JSONSerialization(.fragmentsAllowed)` 生成字面量后
`evaluateJavaScript("window.__inspireResolve(<id>, <json>)")` 回调。
未知方法/坏参数/库未打开一律抛 `PluginBridgeError`（文件末尾 enum），落 NSLog 后 resolve `null`。
`window.inspire` 只读：宿主不暴露任何写库方法。

其他宿主行为：
- 读权限只到插件自身目录：`loadFileURL(entry, allowingReadAccessTo: pluginDirectory)`（第 60 行）。
- `WKUIDelegate.createWebViewWith`（第 289 行）：`window.open`/`target=_blank` 不新开 WebView，
  http/https/mailto 交 `NSWorkspace`，其他 scheme 记日志拦截。
- `WKNavigationDelegate`：`didFail*` → 窗口标题追加「（加载失败：…）」，`cancelled` 不算失败（第 326 行）。
- `windowWillClose`（第 76 行）解除 `removeScriptMessageHandler` + `removeAllUserScripts` + 断 delegate，然后 `onClose?()` 让插件中心释放宿主引用。

## 3. 插件中心（spec §4）

- 左列表：`store.list()` 排序后单列 NSTableView，每行 `名称 · 版本` + `NSSwitch`；
  切换走 `store.setEnabled`，失败 → 开关回滚到原状态 + NSAlert + 日志。
- 右详情：icon（`store.iconURL` → 失败/缺失用 SF Symbol `puzzlepiece.extension`）、
  名称·版本、`作者 · 类型 · 来源 · 启用态`、说明、权限、安装路径（可选中）、打开/卸载。
- 「打开」可用条件：`manifest.kind == .window && record.enabled`；非 window 型显示
  「X 型插件本轮暂不支持运行」（spec §3 末条），禁用按钮。
- 「卸载」：`NSAlert` 确认 → `store.uninstall` → 关掉可能打开的宿主窗口 → 刷新列表。
- 顶部：「从文件安装…」（NSOpenPanel，`allowedContentTypes` = 动态 UTI
  `inspireplugin`/`zip` + `.zip`，与 `.librarypack` 同款做法）→ `store.install(package:)` → 刷新并选中新插件；
  「打开插件市场」（`PluginCatalog.marketplaceURL` → `openMarketplacePage()`，菜单与按钮共用一份）。
- 底部「精选插件」：`PluginCatalog.featured` 五列表（名称/作者/分类/下载量/一句话），
  双击行 → `openMarketplacePage()`。Core 未提供逐条 URL，故双击打开市场首页（spec §0.5「点击在浏览器打开插件市场」）。
- 空态：`还没有装插件，可从文件安装或去插件市场`（列表隐藏时居中显示）。
- 失败路径：`list()`/`install`/`setEnabled`/`uninstall` 全部 `do/catch` + NSAlert + NSLog，无裸 catch、无 `try?` 吞错。

## 4. 菜单（`main.swift`，插在「搜索」之后）

```
插件
  插件中心…            → MainViewController.showPluginCenter(_:)
  从文件安装…          → MainViewController.installPluginFromFile(_:)
  ——
  打开插件市场   → MainViewController.openPluginMarketplace(_:)
```

`MainViewController`：`private var pluginCenter: PluginCenterController?`，
`pluginCenterController()` 懒建并注入 `selectedIDsProvider = { [weak self] in self?.selectedIDs() ?? [] }`
（选中态实时取，插件窗口不缓存）。

## 5. 编译结果

- `swift build --target InspireApp`：**Build complete**，我新增/修改的文件零 Swift warning。
  （输出里仅有 SDK 搜索路径的 `ld: warning: search path ... not found`，来自 CommandLineTools
  工具链本身，改动前同样存在，与本任务无关。）
- 依赖状态：Core 的 `PluginManifest.swift` / `PluginStore.swift` / `PluginCatalog.swift` 已就位并
  成功对接，无需替代类型。首次编译唯一不匹配是 `PluginCatalog.marketplaceURL` 为 `String`
  （spec 未写类型），已按实际签名改为 `URL(string:)` 并集中到 `openMarketplacePage()`。

## 6. 验证边界

已做：
- `swift build --target InspireApp` 通过（零 warning）。
- 桥 JS 契约用 Node 跑通（把 `makeBridgeScript()` 的 raw string 原样抽出来，套 stub
  `window.webkit.messageHandlers.inspireBridge`）：9 个 API 都返回 Promise、`postMessage` 形状为
  `{id: "1…", method, args}`、`__inspireResolve` 能兑现 Promise、重复注入幂等、未知 id 不抛错。

未做（需图形界面）：
- 插件中心窗口的实际视觉/交互（布局已按 760×580 约束搭好，但没有在屏幕上跑过）。
- `loadFileURL` + 真实插件页面里的 `window.inspire` 端到端（需先装一个自造插件，会写真实
  `~/Library/Application Support/Inspire/plugins`，本轮按约束不落盘）。

## 7. 未完成项 / 遗留

1. `inspector` / `format` / `background` 三类运行器：spec 明示第二轮，当前只显示「暂不支持运行」。
2. 精选清单双击只到市场首页：Core 未提供逐条详情 URL，若后续 `PluginMarketEntry` 加 `pageURL`，
   改 `featuredDoubleClicked()` 一处即可。
3. 桥里 `inspire.item.*` 不含 `inspire.json` 派生字段（10 主色/AI 分析）：spec §3 表格未定义，
   按「不扩 API」处理；需要时再加字段而非新方法。
4. `inspire.notification` 按任务要求只 NSLog，未接 `UNUserNotificationCenter`（避免授权弹窗）。
