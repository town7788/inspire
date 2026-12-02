# T25 进度：层级标签（v0.3.0 S1 / spec T2）

## 1. 文件清单

| 文件 | 改动 |
| --- | --- |
| `Sources/InspireCore/TagGroupService.swift` | `TagGroupError` 加 `cycle`；新增 `TagHierarchy` 值类型；`TagGroupFile` 加 `hierarchy` + 手写解码（缺字段 → 空表）；新增层级 API 6 个 + `makeExpander()` |
| `Sources/InspireCore/SearchService.swift` | `ItemFilter` 加 `includeTagDescendants`（默认 true，手写解码兜底 true）；`SearchService` 加可注入 `tagExpander`（`init` 末尾带默认值 nil）；`filter()` 的 tagsAll/tagsAny 改走 `idsTagged(with:mode:in:)` |
| `Sources/InspireApp/TagManagerWindowController.swift` | 标签列表按层级缩进排序、父标签作为层级节点也出现在列表；新增「设父标签…」「取消父标签」按钮与两个 action；删除标签时子标签上提一级并 `NSLog` |
| `Sources/InspireCore/TagMaintenance.swift` | 内部 `ids(tagged:)` 显式 `includeTagDescendants: false`（见第 4 节末） |
| `Tests/InspireCoreTests/TagHierarchyTests.swift` | 新增 10 条测试（见第 7 节） |
| `tasks/T25/progress.md` | 本文件 |

未改（按要求）：`Sources/InspireApp/MainViewController.swift`、`Sources/InspireApp/main.swift`、`Tests/InspireCoreTests/main.swift`。

## 2. 数据格式（`inspire/tags.json`）

```json
{
  "groups" : [
    { "id" : "GKCDJ1HN", "name" : "风格", "tags" : [ "蒸汽波" ] }
  ],
  "hierarchy" : {
    "复古" : "设计",
    "蒸汽波" : "复古"
  },
  "schema" : 1
}
```

- `hierarchy`：子标签 → **直接父标签**，多层靠链条表达，不存路径字符串。`schema` 仍为 1（纯增量字段）。
- 兼容：`TagGroupFile.init(from:)` 全部 `decodeIfPresent`，旧文件（只有 `schema` + `groups`）解出 `hierarchy == [:]`，行为与升级前完全一致；`groups`/`schema` 缺失也各有兜底。
- 写：`.atomic` + `prettyPrinted + sortedKeys`（沿用既有 `save`，未改动策略）；空层级写成 `"hierarchy" : {}`，文件自解释。
- 损坏仍抛 `TagGroupError.corrupt` 且原文保留（未动老逻辑）。

## 3. API

`TagHierarchy`（public struct，值类型快照，`Sendable`）：

| 成员 | 语义 |
| --- | --- |
| `parents: [String: String]` | 子 → 直接父 |
| `parent(of:)` / `depth(of:)` | 直接父 / 祖先层数（UI 缩进用） |
| `descendants(of:)` | 全部后代，不含自身，**按名称升序** |
| `ancestors(of:)` | 直接父 → 最远祖先（由近及远） |
| `expand(_:)` | 自身在前 + 全部后代 |

遇到文件里被手改成环的脏数据：`descendants`/`ancestors` 用 visited 集合截断，不死循环、不抛错。

`TagGroupService`：

| API | 说明 |
| --- | --- |
| `hierarchy() throws -> TagHierarchy` | 读一次盘拿快照 |
| `setParent(tag:parent:) throws` | 成环（含自身作父、A→B→A、以及「新父已在脏环里」）抛 `TagGroupError.cycle(tag:parent:)`，**抛错前不写盘**；已是该父 → no-op |
| `clearParent(tag:) throws -> Bool` | 返回是否真的清掉（本来就无父 → false，不写盘） |
| `parent(of:) / descendants(of:) / ancestors(of:) throws` | 薄包装，空标签抛 `invalidTag` |
| `expand(_:includeChildren:) throws -> [String]` | `includeChildren: false` → 只回自身 |
| `removeFromHierarchy(tag:) throws -> [String]` | 删标签前调用：子标签上提一级（改挂到被删标签的父；被删标签是根则子标签变根），清掉自身父映射，返回被上提的子标签 |
| `makeExpander() -> (String) -> [String]` | 给非 throwing 的筛选路径用：读盘失败时 `NSLog` 并降级为「不展开」 |

