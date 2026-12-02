# T13 进度：打标提速 · 跳过已打标 · 空闲补打

范围（严格按文件边界）：改 `Sources/InspireCore/LocalTaggerBackend.swift`、`Sources/InspireCore/AutoTagCoordinator.swift`、
`Sources/InspireCore/SettingsStore.swift`、`Sources/InspireApp/AppEnvironment.swift`、
`Sources/InspireApp/PreferencesWindowController.swift`；新增 `Sources/InspireCore/UntaggedSelector.swift`、
`Tests/InspireCoreTests/UntaggedSelectorTests.swift`。
**未改** `MainViewController.swift`、`main.swift`、`InspectorViewController.swift`、`Tests/InspireCoreTests/main.swift`，
**未改** `TaggingService.swift`（既有语义原样保留）。未读写用户真实素材库（验证只用临时目录 + 合成图）。

## 1. 文件清单

| 文件 | 状态 | 内容 |
| --- | --- | --- |
| `Sources/InspireCore/LocalTaggerBackend.swift` | 修改 | `loadRGBA(url:inputSize:)` 改按模型输入边长降采样（`max(inputSize, 448)`，保留 EXIF transform）；`batchConcurrency` 2 → 4 |
| `Sources/InspireCore/UntaggedSelector.swift` | 新增 | 未打标判定 + btime 升序（纯内存） |
| `Sources/InspireCore/AutoTagCoordinator.swift` | 修改 | 新增空闲补打状态机 `startIdleSweep()` / `stopIdleSweep()` / `setExternalActivityProbe(_:)` / `setBatchCompletionHook(_:)` + `IdleSweepTiming` |
| `Sources/InspireCore/SettingsStore.swift` | 修改 | `idleAutoTagEnabled`（UserDefaults，缺键 = true） |
| `Sources/InspireApp/AppEnvironment.swift` | 修改 | `openLibrary` 末尾启动补打、`closeLibrary` 先停补打、`rebuildTaggingService` 旧停新启 + 未打标 provider（内存投影） |
| `Sources/InspireApp/PreferencesWindowController.swift` | 修改 | 复选框「空闲时自动补打未打标」（落盘即 `onChange`），面板高度 420 → 450 |
| `Tests/InspireCoreTests/UntaggedSelectorTests.swift` | 新增 | 5 条测试（未注册，见 §7） |

## 2. 一、提速（S1）

### 改动
`loadRGBA` 原来读 `kCGImagePropertyPixelWidth/Height` 求 `max(w,h)` 当 `maxPixelSize`——**等于全尺寸解码**，
再在预处理里缩到 448。现在直接 `maxPixelSize = max(inputSize, 448)`，EXIF 方向仍走
`kCGImageSourceCreateThumbnailWithTransform`（竖拍图宽高互换不变）。`inputSize` 参数默认 448，
既有调用点 `LocalTaggerBackend.loadRGBA(url:)`（测试）与 `analyze` 都不用改语义。

### 单张耗时对比（实测，本机 arm64，release `-O`，各取 6 次均值/最小值）

| 图 | 旧（全尺寸解码） | 新（448 降采样） | 解码提速 | 解码 + 预处理到 448 |
| --- | --- | --- | --- | --- |
| 4032×3024 / 5.8MB JPEG（12MP 手机照） | 57.0ms avg / 49.9ms min，解出 4032×3024 | 30.1ms avg / 29.9ms min，解出 448×336 | **1.9×** | 146.4ms → 124.3ms（1.2×） |
| 2400×1600 / 1.8MB JPEG | 17.0ms avg / 15.3ms min，解出 2400×1600 | 11.0ms avg / 10.8ms min，解出 448×299 | **1.5×** | 116.0ms → 106.9ms（1.1×） |

