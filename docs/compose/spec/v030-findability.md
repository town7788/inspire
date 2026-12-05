# v0.3.0：找得到（层级标签 · XMP 互操作 · 智能相册 · 语义检索）

> 状态：S1/S2/S3 已交付；S4.1 以图搜图已实现（Core+入口，模型未下载未跑真推理）；文搜图待 tokenizer｜ 前置：v0.2.2 ｜ 目标：v0.3.0
> 竞品依据见 `docs/competitive-analysis.md`。

## S1 层级标签

- `inspire/tags.json` 在现有 `groups` 之外新增 `hierarchy`：`{ "子标签": "父标签" }`，支持多层（父的父），检测环。
- `TagGroupService` 新增：`setParent(tag:parent:)`、`clearParent(tag:)`、`descendants(of:)`、`ancestors(of:)`、`expand(_:includeChildren: Bool)`。
- 筛选与搜索：选中标签时默认包含全部后代（`ItemFilter` 增加 `includeTagDescendants`，默认 true）。
- 标签管理窗：按层级缩进展示，可设/清父标签；删除标签时其子标签上移一级并记日志。
- 兼容：`metadata.json` 的 tags 仍是扁平字符串，层级只存在于库级 `tags.json`。

## S2 XMP 元数据互操作

- 新增 `XMPMetadata`（Core）：生成与解析 XMP sidecar。
  - 写入：`dc:subject`（扁平标签）、`lr:hierarchicalSubject`（层级路径）、`xmp:Rating`（星级 0–5）、`dc:description`（备注）。
  - 解析：读上述字段，缺字段忽略；不认识的字段原样保留（对齐可逆互操作原则）。
- 导出：为选中素材在**原件同目录**写 `<原名>.xmp`（原子写），不修改原件。
- 导入：读 sidecar 并合并进素材（标签取并集、星级/备注仅在目标为空时填入，冲突不覆盖并在结果里计数）。
- 入口：素材菜单「导出 XMP」「从 XMP 导入…」（主会话接线）。

## S3 智能相册

- 库级 `inspire/smartAlbums.json`：`{ "schema": 1, "albums": [{ "id", "name", "filter": ItemFilter }] }`。
- `SmartAlbumService`（Core）：`list/save(name:filter:)/rename/delete`，原子写，损坏抛错不清空。
- 侧栏新增「智能相册」分区，点击应用其筛选；筛选面板加「保存为智能相册…」。
- 与普通文件夹一样参与导航历史与状态栏计数。

## S4 语义检索（分两步）

**模型结论（2026-12-03 复查）**：找到 `onnx-community/siglip2-base-patch16-224-ONNX`——底层 `google/siglip2-base-patch16-224` 为 **Apache-2.0**，双编码器齐全（`vision_model.onnx` 355MB + `text_model.onnx` 1077MB / fp16 539MB）+ 多语言 tokenizer。视觉塔已入 `models.json`（`siglip2-vision-b16-224`，sha256 钉版）。

- **S4.1（本版交付）以图搜图**：用视觉编码器（SigLIP base, Apache-2.0）为每个素材算图像 embedding，存索引，按余弦相似度返回相似素材。
  - 索引：`index.sqlite` 新表 `embeddings(item_id TEXT PRIMARY KEY, dim INT, vector BLOB)`，可重建。
  - 模型文件加入 `models.json`（视觉编码器 ONNX），沿用现有下载器与校验缓存。
  - 入口：素材右键「找相似（视觉）」+ 检查器按钮。
- **S4.2（下一版）文搜图**：需自导出中文 CLIP 文本编码器并托管分发，单独排期。

## S5 验收
- [x] 层级标签：设父子后可搜到子标签素材；环检测生效；旧数据不变（10 条测试）
- [x] XMP：导出后 xmllint 解析通过、标签写入、原件识别不受影响；导入只并集不覆盖（10 条测试 + 实机）
- [x] 智能相册：保存/重命名/删除/持久化（6 条测试）；侧栏分区已实机确认
- [x] 以图搜图：Core（VisionEmbedder + embeddings 表 + SemanticIndex）与菜单入口完成，10 条测试；
      **真推理已验（2026-12-05）**：SigLIP2 视觉塔 371.8 MB 下载 + SHA-256 通过，单张 224² 前向
      **约 1.06 s**（CoreML EP），输出 **dim=768**；同内容改亮度相似度 0.9823 > 换内容 0.7922，证伪了
      「布局/预处理喂错也能过形状检查」的风险。真推理同时抓出两个真缺陷并已修：
      ① 该导出暴露 `last_hidden_state [1,196,768]` 与 `pooler_output [1,768]` 两个输出，
      「取第一个输出」拿到的是 patch 特征 → `OnnxSession.runShaped` 增加按名取输出，视觉塔固定取
      `pooler_output`；② 清单路径是 `onnx/vision_model.onnx`（带子目录），而接线用
      `安装目录/vision_model.onnx`，模型装好也会永远报未安装 → 新增
      `ModelBundleManager.installedFileURL(modelID:fileName:)` 按清单解析。
      冒烟入口：`INSPIRE_SMOKE=1 INSPIRE_SMOKE_VISION=1 INSPIRE_SMOKE_INSTALL=1 swift run TestMain`。
- [x] `swift run TestMain` 393 条全绿；`swift build` 零 warning

## S6 任务
- [x] T1 spec
- [x] T2 层级标签
- [x] T3 XMP 互操作
- [x] T4 智能相册
- [x] T5 视觉相似搜索（S4.1，Core+入口）
- [x] T6 接线与验收（三项）
