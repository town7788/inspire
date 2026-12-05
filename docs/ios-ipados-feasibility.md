# Inspire 移植到 iOS / iPadOS：可行性研究

> **后续更新**：产品方向已调整为「移动端优先 + 以苹果相册为源（映射而非复制）」，源模型与分期以
> `ios-photos-first-design.md` 为准；本文的代码审计数据（Core/UI/插件/ONNX 的可移植性）仍然有效，可直接引用。

> 结论先行：**技术可行，但不是「移植」，而是「重写客户端 + 复用内核」。**
> 内核（`InspireCore`，11,101 行）实测约 78% 可原样复用；界面层（`InspireApp`，12,117 行）需要按 iOS 交互模型重写。
> 最大的不确定性不在代码，在**苹果审核规则对插件体系的态度**。

## 一、事实基线（本仓实测，非推测）

| 项 | 数据 | 依据 |
|---|---|---|
| `InspireCore` 文件/行数 | 55 个 / 11,101 行 | `Sources/InspireCore/` |
| `InspireApp` 文件/行数 | 34 个 / 12,117 行 | `Sources/InspireApp/` |
| Core 是否依赖 AppKit | **否**，仅 1 处 `#if canImport(AppKit)` 且已有 `#else` 兜底 | `Importer.swift:2-4`、`:274-279` |
| Core 的框架面 | Foundation(55) / ImageIO(5) / CoreGraphics(5) / CryptoKit(3) / Security(1) / SQLite3(1) / ORT(1) | `grep ^import` 统计 |
| App 的框架面 | AppKit(33) / Foundation(32) / WebKit(4) / UniformTypeIdentifiers(3) / CoreImage(1) | 同上 |
| 构建方式 | SwiftPM 可执行 target（`swift build` + 自建打包脚本） | `Package.swift`、`scripts/make-app.sh` |

关键事实：`AGENTS.md` 定的「Core 禁 UI 依赖」这条红线在代码层面确实成立——**内核天然跨平台**，阻塞点全在「进程 / 路径 / 二进制」三处，不在框架。

## 二、平台差异：会挡住什么

### 1. 界面层：不是翻译，是换设计范式

AppKit 的桌面范式在 iOS 没有对应原语（以下均为实测位置）：

| 桌面交互 | 现状实现 | iOS 需要 |
|---|---|---|
| 鼠标悬停角标 | `ItemCell.swift:314-341`（HoverTrackingView）、`:356` NSCursor | 删掉；改常驻角标或长按操作表 |
| 右键菜单 | `ContentViewController.swift:974-977`、`ItemContextMenu.swift:13-86` | 长按 `UIContextMenu` |
| 滚轮缩放 | `PreviewPanelController.swift:93-106`（scrollWheel + magnification） | 捏合手势 + 双击 |
| 空格预览 | `main.swift:241-243`（keyCode 49 本地监视器） | 无键盘时无解，改点按进全屏 |
| F5 简报模式 | `BriefingWindowController.swift:21-29`（无边框 + screenSaver 层级） | 全屏 modal presentation |
| 18 个浮窗工具 | 18 个 `NSWindowController` 子类 | sheet / popover / push 三种容器重排 |
| 全局快捷键/主菜单 | `main.swift:39-235`（整份主菜单） | 仅蓝牙键盘；改工具栏 + 命令系统 |
| 拖到 Finder 导出 | `ContentViewController.swift:637-646` | 只能走分享面板/文件导出 |

审计结论：可机械平移的部分约 1,300–1,600 行（布局算法、缓存、排序、环境装配），其余约 9,500 行是 UI 绑定与手写布局，必须重写。

**好消息**：网格的虚拟化 / 预取 / 取消策略是纯逻辑，`GridLayout.swift` 的四态布局算法可平移，`ThumbnailScheduler`（并发上限 2、零同步 IO、滚动路径只读内存）这套设计在 iOS 上正好对口 `UICollectionViewDataSourcePrefetching`。

