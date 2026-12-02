# T26 / S2 — XMP sidecar 互操作（Core 层）进度

状态：Core 实现 + 测试完成，等待主会话接线（素材菜单「导出 XMP」「从 XMP 导入…」）。

## 文件

| 文件 | 说明 |
| --- | --- |
| `Sources/InspireCore/XMPMetadata.swift`（新增） | `XMPMetadata.export(meta:hierarchy:to:)`、`XMPMetadata.parse(at:)`、`XMPError`、`MergeConflict`、`MergeResult`、`XMPMerge.merge(parsed:into:)` |
| `Tests/InspireCoreTests/XMPMetadataTests.swift`（新增） | 10 条测试，覆盖导出/转义/缺字段/层级路径/环/非法 XML/合并 |
| `tasks/T26/progress.md` | 本文件 |

未改动 `MainViewController.swift`、`main.swift`、`Tests/InspireCoreTests/main.swift`（注册行见下）。

## 字段映射

| XMP 字段 | XMP 形态 | `<ID>.info/metadata.json` / `inspire.json` |
| --- | --- | --- |
| `dc:subject` | `rdf:Bag` / `rdf:li`，扁平标签，**排序去重** | `ItemMetadata.tags` |
| `lr:hierarchicalSubject` | `rdf:Bag` / `rdf:li`，`父\|子\|孙` 自上而下 | 由 `hierarchy: [子: 父]` 推导；本层不落盘（层级属于 `inspire/tags.json`，S1/T2 API） |
| `xmp:Rating` | 元素 `<xmp:Rating>n</xmp:Rating>`；解析兼容属性写法 `xmp:Rating="n"` | `ItemMetadata.star`（0–5；导出时越界值钳到 0–5；`nil` 整段省略） |
| `dc:description` | `rdf:Alt` / `rdf:li xml:lang="x-default"` | `ItemMetadata.annotation`（空则整段省略） |

- 空标签 / 空层级 / 无星级 / 空备注 → **整段不写**，不产出空 `rdf:Bag`。
- 其它字段（`exif:*` 等）解析时一律忽略，不报错也不改写；只读这四个字段，不做可逆重写。
- 层级只对出现在 `tags` 里的标签生成；`hierarchy` 里出现环 → `XMPError.hierarchyCycle`（显式抛错不静默丢弃；
  `TagHierarchy` 自身对环是截断容忍的，手改 `tags.json` 出的环建议在 UI 层提示修层级，别吞错）。
- 非法 XML → `XMPError.invalidXML`（`XMLDocument` 的 NSError 描述一起带上）；文件不存在 → `XMPError.missingFile`。
- 解析用 `XMLDocument`（`options: [.nodeLoadExternalEntitiesNever]`，禁外部实体），无字符串正则硬解析；命名空间按 `localName + uri` 精确匹配。

## 导出（接线）

```swift
let original = try store.originalFileURL(id: id)          // 只读原件路径
let sidecar = original.deletingPathExtension()
    .appendingPathExtension(original.pathExtension + ".xmp")   // → <原名>.xmp（同目录）
// 或直接 original.appendingPathExtension("xmp")
let meta = try store.readItemMetadata(id: id)
let parents = try TagGroupService(store: store).hierarchy().parents  // S1 的 tags.json 层级（子 → 父）
try XMPMetadata.export(meta: meta, hierarchy: parents, to: sidecar)
```

- 只写 sidecar，绝不改原件；`export` 内部 `.atomic` 写。
- `hierarchy` 缺省可传 `[:]`（此时不写 `lr:hierarchicalSubject`）。
- 失败请把 `XMPError` 直接报给用户（已带中文描述），不要 `try?` 吞掉。

## 导入（接线）

```swift
let parsed = try XMPMetadata.parse(at: sidecarURL)
let current = try store.readItemMetadata(id: id)
let result = XMPMerge.merge(parsed: parsed, into: current)
if result.isChanged { try store.writeItemMetadata(result.metadata) }   // 原子写，走 StoreWriteGate
// result.addedTags      → 新增标签（可写日志/摘要）
// result.conflicts      → 不覆盖的冲突，逐条提示「已存在且不同，保留原值」
// parsed.hierarchicalTags → 需要时按 "父|子" 拆段后逐个 TagGroupService.setParent 写回层级（S1）
```

- 合并语义：标签取并集；`star` / `annotation` 只在目标为空时填入；已存在且不同 → 进 `conflicts` **不覆盖**。
- 目标标签集合只来自 `dc:subject`（`parsed.tags`）；`parsed.hierarchicalTags` 原样返回，交给上层写 `tags.json`，避免 Core 层偷偷改层级。
- 导入不触碰原件，只写 `metadata.json`（`ItemMetadata` 15 字段之外的东西不进 metadata.json）。

## 待注册测试行（写入 `Tests/InspireCoreTests/main.swift`）

```swift
    // XMPMetadataTests（T26 / S2）
    RegisteredTest("XMPMetadataTests.testExportThenParseRoundTripsFields") {
        try XMPMetadataTests().testExportThenParseRoundTripsFields()
    },
    RegisteredTest("XMPMetadataTests.testExportEscapesSpecialCharacters") {
        try XMPMetadataTests().testExportEscapesSpecialCharacters()
    },
    RegisteredTest("XMPMetadataTests.testExportOmitsEmptyFields") {
        try XMPMetadataTests().testExportOmitsEmptyFields()
    },
    RegisteredTest("XMPMetadataTests.testExportBuildsHierarchicalPaths") {
        try XMPMetadataTests().testExportBuildsHierarchicalPaths()
    },
    RegisteredTest("XMPMetadataTests.testExportRejectsHierarchyCycle") {
        try XMPMetadataTests().testExportRejectsHierarchyCycle()
    },
    RegisteredTest("XMPMetadataTests.testParseMissingFieldsReturnsEmpty") {
        try XMPMetadataTests().testParseMissingFieldsReturnsEmpty()
    },
    RegisteredTest("XMPMetadataTests.testParseReadsRatingAttributeForm") {
        try XMPMetadataTests().testParseReadsRatingAttributeForm()
    },
    RegisteredTest("XMPMetadataTests.testParseRejectsInvalidXML") {
        try XMPMetadataTests().testParseRejectsInvalidXML()
    },
    RegisteredTest("XMPMetadataTests.testMergeUnionsTagsAndFillsEmptyFields") {
        try XMPMetadataTests().testMergeUnionsTagsAndFillsEmptyFields()
    },
    RegisteredTest("XMPMetadataTests.testMergeKeepsExistingValuesAndCountsConflicts") {
        try XMPMetadataTests().testMergeKeepsExistingValuesAndCountsConflicts()
    },
```

## 验证结果

- `swift build --target InspireApp` → `Build complete!`，Swift 侧零 error / 零 warning（仅剩既有的 linker search-path 警告，与本任务无关）。
- `swift build --target TestMain`（只编译不执行）→ `Build complete!`，测试文件纳入编译且零 warning。
- 未跑全量测试（按要求）。行为验收用同源独立探针跑完 10 条测试：全部通过。
- 导出样例过 `xmllint --noout`：通过（xpacket 头/尾 + `rdf:Description` 结构合法）。