解码段省下的是「全尺寸解码 + 整幅 RGBA 缓冲」的全部成本（12MP 图 ~48MB 缓冲 → 448 图 ~0.6MB）。
解码后剩下的主项是 `OnnxImagePreprocessor.preprocess` 的 448×448×3 双线性循环（≈90ms，debug 期数组开销），
在 `OnnxPrepost.swift`——**不在本任务文件边界内**，未动；要再提速应从这里下手（加速器/一次性指针）。

判据补充：新旧两条解码路径都归一到 200×200 后逐像素平均差 5.20/255（12MP）/ 2.61/255（2400px），
差异来自重采样相位与 JPEG 分块，量级上是同一张图（非语义变化）。

### 标签数量级：**未能实测，需主会话实机确认**
本机默认编译是 `INSPIRE_ONNX_DISABLED`（ONNX 运行时降级，`swift build` 拉的是 stub），
`analyze` 的推理段跑不起来，因此「同一图 objects 数量不下降」这条验收只能由装好
`INSPIRE_ONNX=1` 的主会话跑。模型文件在本机已安装（`~/Library/Application Support/Inspire/models/wd-convnext-tagger-v3`），
只是运行时没编进去。风险点：降采样图的锐度略低于「全尺寸再缩」的两次重采样结果，
阈值 0.35 附近可能有个别标签进出——若实机发现 objects 数量明显下降，回退方案是把
`maxPixelSize` 放大到 `max(inputSize * 2, 896)`（仍是全尺寸的 1/5 内存，成本可控）。

### batchConcurrency 2 → 4
已改（`LocalTaggerBackend.batchConcurrency`），**并发收益同样未实测**（同上：无运行时）。
回退判据按 spec S1.2：若实机 `analyze` 耗时不再下降或 CoreML 争用变慢，改回 2。

⚠️ **已知冲突**：`Tests/InspireCoreTests/TaggingServiceTests.swift:452` 断言
`expectEqual(tagger.batchConcurrency, 2, "local ONNX batch width")`，本任务文件边界不含该文件，
所以 `swift run TestMain` 里这条会失败。需要主会话把该行改成 4（语义上就是本次变更）。

## 3. 二、未打标口径（S2）

`UntaggedSelector.untaggedIDs(items:inspire:)`：

- 排除 `isDeleted == true`（回收站不补打）；
- `inspire` 缺失、`inspire.ai == nil` → 未打标；
- `ai.status ∈ {pending, running, failed, skipped}` → 未打标；
- `done` → 跳过；
- 排序：btime 升序，btime 相同按 id 兜底（保证稳定）。

`failed/skipped` 算未打标是刻意的：它们代表「这次没拿到可用标签」（无后端/模型未装/结果全空），
当成完成会让这些素材永远补不上。

## 4. 三、空闲补打（S3）

### 触发条件
1. `startIdleSweep()`：`openLibrary` 末尾调用，延迟 `firstDelay = 30s` 首轮；
2. 导入完成后：`handleImported`（既有 importedHook）里触发一次，延迟 `importDebounce = 5s`；
3. 两道开关都要开：`settings.autoTagOnImport == true` **且** `settings.idleAutoTagEnabled == true`，否则一次都不启动；
4. 幂等：已有循环在跑 / 已停止 → 不重复起 Task。

### 循环行为
- 每批 `batchSize = 20` 个 id，`tagging.enqueue(ids:)` **串行**（一次一批，await 完再下一批）；
- **每批前重新取未打标集合**（provider 从 `AppEnvironment` 内存投影算，不扫库），用户中途导入/删除都能反映；
- 两轮之间 `roundInterval = 5s`；
- 集合空了 → 退出循环（不留常驻 Task）。

### 停止条件
- 未打标集合为空；
- `stopIdleSweep()`（`closeLibrary` 里调用，先停补打再 `tagging.cancelAll()`，与既有取消语义同序；`rebuildTaggingService` 里先停旧再建新）；
- 批次抛错（库关掉后 store 断开等）→ 记日志并结束本轮，不空转；
- 剩余项全部达到失败上限 → 记日志结束本轮。