### 2. 文件系统：从「任意路径」变成「容器 + 用户授权目录」

- iOS 没有 `~`、没有 `~/Library`。现有硬编码命中：`ModelBundleManager.swift:233-237`（模型目录）、`PluginStore.swift:59-61`（插件目录）。
- 更隐蔽的坑：**已持久化的绝对路径会失效**。`PluginStore.swift:137` 把插件目录的绝对路径写进记录，iOS 容器路径在升级/迁移时会变化（UUID 段改变）——这类字段必须改成相对路径。
- 访问用户选中的外部目录必须走 `UIDocumentPickerViewController` + `startAccessingSecurityScopedResource()`，并保存 **security-scoped bookmark** 维持跨启动访问；外部盘/SMB 会随时断开，所有 IO 必须容错（WWDC19-719 明确要求）。
- `statfs` + `/Volumes` 判定（`LibraryVolume.swift:7-33`）在 iOS 上是死代码，NTFS/exFAT 警告逻辑要删。

### 3. `Process`：唯一的编译期硬阻断

`LibraryPackImporter.swift:48-51` 调 `/usr/bin/unzip`。iOS **没有 `Process`**，这行直接编译失败。而它是三条链路的共同入口：素材包导入（`.librarypack`）、通用素材库迁移、插件安装（`PluginStore` 也走它）。

必须替换为内置 zip 解包（ZIPFoundation / minizip / `libcompression` + 自写中央目录解析），并且要把现有的安全逻辑一起搬过去：拒绝 symlink 条目（`:141-143`、`:276-279`）与 `..` 逃逸（`:242-249`）——这部分是防 zip-slip 的红线，不能在新实现里丢。

### 4. SQLite / FTS5：可用，但要显式验证

- 现有：系统 `libsqlite3` + `CREATE VIRTUAL TABLE items_fts USING fts5(..., tokenize='unicode61')`（`IndexStore.swift:52-54`），无 WAL、无 busy_timeout、无 external content。
- 苹果系统 SQLite 自 iOS 11/12 起带 `ENABLE_FTS5`（iOS 13 的编译选项里可见 `ENABLE_FTS5`），所以 **FTS5 + unicode61 可用**。
- 但 iOS 上 SQLite 是动态库 `libsqlite3.tbd`，且 App 沙箱下数据库放 `Application Support`；建议同时补 `PRAGMA journal_mode=WAL` 与 `busy_timeout`（现在没有，桌面端没暴露问题是因为写库有串行门）。

### 5. ONNX 本地推理：绑定支持 iOS，风险在内存与速度

- 用的是官方 `onnxruntime-objc` 绑定（经自托管 SPM 镜像），镜像自身声明 `.iOS(.v15)`，CoreML EP 通过 `ORTIsCoreMLExecutionProviderAvailable()` 探测（`OnnxSession.swift:97-101`）——**绑定层面没有发现 iOS 硬阻断**。
- 真正的风险是资源：
  - 模型清单总量约 **798 MB**（tagger 395 MB + SigLIP 372 MB + OCR 31 MB），两个会话都常驻静态缓存（`LocalTaggerBackend.swift:140`、`VisionEmbedder.swift:126-144`）。同时活跃 ≈ 770 MB 权重 + 激活/解码缓冲，逼近 iOS jetsam 上限。iPad 上必须做「同一时刻只驻留一个模型」。
  - 会话选项**没设线程数**，ORT 默认吃掉全部核心；tagger 侧还并发 4 条（`LocalTaggerBackend.swift:34`）。iPad 上必须限 intra-op=2、并发=1~2，否则发热降频。
  - 实测速度：CoreML EP 下 tagger 前向 **约 4.0 s/张**（`research/model-license-audit.md:167-169`）。这意味着「导入即全自动打标」在移动端不可取，只能按需/充电时后台跑。
