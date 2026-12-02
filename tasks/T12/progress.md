# T12 进度：插件第二轮 —— 写操作 API（权限门禁）+ Inspector 面板

范围：只改 `Sources/InspireApp/PluginHostWindowController.swift`、`Sources/InspireApp/PluginCenterController.swift`，
新增 `Sources/InspireCore/PluginPermission.swift`、`Sources/InspireApp/PluginInspectorPanelController.swift`、
`Tests/InspireCoreTests/PluginPermissionTests.swift`。
未改 `MainViewController.swift` / `main.swift` / `InspectorViewController.swift` / `Tests/InspireCoreTests/main.swift`。
未读写用户素材库，未往 `~/Library/Application Support/Inspire/plugins` 装任何东西。

## 1. 文件清单

| 文件 | 状态 | 内容 |
| --- | --- | --- |
| `Sources/InspireCore/PluginPermission.swift` | 新增 | `PluginCapability`（4 个 case，rawValue = manifest 串）+ `PluginPermission.isGranted(_:capability:)` |
| `Sources/InspireApp/PluginHostWindowController.swift` | 改写 | 抽出共用桥 `PluginBridge`（第 9 行）+ Window 宿主（第 449 行起）+ 5 个写方法 + JS 侧 5 个新方法 |
| `Sources/InspireApp/PluginInspectorPanelController.swift` | 新增 | 宽 320 浮动 `NSPanel` + WKWebView，内部持有 `PluginBridge` |
| `Sources/InspireApp/PluginCenterController.swift` | 修改 | 列表/详情区分 window/inspector；inspector 打开浮动面板；两路都注入 permissions + 回传 `onLibraryMutated` |
| `Tests/InspireCoreTests/PluginPermissionTests.swift` | 新增 | 7 条权限测试（未注册，见 §6） |

桥的唯一实现：`PluginBridge`（`Sources/InspireApp/PluginHostWindowController.swift:9`），
`@MainActor final class PluginBridge: NSObject, WKScriptMessageHandler`，持有 `store` / `record` /
`permissions` / `selectedIDsProvider` / `onLibraryMutated`，负责 `dispatch`、JS 脚本、resolve/reject、
`pluginDirectory`、`entryURL()`、`openExternally`、`loadFailureDescription`。
两个宿主只做窗口壳：`content.add(bridge, name: PluginBridge.messageHandlerName)`，
Window 宿主与 Inspector 面板共用同一份 dispatch（没有第二份实现）。

## 2. 五个写 API 的位置

| API | JS 侧（`makeUserScript`） | 原生 switch | 实现函数 |
| --- | --- | --- | --- |
| `inspire.item.addTags({ids,tags})` | `:409` | `:107` | `:124 addTags(env:args:) -> Int` |
| `inspire.item.removeTags({ids,tags})` | `:411` | `:109` | `:134 removeTags(env:args:) -> Int` |
| `inspire.item.setAnnotation({ids,annotation})` | `:414` | `:111` | `:144 setAnnotation(env:args:) -> Int` |
| `inspire.item.setStar({ids,star})` | `:416` | `:113` | `:160 setStar(env:args:) -> Int` |
| `inspire.folder.create({name,parent})` | `:420` | `:115` | `:170 createFolder(args:) -> {id,name}` |

返回语义（spec v012 S2.1）：
- 四个 item 写方法返回**实际改动条数**（写前快照 vs 写后投影比较，`countChanged` :252）；一条都没改动返回 `0`，
  参数非法则 reject（不静默返回 0）。
- `folder.create` 返回 `{id, name}`（`FolderRecord.id` / `name`）。

参数校验（均为 reject）：
- `ids` 不是数组 / 空 / 全部不存在 → `badArguments`；存在的 id 之外的过期 id 先剔除，不拖死整批
  （`targetIDs` :203）。
- `tags` 不是数组或全空 → `badArguments`（`stringList` :213）。
- `star` 非 0–5 整数 → `badArguments`（`starValue` :224，先判 `value == value.rounded()` 再判区间）。
- `annotation` 非字符串、`name` 空、`parent` 传 `""`（视作 nil 挂根）→ 见 `:144` / `:170`。

Promise 语义：JS 侧 `pending[id] = {resolve, reject}`，成功走 `window.__inspireResolve(id, value)`，
失败走 `window.__inspireReject(id, message)`（`:382`，reject 值是 `new Error(message)`）；
写方法的 JS 包装统一走 `callObject(method, payload)`（`:396`，`payload` 缺省补 `{}`）。
**行为变更**：只读方法的失败过去 resolve `null`，现在同样 reject —— 否则写门禁无法让插件区分
「成功但 0 条」与「被拒绝」。

## 3. 门禁位置

1. 权限门禁：`PluginBridge.writePayload`（`:189`）第一行
   `guard PluginPermission.isGranted(permissions, capability: .libraryWrite)`，未声明即
   `throw PluginBridgeError.permissionDenied(.libraryWrite)`；`PluginBridgeError.description`（`:590`）
   返回对外文本 `permission denied: library.write`（不本地化，插件侧 `err.message` 直接可读）。
   五个写方法都先过 `writePayload`，没有旁路。
2. 写库门禁：`organizeWrite`（`:237`）—— `StoreWriteGate.shared.withLock { try body(organize) }`，
   五个写方法**全部**经它落库，无裸调 `OrganizeService` 的路径。
3. 写后同步：同一函数内 `AppEnvironment.shared.reloadLibraryData()`（失败只 NSLog，不让插件误判写失败），
   随后 `onLibraryMutated?()`。
4. 权限来源：`PluginCenterController.openWindowHost`（`:503`）/`openInspectorPanel`（`:519`）传
   `permissions: record.manifest.permissions`；宿主也暴露 `var permissions` 可改，缺省取 manifest。
