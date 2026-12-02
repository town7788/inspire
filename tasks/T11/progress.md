# T11 进度：标签体系（S3）

范围：只新增 4 个文件，未改任何既有文件（未动 `main.swift` / `LibraryStore` /
`OrganizeService` / `IndexStore` / 测试注册表）。测试数据全部落在
`FileManager.temporaryDirectory/inspire-tests/…`，未读写真实用户库、无网络。

## 1. 文件清单

| 文件 | 状态 | 内容 |
| --- | --- | --- |
| `Sources/InspireCore/TagGroupService.swift` | 新增 | 标签组存储：`inspire/tags.json`（`schema` + `groups`），原子写、损坏抛错 |
| `Sources/InspireCore/TagMaintenance.swift` | 新增 | 全库标签改名/合并/删除/使用次数，走 `OrganizeService` + `StoreWriteGate` |
| `Sources/InspireApp/TagManagerWindowController.swift` | 新增 | 标签管理窗 720×520：左组列表、右标签表（标签/使用次数/所属组）+ 五个操作按钮 |
| `Tests/InspireCoreTests/TagGroupTests.swift` | 新增 | 9 条测试（组 CRUD/ID 形状/组内标签/持久化/损坏/改名/合并/删除/usage） |

### 对外 API（主会话对接用）

```swift
// InspireCore
public enum TagGroupError: Error, Equatable { invalidName, invalidTag,
    duplicateName(String), groupNotFound(String), corrupt(String) }
public struct TagGroup: Codable, Equatable, Sendable { id, name, tags }

public final class TagGroupService {
    public static let schemaVersion = 1               // tags.json 的 "schema"
    public let store: LibraryStore
    public let fileURL: URL                            // <库根>/inspire/tags.json
    public init(store: LibraryStore)
    public func listGroups() throws -> [TagGroup]
    public func createGroup(name: String) throws -> TagGroup
    public func renameGroup(id: String, name: String) throws
    public func deleteGroup(id: String) throws
    @discardableResult public func addTag(groupID: String, tag: String) throws -> Bool
    @discardableResult public func removeTag(groupID: String, tag: String) throws -> Bool
}

// InspireCore
public enum TagMaintenanceError: Error, Equatable { invalidTag }
public struct TagUsage: Equatable, Sendable { tag: String, count: Int }

public final class TagMaintenance {
    public init(store: LibraryStore, index: IndexStore,
                organize: OrganizeService, search: SearchService)
    public func rename(old: String, to new: String) throws -> Int   // 受影响素材数
    public func merge(from source: String, into target: String) throws -> Int
    public func delete(tag: String) throws -> Int
    public func usage() throws -> [TagUsage]                        // count 降序
}

// InspireApp
final class TagManagerWindowController: NSWindowController {
    var onTagsChanged: (() -> Void)?     // 素材标签被改动后回调
    init(env: AppEnvironment = .shared)
    func present()
}
```

行为细节（评审用）：
- `tags.json` 不存在 → `listGroups()` 返回 `[]`（不建文件）；存在但解不开/为空 → 抛
  `TagGroupError.corrupt(path: 原因)`，**文件原样保留**，后续写操作也被拦（先 load 再 save）。
- 组 id = `G` + 7 位 `A–Z0–9`，生成时对现有 id 去重；组名去空白后非空且不与现有组重名。
- 组内标签去空白后非空；同一标签可进多个组（spec 明确不强制唯一）；重复加/移返回 `false`
  且不写盘。
- 写盘统一 `JSONEncoder [.prettyPrinted, .sortedKeys]` + `.atomic`。
- `rename`/`merge`/`delete` 覆盖回收站素材（`ItemFilter(includeDeleted: true)`），确实无改动
  的素材不计入计数；同一操作重复执行第二次返回 0（幂等）。写段整段在
  `StoreWriteGate.shared.withLock` 内，素材写入只经 `OrganizeService.setTags` /
  `removeTags`，因此 `metadata.json` 与 `item_tags` 索引同步。
- `usage()` 排除回收站；因 `IndexedItem` 不带 tag 列，实现为「`index.activeIDs()` 取一次 +
  逐标签 `index.idsByTags` 求交」，合计一次 `item_tags` 扫描量级（不逐标签重跑 `allItems()`）。
- 窗口里标签改名/合并后会同步组内旧名（用现有 `addTag` + `removeTag` 组合，未扩 API），
  删除标签会从所有组里摘除。

## 2. 主会话需要接的菜单 / 回调（我未改这些文件）

`Sources/InspireApp/main.swift`，「素材」菜单里「标签编辑…」之后加：

```swift
itemMenu.addItem(
    withTitle: "标签管理…", action: #selector(MainViewController.showTagManager(_:)),
    keyEquivalent: "")
```

`Sources/InspireApp/MainViewController.swift`：

