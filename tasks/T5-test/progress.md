# T5-test 进度：右键菜单 / 副本 / 导出 / 打标可用性测试补齐

只动 `Tests/`，未改 `Sources/`。按要求**未**运行 `swift run TestMain`（主会话统一跑），
只对 5 个文件做了 `swiftc -parse` 语法校验（全部无输出 = 无语法错误）。

## 新增文件

- `Tests/InspireCoreTests/TaggingReadinessTests.swift`
- `Tests/InspireCoreTests/ItemDuplicatorTests.swift`
- `Tests/InspireCoreTests/ImageExporterTests.swift`

## 修改文件

- `Tests/InspireCoreTests/ContextMenuPolicyTests.swift`（按新 `ItemContextAction` 契约重写动作集断言，新增 separator 用例）
- `Tests/InspireCoreTests/main.swift`（注册全部新用例：16 条新增注册）

## 用例清单

TaggingReadinessTests（5，对应 `Sources/InspireCore/TaggingReadiness.swift`）

1. `testLocalReadyWithoutAPIKeyResolvesLocalReady` → `.localReady` + canStart
2. `testLocalReadyWithAPIKeyStaysLocalReady` → `.localReady`（有 key 不改判）
3. `testNoLocalModelWithAPIKeyResolvesAPIReady` → `.apiReady` + canStart
4. `testNeitherBackendResolvesUnavailable` → `.unavailable` + canStart=false
5. `testSummaryDistinctPerState` → 三态文案互不相同且非空

ItemDuplicatorTests（4，对应 `Sources/InspireCore/ItemDuplicator.swift`）

1. `testDuplicateCopiesFilesAndMetadata` → 新 id 不同、原件/缩略图存在、name 带「 副本」、
   tags/folders/star/palette10 继承、索引 2 条且副本 active
2. `testDuplicateSameSHAIsAllowed` → 副本 sha256 与原件相同且不跳过（与导入判重相反）
3. `testDuplicateMissingItemThrows` → `DuplicateError.itemNotFound(id)`
4. `testDuplicatePreservesOriginalUntouched` → 原件 sha256 + mtime + 路径不变

ImageExporterTests（6，对应 `Sources/InspireCore/ImageExporter.swift`）

1. `testExportPNGProducesDecodableFile` → 产物存在、`CGImageSource` 可解码
2. `testExportJPEGUsesJPGExtension` → `.jpg` 后缀且存在
3. `testExportOriginalCopiesBytes` → 文件名与字节均与源一致
4. `testExportRefusesOverwrite` → `ImageExportError.fileExists(dest.path)`
5. `testExportNonImageThrowsDecodeFailed` → `ImageExportError.decodeFailed("note.txt")`
6. `testExportWebPFollowsSystemSupport` → `isFormatSupported(.webp)` 为真则产物存在，
   为假则 `unsupportedFormat("WebP")`（不假设本机支持）

ContextMenuPolicyTests（6 条，其中 1 条新增、1 条按新契约更新）

- 更新 `testLibrarySelectionExposesFullActionSet` → 15 项新顺序：
  open, openInWindow, revealInFinder, rename, duplicate, editTags, addToFolder,
  copyImage, copyFileName, copyFilePath, findSimilar, tagWithAI, batchExport,
  exportOriginal, moveToTrash
- 新增 `testSeparatorBeforeOnlyMarksGroupStarts` → separatorBefore 恰为
  {rename, editTags, findSimilar, moveToTrash, purgeFromTrash}，且不含 open
- 不变：空选返空、trash 仅 restore/purge、starValues、folderActions

## 与现有 API 的核对结论（均以源码为准）

- `TaggingReadiness.resolve(localReady:hasAPIKey:)` / `.canStart` / `.summary` 名称与文案三态：一致。
- `ItemDuplicator(store:index:suffix:)`、`duplicate(id:newID:now:)`、
  `DuplicateError.{itemNotFound,originalMissing,io}`：一致。
- `LibraryStore`: `create(at:)`/`open`、`itemDirURL(id:)`、`itemExists(id:)`、`addItem(_:ext:)`、
  `readItemMetadata`/`writeItemMetadata`、`readInspireMeta`/`writeInspireMeta`、
  `listItemIDs`、`originalFileURL(id:)`、`thumbnailFileURL(id:)`：一致。
- `IndexStore(path:)`、`upsert(meta:inspire:)`、`count()`、`activeIDs()`：一致。
- `ImageExporter.export(source:to:format:quality:baseName:)`（`@discardableResult`）、
  `isFormatSupported(_:)`、`ExportFormat.{original,png,jpeg,webp}`（jpeg → 扩展名 `jpg`，
  `.title` = "WebP"）、`ImageExportError`（Equatable）：一致。
- `ContextMenuPolicy.actions(for:selectionCount:)` / `separatorBefore` / `starValues` /
  `folderActions(isFolderRow:)`：与 `Sources/InspireCore/ContextMenuPolicy.swift` 一致。
- TestKit 断言按 `Sources/TestKit/TestKit.swift`：`expectEqual` / `expectNotEqual` /
  `expect` / `expectFalse` / `expectNotNil` / `expectThrows(expr) { error in ... }` / `unwrap`。

未发现源码与任务书预期不一致之处；唯一的「不一致」是既有测试文件已过期
（旧 8 项动作集），已按新契约更新——这属预期内变动。

## 不确定处 / 需要主会话留意

1. **WebP**：本机 ImageIO 是否注册 `public.webp` 未知，用例按支持/不支持双分支断言，
   不预设结果；若两分支都不满足（例如注册了却编码失败）会暴露 `.encodeFailed`。
2. **mtime 相等断言**：沿用 `IntegrityTests.testOriginalNeverTouchedByOperations` 的
   `contentModificationDate` 精确比较，若命中文件系统时间精度抖动需放宽为 sha256-only。
3. **tags/folders/star 注入方式**：副本继承用例直接 `store.writeItemMetadata` 改字段，
   不经 `OrganizeService`，以避免把副本语义与索引同步/undo 耦合在一起；索引里副本的
   tags 不作为断言对象（只断言条目数与 active）。
4. **缩略图依赖**：`duplicate` 的缩略图断言依赖 `Importer` 生成 `<name>_thumbnail.png`
   （`ImporterTests.testImportSingleFile` 已证明该路径成立）。
5. **未跑测试**：`swift build` / `swift run TestMain` 均未执行（避免与另一子代理争用构建锁），
   因此类型检查层面（而非仅语法层面）尚未验证；如 `expectNotNil(CGImage?)` 的
   Optional→Any? 隐式转换、`Set` 字面量与 `separatorBefore` 比较等若报错，属局部小修。