5. `notification` 不隐含任何能力：`PluginPermission.isGranted` 只做显式串匹配，无层级推断。

## 4. 主会话需接的回调 / 待补 UI

1. **内容区刷新**：`PluginCenterController.onLibraryMutated`（`PluginCenterController.swift:14`）目前为 nil。
   在 `MainViewController.pluginCenterController()`（`MainViewController.swift:1725`）里加一行：
   ```swift
   center.onLibraryMutated = { [weak self] in self?.refreshContent() }
   ```
   插件写库成功后：宿主已 `reloadLibraryData()` → 这个回调负责内容区/侧栏重绘。
2. **S2.2 检查器底部「插件」分区**：`InspectorViewController.swift` 属禁改范围，本轮未做。
   需要主会话在检查器底部加 `inspector` 型已启用插件按钮，点击走
   `PluginInspectorPanelController(store:record:permissions:)` + `present(relativeTo:)`
   （可直接复用 `PluginCenterController` 的 `openInspectorPanel` 形态，或把它提为 internal）。
3. 插件中心的详情页对 inspector 型已放行「打开」并提示「在右侧浮动面板打开」；
   `format`/`background` 仍显示「本轮暂不支持运行」。

## 5. 编译结果

- `swift build --target InspireCore`：**Build complete**，零 warning（唯一输出是工具链自带的
  `ld: warning: search path '/Library/Developer/CommandLineTools/Developer/Library/Frameworks' not found`，
  与本次改动无关）。
- `swift build --target InspireApp`：**三次尝试均失败，失败点全在禁改文件（并行 S1 任务在写状态），与本任务代码无关**：
  1. 首次：`ContentViewController.swift` 语法错误（`extraneous '}'`、`static properties may only be declared on a type`）。
  2. 重试：语法错误消失，缺 S1 新类型 `ListHeaderBar`（`ContentViewController.swift:44`）、
     `ThumbnailBackdropView`（`:714`）、`ThumbnailSizeBadge`（`:732`）。
  3. 再重试：上述两类都消失，只剩 `MainViewController.swift:496:9 error: switch must be exhaustive`
     （`SortMode` 新增 case 后的 switch 未补全）。
  这三处都不在我的可改范围（`MainViewController.swift` / `ContentViewController.swift` 属禁改或并行任务文件），
  故未触碰；等 S1 落地后需重跑一次 `swift build --target InspireApp` 确认。
- 作为替代验收，对本任务涉及的 App 文件做模块级类型检查（与 `swift-version 6`、SDK、InspireCore 模块一致）：
  ```
  swiftc -typecheck -swift-version 6 -target arm64-apple-macos14.0 \
    -sdk "$(xcrun --show-sdk-path)" -I .build/out/Products/Debug \
    Sources/InspireApp/AppEnvironment.swift \
    Sources/InspireApp/PluginHostWindowController.swift \
    Sources/InspireApp/PluginInspectorPanelController.swift \
    Sources/InspireApp/PluginCenterController.swift
  ```
  → exit 0，**零 warning 零 error**；`PluginPermissionTests.swift` 同样 typecheck 通过。
- JS 桥契约用 Node 跑通（把 `makeUserScript()` 的 raw string 抽出，套 stub
  `window.webkit.messageHandlers.inspireBridge`）：14 个 API 全为函数、写方法返回 Promise、
  `postMessage` 形状 `{id, method, args}`、`__inspireResolve` 兑现、`__inspireReject` 得到
  `Error.message === "permission denied: library.write"`、`folder.create()` 空参补 `{}`、
  未知 id 不抛错、重复注入幂等 —— 8 项全 PASS。

## 6. 待注册测试行（`Tests/InspireCoreTests/main.swift`，本任务禁改）

插在 `PluginStoreTests` 之后、`]` 之前：

```swift
    // PluginPermissionTests（T12 插件写权限门禁）
    RegisteredTest("PluginPermissionTests.testDeclaredCapabilityIsGranted") {
        PluginPermissionTests().testDeclaredCapabilityIsGranted()
    },
    RegisteredTest("PluginPermissionTests.testUndeclaredCapabilityIsDenied") {
        PluginPermissionTests().testUndeclaredCapabilityIsDenied()
    },
    RegisteredTest("PluginPermissionTests.testLibraryWriteNotImpliedByRead") {
        PluginPermissionTests().testLibraryWriteNotImpliedByRead()
    },
    RegisteredTest("PluginPermissionTests.testComparisonIsCaseInsensitiveAndIgnoresUnknown") {
        PluginPermissionTests().testComparisonIsCaseInsensitiveAndIgnoresUnknown()
    },
    RegisteredTest("PluginPermissionTests.testEmptyPermissionListDeniesEveryCapability") {
        PluginPermissionTests().testEmptyPermissionListDeniesEveryCapability()
    },
    RegisteredTest("PluginPermissionTests.testNotificationRequiresOwnDeclaration") {
        PluginPermissionTests().testNotificationRequiresOwnDeclaration()
    },
    RegisteredTest("PluginPermissionTests.testRawValuesMatchManifestContract") {
        PluginPermissionTests().testRawValuesMatchManifestContract()
    },
```

未跑全量测试（按要求）。这 7 条未注册前不会进 `swift run TestMain` 的用例表。

## 7. 验证边界

已做：Core 编译、App 相关文件模块级 typecheck（零 warning）、JS 桥契约（Node）。
未做（需图形界面 + 真库）：浮动面板的实际停靠位置/视觉、插件页面里 `inspire.item.addTags` 端到端落库、
写后内容区刷新（依赖 §4.1 未接的回调）、检查器底部插件分区（§4.2，禁改文件）。