`ItemFilter`：`includeTagDescendants: Bool = true`（`init` 插在 `tagsAny` 之后，全部带标签参数 → 老调用点零改动；手写解码缺字段 → true）。

`SearchService`：`init(store:index:tagExpander: ((String) -> [String])? = nil)` + `public var tagExpander`。默认 nil 时 `filter()` 走原来的 `index.idsByTags` 字面匹配，行为与升级前逐字节一致（有测试守着）。

## 4. 筛选语义（一个坑）

展开**不能把整串结果丢给 `idsByTags(_.all)`**：`.all` 是逐标签求交，传 `["复古", "蒸汽波"]` 会变成「同时含父与子」，直接筛空。改成每标签先 `.any` 求自身∪后代，再按 mode 组合各标签的并集（`all` → 交集，`any` → 并集）。

`excludeTags` 维持字面匹配（不展开）：排除维没有 spec 定义子树语义，本任务不扩范围。

配套改了一行 `TagMaintenance.ids(tagged:)`：加 `includeTagDescendants: false`。宿主一旦把 `tagExpander` 注入 `env.search`，这个内部查询就会连带命中子标签——`maintenance.delete(tag: "复古")` 会顺手把「蒸汽波」从子标签素材上抹掉。改名/合并/删除都是「只动这一个标签」，必须钉死字面匹配；`testMaintenanceRenameIgnoresDescendantsEvenWithExpander` 守着这条。

## 5. UI（`TagManagerWindowController`）

- 排序：先按层级决定「谁挂在谁下面」，同一层内仍按使用次数降序、同数按名称升序（原有口径不变）。
- 缩进：`tagName` 列显示 `String(repeating: "    ", count: depth) + "└ " + tag`（空格缩进，列宽变化不漂）。
- 层级里的父标签即使没有任何素材使用，也作为层级节点出现（否则子标签挂不上）。
- 按钮：`[设父标签…] [取消父标签]` 单起一行，放在原标签操作行与标签表之间（原来一行 5 个按钮，再加 2 个会顶出窗口宽度）。`设父` 单选可用；`取消父标签` 单选且有父才可用。
- 删除标签：`maintenance.delete` → `stripFromGroups` → `removeFromHierarchy`，被上提的子标签 `NSLog("TagManager 删除标签后上提子标签 N 个: …")` 并写进结果弹窗。
- 设/清父标签后也调 `onTagsChanged?()`：层级变了，选中父标签的筛选结果随之变化，宿主需要重载投影 + 重刷内容区。

## 6. 接线提示（谁调 `tagExpander`）

`SearchService` 不自己读 `tags.json`（Core 里筛选层不依赖标签组文件），由宿主注入。主会话改 `Sources/InspireApp/AppEnvironment.swift` 即可，两处：

```swift
// openLibrary(at:)，第 73 行 SearchService(...) 处
self.search = SearchService(
    store: store, index: index,
    tagExpander: TagGroupService(store: store).makeExpander())

// reloadLibraryData() 开头（guard let store, let index 之后，第 132 行附近）
search?.tagExpander = TagGroupService(store: store).makeExpander()
```

第二处是关键：`reloadLibraryData()` 已经由 `TagManagerWindowController.onTagsChanged`（MainViewController:1917）调用，所以设父/清父/删标签之后快照会自动刷新——`makeExpander()` 返回的是打开时那一刻的快照，只写第一处会在改完层级后继续用旧层级筛选。

`ItemFilter.includeTagDescendants` 留给筛选面板（`FilterPanelController.swift:235` 构造 `ItemFilter()` 处）当「含子标签」开关，默认 true 即 spec 要求。

## 7. 待注册测试行（`Tests/InspireCoreTests/main.swift`，本轮按要求未改）

