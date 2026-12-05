# iPadOS 优先：以相册为源的「映射式」素材库

> 结论：**可行，而且比文件夹库更贴合「不复制原件」这个诉求。**
> 但要先纠正一个前提：**相册里没有「文件原地址」**。Photos 资产是受管对象，拿不到 POSIX 路径。等价物是
> `PHAsset` 标识：设备内用 `localIdentifier`，跨设备/跨重装用 `PHCloudIdentifier`。
> 另一个决定性事实：**iOS/iPadOS 27 起，PhotoKit 开放了 keywords / rating / caption 的读写**——标签、星级、备注都能真正写回相册。
> 这篇与 `ios-ipados-feasibility.md` 的关系：那份文档假设移动端也用「文件夹库」；本文把**源模型换成相册**，分期顺序相应调整。

## 一、已核实的能力边界

| 能力 | API | 版本 | 用途 |
|---|---|---|---|
| 读标签 | `PHAssetExtendedMetadata.keywords: [String]` | **iOS 27+** | 标签回读 |
| 写标签 | `PHAssetChangeRequest.addKeyword(_:)` / `removeKeyword(_:)` | **iOS 27+** | 标签写回相册 |
| 星级 | `PHAsset.rating` / `PHAssetChangeRequest.rating`（`unset` + 1–5） | **iOS 27+** | 与现有 0–5 星 1:1 |
| 备注 | `PHAssetChangeRequest.caption` / `PHAssetExtendedMetadata.caption` | **iOS 27+** | 备注写回 |
| 收藏 | `PHAsset.isFavorite` | iOS 8+ | 只能表达「是/否」，不能替代 0–5 星 |
| 相簿 | `PHAssetCollectionChangeRequest` | iOS 8+ | 文件夹/相册映射 |
| 按关键词查询 | **不存在** | — | PhotoKit 明确不提供（WWDC26 lab 确认）→ 必须自建索引 |
| 原图字节（不落盘复制） | `PHAssetResourceManager.requestData(for:options:dataReceivedHandler:)` | iOS 9+ | 流式读、可算哈希、可导出 |
| 缩略图 | `PHCachingImageManager.requestImage(for:targetSize:...)` | iOS 8+ | 网格主力，系统级缓存 |
| 跨设备标识 | `cloudIdentifierMappings(forLocalIdentifiers:)` / `localIdentifierMappings(for:)` | iOS 15+ | 换机、重装、多设备 |

两条容易踩的语义：

1. **`localIdentifier` 不是永久标识。** 它是「设备 + 该库」内有效；社区有系统大版本升级后全部失效的实测报告。跨设备/跨重装必须用 `PHCloudIdentifier`，且映射是**昂贵操作**，只应在加载与保存两个时点批量做（WWDC21-10046）。
2. **limited 模式是真限制。** iOS 14+ 用户可只授权部分照片；此时只能操作被选中的资产，且**不能创建或获取用户相簿**。产品必须能在 limited 下工作，不能假设全库。

## 二、架构：库 = 源 + 映射 + 派生

现有 macOS 版的「库」是一个目录（`metadata.json` + `images/<id>.info` + `inspire.json`）。相册源没有目录，所以要把库抽象成三层：

| 层 | 相册源（iPad） | 文件夹源（macOS，现状） |
|---|---|---|
| 源 | Photos 库（只读，系统管理） | 用户选的目录（只读原件） |
| 映射 | `localIdentifier` + `PHCloudIdentifier` + 元数据快照 | `sha256` + 相对路径 |
| 派生 | 缩略图、主色、dHash、embedding（全部落在 App 容器） | 同左 |

```mermaid
graph TD
    Photos["Photos 库（系统管理，只读）"]
    Index["映射索引 SQLite（可重建）<br/>cloudID / localID / keywords 快照 / rating / 派生"]
    Derived["派生数据（App 容器）<br/>缩略图 · 主色 · dHash · embedding"]
    App["iPad App<br/>网格 / 检查器 / 筛选"]
    Write["写回通道<br/>performChanges：keywords · rating · caption · 相簿"]

    Photos -->|"枚举 + 增量变更通知"| Index
    Photos -->|"PHCachingImageManager"| Derived
    Index --> App
    Derived --> App
    App --> Write
    Write -->|"变更落回相册"| Photos
```

