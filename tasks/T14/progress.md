# T14 — build/Inspire.app 实机验证（五项）

- App：`build/Inspire.app`（已在运行，主窗口 171,90 1400×900，屏幕 2x）
- 库：`~/Documents/Inspire Library`（93 项）
- 操作方式：Swift + CGEvent 自建点击/按键（osascript keystroke 送不到该 App）、`screencapture` 截图
- 数据安全：验证前后全库 `name/tags/star` 快照比对 **0 差异**；93 项数量不变；`inspire/index.sqlite` 未触碰；导出只写 `/tmp/qa-export`

## 结论总表

| # | 项目 | 结论 |
|---|------|------|
| 1 | 列表表头排序 | **部分通过**：五列表头存在且点击排序正常；但列表行内容渲染缺陷（无名称/无列值） |
| 2 | 内联重命名三键 | **通过**（Enter / Esc / 失焦三键全部符合预期） |
| 3 | 批量导出 | **通过**（原件 / PNG / JPEG 均落盘可解码；WebP 按设计明确拒绝） |
| 4 | 插件写 API 落库 | **未完成**（按上级指令中途收尾，未开始） |
| 5 | 随机排序 | **未完成**（按上级指令中途收尾，未开始） |

---

## 1. 列表表头排序 —— 部分通过

**通过部分**

- 视图 → 列表切换成功，状态栏显示「布局: 列表」。
- 表头五列齐全，顺序为：`名称` / `尺寸` / `扩展名` / `大小` / `添加日期`，与源码 `ListHeaderBar.columns` 一致。
- 点击「名称」表头三次，箭头与顺序均正确翻转：

| 操作 | 表头 | 行首项 | 证据 |
|------|------|--------|------|
| 初始 | 名称 ▲ | OPEN 雕塑海报 | `shots/t1_list_initial.png` |
| 点 1 次 | 名称 ▼ | 红瓶酒海报（顺序改变） | `shots/t1_p1_desc1.png` |
| 点 2 次 | 名称 ▲ | 回到 OPEN 雕塑海报 | `shots/t1_p2_asc.png` |
| 点 3 次 | 名称 ▼ | 与「点 1 次」逐行指纹完全一致 | 见下 |

- 逐行指纹比对（缩略图 dHash + 平均色）：
  - 第 2 次点击 vs 第 1 次点击 → **顺序不同**（排序生效）
  - 第 3 次点击 vs 第 1 次点击 → **逐行完全一致**（降序可重复、稳定）
- 点击「尺寸」列 → 表头变 `尺寸 ▼`（该列自然方向为降序），确认换列走各列自然方向。证据：`shots/t1_col_dimension.png`

**失败部分（渲染缺陷，导致列表不可用）**

列表模式下每行只画出一张缩略图 + 一个「1080×1920」尺寸角标，**没有名称文字，`尺寸/扩展名/大小/添加日期` 四列没有任何取值**，行背景为大面积纯黑/深色块。

- 证据：`shots/t1_rows_amplified2.png`（三行对比度拉伸后，除缩略图与尺寸角标外无任何文字）
- 截图：`shots/t1_list_initial.png`、`shots/t1_evidence_desc.png`
- 根因定位（只读源码，未改动）：`Sources/InspireApp/GridLayout.swift:62` 的 `.list` 分支把行高定为 64pt，但未使用独立列表 cell；`ContentViewController` 复用网格 `ItemCell`（`Sources/InspireApp/ItemCell.swift:198 configure`）——缩略图在上、标题在其下方，标题被 64pt 行高裁掉；整个 cell 拉伸到整行宽，因此第 2–5 列没有任何视图去填值。

> 结论：排序机制正确，但「列表」视图内容未实现，用户无法在列表中看到任何名称/列信息。

## 2. 内联重命名三键 —— 通过

测试对象：`M8PSTNCCMD3T9`，原名 `微信图片_20260724174342_8_2`（网格首项）。右键 → 重命名 → 内联输入框激活（`shots/rename_active.png`）。

