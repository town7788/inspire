# T23 进度：从 URL 安装 + 更新检查（v0.2.1 S3/S4）

## 1. 文件清单

| 文件 | 改动 |
| --- | --- |
| `Sources/InspireCore/PluginStore.swift` | `PluginRecord` 新增 `sourceURL: String?`（可选字段 → `decodeIfPresent`，旧 registry.json 照常解）；`install(package:replace:sourceURL:)` 新增参数；重装不带 sourceURL 时保留原更新源 |
| `Sources/InspireCore/PluginRemoteInstaller.swift` | 新增：https 直链下载 → `PluginStore.install` → 记录 `sourceURL`；`update(_:)` 复用 `replace: true`；`checkUpdate(for:)` / `checkUpdates(for:)` 三态检查；`compareVersion` 语义化版本比较；`PluginRemoteError` / `PluginUpdateStatus` / `PluginVersionOrder` |
| `Sources/InspireApp/PluginCenterController.swift` | 顶部「从 URL 安装…」按钮；详情区「检查更新」+「更新到 vX.Y.Z」+ 状态文案；下载/检查期间互斥置灰；详情显示「更新源：<URL>」；卸载时清掉该插件的更新态缓存 |
| `Sources/InspireApp/PluginURLInstallSheet.swift` | 新增：输入直链的 sheet，复用 `PluginRemoteInstaller.validatedURL` 做形状校验，非法就地红字提示、不关窗 |
| `Tests/InspireCoreTests/PluginRemoteTests.swift` | 新增 14 条测试（见第 5 节），网络全走 `DownloadStubURLProtocol` 桩 |
| `tasks/T23/progress.md` | 本文件 |

未改（按要求）：`MainViewController.swift`、`main.swift`、`PluginHostWindowController.swift`、`PluginManifest.swift`、`Tests/InspireCoreTests/main.swift`。

## 2. 下载安全限制

| 项 | 做法 |
| --- | --- |
| 协议 | 只收 `https`：`validatedURL` 先 trim、要求可解析 + 有 host，scheme 非 https 直接 `PluginRemoteError.notHTTPS`，**不发任何请求**（测试断言 `requestCount == 0`） |
| 超时 | `timeoutIntervalForRequest` 与 `timeoutIntervalForResource` 都钉 60s（后者管整包，卡住的长连接会被整段掐掉） |
| 体积上限 | 200MB（`maxPackageBytes`，构造可注入小值供测试）。两道闸：① `Content-Length` > 上限立刻拒（不白下）；② 流式落盘时累计计数，超过即在 64KB 刷盘点抛 `tooLarge` 中止下载 |
| 解包前清理 | 每次下载独占 `tempRoot/inspire-plugin-dl-<uuid>/`；成功与失败分别由 `defer` / `catch` 删整目录，不留半包 |
| 包校验 | 不在 RemoteInstaller 复制白名单：包扩展名、包根定位、symlink 拒绝、manifest 解析统一由 `PluginStore.install` 判定，非 zip → `unsupportedPackage`（把内部临时路径换成用户输入的直链再报文） |
| 临时 store 探测 | 更新检查要读远端版本，用一次性 `PluginStore(root: tempRoot/inspire-plugin-probe-<uuid>)` 走完整安装校验后取 version，`defer` 删根 —— 解包/包根逻辑只有一份实现，代价是多一次临时落盘 |

错误全部是显式 `enum PluginRemoteError`（`invalidURL` / `notHTTPS` / `unsupportedPackage` / `httpStatus` / `tooLarge` / `network` / `io` / `install` / `noSourceURL`），无裸 catch；清理失败走 `NSLog` 留痕。

## 3. 版本比较规则（`PluginRemoteInstaller.compareVersion`）

- 按 `.` 切段，段数不等时缺的段按 `"0"`（`1.2 == 1.2.0`）。
- 同位置两段**都是纯数字**（`Int(...)` 可解，含前导零）→ 数值比较：`1.10 > 1.2`（不是字符串比较）。
- 否则（任一段非数字）→ 字符串比较：`1.0.alpha < 1.0.beta`。
- 返回 `PluginVersionOrder`：`.older` / `.same` / `.newer`（左边相对右边）。
- 三态判定：远端 `.newer` → `.updateAvailable(version:)`；`.same` 或 `.older`（远端回滚旧包）→ `.upToDate(version: 已装)`；异常 → `.cannotCheck(reason:)`；无 `sourceURL` → `.cannotCheck(reason: "本地安装，无更新源")`。

## 4. UI 入口位置