**这套结构反而让现有的核心红线更成立**：用户写的标签/星级/备注都在相册里，我方 SQLite 真的只是缓存——「索引可随时全量重建」这条不变量第一次在移动端也成立。

## 三、关键设计决策

### 3.1 元数据归属：写回相册，而不是存在 App 里

- iOS 27+：标签 → `keywords`，星级 → `rating`，备注 → `caption`。App 卸载重装后数据仍在（重新枚举即可恢复）。
- iOS 27 以下：只有 `isFavorite`（二元）+ 相簿可写。标签无处安放 → 必须存在我方存储并自己做 iCloud 同步，价值大幅缩水。
  **这就是「最低系统」的核心取舍**，见第六节。
- 层级标签没有相册对应物：写回时必须**扁平化成完整路径字符串**（`字体/衬线`），本地索引里保留层级关系；从相册回读时按 `/` 还原。

### 3.2 标识策略：双列存储

映射表两列都存：`cloud_id`（`PHCloudIdentifier.stringValue`，作为长期主键）+ `local_id`（当前设备解析结果，交互时用）。

- 启动/切前台：批量做 cloud → local 映射，失败项标「本设备不可用」（`Identifier Not Found`）或「多重匹配」（`Multiple Identifiers Found`，需让用户选）。
- 保存点：local → cloud 回写，保证新资产也有云标识。
- 映射成本高，必须批量 + 缓存，禁止逐条互转。

### 3.3 去重：从「SHA-256 锚定」降级为「软指纹 + 可选深校验」

现有红线是「每个素材必算 SHA-256」。相册源做不到无痛照搬：

- 拿 `PHAssetResource.originalFilename`、`PHAsset.pixelWidth/pixelHeight`、`creationDate` 组成软指纹，成本近乎为零。
- 文件大小不是公开属性，不能依赖。
- 需要对某批资产做真哈希时，用 `PHAssetResourceManager.requestData` 流式读、边读边算，不落盘复制；但 iCloud-only 资产会触发下载，必须设 `isNetworkAccessAllowed` 并给用户进度。
- **建议**：默认软指纹去重；「深度校验」作为显式动作（充电/仅在本地资产），结果记入索引。

### 3.4 缩略图与滚动

- 用 `PHCachingImageManager`：按网格列宽 × 屏幕 scale 算 `targetSize`，配合 `PHImageRequestOptions.deliveryMode = .fastFormat` 与 `isNetworkAccessAllowed = false`（滚动时绝不触发 iCloud 下载）。
- 派生缩略图落 `Caches/`（系统可清），原尺寸预览按需请求。
- 现有 `ThumbnailScheduler`（并发上限 2、滚动路径零同步 IO）的策略直接沿用，只是把 IO 换成 PhotoKit 异步请求。

### 3.5 语义替换

| macOS 概念 | 相册源的对应 |
|---|---|
| 导入（复制文件） | **注册映射**（不复制），外加可选「从文件/相册添加」 |
| 文件夹 | 相簿映射（可选）或仅我方索引的分组 |
| 回收站 → 彻底删除 | 「从库移除映射」；**不删相册资产**。真要删需 `PHAssetChangeRequest.deleteAssets`，必须二次确认并说明会影响相册 |
| 打开原件（`NSWorkspace`） | 分享面板 / 导出（`PHAssetResourceManager.writeData`） |
| XMP sidecar | 不适用；导出时由 PhotoKit 把 keywords 写进 IPTC/XMP |

### 3.6 双向同步与冲突