### 失败上限（防死循环）
按「本轮尝试次数」计：`attempts[id] += 1` 每批一次，`attempts >= failureLimit(2)` 的本轮不再选；
成功项打标后不再出现在未打标集合里，计数自然只对失败项累加。
实测：25 个必失败项 → 20 + 20 + 5 + 5 共 4 批、100 次 `analyze`（每批含 TaggingService 的 1 次重试）
后停住，不再有第 3 轮。注意实际 analyze 次数 = `failureLimit × (1 + retryLimit)`，
生产 `retryLimit = 2` 时是 6 次/素材——如果嫌多，把 `failureLimit` 调 1 即可（本任务按 spec 的「两次」保留 2）。

### 互斥（手动打标 / 导入中）
- **导入中**：Core 看不到 UI 的 `isImporting`（`MainViewController` 私有且不在文件边界内），
  改用「导入活动静默期」：`handleImported` 每次刷新 `lastImportActivity`，静默不足
  `importDebounce = 5s` 时本轮推迟到下一轮间隔，导入还在跑就不会开打；导入结束后 5s 内自然开跑。
- **手动打标中**：`setExternalActivityProbe(_:)` 允许宿主注入活动探针（返回 true 则本轮推迟）。
  ⚠️ **当前未接线**：`MainViewController.isTagging` 是私有字段且不在边界内，App 侧没有可用信号，
  所以探针默认 nil。兜底互斥由 `TaggingService` 的 `BatchGate` 提供——补打批次永远排在手写批次之后，
  不会两条流水线同时改库（代价是手动打标期间补打会等着，而不是「不启动」）。
  主会话若要完全满足「手动打标中不启动」，只需在 `startTagging`/`finishTagging` 里给
  `env.autoTag?.setExternalActivityProbe { ... }` 接 `isTagging` 即可，Core 侧不用再改。

## 5. 四、设置项与偏好窗

- `SettingsStore.idleAutoTagEnabled`：缺键读 `true`（与 `hoverPreviewEnabled` 等老键同风格），写入走 UserDefaults；
- `PreferencesWindowController`：「导入与打标」区新增复选框「空闲时自动补打未打标」，
  `loadSettings` 回填、`controlChanged` 立即落盘并 `onChange?()`（沿用既有「没有确定/取消」的交互）。

## 6. 五、AppEnvironment 接线

- `openLibrary`：数据载入后 `autoTag?.startIdleSweep()`（先 reload 再启动，首轮 30s 后才有数据可算）；
- `closeLibrary`：第一行 `autoTag?.stopIdleSweep()`（提前于 `tagging?.cancelAll()`）；
- `rebuildTaggingService`：`autoTag?.stopIdleSweep()` → 建新 TaggingService → 建新 `AutoTagCoordinator` 并 `startIdleSweep()`
  （`autoTag` 是强持有字段，重建后必须显式重启，否则补打静默停摆）；
- `makeAutoTagCoordinator`：把「未打标 ids」做成 `@Sendable () async -> [String]`，
  内部 `await MainActor.run { UntaggedSelector.untaggedIDs(items:inspireByID:) }`——用内存投影，
  避免每轮读全库 `inspire.json`；
- **必须的回读**：`setBatchCompletionHook` 在每批落库后把该批 id 的 `ai` 状态从库读回内存
  （`refreshAIStatus`）。只按内存投影算「未打标」而不回读，集合永远是旧快照——同一批会被当成
  未打标反复重打，实测会把 N 项打成 N×(failureLimit) 次（harness F 就是这条的回归验证）。

## 7. 六、测试

`Tests/InspireCoreTests/UntaggedSelectorTests.swift`（5 条，未在注册表登记）：
btime 升序选择、done 跳过、deleted 排除、failed/skipped/running 算未打标、空输入返回空。

**待注册测试行**（加进 `Tests/InspireCoreTests/main.swift` 的 `tests` 数组，本任务不改该文件）：

