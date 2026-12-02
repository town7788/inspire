# T19 筛选器补全（v0.1.5 S1.1 + S1.2 核心与 UI）

## 改动文件

- `Sources/InspireCore/SearchService.swift`
  - 新增 `AspectShape`（landscape/portrait/square）+ `ItemFilter.shapes/colorHex/colorThreshold/
    annotationContains/urlContains/excludeExts/excludeTags`；`ItemFilter` 转 `Codable`，手写
    `init(from:)` 全部走 `decodeIfPresent` + 默认值，旧存档缺字段不会解码失败。
  - 抽出 `okLab(hex:)` 与 `bestPaletteDistance(json:target:)`，`searchByColor` 与颜色筛共用，
    OKLab 距离口径唯一。
  - `filter` 实现新维：形状（宽高任一为 0 不入任何档）、颜色、注释、链接、排除扩展名、排除标签；
    维度间 AND，**先包含后排除**（排除维最后执行）。
- `Sources/InspireCore/IndexStore.swift`
  - 新增 `idsWithAnnotation(containing:)` / `idsWithURL(containing:)`（只加查询，**未改 schema**）。
- `Sources/InspireApp/FilterPanelController.swift`
  - 形状三选复选（横/竖/方）、颜色 hex + 阈值、注释、链接、排除扩展名、排除标签控件；
    `applyFilter` 写入新字段后仍走既有 `onApply` 回调；窗口高度 660 → 820。
  - 顺手把格式/标签/文件夹三处重复的「逗号分词」收敛为 `listValues(_:)`（行为不变）。
- `Tests/InspireCoreTests/FilterDimensionsTests.swift`（新增，10 条测试）。

未改：`MainViewController.swift`、`main.swift`、`InspectorViewController.swift`、
`ContentViewController.swift`、`Tests/InspireCoreTests/main.swift`、`index.sqlite` schema。

## 新查询与复杂度

| 查询 | SQL | 复杂度 |
|---|---|---|
| 注释包含 | `SELECT id FROM items_fts WHERE annotation LIKE '%' \|\| ? \|\| '%' ESCAPE '\'` | 5 万行 = 5 万次内存字符串比较（整列扫，线性，常数小，**不读盘**） |
| 链接包含 | 同上，列换 `url` | 同上 |
| 颜色 | 无新 SQL：单趟 `palettes()`，仅对候选集内行解码 palette（每行最多 1 次 JSON 解码） | 候选集 × 每行 UUID 集合查询 + 解码；放在包含维之后，候选集缩小后成本同比下降 |
| 排除标签 | 复用 `idsByTags(_:mode:.any)`（每标签 1 条 prepared statement） | O(排除标签数 × 命中行数) |
| 排除扩展名 | 无新 SQL：用已取的 `rows` 投影内存削减 | O(行数)，无 IO |

5 万量级风险：注释/链接维是 `items_fts` 整列 LIKE 扫描，扫的是索引缓存列而非 `metadata.json`，
无逐条读盘；即使全库 5 万行也在毫秒级（与 `searchNameLike` 同口径）。颜色维的瓶颈是每行 JSON
解码（与 `searchByColor` 同），已有「只解候选集」优化；若未来候选集常为全库，需要改走
`palette` 列哈希/预计算分桶（本次不做，避免动 schema）。

## 待注册测试行（写入 `Tests/InspireCoreTests/main.swift` 的 `tests` 数组，本任务按要求未改该文件）

```swift
    // FilterDimensionsTests（v0.1.5 S1 筛选器补全）
    RegisteredTest("FilterDimensionsTests.testShapeFilterSelectsEachTier") {
        try FilterDimensionsTests().testShapeFilterSelectsEachTier()
    },
    RegisteredTest("FilterDimensionsTests.testShapeFilterSkipsItemsWithoutDimensions") {
        try FilterDimensionsTests().testShapeFilterSkipsItemsWithoutDimensions()
    },
    RegisteredTest("FilterDimensionsTests.testColorFilterHitsPaletteColorAndMissesOtherColor") {
        try FilterDimensionsTests().testColorFilterHitsPaletteColorAndMissesOtherColor()
    },
    RegisteredTest("FilterDimensionsTests.testColorFilterThresholdControlsNearMiss") {
        try FilterDimensionsTests().testColorFilterThresholdControlsNearMiss()
    },
    RegisteredTest("FilterDimensionsTests.testAnnotationContainsMatchesSubstring") {
        try FilterDimensionsTests().testAnnotationContainsMatchesSubstring()
    },
    RegisteredTest("FilterDimensionsTests.testURLContainsMatchesSubstring") {
        try FilterDimensionsTests().testURLContainsMatchesSubstring()
    },
    RegisteredTest("FilterDimensionsTests.testExcludeExtsDropsMatchingExtensions") {
        try FilterDimensionsTests().testExcludeExtsDropsMatchingExtensions()
    },
    RegisteredTest("FilterDimensionsTests.testExcludeTagsDropsItemsHoldingAnyExcludedTag") {
        try FilterDimensionsTests().testExcludeTagsDropsItemsHoldingAnyExcludedTag()
    },
    RegisteredTest("FilterDimensionsTests.testNewDimensionsIntersectWithEachOther") {
        try FilterDimensionsTests().testNewDimensionsIntersectWithEachOther()
    },
    RegisteredTest("FilterDimensionsTests.testLegacyFilterArchiveDecodesWithDefaults") {
        try FilterDimensionsTests().testLegacyFilterArchiveDecodesWithDefaults()
    },
```

## 编译与验证结果

- `swift build --target InspireApp`：**Build complete，零源码 warning**（仅工具链固有的
  ld search path warning，非本次引入）。
- `swift build --target TestMain`：Build complete（新测试文件在 TestMain target 内可编译）。
- 新增 10 条测试在未改 `main.swift` 的前提下，用临时探针（`swiftc` 直连 `.build/debug/
  InspireCore.o` + `TestKit.o`，源码放 `/tmp`，未入仓）真实跑通：**10/10 ALL PASS**；
  另用一条故意失败的断言确认该断言链会返回非零退出码（探针有效，不是假绿）。
- 未跑全量 `swift run TestMain`（按任务要求），未触任何用户库。

## 验证边界（如实声明）

- UI 控件只做编译验证，未在真实窗口里手动点过（无 GUI 自动化）；`onApply` 签名与调用点未变，
  `MainViewController.applyFilter` 依旧用 `search.filter` 结果更新 `activeFilterIDs` 与
  「筛选 → N 项」状态栏文本，故筛选生效后计数与结果集同源。
- 颜色筛选与检查器点色筛选共用 `okLab(hex:)` + `bestPaletteDistance`，口径一致由代码复制消解
  保证，未加跨调用点断言。
