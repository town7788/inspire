# T22 进度：Format + Background 插件运行器（v0.2.1 S1/S2）

> 范围：只做运行器本体与 manifest 扩展；**未接线**（双击/右键/启动时机由主会话的 T4 负责）。

## 1. 文件清单

| 文件 | 改动 |
| --- | --- |
| `Sources/InspireCore/PluginManifest.swift` | 新增 `formats: [String]`（默认 `[]`）；自定义 `init(from:)` 用 `decodeIfPresent` 兜旧 registry；解析侧 `normalizedFormats` / `resolvedKind`（`type=="format"` 或 formats 非空 → `.format`）；第三方包 `extensions` 映射到 formats |
| `Sources/InspireApp/PluginHostWindowController.swift` | `PluginBridge` 新增 `currentFilePath: String?`、`file.getCurrent` 分发、`currentFilePayload` / `fileSize`、JS 侧 `inspire.file.getCurrent()` |
| `Sources/InspireApp/PluginFormatHost.swift` | 新增：900×640 可缩放窗口 + WKWebView，复用 `PluginBridge`，`open(store:record:fileURL:)` |
| `Sources/InspireApp/PluginBackgroundHost.swift` | 新增：每个 background 插件一个离屏 WKWebView，`start/stop/stopAll/sync/reload/reloadAll`，上限 8 |
| `Tests/InspireCoreTests/PluginFormatManifestTests.swift` | 新增 6 条测试（注册行见第 5 节，**未注册**） |
| `tasks/T22/progress.md` | 本文件 |

未改（禁止区）：`MainViewController.swift`、`main.swift`、`PluginCenterController.swift`、`PluginStore.swift`、`Tests/InspireCoreTests/main.swift`。

## 2. 桥新 API（`PluginBridge`，全宿主共用）

- 原生属性：`PluginBridge.currentFilePath: String?`（`PluginHostWindowController.swift:19`）。宿主在 `loadFileURL` 前注入；`nil` 表示没有待预览文件。
- 原生方法：`file.getCurrent`（`PluginHostWindowController.swift:77`）→ `currentFilePayload`（`:312`）。
  - 有文件：`{ "path": 绝对路径, "name": 文件名, "ext": 小写扩展名, "size": 字节数 }`
  - 无文件：JSON `null`（`NSNull`，`fragmentsAllowed` 序列化）
  - 文件已被移走：仍回路径，`size` 记 0 并落日志（不因取不到体积失败）
  - **只回路径与文件属性，不读内容**（spec v021 S1.2）；不做权限门禁（与 `item.get` 同级的只读投影）。
- JS 侧：`window.inspire.file.getCurrent()` → `Promise<{path,name,ext,size}|null>`（`PluginHostWindowController.swift:434`）。

## 3. Format 触发方式（供 T4 接双击/右键）

宿主 API：`PluginFormatHost`（`PluginFormatHost.swift`）

```swift
let host = PluginFormatHost()                       // 或 init(permissions:onLibraryMutated:)
host.permissions = record.manifest.permissions      // 可选：nil → 退回 manifest.permissions
host.onLibraryMutated = { [weak self] in self?.refreshContent() }   // 可为 nil
host.onClose = { [weak self] in self?.formatHost = nil }
host.open(store: store, record: record, fileURL: url)   // fileURL 为 nil ⇒ inspire.file.getCurrent() === null
```

- 匹配规则（T4 用）：`record.enabled && record.manifest.kind == .format`，且 `record.manifest.formats.contains(item.ext.lowercased())`。
- 同一实例可重复 `open` 换文件（只更新 `currentFilePath` 并重载 entry）；换插件 id 会销毁旧 WebView 重建。
- 双击非内置可预览素材（非图片/视频/文本）时：有唯一匹配 → `open`；多个匹配 → 走右键菜单让用户选（T4 决定 UI）。
- 右键「用插件打开 ▸」：列出扩展名匹配的启用插件即可，无需额外状态。
- 失败可见性：entry 不可用弹 NSAlert + 标题后缀；导航失败只改标题（不弹窗）。

## 4. Background 启动与停止条件

宿主 API：`PluginBackgroundHost`（`@MainActor`，`PluginBackgroundHost.swift`）

