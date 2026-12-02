# T7 进度：M6 Core（插件 manifest 解析 + 安装事务 + registry + 精选清单）

范围：只新增 `Sources/InspireCore/` 三个文件 + 一个测试文件，并注册测试。
未改 `Sources/InspireApp/`、未改 `LibraryPackImporter.swift` / `LibraryMigrationImporter.swift`、未改 `Package.swift`。
未运行 `swift run TestMain`（按任务约束由主会话统一跑）。

## 1. 文件清单

| 文件 | 内容 |
| --- | --- |
| `Sources/InspireCore/PluginManifest.swift` | `PluginManifest`（含 `Kind` / `Source`）、`PluginManifestError`、`PluginManifestParser.parse(data:source:)` / `.load(at:source:)` |
| `Sources/InspireCore/PluginStore.swift` | `PluginRecord`、`PluginStoreError`、`PluginStore`（`defaultRoot` = `~/Library/Application Support/Inspire/plugins`） |
| `Sources/InspireCore/PluginCatalog.swift` | `PluginMarketEntry`、`PluginCatalog.marketplaceURL` / `.featured`（20 条） |
| `Tests/InspireCoreTests/PluginStoreTests.swift` | 16 个用例（manifest 解析 + 安装/启停/卸载 + 包边界） |
| `Tests/InspireCoreTests/main.swift` | 追加 16 条 `RegisteredTest("PluginStoreTests.xxx")` 注册 |

复用（未改动）：`LibraryPackImporter.unzip(_:to:)`（解包）、`LibraryPackImporter.resolve(file:under:)`（包内相对路径边界）、`LibraryPackImporter.isSymbolicLink(_:)`（链接判定）、`LibraryMigrationImporter.isInside(_:of:)`（canonical 路径包含判定）。

## 2. API 与 spec 差异

**签名零差异**：第 2 节列出的类型、成员、方法（含默认参数 `replace: Bool = true`、`root: URL = PluginStore.defaultRoot`）逐一对应。
具体细节说明（均属 spec 未规定处，不是签名改动）：

1. 三个 struct 补了 `public init`：spec 只列存储属性，跨模块（App 层）需要可构造；未改任何已有成员名/类型。
2. `root` 落成 `public let root: URL`：spec 写 `public var root: URL { get }`，对调用方同为只读，源兼容。
3. `PluginManifest.isValidID(_:)` 为 `internal static`（id 形状判定，parser 与 store 共用一份，按规范不外暴露）。
4. spec 未细化错误分支映射，实现取：entry 解析后逃出包根 → `pathEscape`；entry 在包根内但文件不存在 → `manifest(.invalid)`；`installedAt` 之后 entry 被删 → `entryURL` 抛 `io`；`setEnabled`/`uninstall` 的 id 形状非法 → `invalidID`（这也是 `invalidID` 的真实触发点，parser 层的非法 id 报 `PluginManifestError.invalid`）。
5. `replace == true` 时保留旧记录的 `enabled`（用户手动禁用过的插件升级后不被悄悄重新启用），新装记录 `enabled = true`。
6. `.zip` 的来源判定按 spec 1.2：JSON 缺 `schema`/`entry`/`type` → 按第三方包映射，否则按通用格式；`.inspireplugin` / 第三方包 扩展名优先。
7. 第三方映射结果 `schema = 1`（第三方包无该字段），`type` 固定 `window`，`permissions` 固定 `["library.read"]`。
8. `list()` 实现 spec 2.2 的「目录在但 registry 无记录 → 不自动收养，仅日志」（`NSLog`，跳过 `.staging-` / `.backup-` 残渣）。
9. 安装目录切换顺序：`<id>.staging-<UUID>` 复制 → 旧目录 rename 成 `<id>.backup-<UUID>` → staging rename 成 `<id>` → 写 registry（原子）→ 删 backup。registry 写失败会把 backup 改回、删新目录（避免「记录旧、目录新」）；rollback 自身失败只 `NSLog`，不覆盖原错误。
10. `registry.json` 只用私有类型 `PluginRegistry`（`{schema: 1, plugins: [...]}`）落地，`JSONEncoder` = `prettyPrinted + sortedKeys`，`Data.write(options: .atomic)`；文件不存在 → 空数组（首次使用不算错），解析失败 → `io` 且不静默清空。

