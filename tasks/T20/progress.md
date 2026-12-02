# T20 进度：重复文件扫描（v0.1.5 S2.1–S2.3 的 Core + 窗口）

## 1. 文件清单（全部新增，未改任何既有文件）

| 文件 | 内容 |
| --- | --- |
| `Sources/InspireCore/PerceptualHash.swift` | `PerceptualHashError`（invalidSize / decodeFailed / rasterizeFailed）+ `PerceptualHash.dHash(fileURL:size:)`、`dHash(image:size:)`、`hamming(_:_:)`、`maxSide = 8` |
| `Sources/InspireCore/DuplicateScanner.swift` | `DuplicateGroup`、`DuplicateScanSkip`、`DuplicateScanReport`、`DuplicateScanError`、`DuplicateScanner.scan(...)`（spec 签名）+ `scanDetailed(...)`（带 skipped/进度/取消） |
| `Sources/InspireApp/DuplicateWindowController.swift` | 760×560 窗口（左分组 / 右成员 / 每组「保留最早、其余移到回收站」/ 底部「重新扫描」+ 进度），`present()`、`onLibraryChanged` |
| `Tests/InspireCoreTests/DuplicateScannerTests.swift` | 12 条测试（见第 5 节） |
| `tasks/T20/progress.md` | 本文件 |

未接线部分（不在本次边界内）：`main.swift` 菜单项「素材 ▸ 查找重复…」与 `MainViewController` 持窗/接 `onLibraryChanged` 属 T4 接线；`DuplicateWindowController` 目前无人实例化，但 `swift build --target InspireApp` 零 warning 通过。

## 2. dHash 口径

- 缩到 `(size+1) × size` 后比相邻像素，`size` 默认 8 → 64 bit（位序：`y*size + x`，最低位 = 左上第一对）。
- 解码沿用 `LocalTaggerBackend.loadRGBA` 的 ImageIO 惯例（`CreateThumbnailFromImageAlways` + `CreateThumbnailWithTransform`），EXIF 方向已应用；`maxPixelSize = max((size+1)*8, 64)`，不做全尺寸解码。
- 灰度在 sRGB RGBA 上下文里按 ITU-R 601 换算；不用 `deviceGray`（设备相关，换机可能变哈希）。
- **解码失败抛 `PerceptualHashError`，任何路径都不返回 0**（0 是「每行左亮右暗」的合法哈希，当失败值会与所有图相似）。`dHash(image:)` 同样 `throws`（与 spec 片段的非抛签名略有差异：不可抛版本只能拿假值兜底，正是要禁止的）。

## 3. LSH 分段与阈值

- **主桶 = 64 bit 拆 4 段 16-bit**（spec 口径），每段值单独建桶。
- **补召回 = 再拆 8 段 8-bit 子桶**：阈值 ≤ 7 时鸽巢原理保证真对至少共享一个整字节相同的桶；只用 4×16 会漏「6 bit 分到 3 段、没有整段相同」的真对。
- 每条素材建 12 个桶键（key = kind<<60 | band<<52 | value），跨桶重复的对用打包 key（`low<<32|high`）去重，命中候选才真算汉明距离。
- 阈值默认 **6/64**（`DuplicateScanner.defaultThreshold`），入参夹到 0…64。
- 聚合 = 并集（根取较小下标，输入先按 id 排序 ⇒ 结果与输入顺序无关）；输出按组内数量降序 → 最早 btime → 首 id 稳定排序；组内按 btime 升序（同 btime 按 id）。
- `maxDistance` = 组内**被判定为重复的候选对**里的最大距离（边口径：传递聚合后 A-C 可能更远，但阈值证据强度仍是那些边）。
- 只扫 `!isDeleted` 的项；缩略图优先，缺失或损坏回退原件；两个都解不出的项进 `skipped`（`scan()` 落 `NSLog`，UI 显示「跳过 N 项」），不静默。

## 4. 复杂度（5 万量级）

- 哈希：`O(n)` 次解码，解码是主项（每张只解 `(size+1)*8` 见方的缩略图，约 60px）。
- 建桶：`O(12n)` 插入（5 万 = 60 万条键）。
- 候选对：正常图库每桶只含真重复 + 同哈希纯色图，验证次数 ~`O(n + 命中对数)`；**没有 `n²`**（5 万两两 = 12.5 亿对被彻底排除）。
- 退化保护：单桶 > 2048 项（大量纯色图同哈希）只落日志并保留精确结果（该桶内会退化到桶内两两，5 万全同哈希时 = 12.5 亿次 `hamming` 级的 1 循环比较 + Set 插入，属已知极端场景）。
- 内存：桶字典 60 万键 + 每素材 8 字节哈希，5 万级约几十 MB。