- **启动**：`start(store:record:)`（单个）/ `startAll` 语义由 `sync(store:records:)` 覆盖（`PluginBackgroundHost.swift:47`）。
  - 前置：`record.enabled && record.manifest.kind == .background`；已在运行直接返回；`runners.count >= 8` 记日志跳过（`:65`）。
  - 每个实例 = 一个离屏 `NSWindow`（borderless、原点 `-20000,-20000`、`orderFrontRegardless()`，理由：窗口必须在窗口列表里 WebKit 才不挂起插件定时器）+ 320×240 WKWebView + 独立 `PluginBridge`。
  - entry 取不到 / 导航失败：只 `NSLog` 并停掉该实例，其它插件与主界面不受影响（`:81` / `reportLoadFailure`）。
- **停止**：`stop(id)`（断 handler → 清 user scripts → stopLoading → 拆 contentView → close 窗口）；`stopAll()`。
- **对齐**：`sync(store:records:)` = 先停掉「不再 enabled / 不再 background / 已卸载」的 id，再启动 registry 里该运行的——插件中心每次改状态后调它即可覆盖「禁用/卸载/启用」三种情形。
- **重新加载**：`reload(store:record:)`、`reloadAll(store:records:)`（停掉重建，插件内存态跟 WebView 一起丢）。
- **库关闭**：调 `stopAll()`（AppEnvironment 关库处，T4 接线）。
- **状态查询**：`isRunning(id)` / `runningIDs`（插件中心「运行中 / 已停止」用）。
- 写库回调：`onLibraryMutated` 属性，`makeRunner` 时注入给每个桥；可为 nil。

## 5. 待注册测试行（`Tests/InspireCoreTests/main.swift`，本任务未改该文件）

```swift
    // PluginFormatManifestTests（v0.2.1 S1.1 manifest formats / 第三方 extensions）
    RegisteredTest("PluginFormatManifestTests.testGenericFormatsNormalizedAndTreatPluginAsFormat") {
        try PluginFormatManifestTests().testGenericFormatsNormalizedAndTreatPluginAsFormat()
    },
    RegisteredTest("PluginFormatManifestTests.testThirdPartyExtensionsMappedToFormats") {
        try PluginFormatManifestTests().testThirdPartyExtensionsMappedToFormats()
    },
    RegisteredTest("PluginFormatManifestTests.testManifestWithoutFormatsDefaultsToEmpty") {
        try PluginFormatManifestTests().testManifestWithoutFormatsDefaultsToEmpty()
    },
    RegisteredTest("PluginFormatManifestTests.testTypeFormatTreatedAsFormatWithoutFormats") {
        try PluginFormatManifestTests().testTypeFormatTreatedAsFormatWithoutFormats()
    },
    RegisteredTest("PluginFormatManifestTests.testManifestDecodedFromLegacyJSONHasEmptyFormats") {
        try PluginFormatManifestTests().testManifestDecodedFromLegacyJSONHasEmptyFormats()
    },
    RegisteredTest("PluginFormatManifestTests.testFormatsRoundTripThroughCodable") {
        try PluginFormatManifestTests().testFormatsRoundTripThroughCodable()
    },
```

## 6. 编译结果

- `swift build --target InspireCore` ✅（仅 Package.swift 既有的 `search path ... Frameworks not found` 链接器 warning）。
- `swift build --target TestMain` ✅ 零 warning（新测试文件编译通过，仅既有链接器 search path warning）。
- `swift build --target InspireApp` ✅ **Build complete**，零 Swift warning（只剩 Package.swift 既有的 ld search path warning）。
  - 期间一度只在 `PluginURLInstallSheet.swift:112`（`private func close()` 与 `NSWindowController.close()` 冲突）与 `PluginCenterController.swift` 缺失 T3 action 上报错；那是 T3 在改的文件，随后由 T3 修好，本任务文件全程无诊断。
- 本任务文件另有独立验证：把 `Sources/InspireApp/*.swift` 复制到临时目录做整模块 `swiftc -typecheck -swift-version 6`，`PluginFormatHost.swift` / `PluginBackgroundHost.swift` / `PluginHostWindowController.swift` **零 error 零 warning**。
- 测试实际执行：`PluginFormatManifestTests` 6 条全绿（临时 runner 直连 `InspireCore.o` + `TestKit.o`，exit 0）；`PluginStoreTests` 12 条 manifest/安装/registry 用例全绿（无回归）。

## 7. 未覆盖 / 交回主会话

- 双击、右键菜单、App 启动时 `sync`、库关闭时 `stopAll`、插件中心「运行中/已停止」徽标：全部属 T4 接线，本任务未改 UI 与生命周期调用点。
- UI 行为未做真人点击验证（窗口/离屏实例只在代码层 typecheck 通过）；Format/Background 的 WebView 实际加载需在 T4 接好后再走一遍金色路径。
