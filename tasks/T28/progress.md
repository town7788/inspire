# T28 进度：v0.3.1 S4.1 以图搜图（VisionEmbedder + embeddings 表 + SemanticIndex）

## 1. 文件

| 文件 | 变更 |
| --- | --- |
| `Sources/InspireCore/VisionEmbedder.swift` | 新增：`VisionEmbedderError`、`VisionEmbedder`（SigLIP2 视觉塔，注入式 `sessionProvider`） |
| `Sources/InspireCore/SemanticIndex.swift` | 新增：`SemanticIndexError`、`SemanticSearchStatus`、`SemanticMatch`、`SimilarityResult`、`SemanticIndexProgress`、`SemanticIndex` |
| `Sources/InspireCore/IndexStore.swift` | 新增 `embeddings` 表 + `upsertEmbedding/embedding/allEmbeddings/deleteEmbedding/missingEmbeddingIDs`；`Bind` 加 `.blob`；`remove(id:)` 级联删向量 |
| `Sources/InspireCore/OnnxSession.swift` | 新增 `OnnxShapedInferring`（`runShaped` 返回值 + 输出形状）；`OnnxSession.run` 改为委托 `runShaped`（行为不变） |
| `Tests/InspireCoreTests/SemanticIndexTests.swift` | 新增 10 条测试（假 session，未注册进 `main.swift`，见 §4） |

未改动：`MainViewController.swift`、`main.swift`、`ItemContextMenu.swift`、`ContextMenuPolicy.swift`、
`Tests/InspireCoreTests/main.swift`（验证时曾临时替换注册表，已按 md5 还原，`git status` 无该文件改动）。

## 2. 表结构

```sql
CREATE TABLE IF NOT EXISTS embeddings (
    item_id TEXT PRIMARY KEY,
    dim     INTEGER NOT NULL,
    vector  BLOB    NOT NULL     -- Float32 小端，长度必须 = dim*4
);
```

- 建表走 `CREATE TABLE IF NOT EXISTS`，`IndexStore.init` 里建；不动 `items/items_fts/item_tags/item_folders`。
- 向量按位拼装（`bitPattern.littleEndian`），读取按 4 字节还原，不依赖内存对齐/端序。
- `dim` 与字节数不自洽 → `LibraryError.corrupt`（索引可 rebuild）。
- 空向量拒绝写入（否则会被当「已索引」却算不出相似度）。
- `remove(id:)` 顺带 `DELETE FROM embeddings`；`rebuild()` **不**清 embeddings（重算是模型推理，代价高）。
- 全部 SQL 走 prepared statement 参数绑定；`missingEmbeddingIDs` 用 `SELECT item_id FROM embeddings`
  取已有集合再内存差集，避免动态拼 `IN (?,?,…)`。

## 3. 向量维度获取方式

- 不硬编码 768：`OnnxSession.runShaped` 从 `ORTValue.tensorTypeAndShapeInfo().shape` 取真实输出形状，
  `VisionEmbedder.firstRow` 要求形状为 `[1, dim]`（兼容 `[dim]`），返回 `values` 并据此得到 dim；
  多行（batch > 1）或 dim 与浮点数不符 → `VisionEmbedderError.unexpectedOutputShape`。
- 写库时 `dim = vector.count`；读库时以 BLOB 字节数校验 dim。
- 相似查询只比较同维向量；维度不符（换过模型）计为 `staleDimension` 并在 `status` 里报出。

### 预处理

`LocalTaggerBackend.loadRGBA`（同一 module 保留的唯一 ImageIO 解码实现：EXIF 方向 + 长边封顶）→
`OnnxImagePreprocessor.preprocess`（双线性直接 resize 到 224×224 正方形，SigLIP 惯例不中心裁剪；
1/255 rescale + mean/std 0.5）→ NCHW `[1,3,224,224]` → 输出首行 → L2 归一化（`[Float]`，点积即余弦）。

### API 摘要

```swift
VisionEmbedder.embed(imageURL:) throws -> [Float]          // 未装 → ModelBundleError.notInstalled
                                                          // 运行时降级 → OnnxRuntimeError.runtimeUnavailable（原样抛）
VisionEmbedder(modelURL:modelID:inputSize:mean:std:sessionProvider:)   // sessionProvider 供测试注入

SemanticIndex.indexMissing(ids:store:index:embedder:limit:onProgress:) async throws -> Int
SemanticIndex.similar(to:store:index:limit:threshold:) throws -> [(id: String, score: Double)]
SemanticIndex.similarity(to:store:index:limit:threshold:) throws -> SimilarityResult  // 带 status
```

- 会话单槽缓存（按 mtime/size 戳）：同一 embedder 实例批量算图不重复建 ORT 会话。
- `indexMissing`：每素材 `Task.checkCancellation()`；单张失败（原件缺失/解码失败/模型未装）落
  `NSLog` 并计入 `failedCount`，批次继续；写库失败向上抛。返回本次写库条数。
