# T21 进度：模型校验结果缓存（启动不再重算 395MB SHA-256）

## 1. 文件清单

| 文件 | 改动 |
| --- | --- |
| `Sources/InspireCore/ModelBundleManager.swift` | 新增 `VerifyFileStamp` / `VerifyCacheRecord` / `VerifyCacheFile`（缓存格式）、`verifyCacheURL`、`verify(installation:)` 指纹命中短路、`invalidateVerifyCache(modelID:)`、`loadVerifyCache` / `writeVerifyCache` / `pinSignature` / `observe` / `computeStatus`；`HashMismatch`、`SizeMismatch` 加 `Codable`（仅为落缓存） |
| `Tests/InspireCoreTests/ModelVerifyCacheTests.swift` | 新增 8 条测试（见第 5 节） |
| `tasks/T21/progress.md` | 本文件 |

未改：`LocalTaggerBackend.swift`、`AppEnvironment.swift`、`MainViewController.swift`、`main.swift`、`Tests/InspireCoreTests/main.swift`、其他 Core 文件。`verify` 变快后 `inspectInstalled` 的主线程开销自然消失，`AppEnvironment` 无需改动。

## 2. 缓存文件格式

路径：`<installRoot>/.verify-cache.json`（默认 `~/Library/Application Support/Inspire/models/.verify-cache.json`）。放在**安装根目录**而非安装目录内：`commit()` 是整目录 rename，缓存留在根目录才不会被换掉。

写入走 `.atomic` + `prettyPrinted + sortedKeys`（可 diff、可归档）。真实产物：

```json
{
  "entries" : {
    "m1" : {
      "files" : [
        {
          "mtime" : 1796151910,
          "path" : "model.onnx",
          "size" : 3
        }
      ],
      "pin" : "808d4e4b767f0376e0270ed032a7c7878440909e77898583c8cf74a682ce4648",
      "status" : "ok"
    }
  },
  "version" : 1
}
```

- `files[]` = 清单里每个文件的 stat 指纹：`path` + `size` + 秒级 `mtime`（`Int(timeIntervalSince1970)`）。`size/mtime = -1` 是**缺失哨兵**（路径越界 / 文件不存在 / 读不出）。
- `pin` = 清单钉版签名 `sha256("path|sha256|size" 按清单顺序换行拼接)`。models.json 换版本（sha256/尺寸变）时，即使文件 stat 一字不变也必须重算，否则会把旧结论当新版本结论用。
- `status` = `ok` / `notInstalled` / `hashMismatch` / `sizeMismatch`；失败明细落 `missing` / `hashMismatches` / `sizeMismatches`（nil 省略），命中时原样还原成 `ModelVerifyStatus`，结论与真实校验完全一致（含缺哪些文件、哪个文件哈希不符）。
- `version` 与本模块 `VerifyCacheFile.currentVersion` 不符 → 当无缓存（升级格式不改语义）。

## 3. 失效条件（任一成立即走真实哈希并回写）

1. 条目不存在 / `version` 不符 / JSON 解不出。
2. 清单条目 `pin` 变了（换模型版本、改 pinned sha256 或 size）。
3. 任一文件指纹变了：`size`、秒级 `mtime`，或存在性（缺失 ↔ 存在）。
4. 显式 `invalidateVerifyCache(modelID:)`。
5. 缓存文件读失败 / 缓存位被占（如被同名目录占用）→ 当无缓存，**结论仍由真实哈希给出**。

降级语义（红线）：缓存读不出、写不进、JSON 损坏，一律只 `NSLog` 并退回全量哈希；**缓存问题永不改变 verify 结论**，尤其不会把已装模型误判成未安装。写失败（只读卷、无权限）不影响启动，只是每次照旧算哈希。

哈希读失败从原来的 `try?` 静默变成 `NSLog` + 按缺失处理，不吞掉失败。

## 4. 实测耗时对比（临时库 + 合成 395MB 文件，`/tmp`，未碰真实模型）

`verify(modelID:)` 单次耗时（Debug `-Onone` 构建，冷 = 无缓存，热 = 指纹命中）：

| 路径 | 耗时 |
| --- | --- |
| 冷（算 395MB SHA-256 + 写缓存） | **167.2 ms** |
| 热（命中缓存，只 stat 3 个文件 + 读 1 个小 JSON） | **0.18 ms**（5 次均值） |
| 提速 | **约 930×** |

注意边界：这是 page cache 已热（刚写完文件）的读数。真实启动读的是磁盘上的 395MB，冷读会更慢（SSD 上约 0.3–1 s，外置/网络卷可能数秒）。**结论：本次改动消掉的是「每次启动重复哈希 395MB」这一项，量级在 0.2–数秒，不是 15–30 s 的全部**；若启动仍慢，剩余成本在 `openLibrary` 的别处（`reloadLibraryData` 全量读 metadata、sqlite、缩略图），需另行 profile——不在本任务边界内。

## 5. 待注册测试行（`Tests/InspireCoreTests/main.swift` 未改，接线时粘贴到 `ModelBundleManagerTests` 的注册块后）

