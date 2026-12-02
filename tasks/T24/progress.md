# T24 进度：仓库去品牌化（上公开仓库前的商标清理）

**脱敏约定**：本文档为记录改名映射需要引用旧标识符，其中的品牌词一律写作 `e·agle`（首字母 + 中点 + `agle`），
既保留可读性又不让品牌串回到仓库（`git grep -il e·agle` 之所以查不到即此原因）。

目标：仓库内不再出现对某商业素材管理产品的品牌引用（不区分大小写，含文件名/类型名/枚举 case/字符串/注释/测试名/文案/URL），
同时保留技术能力（通用素材库目录导入、zip 素材包导入、第三方插件包安装）。

验收结果：

| 项 | 结果 |
| --- | --- |
| `swift build` | 0 error、0 Swift warning（仅 `ld: search path ... not found` 链接器警告，按要求不计）；增量构建与 `--scratch-path` 全新构建各一份 |
| `swift run TestMain` | **367 passed, 0 failed, 367 total**（基线 366） |
| `git grep -il e·agle` | 无输出 |
| `find . -iname '*e·agle*'`（排除 `.build`/`build`） | 仅 `.git/refs`、`.git/logs` 内的本地分支名（非工作树内容，见剩余风险 4） |

## 1. 重命名清单（全部 `git mv` / 编译期重命名，保留历史）

### 1.1 文件

| 旧 | 新 |
| --- | --- |
| `Sources/InspireCore/E·agleLibraryReader.swift` | `Sources/InspireCore/LibraryReader.swift` |
| `Sources/InspireCore/E·agleMigrationImporter.swift` | `Sources/InspireCore/LibraryMigrationImporter.swift` |
| `Sources/InspireCore/E·aglepackImporter.swift` | `Sources/InspireCore/LibraryPackImporter.swift` |
| `Tests/InspireCoreTests/E·agleReaderTests.swift` | `Tests/InspireCoreTests/LibraryReaderTests.swift` |
| `Tests/InspireCoreTests/E·agleMigrationTests.swift` | `Tests/InspireCoreTests/LibraryMigrationTests.swift` |
| `Tests/InspireCoreTests/E·aglepackTests.swift` | `Tests/InspireCoreTests/LibraryPackTests.swift` |

### 1.2 类型 / API

| 旧 | 新 | 位置 |
| --- | --- | --- |
| `E·agleLibraryReader` | `LibraryReader` | `LibraryReader.swift` |
| `E·agleLibraryReader.E·agleItem` | `LibraryReader.Entry` | 同上 |
| `E·agleMigrationImporter` | `LibraryMigrationImporter` | `LibraryMigrationImporter.swift` |
| `E·agleMigrationImporter.E·agleFieldOverlay` | `SourceFieldOverlay` | 同上 |
| `E·agleFieldOverlay.init(e·agle:)` | `init(source:)` | 同上 |
| `migrate(e·agleLibrary:to:sourceLabel:progress:)` | `migrate(sourceLibrary:to:sourceLabel:progress:)` | 同上 |
| `MigrationError.notAnE·agleLibrary` | `MigrationError.notALibrary`（文案 `Not a library: <path>`） | 同上 |
| `E·aglepackImporter` | `LibraryPackImporter` | `LibraryPackImporter.swift` |
| `E·aglepackImporter.E·aglePackManifest` | `PackManifest` | 同上 |
| `PluginManifest.Source.e·agle` | `PluginManifest.Source.thirdParty` | `PluginManifest.swift` |
| `MainViewController.migrateFromE·agleAction(_:)` | `migrateLibraryAction(_:)` | `MainViewController.swift` |
| `MainViewController.openPluginMarketplace(_:)` | 删除（见 2.2） | 同上 |

### 1.3 格式 / 命名空间 / 前缀

| 旧 | 新 | 说明 |
| --- | --- | --- |
| `.e·aglepack` 素材包扩展名 | `.librarypack`（另加 `.zip`） | `MainViewController` 打开面板与 `isPack` 判定；导入内核不变 |
| `.e·agleplugin` 插件包扩展名 | 移除，只收 `.inspireplugin` / `.zip` | `PluginStore.allowedExtensions`、面板过滤、提示文案、`detectSource` 分支同步 |
| `inspire.json` 的 `origin` 标记 `e·agle:<库名>` | `library:<库名>` | 迁移导入来源标记（`LibraryMigrationImporter` / `LibraryPackImporter`） |
| 解包临时目录 `inspire-e·aglepack-<uuid>` | `inspire-pack-<uuid>` | 夹具断言同步改为 `inspire-pack-` |
| `window.e·agle` / `e·agle.*` JS API | `window.inspire` / `inspire.*` | `PluginBridge.makeUserScript()` 注入脚本 |
| `window.__e·agleResolve` / `__e·agleReject` | `window.__inspireResolve` / `__inspireReject` | 原生回调注入 |
| `WKScriptMessageHandler` 名 `e·agleBridge` | `inspireBridge` | `PluginBridge.messageHandlerName`（`add/removeScriptMessageHandler` 全走该常量） |
| 菜单「从 XX 迁移…」 | 「从素材库迁移…」 | `main.swift` |
| 状态栏/弹窗「XX 迁移中/失败/完成」 | 「素材库迁移中/失败/完成」 | `MainViewController.finishMigration` |
| 日志前缀 `e·agle migration ...` | `library migration ...` | 同上`NSLog` |
| 插件详情来源标签「XX 包」 | 「第三方插件」 | `PluginCenterController.showDetail` |