| 键位 | 输入 | 结果（落盘 `metadata.json` 校验） | 结论 |
|------|------|--------------------------------|------|
| Enter | `qa-rename-enter` | 名称变为 `qa-rename-enter` | 提交成功 |
| Esc | `qa-esc-should-not-apply` | 名称仍为 `qa-rename-enter`（未变） | 取消成功 |
| 失焦（点另一格） | `qa-blur-commit` | 名称变为 `qa-blur-commit` | 提交成功 |

证据：`shots/t2a_enter_ok.png`、`shots/rename_esc_typed.png`、`shots/rename_blur_typed.png`

**注意（过程中的坑，非缺陷）**：第一次 Enter 提交后素材按新名重新排序，网格首项换成了别的素材，导致「失焦提交」这一枪实际打在了第二个素材 `M8PSTKRP9MKP8` 上（落盘为 `qa-blur-commit`）。两处改动均已用搜索框 `qa-` 精确定位后，逐个改回原名。

**数据恢复**：两个素材均已改回原值，最终快照 `name/tags/star` 与验证前 **0 差异**。

## 3. 批量导出 —— 通过

选中 2 项（`shots/t3_selected.png`），右键 → 批量导出… → 选格式 → 选择目录 → `/tmp/qa-export`。

| 格式 | 目录结果 | 校验 | 状态栏文案 | 结论 |
|------|----------|------|-----------|------|
| 原件 | 2 个 `.jpg` 392,922 / 503,175 B | `file`: JPEG 1080×1920 | 已导出 2 项 原件（跳过 0 项同名） | 通过 |
| PNG | 2 个 `.png` 1,968,595 / 2,829,609 B | `file` + PIL 解码 OK，1080×1920 RGB | 已导出 2 项 PNG（跳过 0 项同名） | 通过 |
| JPEG | 2 个 `.jpg` 526,594 / 669,830 B | `file`: JPEG 1080×1920（体积与原图不同 → 确认重编码而非拷贝） | 已导出 2 项 JPEG（跳过 0 项同名） | 通过 |
| WebP | **0 个文件** | 弹出「不支持 WebP 导出」 | — | 按设计拒绝 |

**WebP 错误文案（原文）**：

> 不支持 WebP 导出
> 系统 ImageIO 未注册该编码目标，无法保证输出可用。

证据：`shots/t3_webp_unsupported.png`、`shots/t3_status_original.png`、`shots/t3_status_png.png`、`shots/t3_status_jpeg.png`

WebP 拒绝后目录为空，**没有产出损坏文件**，与 `ImageExporter.isFormatSupported` 的「明确报不支持、不静默产出」一致。

## 4. 插件写 API 真实落库 —— 未完成

按上级指令在 WebP 轮次后立即收尾，本项**未开始**（未创建 `qa-write-test` 插件目录，未改 `registry.json`）。

已核实现场干净：

```
~/Library/Application Support/Inspire/plugins/
  registry.json   (40 B, 内容仍为 {"plugins":[],"schema":1})
```

全库标签快照比对 `qa-write-test` 标签**从未出现**，标签 0 差异。

## 5. 随机排序 —— 未完成

按上级指令收尾，本项**未开始**（未点 视图 → 排序:随机）。

---

## 数据安全核对（最终）

| 检查项 | 结果 |
|--------|------|
| 素材数量 | 93 → 93 |
| 名称差异 | 0 |
| 标签差异 | 0 |
| 星标差异 | 0 |
| 删除素材 | 无 |
| `inspire/index.sqlite` | 未读写 |
| `plugins/registry.json` | 未改动 |
| 导出写入范围 | 仅 `/tmp/qa-export` |

## 附带发现（超出五项，未修）

1. 列表模式内容未实现（见上，`GridLayout.swift:62` + 复用网格 cell）。
2. 单次内联重命名后网格立即按新名重排，鼠标位置上的素材会换成另一条——连续操作（如紧接再做一次重命名）容易打错目标，建议改名后保持该格位置或做短暂高亮。
3. 系统弹出的无关授权框（"Xiaomi MiMo 想访问网络卷上的文件"）会盖住检查器区域，需手动 Esc 关掉。