## 5. 待注册测试行（`Tests/InspireCoreTests/main.swift` 未改动，需 T4 接线时粘贴）

```swift
    // DuplicateScannerTests（v0.1.5 S2 重复扫描）
    RegisteredTest("DuplicateScannerTests.testSameImageDifferentSizeHashDistanceWithinThreshold") {
        DuplicateScannerTests().testSameImageDifferentSizeHashDistanceWithinThreshold()
    },
    RegisteredTest("DuplicateScannerTests.testUnrelatedImagesHashDistanceLarge") {
        DuplicateScannerTests().testUnrelatedImagesHashDistanceLarge()
    },
    RegisteredTest("DuplicateScannerTests.testHammingBoundaries") {
        DuplicateScannerTests().testHammingBoundaries()
    },
    RegisteredTest("DuplicateScannerTests.testDecodeFailureThrowsInsteadOfZero") {
        DuplicateScannerTests().testDecodeFailureThrowsInsteadOfZero()
    },
    RegisteredTest("DuplicateScannerTests.testScanGroupsSameImageAndOrdersByBtime") {
        DuplicateScannerTests().testScanGroupsSameImageAndOrdersByBtime()
    },
    RegisteredTest("DuplicateScannerTests.testScanOrdersLargerGroupFirst") {
        DuplicateScannerTests().testScanOrdersLargerGroupFirst()
    },
    RegisteredTest("DuplicateScannerTests.testScanExcludesDeletedItems") {
        DuplicateScannerTests().testScanExcludesDeletedItems()
    },
    RegisteredTest("DuplicateScannerTests.testScanFallsBackToOriginalWhenThumbnailMissing") {
        DuplicateScannerTests().testScanFallsBackToOriginalWhenThumbnailMissing()
    },
    RegisteredTest("DuplicateScannerTests.testScanReportsUndecodableThumbnailInsteadOfHidingIt") {
        DuplicateScannerTests().testScanReportsUndecodableThumbnailInsteadOfHidingIt()
    },
    RegisteredTest("DuplicateScannerTests.testScanPrefersThumbnailOverOriginal") {
        DuplicateScannerTests().testScanPrefersThumbnailOverOriginal()
    },
    RegisteredTest("DuplicateScannerTests.testScanCancelledThrowsExplicitError") {
        DuplicateScannerTests().testScanCancelledThrowsExplicitError()
    },
    RegisteredTest("DuplicateScannerTests.testScanThresholdZeroKeepsOnlyIdenticalHash") {
        DuplicateScannerTests().testScanThresholdZeroKeepsOnlyIdenticalHash()
    },
```

## 6. 编译与验证结果

- `swift build --target InspireApp` → **Build complete**，零 warning（仅 CommandLineTools 固有的 ld `search path ... not found` 提示，仓库既有）。
- `swift build --target TestMain` → 通过，`DuplicateScannerTests.swift` 零 warning（修掉了 2 处不必要的 `try`）。
- 未跑全量 `TestMain`（按要求）；为验证新测试，用临时脚本链接 `.build/out/Products/Debug/{InspireCore,TestKit,OnnxRuntimeBindings}.o` 只跑本文件的 12 条：**12/12 全通过**。
- UI 验证边界：窗口未接线、也未在真实库上手动点过（菜单项与宿主属 T4）。已 headless 覆盖的只有 Core；窗口代码只保证编译与结构正确（后台 `Task.detached` + 进度节流 + 关窗 `cancel()` 使 old generation 结果被丢弃）。

## 7. 已知取舍

- `dHash(image:size:)` 改为 `throws`（spec 片段是非抛）：非抛签名遇栅格化失败只能编个假值，和「不得返回 0」冲突。
- 纯色图的 dHash 天然接近 0/常量，这类图会互相误报为重复；这是 dHash 的固有性质，不是实现缺陷，量化阈值（6）下仍可控。
- `maxDistance` 取边口径而非组内全两两，见第 3 节说明。