- 顶部工具条（`buildUI` 的 `topBar`）：`[从文件安装…] [从 URL 安装…] [打开插件市场]`。点「从 URL 安装…」→ `PluginURLInstallSheet` 以 sheet 挂在插件中心窗口上 → 确认后异步 `RemoteInstaller.install(from:)`，成功 `refreshList(selecting: id)` 并选中该插件，失败 `presentAlert("从 URL 安装失败")`。
- 详情区（`makeDetailPane` 末尾 `updateRow`）：`[检查更新] [更新到 vX.Y.Z（有更新才出现）] 状态文案`。文案四态：`尚未检查更新` / `有更新 vX.Y.Z` / `已是最新（vX.Y.Z）` / `无法检查（<原因>）`；无更新源的插件恒显示「本地安装，无更新源」。
- 检查更新是全局动作（对所有带 `sourceURL` 的插件逐个查，`checkUpdates(for:)`），无选中也可点；下载/检查/更新期间 `isRemoteBusy` 互斥，三个按钮一并置灰，避免并发写 registry。
- 详情 `pathLabel` 追加一行「更新源：<URL>」。

## 5. 待注册测试行（`Tests/InspireCoreTests/main.swift`，本轮按要求未改）

```swift
    // PluginRemoteTests（v0.2.1 T3 URL 安装 + 更新检查）
    RegisteredTest("PluginRemoteTests.testVersionComparePatchBumpIsNewer") {
        PluginRemoteTests().testVersionComparePatchBumpIsNewer()
    },
    RegisteredTest("PluginRemoteTests.testVersionCompareMinorIsNumericNotLexical") {
        PluginRemoteTests().testVersionCompareMinorIsNumericNotLexical()
    },
    RegisteredTest("PluginRemoteTests.testVersionCompareEqualAndMissingSegmentsAreSame") {
        PluginRemoteTests().testVersionCompareEqualAndMissingSegmentsAreSame()
    },
    RegisteredTest("PluginRemoteTests.testVersionCompareNonNumericSegmentsCompareAsStrings") {
        PluginRemoteTests().testVersionCompareNonNumericSegmentsCompareAsStrings()
    },
    RegisteredTest("PluginRemoteTests.testNonHTTPSURLRejectedWithoutNetworkRequest") {
        try await PluginRemoteTests().testNonHTTPSURLRejectedWithoutNetworkRequest()
    },
    RegisteredTest("PluginRemoteTests.testOversizeDownloadAbortsAndLeavesNoTempFiles") {
        try await PluginRemoteTests().testOversizeDownloadAbortsAndLeavesNoTempFiles()
    },
    RegisteredTest("PluginRemoteTests.testDownloadFailureCleansTempFiles") {
        try await PluginRemoteTests().testDownloadFailureCleansTempFiles()
    },
    RegisteredTest("PluginRemoteTests.testInstallFromURLRecordsSourceURL") {
        try await PluginRemoteTests().testInstallFromURLRecordsSourceURL()
    },
    RegisteredTest("PluginRemoteTests.testRegistryWithoutSourceURLDecodes") {
        try PluginRemoteTests().testRegistryWithoutSourceURLDecodes()
    },
    RegisteredTest("PluginRemoteTests.testCheckUpdateReportsNewerVersionAvailable") {
        try await PluginRemoteTests().testCheckUpdateReportsNewerVersionAvailable()
    },
    RegisteredTest("PluginRemoteTests.testCheckUpdateReportsUpToDate") {
        try await PluginRemoteTests().testCheckUpdateReportsUpToDate()
    },
    RegisteredTest("PluginRemoteTests.testCheckUpdateReportsCannotCheckWithReason") {
        try await PluginRemoteTests().testCheckUpdateReportsCannotCheckWithReason()
    },
    RegisteredTest("PluginRemoteTests.testCheckUpdateWithoutSourceURLReportsLocalInstall") {
        await PluginRemoteTests().testCheckUpdateWithoutSourceURLReportsLocalInstall()
    },
    RegisteredTest("PluginRemoteTests.testUpdateReplacesInstalledPackageAndKeepsSourceURL") {
        try await PluginRemoteTests().testUpdateReplacesInstalledPackageAndKeepsSourceURL()
    },
```

## 6. 编译与验证结果

- `swift build --target InspireCore`：Build complete，0 error / 0 Swift warning。
- `swift build --target InspireApp`：Build complete，0 error / 0 Swift warning（仅有工具链预存的 `ld: warning: search path ... not found`）。
- `swift build --target TestMain`：Build complete，0 warning（测试已进 target，只是未注册）。
- 14 条新测试实跑：`14 passed, 0 failed`（临时 `/tmp` 独立 runner 编译同一份 `PluginRemoteTests.swift` + 现成 `DownloadStubURLProtocol` 桩，跑完即删；未改注册表、未跑全量）。
- UI 验证边界：只做到编译通过。未启动 App、未真连外网、未碰真实插件目录与用户库；sheet 焦点/置灰/「更新到 vX」出现时机的运行期表现需人工点一遍。