```swift
    // ModelVerifyCacheTests（T21 verify 校验缓存）
    RegisteredTest("ModelVerifyCacheTests.testFirstVerifyWritesCacheEntry") {
        try ModelVerifyCacheTests().testFirstVerifyWritesCacheEntry()
    },
    RegisteredTest("ModelVerifyCacheTests.testSecondVerifyHitsCacheWithoutHashing") {
        try ModelVerifyCacheTests().testSecondVerifyHitsCacheWithoutHashing()
    },
    RegisteredTest("ModelVerifyCacheTests.testVerifyRecomputesAfterMtimeChange") {
        try ModelVerifyCacheTests().testVerifyRecomputesAfterMtimeChange()
    },
    RegisteredTest("ModelVerifyCacheTests.testCorruptCacheFileFallsBackToRealHash") {
        try ModelVerifyCacheTests().testCorruptCacheFileFallsBackToRealHash()
    },
    RegisteredTest("ModelVerifyCacheTests.testUnwritableCacheDoesNotBlockVerify") {
        try ModelVerifyCacheTests().testUnwritableCacheDoesNotBlockVerify()
    },
    RegisteredTest("ModelVerifyCacheTests.testInvalidateCacheEntryForcesRehash") {
        try ModelVerifyCacheTests().testInvalidateCacheEntryForcesRehash()
    },
    RegisteredTest("ModelVerifyCacheTests.testDeletedInstallInvalidatesCachedOk") {
        try ModelVerifyCacheTests().testDeletedInstallInvalidatesCachedOk()
    },
    RegisteredTest("ModelVerifyCacheTests.testManifestPinChangeInvalidatesCache") {
        try ModelVerifyCacheTests().testManifestPinChangeInvalidatesCache()
    },
```

覆盖（每条一个行为）：

1. `testFirstVerifyWritesCacheEntry` — 首次 verify（无缓存）算哈希并写缓存，条目字段齐全（status=ok、path/size、pin 非空）。
2. `testSecondVerifyHitsCacheWithoutHashing` — 同尺寸改写内容 + 还原 mtime 后仍报 `ok`（证明没有重算哈希）。
3. `testVerifyRecomputesAfterMtimeChange` — mtime 推后 5 s 即失效，报 `hashMismatch` 且回写 `hashMismatch`。
4. `testCorruptCacheFileFallsBackToRealHash` — 缓存写坏成非 JSON，verify 仍 `ok`（不会误判未安装），并重写好缓存。
5. `testUnwritableCacheDoesNotBlockVerify` — 缓存位被同名目录占住（读写都失败）时结论仍 `ok`。
6. `testInvalidateCacheEntryForcesRehash` — `invalidateVerifyCache(modelID:)` 清掉条目后强制重算（坏内容被抓出）。
7. `testDeletedInstallInvalidatesCachedOk` — 缓存 ok 后删掉安装目录 → `notInstalled(["model.onnx"])`，不被旧结论掩盖。
8. `testManifestPinChangeInvalidatesCache` — 字节不变、清单换 pinned sha256 → 失效并报 `hashMismatch`。

探针手法：测试里不注入计时器/哈希计数，改成「同尺寸改写内容 + 还原秒级 mtime」——命中缓存则结论不变，真重算必然变 `hashMismatch`，比计时更确定。

## 6. 编译与测试结果

- `swift build`：**Build complete**，零源码 warning（仅 `ld: warning: search path ... not found` 的历史链接器提示，`Package.swift` 既有）。
- 未跑全量 `swift run TestMain`（红线：不跑全量）。为验证新增/相关用例，用临时探针二进制把 `ModelVerifyCacheTests.swift`（8 条）+ `ModelBundleManagerTests.swift`（7 条，含 `models.json` 真实清单解析）一起编译执行：**15 passed, 0 failed**。
- 真实模型目录 `~/Library/Application Support/Inspire` 全程未读写（探针全部在 `/tmp` 临时库）。

## 7. 越界未做 / 待接线（需改本任务禁改文件，故只记录）

1. **下载/删除后的显式失效未接线**：`download` / `commit` 在 `Sources/InspireCore/ModelDownloader.swift`（本任务禁改）。`commit()` 成功后加一行 `invalidateVerifyCache(modelID: entry.id)` 即可。**当前不接线也不会用到错结论**：commit 把新目录 rename 到位后文件 size/mtime 指纹必变，缓存自然失效；显式调用只是不依赖秒级 mtime 粒度的兜底。
2. **「校验」按钮语义变化**：`AISettingsPanelController.statusText` / `verifyTapped`（`Sources/InspireApp/AISettingsPanelController.swift:260`、`:335`）走同一个 `verify(modelID:)`，现在指纹未变时返回缓存结论、不重算哈希。若要保证「手动校验=强制重算」，需在 `verify` 加 `force: Bool = false` 并在该按钮路径传 `true`——两处都在边界外，未做。
3. **秒级 mtime 的固有盲区**：同一秒内改写且长度不变的内容不会被发现（与 `git` stat cache 同源）。要更强可加子秒 mtime 或 inode，代价是缓存命中率下降（如 `cp -p` 类拷贝）。当前按 spec 口径保秒级。
4. `ModelBundleManager.verifyCacheURL` 为 internal（`@testable` 可读，不进公开 API）。