```swift
    // UntaggedSelectorTests（v0.1.3 S2/S3 未打标选择）
    RegisteredTest("UntaggedSelectorTests.testUntaggedIdsAreSortedByBtimeAscending") {
        UntaggedSelectorTests().testUntaggedIdsAreSortedByBtimeAscending()
    },
    RegisteredTest("UntaggedSelectorTests.testDoneItemsAreSkipped") {
        UntaggedSelectorTests().testDoneItemsAreSkipped()
    },
    RegisteredTest("UntaggedSelectorTests.testDeletedItemsAreExcluded") {
        UntaggedSelectorTests().testDeletedItemsAreExcluded()
    },
    RegisteredTest("UntaggedSelectorTests.testFailedAndSkippedCountAsUntagged") {
        UntaggedSelectorTests().testFailedAndSkippedCountAsUntagged()
    },
    RegisteredTest("UntaggedSelectorTests.testEmptyInputReturnsEmpty") {
        UntaggedSelectorTests().testEmptyInputReturnsEmpty()
    },
```

警告：注册后如果 `TaggingServiceTests.testLocalTaggerWarmupBuildsSessionOnce` 未同步改 4，
`swift run TestMain` 会因 §2 那条断言失败。

## 8. 编译与验证结果

- `swift build --target InspireCore`：Build complete，**0 Swift warning**；
- `swift build --target InspireApp`：Build complete，**0 Swift warning**；
- `swift build`（全包）：0 Swift warning，仅剩 Package.swift 的 2 条 `ld: warning: search path .../CommandLineTools/Developer/... not found`
  （本机只有 CommandLineTools 导致的环境告警，与本次改动无关，改动前就在）；
- `swift build --target TestMain`：Build complete（新测试文件参与编译，未注册）；
- 未跑全量 `swift run TestMain`（按任务要求）。

补充验证（不改仓库文件，临时 harness 放 /tmp 并用已构建 module 链接，不进仓库）：

| 验证 | 结果 |
| --- | --- |
| `UntaggedSelectorTests` 5 条实跑 | 5/5 通过，0 failure |
| `LocalTaggerBackendTests` 3 条实跑（EXIF 方向 + session 缓存 + 安装变更失效）| 3/3 通过（新的 448 降采样不影响 EXIF 换向） |
| 空闲补打 A：45 项分批清空 | 20/20/5 三批，`analyze` 45 次，全部 done |
| 空闲补打 B：25 项全失败 | 各试 2 轮后停，`analyze` 100 次，仍留 failed 未打标，无第 3 轮 |
| 空闲补打 C：停止语义 | `stopIdleSweep` + `cancelAll` 后调用数冻结在 21，不再开新批次 |
| 空闲补打 D：`idleAutoTagEnabled=false` | 0 次调用；改回 true 重启后能补打 |
| 空闲补打 E：`handleImported` | `autoTagOnImport=false` → 0 次；true → 打标并清空 |
| 空闲补打 F：陈旧内存投影 + 每批回读 | 3 项各打 1 次后收敛到 done（无回读会重复打） |
| 解码耗时对比 | 见 §2（12MP 解码 1.9×、2400px 1.5×） |

## 9. 遗留（交给主会话）

1. `TaggingServiceTests.swift:452` 的并发断言需 2 → 4（文件边界外）。
2. 「标签数量级不降」与「并发 4 是否更快」必须在 `INSPIRE_ONNX=1` 的实机上验收（本机运行时降级）。
3. 「手动打标中不启动」的探针未接线（`MainViewController.isTagging` 私有，文件边界外）；当前靠 BatchGate 串行兜底。
4. 若后续要让 UI 立即反映补打结果，需在补打批次结束时刷新列表（现只落库 + 日志；`reloadLibraryData` 由主会话决定时机）。
5. `OnnxImagePreprocessor.preprocess` 已成为单张耗时主项（≈90ms），下轮提速应从这里下手。