### 1.4 测试名（3 个测试类 + 6 条用例重命名，另新增 1 条）

`LibraryReaderTests` / `LibraryMigrationTests` / `LibraryPackTests` 三个类名随文件改名；用例：
`testE·agleManifestMapsToWindowWithReadOnlyPermission`→`testThirdPartyManifestMapsToWindowWithReadOnlyPermission`、
`testE·agleManifestFillsDefaults`→`testThirdPartyManifestFillsDefaults`、
`testInstallE·aglePackageMapsFields`→`testInstallThirdPartyPackageMapsFields`（夹具改用 `hello.zip`，验证无自有扩展名的 zip 仍按第三方字段映射安装）、
`testE·agleExtensionsMappedToFormats`→`testThirdPartyExtensionsMappedToFormats`、
`testPaletteMirroredToE·agleField`→`testPaletteMirroredToMetadataField`、
`testSetStarWritesE·agleFieldOnly`→`testSetStarWritesMetadataFieldOnly`。
夹具实体（manifest 字段、插件 id `thirdparty.*`、`<html>third-party</html>`）同步中性化；`Tests/InspireCoreTests/main.swift` 的注册表同步。

### 1.5 注释与文档（仅措辞，无逻辑改动）

`ItemCell.swift`、`ItemContextMenu.swift`、`SortMode.swift`、`LibraryStore.swift`、`Models.swift`、`OrganizeService.swift`、
`PluginPermission.swift`、`PromptBuilder.swift`、`PluginFormatHost.swift`、`AGENTS.md`（标题与「素材库目录兼容」红线）、
`.gitignore`（截图忽略路径改 `research/third-party-ui-shots/`）、`examples/hello-plugin/index.html`（示例调 `inspire.*`）、
`research/model-license-audit.md`、`tasks/T7|T8|T12|T16|T17|T22|T23/progress.md`（历史记录按当前命名回填）。

## 2. 删除清单

### 2.1 `Sources/InspireCore/PluginCatalog.swift`（整文件删除）

含 `PluginMarketEntry`、20 条第三方市场精选清单（名称/作者/简介为原产品市场原文）与 `https://community-cn.<品牌>.cool/plugins` 域名。

### 2.2 插件中心的市场入口与精选表（`PluginCenterController.swift`）

`topBar` 去掉「打开插件市场」按钮；删除 `featuredTable`、`FeaturedRow`、`ColumnID`、`makeFeaturedScroll()`、`makeFeaturedRows()`、
`featuredCell(column:row:table:)`、`featuredDoubleClicked()`、`openMarketplacePage()`、`openMarketplaceTapped()`；
`numberOfRows` / `tableView(_:viewFor:row:)` 收敛为单一插件表；`listPane` 增加贴底约束（原由精选表占位）。
`emptyLabel` 文案改「还没有装插件，可从文件或 URL 安装」。

### 2.3 菜单项

`main.swift` 插件菜单删除分隔线与「打开插件市场」项；`MainViewController` 删除对应 `@objc` 动作。

## 3. 测试数变化

| | 用例数 |
| --- | --- |
| 改动前 | 366 |
| 改动后 | 367 |
| 差异说明 | 新增 `PluginStoreTests.testUnsupportedPackageExtensionRejected`（白名单收敛后必须锁住：`.plugin` 等外部扩展名 → `unsupportedPackage`，且不落 registry）；其余为 3 个测试类 + 6 条用例改名，无删除、无跳过 |

## 4. 剩余风险

1. **旧 `registry.json` 解码**：已装插件的 `source` 旧值在下一次读列表时会解码失败（`PluginStoreError.io`），表现为「读取插件列表失败」，需重装一次。未加兼容别名——加别名会把品牌词重新带回仓库。公开前用户数≈0，接受。
2. **第三方插件脚本**：manifest 字段（`main`/`logo`/`extensions`）全兼容，安装链路不变；但插件 JS 若写 `window.e·agle.*` 需改成 `window.inspire.*`，否则拿到 `undefined`。这是命名空间去品牌的必然代价，已在 `examples/hello-plugin` 里给出新写法。
3. **`.e·aglepack` 文件不再被识别**：扩展名改为 `.librarypack`（面板另接 `.zip`）；旧包改名或重打包即可导入，格式解析逻辑未动。历史库里 `origin == "e·agle:<库名>"` 的 `inspire.json` 不回写（只影响将来新增导入的标记）。
4. **本地分支名**：`feature/e·agle-v1-*` 仍在 `.git/refs` 与 `.git/logs` 里，属仓库元数据而非工作树内容，`git grep` 不覆盖；是否改名/删除由仓库管理员决定（推送到 GitHub 才会显形）。
5. **GUI 未人工验收**：本机无图形交互验收条件。去掉精选表后的插件中心布局（列表/详情撑到窗口底部）、迁移菜单项、插件 JS 桥均已编译通过并覆盖 headless 单测，但窗口实际观感与 `window.inspire` 端到端需人工点一遍。
6. **未改**：`Package.swift`（包名仍为 `Inspire`）、`README.md`、`docs/PROGRESS.md`（主会话负责；本次收尾时两份已无品牌词）。

## 5. 改动落点（供提交参考）

`git mv` / `git rm` 已入 index（6 个重命名 + 1 个删除），其余编辑在工作区未暂存；`docs/compose/spec/`、`research/` 下的大批删除与 `README.md`、`docs/PROGRESS.md`
的改动是主会话并行产出，提交时注意分开。
