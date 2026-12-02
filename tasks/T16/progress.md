# T16 实机验证：插件写 API 落库 + 随机排序

日期：2026-12-02 ｜ 环境：build/Inspire.app（0.1.0），macOS，屏幕 2560×1410@2x
方式：不改源码；用自写 CGEvent/AX 工具（/tmp/qa）驱动 UI；数据校验读 `metadata.json`。
素材库：`~/Documents/Inspire Library`（93 项）。测试素材：`M8PSTKER59N8R`
（`微信图片_20260724174345_10_2`，基线 14 个标签）。

## 结论一：插件写 API 真实落库 —— 通过

插件 `qa-write-test`（schema 1 / type window / permissions library.read + library.write）
手工登记进 `plugins/registry.json` 后重启 App，插件中心正常列出并可按 manifest 权限打开，
窗口型宿主 `插件 — QA Write` 打开成功。

- 读：页面 `inspire.item.getSelected()` 返回 1 项，id 与主窗口选中素材一致
  （`M8PSTKER59N8R`），标签列表与右栏 chips 一致 → `evidence/03_plugin_selected.png`
- 写：点「加标签」→ `addTags` 返回 `1`（变更条目数）→ `evidence/06_plugin_addtag_done.png`
  - 磁盘：`M8PSTKER59N8R.info/metadata.json` 的 `tags` 由 14 项变 15 项，末尾为
    `qa-write-test` → 写穿透到事实源，非仅内存
  - 界面：主窗口右栏标签 chips 出现 `qa-write-test`
    → `evidence/07_main_chip_added.png`、`evidence/08_main_chip_added_visible.png`
- 撤销写：点「移除标签」→ `removeTags` 返回 `1` → `evidence/09_plugin_removetag.png`
  - 磁盘：`tags` 回到基线 14 项，顺序与基线完全一致
  - 界面：chip 消失 → `evidence/10_main_chip_removed.png`
- 清理后复核（重启 App）：`tags` 14 项、无 `qa-write-test`；右栏 14 个 chips 与基线一致
  → `evidence/14_final_tags_clean.png`；插件中心回到「还没有装插件」
  → `evidence/15_plugin_center_empty.png`

`metadata.json` 与基线逐字段 diff：仅 `modificationTime` 变化（写库必然刷新），
`tags` / `star` / `annotation` / `folders` 全部原值。

## 结论二：随机排序 —— 通过

- 进入「排序: 随机」后顺序与「名称」序完全不同，状态栏显示「排序: 随机」
  → `evidence/11_sort_random_A.png`
- 同一视图连续两次取样：顺序完全相同（前 12 项逐项一致），截图逐字节相同
  → `evidence/12_sort_random_A_again.png`（与 11 的 sha 一致）
- 切到「排序: 日期」再切回「排序: 随机」：前 12 项与第一次随机序 0/12 位置相同
  （即整体重洗）→ `evidence/13_sort_random_B.png`
- 顺序原始记录：`evidence/order_random_A.txt`、`order_random_B.txt`、`order_date.txt`

结论：随机序「同视图稳定、重进/换视图重洗」的行为符合 ContentViewController 的
`ensureRandomRanks`（`randomNeedsReshuffle` 标志）设计，无抖动。

## 数据安全

- 测试标签已移除，磁盘与 UI 双向核对；素材、星标、注释、文件夹均未改。
- 插件目录已删除；`registry.json` 由 `/tmp/qa/backup/registry.json.bak` 原样恢复
  （md5 `276b91b226e2eb2d19ddabdd6c8440eb`，恢复后一致）。
- 未手工读写 `inspire/index.sqlite`：索引变化来自 App 自身写库链路。
- 只写 `/tmp`、插件目录与 `tasks/T16/`。

## 遗留观察（未修，超出本次范围）

1. 重启后首次进入「列表」布局时内容区整片空白（有行无文字无缩略图），切一次布局
   即恢复正常渲染，属刷新时机问题，值得单独记一条。
2. `插件中心` 窗口在 AX 里不出现于 `AXWindows`（窗口存在、CGWindowList 可见），
   只能坐标点击；插件宿主窗口则正常暴露 AX。

## 复现用的工具（/tmp 下，不入库）

`/tmp/qa/cgui`（CGEvent 点击/按键/滚动）、`/tmp/qa/axqt`（AX 树、按内容定位并
press/click、滚动、窗口枚举与移窗）、`/tmp/qa/wins`（CGWindowList 取窗口框）。
要点：窗口非 key 时第一次点击只用于激活；坐标以 CGWindowList 的 frame 为准；
WKWebView 内按钮要用截图量出来的像素矩形反推点坐标。