- 订阅 `PHPhotoLibraryChangeObserver`：用户在「照片」App 里改标签/星级，我方索引按 `PHChange` 增量更新。
- 写回用 diff：关键词是集合，只 add/remove 差量；批量打标时把同一批 `performChanges` 合并提交，避免每张一次事务（4 s/张的推理速度下，这层合并是必须的）。
- 冲突原则：**相册为准**。我方索引永远是相册的投影，不做反向覆盖。

### 3.7 权限与退化路径

- 请求 `.readWrite`（写回 keywords/rating 需要）；`NSPhotoLibraryUsageDescription` 写清「读取与整理你的照片标签、评分与备注」。
- limited 模式：功能全可用但不完整，UI 要显示「当前仅访问 N 张」并提供「管理可访问照片」入口；相簿映射在此模式下必须隐藏。
- 未授权：不崩、不空屏，给引导页 + 「打开设置」。

## 四、与现有 Core 的映射

**可直接复用（约 78%）**：`OrganizeService`、`TaggingService`（续跑语义照用）、`SearchService`（换索引来源）、`PaletteExtractor`、`PerceptualHash`、`SemanticIndex`、`XMPMetadata`、`Models`、`Pinyin`、`AtomicFileCopy`、`ThumbnailScheduler`。

**需要改写**：

| 现有组件 | 改法 |
|---|---|
| `LibraryStore`（目录即库） | 增加 `AssetSource` 描述符，库 = 源 + 索引路径 |
| `Importer`（复制 + 哈希） | 拆成「注册相册资产」与「复制文件导入」两条实现 |
| `Thumbnailer` / 缩略图管线 | 改 `PHCachingImageManager` |
| `Integrity`（SHA 巡检） | 改为软指纹巡检 + 可选深校验 |
| `LibraryVolume`（statfs/`/Volumes`） | 相册源不需要，删或仅文件夹源保留 |
| 回收站 / 彻底删除 | 改为「移除映射」，删除相册资产需显式确认 |
| `IndexStore` | 增列：`cloud_id`、`local_id`、`rating`、`caption`；补 WAL + busy_timeout |

**新增**：`PhotoSourceKit`（授权、枚举、增量变更、标识映射、写回、批处理合并）。

## 五、分期（iPad 优先）

### M0 · 验证（3–5 人日，先做完再决定投入）

| 验证项 | 通过标准 | 失败退路 |
|---|---|---|
| 5 万张相册枚举 + 增量同步 | 首次建索引可接受（给实测秒数），增量 < 1 s | 分页/后台建索引 |
| keywords / rating / caption 写回 | 写入后「照片」App 可见，导出带 IPTC 标签 | 退回「本地存标签 + 手动导出」 |
| 云标识映射 | 重装 App 后能全量重链，失败率可统计 | 软指纹重匹配 + 用户确认 |
| 滚动性能 | 1 万张 60fps，内存峰值 < 800 MB | 降 targetSize / 减小预取 |
| iCloud-only 资产体验 | 缩略图不触发下载；打开详情有下载进度 | 明确标记「需下载」 |
| limited 模式 | 全流程可用且有清晰提示 | 首版仅支持完全授权 + 提示 |
| ORT 真跑一次 | 单张出标签，记录耗时/内存 | AI 延后 |

### 后续

| 期 | 内容 | 人日 |
|---|---|---|
| M1 | 相册只读浏览：三栏、网格、检查器、FTS5 搜索、筛选 | 6–10 |
| M2 | 元数据写回 + 双向同步：标签 / 星级 / 备注 | 5–8 |
| M3 | 相簿映射、智能相册、批量操作、导出 | 8–12 |
| M4 | AI：ORT + CoreML EP、按需打标、充电批处理、以图搜图 | 6–10 |
| M5 | 文件来源（Files/外部盘 bookmark），与 macOS 库格式互通 | 8–10 |

到「相册浏览 + 标签星级可写回」约 **14–23 人日**，这条线已经是可用的产品了。

## 六、需要拍板的三件事

