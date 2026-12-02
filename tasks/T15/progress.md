# T15 — 列表模式真行视图（五列有值）

## 改动文件

| 文件 | 性质 | 内容 |
|------|------|------|
| `Sources/InspireApp/ListRowView.swift` | **新增** | `ListColumns` 列定义/尺寸常量、`ItemCellHosting` 协议、`ListRowView` 列表行 |
| `Sources/InspireApp/ContentViewController.swift` | 修改 | 数据源按布局分支、缩略图/悬停/外观改走 `ItemCellHosting`、表头列宽改用共用常量 |
| `Sources/InspireApp/GridLayout.swift` | 修改 | 列表行高与左右留白改取 `ListColumns` |

未触碰 `ItemCell.swift` / `MainViewController.swift` / `main.swift` / 测试注册表；未恢复 `ItemListCellView`。

## 列宽常量位置（唯一一份）

`Sources/InspireApp/ListRowView.swift` 的 `enum ListColumns`：

```
horizontalInset = 12      // 内容区左右留白（行 frame 左缘 = 表头内容左缘）
thumbnailSize   = 48      // 48×48 缩略图
columnGap       = 8       // 缩略图↔名称
nameColumnLeading = 12 + 48 + 8 = 68   // 名称文本起点，表头「名称」缩进到同一条线
columns: 名称(flex) / 尺寸 100 / 扩展名 90 / 大小 80 / 添加日期 140
```

- 表头 `ListHeaderBar` 直接 `private static let columns = ListColumns.all`；名称列改为「吃掉剩余宽度」（hugging/压缩阻力降到 1，末列 trailing 由 `lessThanOrEqual` 改成 `equalTo`），否则各列会随标题长度（含 ▲/▼ 箭头）漂移，永远对不齐行。
- 行视图用同一批宽度建约束；行 frame 由 `ContentGridLayout` 用 `horizontalInset` 摆位，故行内不再加左右留白。
- 添加日期实测 130pt 时中文日期「2026年7月24日 17:48」顶到列尾，放宽到 140pt 留余量。

## 行高取值与理由

`ListColumns.rowHeight = 56`：48pt 缩略图 + 上下各 4pt。布局层再减 `rowGap = 2` 作为行缝，内容区 54pt，缩略图垂直居中后上下各余 3pt——能完整显示一行且不显空。原 64pt 是为网格单元（缩略图 + 名称 + 星级）留的，换成单行内容后偏高，故下调。

## 行为保持

- 选中：`isSelected` 驱动整行高亮，色值与网格同源（`GridAppearance.selectionColor` + `selectionFillAlpha`），边框 1pt 同色。
- 双击打开 / 右键菜单 / 拖拽 / 悬停预览：全部在 collection view 层，未改判定入口；缩略图与悬停改由 `ItemCellHosting` 统一（网格 `ItemCell` 通过 extension 满足，无第二套逻辑）。
- 列表行接触发内联重命名。**已知限制**：列表模式下右键「重命名」（`beginInlineRename`）按设计早退、无弹窗替代，需后续补一个入口。

## 编译

- `swift build --target InspireApp` → `Build complete`，Swift 编译器 0 warning（仅剩 `Package.swift` 里 SDK 搜索路径的 ld warning，全 target 共有，非本次引入）。
- `swift build`（全 target，含 TestMain）通过。

## 实机验收（已做）

Debug 二进制装进临时 bundle、`HOME` 指向临时目录（库为 `~/Documents/Inspire Library` 的 42MB 副本），真实桌面实例未受影响：

1. 列表模式渲染出 48pt 缩略图 + 名称 + `1080×1920` + `JPG` + `393 KB` + `2026年7月24日 17:48`，五列全部有值，与表头逐列对齐（截图 `shots/t15_list_rows.png`）。
2. 93 项滚动流畅，缩略图正常解码。
3. **首轮实机就抓到一个编译期看不出的缺陷**：`ListRowView` 漏写 `ItemCellHosting` 一致性 → 数据源 `as?` 失配，返回未配置的空白行（表头在、行全空）。补上一致性后恢复正常。合成点击（CGEvent）在该进程无辅助功能授权，选中态/双击/右键未能在实机上点验。

## 待人工点验

1. 切到列表 → 点一行：应出现与网格一致的蓝色选中底 + 1pt 蓝边，检查器显示该素材。
2. 同一行双击 → 打开详情窗；右键 → 菜单齐全（重命名在列表模式暂为 no-op，见上）。
3. 拖动行到侧栏文件夹 → 归属生效（载荷未改，预期正常）。
4. 悬停 350ms → 右侧放大预览；移出即隐。
5. 点表头五列各一次 → 排序方向与箭头正确，行内容随之重排（`尺寸`/`大小`/`添加日期` 列排序值必须与列显示值一致）。
6. 窗口拉窄到 ~700pt → 名称列截断、四列数值仍与表头对齐、无约束告警（Console 搜 "Unable to simultaneously satisfy"）。
7. 切回网格/瀑布流 → 仍是缩略图格，无空白或错位（注册标识按布局分支）。