- iOS 侧还应把 CoreML EP 选项打开 `ModelFormat=MLProgram`（要 iOS 15+/CoreML 5+）与 `MLComputeUnits=ALL`，现有代码用的是空配置（全部默认 false）。

### 6. 审核：插件体系是最大风险，不是技术问题

苹果规则原文（App Review Guidelines 2.5.2）：

> Apps should be self-contained in their bundles, and may not read or write data outside the designated container area, **nor may they download, install, or execute code which introduces or changes features or functionality of the app**.

以及 4.7 针对「mini apps / plug-ins」的附加条款（需提供索引、内容过滤、举报机制、年龄分级等）。

现状对照：`PluginRemoteInstaller` 支持从 https 直链下载 `.inspireplugin`（zip）→ 解包 → 在 `WKWebView` 里执行其中的 HTML/JS，并通过 `inspireBridge` 调用原生 API（`PluginHostWindowController.swift:10`、`:68-124`）。这属于「下载并执行代码改变 App 功能」，是 2.5.2 的典型高危形态。

先例：Scriptable / Pythonista 这类「用户自己写脚本」的 App 长期在架，而 iSH 曾因「远程包管理」被援引 2.5.2 下架（后申诉恢复）。区别在于——**用户本地创作/本地导入 vs 从你的服务器拉取分发**。

结论：iOS 版若想上 App Store，插件必须收敛为「只在本地安装（从「文件」选择包），不做 URL 安装、不做插件市场」，并在审核备注里说明这是用户自带内容的解释型脚本。远程安装/市场应当留在 macOS 版。

### 7. 后台与生命周期

- iOS 的后台执行是「机会性」的，默认进后台即挂起。批量打标/建索引不能假设能跑完。
- 可选：`BGProcessingTask`（iOS 13+，适合充电时跑批）、`BGContinuedProcessingTask`（较新的 API，专门面向「用户主动发起、切后台后仍需继续」的长任务，例如为相册批量生成缩略图或 Core ML 处理）。
- 因此 AI 管线必须改成「可断点续跑」：每个素材处理完立刻落库（现有 `TaggingService` 已有续跑语义，这部分能直接受益）。

## 三、三条路线对比

| 路线 | 做法 | 工作量 | 判断 |
|---|---|---|---|
| **A. 共享内核 + 原生移动端**（推荐） | `InspireCore` 原样作为 Swift Package 依赖；新建 iOS App target（UIKit 承载网格 + SwiftUI 承载面板） | 35–50 人日到可用 MVP | 唯一能做出「像 iPad 应用」的路；内核复用率高 |
| B. Mac Catalyst | 把现有 AppKit 代码搬到 Catalyst | 不可行 | Catalyst 只从 UIKit 出发，AppKit 代码无法复用；18 个 NSWindow 控制器与 NSCollectionView 布局都要重写，等于做 A 但更差 |
| C. 纯 Web / PWA | 用网页重做 | 与现有资产冲突 | 失去 ImageIO/SQLite/ORT 的性能与离线优势，不做 |

推荐 A，并且**先只做 iPadOS**：这个产品是「设计师素材库」，iPad + 外部盘 + 触控/手指精度足够，iPhone 屏幕放不下三栏，最多做「浏览 + 快速打星」的伴侣端。

```mermaid
graph TD
    subgraph 共用
        Core["InspireCore<br/>11.1k 行，零 AppKit<br/>库格式/哈希/索引/图像/AI"]
        Pkg["Swift Package<br/>InspireKit"]
    end
    subgraph macOS 版
        MacApp["InspireApp（AppKit）<br/>12.1k 行，现状不动"]
    end
    subgraph iOS / iPadOS 版（新建）
        MobileApp["InspireMobile（UIKit 网格 + SwiftUI 面板）"]
        Bridge["移动端适配层<br/>FileProvider 访问 / zip 解包 / 后台任务 / 内存治理"]
    end
    Core --> Pkg
    Pkg --> MacApp
    Pkg --> MobileApp
    Bridge --> MobileApp
    MobileApp --> Photos["Photos 框架 / 文件 App 导入"]
```