1. **最低 iPadOS 版本**
   - **27+**：标签/星级/备注可写回相册，产品价值完整，但设备覆盖收窄。
   - **17/18**：覆盖面大，元数据只能存在 App 内（`isFavorite` 顶多当「精选」用），等于把「不复制」换成了「元数据也锁在我这儿」。
   建议：**27 为基线**，低于 27 的设备不发布；用老系统换来的覆盖面，换不到这个产品的核心价值。
2. **标签体系**
   - Photos 的 keywords 是扁平集合，没有层级、没有顺序。
   - 建议：写回时扁平化为完整路径（`字体/衬线`），本地索引保留层级与分组；回读时按 `/` 还原层级。这样相册里能看懂、App 里仍是树。
3. **iPhone**：相册源 + 元数据写回在 iPhone 上同样成立，但三栏布局不适合。建议首发只做 iPad（含 iPad mini），iPhone 端只做「浏览 + 打星 + 标签」的轻量版，后续再定。

## 七、风险登记

| 风险 | 影响 | 缓解 |
|---|---|---|
| iOS 27 门槛 | 覆盖设备少 | 明确系统要求；不做「先上老系统再补」，避免两套元数据模型 |
| `localIdentifier` 失效（系统升级/重装/换机） | 映射断裂 | 云标识为主键 + 软指纹重匹配 + 一键「修复库」 |
| 关键词无查询 API | 无法依赖相册搜索 | 自建 FTS5 索引（与现状一致，非新增风险） |
| 批量写回触发大量 `performChanges` | 慢、可能失败 | 合并事务 + 失败重试队列 + 写回进度 |
| 用户在「照片」里手改元数据 | 索引漂移 | `PHPhotoLibraryChangeObserver` 增量同步，相册为准 |
| iCloud 优化存储（原图不在本地） | 导出/深校验要等下载 | 显式「需下载」标记 + 进度 + 可取消 |
| 审核 | 相册权限 + 插件体系 | 权限说明写清用途；插件按上一份文档收敛为本地安装 |
| 与 macOS 版库格式分叉 | 两端不能互开库 | 用 source descriptor 区分来源，派生数据与元数据模型共享 |

## 八、这个方向的产品意义

相册源其实比文件夹库更「无侵入」：不复制、不改原件，标签/星级/备注直接留在用户自己的相册里，甚至能在「照片」App 和导出文件中看到。这正好是 macOS 文件夹库做不到的事，两端定位因此不冲突：

- **iPad**：你相册里的素材，秒级可筛、可打标、可找相似。
- **macOS**：你磁盘上的素材库，原件只读 + SHA 锚定 + 插件扩展。

两条线共享 `InspireCore`，不共享库格式。

## 九、AI 打标与在线 API 在 iOS 上怎么落地

三条路线并存，顺序不同。结论：**v1 用系统自带能力打底，云端自定义 API 做主力的「高质量选项」，ONNX 降级为可选专业模式。**

### 9.1 路线一：Vision 系统能力（v1 建议，零下载）

| 能力 | API | 版本 | 替代掉 |
|---|---|---|---|
| 多标签分类 | `ClassifyImageRequest`（1300+ 类，多标签，带 precision/recall 过滤） | iOS 18+ | 395 MB 的 WD14 tagger |
| 图像特征向量 | `GenerateImageFeaturePrintRequest` + `computeDistance` | iOS 13+ / 新 API 18+ | 372 MB 的 SigLIP2 视觉塔 |
| 文字识别 | `RecognizeTextRequest` / Foundation Models 的 `OCRTool` | iOS 13+ | 31 MB 的 PP-OCR |

优势：系统自带、无需下载、无内存压力、毫秒级、离线、隐私零外发。
代价（必须写进产品预期）：分类标签是英文 taxonomy，质量不如专用 tagger，没有「图中字体 / 设计风格 / 节日」这类设计师语义——需要自建「英文标签 → 中文设计词」映射表，并用云端 API 补足语义维度。

### 9.2 路线二：云端自定义 API + 用户自备 Key（v1 保留）