```swift
    // TagHierarchyTests（v0.3.0 T2 层级标签）
    RegisteredTest("TagHierarchyTests.testSetAndClearParentPersistsAcrossInstances") {
        try TagHierarchyTests().testSetAndClearParentPersistsAcrossInstances()
    },
    RegisteredTest("TagHierarchyTests.testSetParentRejectsSelfParentWithoutWritingFile") {
        try TagHierarchyTests().testSetParentRejectsSelfParentWithoutWritingFile()
    },
    RegisteredTest("TagHierarchyTests.testSetParentRejectsIndirectCycleWithoutWritingFile") {
        try TagHierarchyTests().testSetParentRejectsIndirectCycleWithoutWritingFile()
    },
    RegisteredTest("TagHierarchyTests.testDescendantsAndAncestorsWalkMultipleLevels") {
        try TagHierarchyTests().testDescendantsAndAncestorsWalkMultipleLevels()
    },
    RegisteredTest("TagHierarchyTests.testExpandIncludesSelfAndAllDescendants") {
        try TagHierarchyTests().testExpandIncludesSelfAndAllDescendants()
    },
    RegisteredTest("TagHierarchyTests.testOldTagsFileWithoutHierarchyLoadsEmptyHierarchy") {
        try TagHierarchyTests().testOldTagsFileWithoutHierarchyLoadsEmptyHierarchy()
    },
    RegisteredTest("TagHierarchyTests.testRemovingTagPromotesItsChildrenOneLevel") {
        try TagHierarchyTests().testRemovingTagPromotesItsChildrenOneLevel()
    },
    RegisteredTest("TagHierarchyTests.testFilterExpandsSelectedTagToDescendants") {
        try TagHierarchyTests().testFilterExpandsSelectedTagToDescendants()
    },
    RegisteredTest("TagHierarchyTests.testFilterWithoutExpanderKeepsExactTagMatch") {
        try TagHierarchyTests().testFilterWithoutExpanderKeepsExactTagMatch()
    },
    RegisteredTest("TagHierarchyTests.testMaintenanceRenameIgnoresDescendantsEvenWithExpander") {
        try TagHierarchyTests().testMaintenanceRenameIgnoresDescendantsEvenWithExpander()
    },
```

覆盖：设/清父（含跨实例持久化）、自身作父、间接环（A→B→A）、多层的后代/祖先、expand（自身在前、`includeChildren: false`、未知标签）、旧文件无 `hierarchy` 兼容、删标签后子上提一级（含删根标签）、筛选展开命中后代、不注入 expander 时行为不变、注入 expander 后改名仍不碰子标签素材。

## 8. 编译与验证结果

- `swift build --target InspireCore`：Build complete，0 error、0 Swift warning。
- `swift build --target InspireApp`：Build complete，0 error、0 Swift warning（只有工具链预存的 `ld: warning: search path … not found`，与本改动无关）。
- `swift build --target TestMain`：Build complete（新测试文件已进 target，只是未注册）。
- 10 条新测试实跑：**10 passed, 0 failed**（临时 `/tmp` 独立 runner，链接 `.build/debug/InspireCore.o`，跑完即删；未改注册表、未跑全量）。
- 回归抽查 11 条既有测试实跑：**11 passed, 0 failed**（`SearchServiceTests` 4 条、`FilterDimensionsTests` 3 条、`TagGroupTests` 4 条），确认 `ItemFilter.decode` 默认值、`.all`/`.any` 组合、标签组 CRUD、改名/合并/删除计数未被改坏。
- UI 验证边界：只做到编译通过。未启动 App、未点按钮：缩进层级、两个新按钮的置灰时机、删除后弹窗文案需人工过一眼。

## 9. 已知边界 / 剩余风险

- **并发改动提醒**：`Sources/InspireCore/TagGroupService.swift` 除本任务的层级代码外，还含另一并行任务（智能相册）把组 ID 生成抽到 `LibraryID.make(prefix:excluding:)` 的重构（`LibraryID.swift` 为新文件）。两层改动在当前工作树并存，`swift build` + 本轮测试均通过；合并/评审时请把该文件当「双任务共同改动」处理。
- **标签改名不同步层级**：`TagManagerWindowController` 里重命名/合并标签只同步了标签组（`syncGroups`），`hierarchy` 里仍留着旧名——旧名成孤儿节点，子标签退化成根显示。修法：给 `TagGroupService` 再加一个 `renameInHierarchy(from:to:)`（本轮 spec 未要求，未做）。
- 删标签的上提只做「一级」：spec 明确要求一级，不做整体重挂。
- `tagExpander` 是快照：只按第 6 节接线（两处都写）才保证改层级后筛选跟着变；若只写 `openLibrary` 一处，重开库之前会用旧层级。
- `SearchService` 因持有闭包不再可 `Sendable`（本来也没声明），`tagExpander` 的调用在 `filter()` 内是纯内存展开，无锁问题。