## 四、需要改造的内核（按优先级）

| # | 改造点 | 位置 | 说明 |
|---|---|---|---|
| 1 | 去掉 `Process`/`unzip`，换内置解包 | `LibraryPackImporter.swift:47-55` | 同时保留 symlink 拒绝与路径逃逸校验 |
| 2 | 目录改容器相对路径 | `ModelBundleManager.swift:233-237`、`PluginStore.swift:59-61,137` | 持久化字段一律存相对路径 |
| 3 | 平台判定去除 macOS 硬编码 | `PlatformCompat.swift:20`、`ModelDownloader.swift:137` | 改成 `#if os(macOS)` / 能力探测，iOS 上不要恒假 |
| 4 | 删除 `statfs`/`/Volumes` 死代码 | `LibraryVolume.swift:7-33` | iOS 上恒为「非离线」 |
| 5 | 粘贴板导入接 `UIPasteboard` | `Importer.swift:274-279` | `#else` 分支已就位，填实现即可 |
| 6 | SQLite 补 WAL/busy_timeout | `IndexStore.swift:27` | 移动端并发写更敏感 |
| 7 | ORT 会话限线程 + 开 MLProgram | `OnnxSession.swift:85-102` | 否则发热降频、抢占 UI |
| 8 | 模型按需驻留/卸载 | `LocalTaggerBackend.swift:140`、`VisionEmbedder.swift:126-144` | 同一时刻只留一个模型 |
| 9 | 下载器支持后台与续传 | `ModelDownloader.swift:160-165` | 现在无 Range、无 background session |
| 10 | Keychain 补 accessibility | `MimoBackend.swift:25-70` | 显式 `kSecAttrAccessibleAfterFirstUnlock` |

顺带修一个既存缺陷（与平台无关）：插件的**读 API 没有校验 `library.read`**（`PluginHostWindowController.swift:68-124` 无 gate，写库则有门禁）。iOS 版要重写宿主，正好一并补上。

## 五、分期计划

### M0 · 技术验证（3–5 人日，先做，做完再决定投入）

目标：用最小 spike 证明 8 件事，任一失败则调整方案。

| 验证项 | 通过标准 | 失败退路 |
|---|---|---|
| 1. Swift Package 被 iOS App target 引用并可编译 | iPad 模拟器跑起 `InspireCore` 全部代码 | 拆出 iOS 专属 shim 文件 |
| 2. FTS5 + unicode61 在 iPad 模拟器可用 | 建表/写入/MATCH 查询通过 | 自带 SQLite 编译 `SQLITE_ENABLE_FTS5` |
| 3. ORT iOS 二进制可链接并跑一次真实推理 | tagger 单张出标签，记录耗时/内存峰值 | 仅保留云端打标，本地推理延后 |
| 4. security-scoped bookmark 访问外部目录 | 选一次外部文件夹，重启后仍可读写 | 只支持「复制进容器」模式 |
| 5. 内置 zip 解包替代 `Process` | 解出 `.librarypack` 且 symlink 条目被拒 | 改用系统 `Archive`/第三方库 |
| 6. 1 万张库的滚动与缩略图 | 60fps 滚动，内存峰值 < 800MB | 降缩略图尺寸/预取半径 |
| 7. 后台跑批 | 切后台 10 分钟不丢进度、可续跑 | 只允许前台跑 + 充电时跑 |
| 8. WKWebView 加载本地插件包 | 本地包可运行且桥可用 | 插件功能 iOS 首发不做 |

### M1 · 只读浏览（8–12 人日）

库打开（含从「文件」导入一个现有库目录）、三栏自适应布局、网格四态布局、缩略图管线、检查器只读、FTS5 搜索、颜色/星级筛选。交付物：能在 iPad 上翻自己的库。

### M2 · 导入与整理（12–16 人日）