- `similar`：目标无向量 → 抛 `SemanticIndexError.notIndexed(id:)`；无可比项 → `[]`（原因取
  `similarity().status`：`.notIndexed` / `.noMatch(staleDimension:)`）。排除自身、排除软删素材、
  按余弦降序（同分按 id 升序）。

## 4. 待注册测试行（主会话把下面整段插进 `Tests/InspireCoreTests/main.swift` 的 `tests` 数组末尾）

```swift
    // 以图搜图（v0.3.1 S4.1）
    RegisteredTest("SemanticIndexTests.testEmbedNormalizesVectorToUnitLength") {
        try SemanticIndexTests().testEmbedNormalizesVectorToUnitLength()
    },
    RegisteredTest("SemanticIndexTests.testEmbedThrowsNotInstalledWithoutModelFile") {
        try SemanticIndexTests().testEmbedThrowsNotInstalledWithoutModelFile()
    },
    RegisteredTest("SemanticIndexTests.testUpsertEmbeddingReadsBackSameVector") {
        try SemanticIndexTests().testUpsertEmbeddingReadsBackSameVector()
    },
    RegisteredTest("SemanticIndexTests.testMissingEmbeddingIDsSkipsIndexedAndDedupes") {
        try SemanticIndexTests().testMissingEmbeddingIDsSkipsIndexedAndDedupes()
    },
    RegisteredTest("SemanticIndexTests.testIndexMissingWritesOnlyMissingVectors") {
        try await SemanticIndexTests().testIndexMissingWritesOnlyMissingVectors()
    },
    RegisteredTest("SemanticIndexTests.testIndexMissingCountsItemFailureWithoutAbortingBatch") {
        try await SemanticIndexTests().testIndexMissingCountsItemFailureWithoutAbortingBatch()
    },
    RegisteredTest("SemanticIndexTests.testSimilarExcludesSelfAndSortsByScoreDescending") {
        try SemanticIndexTests().testSimilarExcludesSelfAndSortsByScoreDescending()
    },
    RegisteredTest("SemanticIndexTests.testSimilarAppliesThreshold") {
        try SemanticIndexTests().testSimilarAppliesThreshold()
    },
    RegisteredTest("SemanticIndexTests.testSimilarSkipsMismatchedDimensionVectors") {
        try SemanticIndexTests().testSimilarSkipsMismatchedDimensionVectors()
    },
    RegisteredTest("SemanticIndexTests.testSimilarReportsNotIndexedTarget") {
        try SemanticIndexTests().testSimilarReportsNotIndexedTarget()
    },
```

## 5. 编译与验证

- `swift build --target InspireApp`：Build complete，无源码 warning（残留 3 条 `ld: search path …`
  为 CommandLineTools 环境的既有 linker warning，与本任务无关）。
- `swift build --target TestMain`：通过（含新测试类型检查）。
- 新测试实跑：**10 passed / 0 failed**（临时把 10 条注册进 `main.swift` 跑单批，跑完按 md5 还原
  原文件；未跑全量 `swift run TestMain`）。
- 未下载真模型（`INSPIRE_ONNX=1` 分支未编译验证，见遗留风险）；未触碰用户库。

## 6. 遗留风险

1. **ONNX 分支未编译**：默认 `INSPIRE_ONNX_DISABLED` 下 `runShaped` 的 ORT 分支不参与类型检查；
   `info.shape`（`[NSNumber]`）用法按 `.build/checkouts/onnxruntime-spm` 头文件核对过，但需在
   `INSPIRE_ONNX=1` 环境实测一次真实 SigLIP2 推理。
2. **输入布局/预处理未用真模型验证**：SigLIP2 base patch16-224 期望 NCHW `[1,3,224,224]`、
   mean/std 0.5；若该导出的输入名/布局不同（如需 `pixel_values` 固定名），ORT 会报维度错。
   `OnnxSession` 取第一个输入名，与 tagger 同策略。
3. **精度**：向量按 Float32 存储，5 万素材 × 768 维约 150MB BLOB；`allEmbeddings()` 全量读内存打分，
   更大库（>20 万）需改成流式打分或分块。
4. **模型换代不做自动重算**：`missingEmbeddingIDs` 只看行是否存在，维度不符只在查询期被跳过并报
   `staleDimension`；触发重算需要接线层按 `dim` 差异主动 `deleteEmbedding` 再 `indexMissing`。
5. **解码复用 tagger 的 helper**：`VisionEmbedder` 调 `LocalTaggerBackend.loadRGBA`（避免第二份
   ImageIO 实现）；将来若把解码上移到 `OnnxPrepost`，需同步改这里。
6. **进度语义**：`indexMissing` 的 `totalCount` 是「本次待补算条数」（不是全部候选数），UI 文案按此对齐。
7. **接线未做**（主会话负责）：`models.json` 已登记 `siglip2-vision-b16-224`，模型路径为
   `ModelBundleManager.installationDirectory(for:).appendingPathComponent(VisionEmbedder.modelFileName)`；
   右键「找相似（视觉）」需先 `indexMissing` 再 `similar`，`notIndexed` 提示用户建索引。
8. `models.json` 工作区里已有他人改动（本任务未触碰）。