现有 `MimoBackend` 是纯 `URLSession` + `SecItemKeychainStore`，iOS 可直接复用。四个 iOS 特有约束：

1. **ATS 强制 HTTPS**。用户填 `http://` 的内网端点会被系统拦截；要么强制 https，要么配 `NSExceptionDomains`（不能通配 IP，审核会问用途）。
2. **Key 的 accessible 属性**。锁屏后台跑批时读不到 key——必须显式设 `kSecAttrAccessibleAfterFirstUnlock`，否则后台任务里全失败。
3. **Keychain 不随 App 删除清除**（iOS 行为）。「清除我的数据」必须显式 `SecItemDelete`，否则用户以为删干净了其实没有。
4. **上传照片需显式同意**。默认本地优先；一旦走云端，必须在设置里单独开关并写清「该图片将发送至你填写的第三方服务」。

顺带必须修的既存缺陷：`ModelDownloader.swift:137`、`PluginRemoteInstaller.swift:192`、`MimoBackend.swift` 里的
`#available(macOS 12.0, *)` 在 iOS 上语义错误（`*` 恒真）——平台门必须改成 `#if os(macOS)` 或能力探测，否则 iOS 上功能会误判。

### 9.3 路线三：ONNX 本地模型（保留现有资产，作为专业模式）

技术可行：`onnxruntime-objc` 官方镜像声明 `.iOS(.v15)`，CoreML EP 可用，模型文件属「数据」不属「代码」，审核无 2.5.2 问题。但代价是硬的：

| 项 | 数值 | 影响 |
|---|---|---|
| 模型下载总量 | ≈ 798 MB | 必须 background URLSession + 仅 Wi-Fi + 可续传 |
| 常驻权重 | tagger 395 MB + SigLIP 372 MB | 必须单模型驻留、用完卸载，否则逼近 jetsam |
| 实测速度 | CoreML EP 下 ≈ 4.0 s/张 | 只能充电/空闲跑批，不能「导入即打标」 |

建议：iOS v1 不预置 ONNX；等 Vision 路线跑出真实质量数据后，再把 ONNX 做成「设置 → 专业模式 → 主动下载模型」。

### 9.4 不要依赖：Foundation Models（Apple 智能）

iOS 27 起 `SystemLanguageModel` 支持图像输入（`Attachment(image)`）和 `contentTagging` 用例，海外是极佳方案。**但它不能作为中国区 iPad 产品的依赖**：

- Apple 官方支持文档（2026-11-12）明确：**在中国大陆购买的受支持设备目前无法使用 Apple 智能**；国行首批只批了 iPhone（随 iOS 27.3），**iPad 与 Mac 的审批尚未落地**。
- 且「新的 Apple Intelligence 功能不会在中国提供」。

结论：海外可作增强路径（检测 `SystemLanguageModel.default.availability` 后启用），国行必须能完全脱离它运行——这也正好是 Vision 路线的价值。

### 9.5 建议的落地顺序

| 期 | 打标 | 找相似 | OCR |
|---|---|---|---|
| v1 | Vision `ClassifyImageRequest` + 中文词表映射 | Vision FeaturePrint | Vision 文字识别 |
| v1（可选） | 云端自定义 API + 自备 Key | 同上 | 同左 |
| v2 | 海外增强：Foundation Models 多模态结构化输出 | — | OCRTool / BarcodeReaderTool |
| v2（专业模式） | ONNX WD14 / SigLIP（主动下载） | SigLIP embedding | PP-OCR |

## 十、需要拍板的三件事（更新）

1. 最低 iPadOS：**27**（相册元数据可写回）还是 17/18（覆盖大但元数据锁在 App 内）。
2. 标签体系：写回时扁平化为路径字符串（`字体/衬线`），本地保留层级；是否接受相册里看到的是扁平串。
3. iPhone 端：首发只做 iPad，还是同步做「浏览 + 打星 + 标签」轻量版。