文件 App 拖入/选择导入、Photos 导入、SHA-256 去重、文件夹与标签、回收站、撤销重做、批量操作、XMP 导入导出。这一步把「只读浏览」变成「能干活」。

### M3 · AI（6–10 人日）

ORT + CoreML EP 上机、单模型驻留策略、按需打标 + 充电时段批处理、以图搜图（SigLIP embedding 索引）。验收必须带真机耗时与内存数据。

### M4 · 插件（8–12 人日，且需先过审核口径）

只在本地安装（不做 URL 安装/市场），四型宿主改写为 UIKit 容器，补齐读权限门禁，插件目录改为容器相对路径。

合计到「可用 MVP（M0–M2）」约 **23–33 人日**；到「功能对齐 macOS 版（含 AI 与插件）」约 **37–55 人日**。

## 六、必须先定的产品决策

1. **库模型**：默认「导入即复制进 App 容器」（符合只读原件 + SHA 锚定），可选「引用外部文件夹」（bookmark 只读）。外部盘随时可拔，不能当唯一存储。
2. **与 macOS 版共存**：两端共用同一套库目录格式，天然可放在 iCloud Drive/外部盘上互开；但同一时刻只能一端写入（需要提示「另一设备正在使用」的锁）。
3. **iPhone**：首发不做完整版，只做「浏览 + 打星 + 分享」伴侣端，避免三栏屏宽灾难。
4. **最低系统**：建议 iPadOS 17（覆盖面与现代 API 的平衡）；若要用 `BGContinuedProcessingTask` 这类新后台能力，作为 26+ 的增强而非基线。
5. **分发**：上 App Store 就必须砍掉远程插件安装；若坚持完整插件市场，只能 TestFlight/企业分发，等于放弃公开分发。

## 七、风险登记

| 风险 | 影响 | 缓解 |
|---|---|---|
| 审核以 2.5.2 拒绝插件体系 | 无法上架 | 首发砍远程安装，仅本地包；审核备注写清「解释型、用户自带」 |
| 双模型常驻触发 jetsam | 崩溃 | 单模型驻留 + 用完卸载 + 峰值监控 |
| 打标 4 s/张 | 体验差 | 只在充电/空闲跑批，前台只做单张按需 |
| 外部盘/SMB 断连 | 数据读取失败 | 全路径 IO 容错 + 自动重建索引 |
| 容器路径变化导致持久化失效 | 插件/模型「丢失」 | 一律相对路径 + 启动时自愈 |
| 大库（5 万）滚动掉帧 | 核心体验崩 | 复用现有 prefetch/cancel 策略，缩略图分级 |
| 内核改动波及 macOS 版 | 回归 | 所有改造走 `#if os()` 或抽象接口，macOS 测试全绿是合并门槛 |

## 八、不建议做

- 不要试图把 `InspireApp`（AppKit）改成 Catalyst——成本高于重写。
- 不要在 iPhone 上复刻三栏桌面布局。
- 不要为了「一次写完两端」而抽一层跨平台 UI 抽象——两端的交互模型差异太大，抽象层只会变成两套特例的拼盘。
- 不要在首发版本带 URL 插件安装。

## 九、与当前主线的关系

- 本方案不阻塞 v0.3.0。移动端应当作为**独立 target 并行推进**，内核改造（第四节 1–5 项）对 macOS 版是净收益，可先落地。
- `Package.swift` 需增加 `.iOS(.v17)` 平台声明，并把 `InspireApp` 拆成「内核库 target + 平台壳 target」；iOS 壳因 SPM 无法产出 `.app`，需要一个极薄的 Xcode 工程（或用 XcodeGen/Tuist 生成）作为唯一入口（已核实：SPM 本身不能打 iOS app 包）。

## 十、下一步建议

先做 M0 的 8 项 spike，其中第 3 项（ORT 在 iPad 上真跑一次）和第 6 项（1 万张滚动）决定这个产品在移动端是否成立——这两项一旦不达标，后面 30 人日都是白投。
