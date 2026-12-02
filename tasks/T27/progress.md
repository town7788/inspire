# T27 进度：v0.3.0 S3 智能相册

## 1. 文件

| 文件 | 变更 |
| --- | --- |
| `Sources/InspireCore/SmartAlbumService.swift` | 新增：`SmartAlbumError`、`SmartAlbum`、`SmartAlbumFile`、`SmartAlbumService` |
| `Sources/InspireCore/LibraryID.swift` | 新增：库级短 ID 生成（标签组/智能相册共用，去掉两处随机串重复实现） |
| `Sources/InspireCore/TagGroupService.swift` | 改用 `LibraryID.make(prefix: "G", …)`，删除自有 `makeID/idLength/idAlphabet`（行为不变） |
| `Sources/InspireApp/SidebarViewController.swift` | 新增「智能相册」分区、`onSelectSmartAlbum` 回调、`reloadSmartAlbums()` |
| `Tests/InspireCoreTests/SmartAlbumTests.swift` | 新增：6 条测试（未注册进 `main.swift`，见 §4） |

未改动：`MainViewController.swift`、`main.swift`、`Tests/InspireCoreTests/main.swift`。

## 2. 数据格式

库根 `inspire/smartAlbums.json`，原子写、`prettyPrinted + sortedKeys`：

```json
{
  "albums" : [
    { "filter" : { … ItemFilter … }, "id" : "A7K2M9QZ", "name" : "横图" }
  ],
  "schema" : 1
}
```

- 文件不存在 → `list()` 返回 `[]`（不建文件）。
- 文件损坏/空文件 → 抛 `SmartAlbumError.corrupt`，**不写、不清空**，原文件字节保持原样。
- 旧数据兼容：缺 `albums` → `[]`；缺 `schema` → 1；单条相册缺 `filter` → `ItemFilter()` 默认值
  （`ItemFilter` 自身的解码已对每个维度做了 `decodeIfPresent` 兜底）。
- id：`A` + 7 位大写字母/数字，共 8 字符，按已有 id 去重。
- 校验：空名 → `.invalidName`；同名（新建或改名撞他人）→ `.duplicateName`；改自己的名字不算重名；
  id 不存在 → `.albumNotFound`。

API：

| 签名 | 行为 |
| --- | --- |
| `list() throws -> [SmartAlbum]` | 按文件顺序返回 |
| `save(name:filter:) throws -> SmartAlbum` | 新建并返回（含生成的 id） |
| `rename(id:name:) throws` | 改名，不存在的 id 抛错 |
| `delete(id:) throws` | 删除，不存在的 id 抛错 |
| `album(id:) throws -> SmartAlbum` | 取单条，缺失抛 `.albumNotFound` |

## 3. 侧栏回调签名

```swift
/// 点击智能相册行：只发 id，筛选由主会话查 SmartAlbumService.album(id:) 后应用。
var onSelectSmartAlbum: ((String) -> Void)?
```

配套：`func reloadSmartAlbums()`（相册增删改后刷新侧栏树，展开态保留）。

结构：资源库 → 智能视图（`◈`）→ 文件夹分区（`▾`，内容不变）→ **智能相册分区**（`▾`，行前缀 `◇`，
不可展开、无计数）。分区为空时标题显示为不可展开行。侧栏直读库文件（`env.store` 为 nil 时为空），
读取失败只 `NSLog` 并留空分区，绝不回写。

## 4. 待注册测试行（主会话把下面几行插进 `Tests/InspireCoreTests/main.swift`）

```swift
    // SmartAlbumTests（T27 智能相册）
    RegisteredTest("SmartAlbumTests.testSaveListRenameDeleteAlbum") {
        try SmartAlbumTests().testSaveListRenameDeleteAlbum()
    },
    RegisteredTest("SmartAlbumTests.testAlbumsPersistAcrossServiceInstancesWithFilterIntact") {
        try SmartAlbumTests().testAlbumsPersistAcrossServiceInstancesWithFilterIntact()
    },
    RegisteredTest("SmartAlbumTests.testCorruptFileThrowsWithoutClearingIt") {
        try SmartAlbumTests().testCorruptFileThrowsWithoutClearingIt()
    },
    RegisteredTest("SmartAlbumTests.testAlbumIDPrefixedAWithUppercaseAlnumAndUnique") {
        try SmartAlbumTests().testAlbumIDPrefixedAWithUppercaseAlnumAndUnique()
    },
    RegisteredTest("SmartAlbumTests.testLegacyFileMissingAlbumsFieldLoadsEmpty") {
        try SmartAlbumTests().testLegacyFileMissingAlbumsFieldLoadsEmpty()
    },
    RegisteredTest("SmartAlbumTests.testAlbumMissingFilterFieldLoadsEmptyFilter") {
        try SmartAlbumTests().testAlbumMissingFilterFieldLoadsEmptyFilter()
    },
```

## 5. 编译与测试结果

| 项 | 结果 |
| --- | --- |
| `swift build --target InspireApp` | 成功，**0 error / 0 Swift warning**（仅 `ld: warning: search path … not found` 链接器警告，与 T24 基线一致） |
| 智能相册测试 | **6 passed, 0 failed**（临时 runner 链接 `InspireCore.o`+`TestKit.o` 直接跑，因 `main.swift` 不允许改） |
| 回归 `TagGroupTests` 4 条 | **4 passed, 0 failed**（验证 ID 生成抽到 `LibraryID` 后标签组行为不变） |
| `swift run TestMain` 全量 | 未跑（按任务约定不跑全量；且 `main.swift` 注册需主会话补） |

## 6. 验证边界与待办

- 侧栏新增分区只做了编译验证，**未手点 UI**（无法在 headless 下点 NSOutlineView）。
- 主会话接线待办：`onSelectSmartAlbum` 落地（查 `album(id:)` → 应用 filter）、保存/重命名/删除入口
  （筛选面板「保存为智能相册…」+ 相册行右键）、导航历史与状态栏计数。
- 并发提示：本任务期间 `TagGroupService.swift`（T2 层级标签）由另一会话同时修改，构建/测试为当前
  工作树快照，最终合并以主会话全量跑 `TestMain` 为准。