精选清单（`PluginCatalog`）：20 条取自 `research/third-party-inspection/plugin-marketplace.md` 第 2 节表格序号 1–20，字段为原文；`category` 用「官方分类」，该列为「—」的条目录其能力分类；`summary` 为原文首句（Prompt Inspector / Danbooru Tag Assassin / ComfyUI Auto Tagger 三条原文是一整段，只取首句以便列表单行展示）。无编造内容。

## 3. 用例清单（`PluginStoreTests`，16 条）

manifest：
1. `testGenericManifestParsesAllFields`：通用格式全字段 + 未知字段忽略 + `type=inspector` + permissions。
2. `testGenericManifestFillsDefaults`：`schema=1`、`type=window`、`name=id`、`version=0.0.0`、`icon=nil`。
3. `testMissingIDThrowsInvalid`：缺 id → `invalid`。
4. `testMissingEntryThrowsInvalid`：缺 entry → `invalid`。
5. `testIDWithDotDotThrowsInvalid`：`com..evil` → `invalid`。
6. `testIDWithSlashThrowsInvalid`：`com/evil` → `invalid`。
7. `testThirdPartyManifestMapsToWindowWithReadOnlyPermission`：`main→entry`、`logo→icon`、`window`、`["library.read"]`、`source=thirdParty`。
8. `testThirdPartyManifestFillsDefaults`：缺 main/logo/name/version 的缺省值。

安装与状态：
9. `testInstallGenericPackageRegistersRecord`：`.inspireplugin` → 记录出现、`enabled=true`、目录存在、`entryURL` 落地、声明了但缺失的 icon 返回 nil。
10. `testInstallThirdPartyPackageMapsFields`：`.zip` 第三方包（一层子目录包根）→ 正确映射、entry 与 icon 可解析。
11. `testInstallWithoutReplaceThrowsAlreadyInstalled`：`replace=false` 重复安装 → `alreadyInstalled`，列表仍 1 条。
12. `testInstallWithReplaceOverwritesExisting`：`replace=true` → 内容换成新包、无重复记录、无 staging/backup 残渣。
13. `testSetEnabledPersistsAcrossStoreInstances`：关/开后 new 一个 `PluginStore` 读回仍生效。
14. `testUninstallRemovesDirectoryAndRecord`：删目录 + registry 移除、`list()` 为空。

包边界：
15. `testEntryEscapeRejected`：`entry="../evil.html"` → `pathEscape`，registry 不落盘。
16. `testSymlinkPackageRejected`：包内 symlink（`leak.html -> ../secret.html`，目标在包根外、解包目录内）→ `pathEscape`，registry 不落盘。

夹具：`TestSupport.tempDir` + 自造 payload，打包统一走 `Process` 调 `/usr/bin/zip`（symlink 用 `-y`），无自写 ZIP 编码器；测试不触网络、不触真实用户数据。

## 4. 编译结果

- `swift build --target InspireCore`：**Build complete，零 Swift warning / 零 error**。
- `swift build --target TestMain`（仅编译，未运行）：**通过，零 Swift warning / 零 error**。
- `swift build`（全包）：通过，`PluginStoreTests` 与 `main.swift` 注册一并编译。
- 留存告警仅 `Package.swift` 的环境性链接告警 `ld: warning: search path ... not found`（CommandLineTools 路径，仓库原有、与代码无关）。
- 夹具机械性已单独验证：`zip -y` + `unzip` 往返后 `payload/leak.html -> ../secret.html` 链接被保留，故第 16 条会真的走到 symlink 拒绝分支。

## 5. 未覆盖 / 后续（App 层任务）

- 本任务不含 UI 与 WKWebView 宿主（spec 第 3–5 节，T3），未实机验收。
- `entryURL` 只校验「在目录内 + 存在」，不校验 entry 是普通文件（`.html` 之外的目录型 entry 会在 App 层 `loadFileURL` 失败）；如需前置拦截，加 `isRegularFile` 判定即可。
- 安装不做并发保护（spec 未要求）；插件中心为单窗口串行调用，若后续出现并发安装，需要在 store 层加串行队列。