```swift
private var tagManager: TagManagerWindowController?   // 强持有（窗口 isReleasedWhenClosed = false）

@objc func showTagManager(_ sender: Any?) {
    tagManagerController().present()
}

private func tagManagerController() -> TagManagerWindowController {
    if let tagManager { return tagManager }
    let controller = TagManagerWindowController(env: env)
    controller.onTagsChanged = { [weak self] in
        guard let self else { return }
        do {
            try self.env.reloadLibraryData()
        } catch {
            NSLog("reload after tag maintenance failed: \(error)")
        }
        self.refreshContent()
        if let first = self.selectedIDs().first {
            self.inspector.show(item: first)
        } else {
            self.inspector.showEmpty()
        }
    }
    tagManager = controller
    return controller
}
```

时序提醒：`onTagsChanged` 在窗口内部已 `refresh()` 之后才回调，回调里只做「重载内存投影 +
内容区/检查器刷新」，不要反过来驱动窗口。

## 3. 待注册测试行（`Tests/InspireCoreTests/main.swift`，我未改）

插在 `exit(TestRunner.run(tests))` 之前的 `tests` 数组末尾：

```swift
    // TagGroupTests（T11 标签体系）
    RegisteredTest("TagGroupTests.testCreateListRenameDeleteGroup") {
        try TagGroupTests().testCreateListRenameDeleteGroup()
    },
    RegisteredTest("TagGroupTests.testGroupIDPrefixedGWithUppercaseAlnumAndUnique") {
        try TagGroupTests().testGroupIDPrefixedGWithUppercaseAlnumAndUnique()
    },
    RegisteredTest("TagGroupTests.testAddAndRemoveTagInGroup") {
        try TagGroupTests().testAddAndRemoveTagInGroup()
    },
    RegisteredTest("TagGroupTests.testGroupsPersistAcrossServiceInstances") {
        try TagGroupTests().testGroupsPersistAcrossServiceInstances()
    },
    RegisteredTest("TagGroupTests.testCorruptTagFileThrowsWithoutClearingIt") {
        try TagGroupTests().testCorruptTagFileThrowsWithoutClearingIt()
    },
    RegisteredTest("TagGroupTests.testRenameTagCountsAffectedItemsAndIsIdempotent") {
        try TagGroupTests().testRenameTagCountsAffectedItemsAndIsIdempotent()
    },
    RegisteredTest("TagGroupTests.testMergeTagDeduplicatesAndCountsAffectedItems") {
        try TagGroupTests().testMergeTagDeduplicatesAndCountsAffectedItems()
    },
    RegisteredTest("TagGroupTests.testDeleteTagRemovesEverywhereAndIsIdempotent") {
        try TagGroupTests().testDeleteTagRemovesEverywhereAndIsIdempotent()
    },
    RegisteredTest("TagGroupTests.testUsageCountsTagsDescending") {
        try TagGroupTests().testUsageCountsTagsDescending()
    },
```

## 4. 编译 / 测试结果

- `swift build --target InspireCore` → **Build complete**，新增两个 Core 文件零 warning
  （输出里只有工具链自带的 `ld: warning: search path … not found`，改动前同样存在）。
- `swift build --target TestMain` → **Build complete**，`TagGroupTests.swift` 编译零 warning
  （能编译但未注册，所以不会进全量运行）。
- `swift build --target InspireApp` → **失败，且与本次改动无关**：
  `Sources/InspireApp/ContentViewController.swift:693` `static properties may only be declared
  on a type` + `:800` `extraneous '}'`。该文件是**其他在飞改动的半成品**（HEAD 632 行 → 工作区
  810 行，`git status` 显示 `M`），破坏点在 class 体提前闭合处，我按约束未动它。
  证据：`swiftc -typecheck TagManagerWindowController.swift AppEnvironment.swift`
  （`-swift-version 6 -target arm64-apple-macos14.0`）**零输出零报错**，说明新窗控编译干净。
  主会话修好 `ContentViewController.swift` 后重跑 `swift build --target InspireApp` 即可确认整包。
- 9 条新测试已实跑通过：用 `/tmp` 下的临时 harness（`TagGroupTests.swift` +
  `TestSupport.swift` + 一份注册表，链接 `.build/out/Products/Debug/InspireCore.o`）得到
  `9 passed, 0 failed, 9 total`。未改仓库内测试注册表，也未跑全量 `swift run TestMain`。

## 5. 验证边界 / 遗留

- 窗口的视觉与交互（布局、按钮启用态、确认弹窗文案）只做了编译与代码走查，**没有在屏幕上
  跑过**；需要实机点一遍（spec S4 的实机验收归主会话）。
- 组内标签顺序按添加序（不排序），窗口右侧表按「次数降序 + 名称升序」。
- 删除素材标签不影响索引重建路径：`index.rebuild()` 仍从 `metadata.json` 全量恢复，未新增
  事实源。
