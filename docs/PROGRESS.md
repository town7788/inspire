# Inspire 项目进度与工程经验

> 开源 macOS 原生设计师图片灵感库。Swift 6 / AppKit / SwiftPM，macOS 14+ Apple Silicon。
> 最后更新：2026-12-02 · 分支 release（跟踪 origin/main）

## 一、项目定位

本地优先、原件只读的设计师素材库：通用素材库目录格式（`metadata.json` + `images/<id>.info`）、SHA-256 去重、SQLite 可重建索引、本地 AI 五维打标、通用插件体系。

## 二、里程碑

| 批次 | 内容 | 测试 |
|---|---|---|
| M1 库核心 | 目录格式 + 扩展命名空间（`inspire.json`）、SHA-256 锚定/巡检、导入管线、OKLab 主色、FTS/拼音索引、TestKit | 33 |
| M2 浏览整理 | 三栏 AppKit、虚拟化网格、详情/空格预览、文件夹/标签/星级/回收站/撤销、搜索与颜色筛选 | 63 |
| M3 AI 管线 | 结构化分析 schema、打标队列（续跑/重试/重跑）、云端 API 后端、Prompt 红线与消毒、模型清单骨架 | 131 |
| M3.5 导入 | 导入编排、拖入/菜单/剪贴板、收藏分类、导入即排队、写库串行门 | 148 |
| M3b 本地模型 | 许可审计、下载器（目录级事务/镜像轮换）、ONNX 运行时（CoreML/NHWC/EXIF）、本地优先组合后端、真实冒烟 | 193 |
| M4 加固与迁移 | 素材库迁移导入器（全字段/文件夹树/源只读/路径边界）、zip 双形态、完整性巡检、错误一致性、缩略图管线、5 万基准 | 236 |
| M4.5 体验修复 | 无 key 本地打标、检查器缩略图、预览缩放、自绘动作栏、本地并发 2 | 243 |
| UI-P0 | 右键菜单分层策略、网格 8pt 与选中态、检查器重构、工具栏三件套（面包屑/缩放/布局） | 258 |
| v0.1.1 | 纯本地优先打标、去百分比展示、点色即筛、右键 14 项（重命名/副本/以图找图/复制图片/批量导出/AI 打标） | 274 |
| v0.1.2 | 侧栏计数、最近/随机、列表五列表头、F5 简报、偏好设置、插件写 API 与权限门禁、标签组与标签管理、删死代码 | 311 |
| v0.1.3 | 打标解码降采样（1.9×）与并发 4、未打标选择器、空闲自动补打、未验项实机收口 | 316 |
| v0.1.4 | 自适应布局、悬停角标可点、黑白预览、分场景空态、窗口置顶、多选批量栏 | 316 |
| v0.1.5 | 筛选器补全（形状/颜色/注释/链接/排除）、dHash + LSH 重复扫描（默认阈值 4） | 338 |
| v0.1.6 | 启动提速（模型校验 stat 指纹缓存，15–30s → <1.5s）、置顶不持久化 | 346 |
| v0.2.0–0.2.1 | 插件体系：通用 `.inspireplugin`、四型运行器（Window/Inspector/Format/Background）、写 API 门禁、URL 安装与更新检查 | 366 |
| v0.2.2 | 应用图标、未签名 DMG 脚本、README、Apache-2.0 LICENSE、版本号参数化 | 366 |
| v0.3.0–0.3.2 | 层级标签、XMP、智能相册、以图搜图（真推理验证）、五语言、分栏可调、设置六分区、标签分区 | 418 |
| v0.3.3–0.3.5 | 仅 Apple Silicon 收敛、文案补齐 247 键、搜索谓词、配色导出（HEX/CSS/ASE）、重复合并三态+UI、Quick Look 扩展、索引指纹自愈 | 436 |
| v0.3.7 | 修复窗口高度死锁、搜索未覆盖标签、颜色筛选过松且不排序（合并 v0.3.6/v0.3.8） | 439 |

验收命令：`swift run TestMain`（406 条，约 40s）；`INSPIRE_PERF=1` 追加 5 万基准（约 3 分钟）。

## 三、关键架构决策

1. **原件只读**：导入后永不改写原文件；派生数据只写扩展命名空间、缩略图与可重建索引。
2. **SHA-256 锚定**：每个素材必算哈希，重复内容跳过复制；显式「创建副本」例外（用户明确要求）。
3. **索引只是缓存**：`index.sqlite` 随时可全量重建，禁止当事实源。
4. **本地优先 → API 补缺**：本地 tagger 可用时完全不看 API key；无 key 也能产出标签。
5. **写库串行**：`StoreWriteGate` 包住导入/打标/插件写/关库，关库必须持门关索引。
6. **插件沙箱**：WKWebView 只授予插件自身目录读权限；写库需 `library.write` 权限声明；四型运行器共用一套桥。
7. **测试工程**：全仓零真网（URLProtocol 桩）、并发等待超时化、重基准环境变量门控、新用例必须登记注册表。

## 四、供应链事实（发布前必看）

- ONNX Runtime 走 MIT 自托管镜像（官方 SPM 仓已 404），`Package.resolved` 钉版；发布前建议换官方渠道或 vendor 二进制。
- 模型下载镜像（hf-mirror.com）与上游字节一致；直连源站 DNS 污染，大件需退避重试。
- 模型许可已审：仅收 Apache-2.0 授权权重。

## 五、工程经验

1. spec 与实测冲突时以实测为准，并回写 spec。
2. `standardizedFileURL` 不解析 symlink、不处理大小写，路径包含检查必须 `resolvingSymlinksInPath` + 大小写不敏感。
3. 「cancel 置位」≠「安全 teardown」：关库要在写门上 drain 且持门 close。
4. 无边框 `NSWindow` 必须重写 `canBecomeKey`，否则键盘事件全失效。
5. 辅助窗口一律 `isRestorable = false`，否则退出再开会被系统自动拉起。
6. `NSCollectionView` 单元漏声明宿主协议时静默失配，行渲染空白且无日志，必须实机截图。
7. 未签名 App 每次重建都会让系统重新询问文件夹授权；用固定自签证书签名可避免（`scripts/setup-dev-signing.sh`）。
8. 高频 UI 参数必须节流（滑杆 80ms 防抖），否则自定义布局全量重建拖垮帧率。
9. 感知哈希（dHash）对「同模板不同内容」会误报，阈值不能放宽；删除类操作前必须实机验证误报率。

10. **`codesign --deep` 会抹掉内嵌 appex 的 entitlements**：正确顺序是主包 `--deep` 在前、appex 单独补签在后；之后 `codesign -vv --deep` 仍通过（嵌套代码不在资源封条内）。
11. **Quick Look appex 必须带 `com.apple.security.app-sandbox`**：macOS 26/27 的 pkd 完全不登记未沙箱的扩展，`pluginkit -m` 永远查不到，与 hack 无关，纯 entitlement 门槛。
12. **自签 appex 需 LaunchServices 重扫**：`lsregister -f <App>` 才被收录，`pluginkit -a` 单独用不够。
13. **`QLPreviewingController` 在 macOS 属于 QuickLookUI**（`QuickLook` 只有旧 C 生成器 API）；CLT-only 工具链可用 `xcrun swiftc -application-extension -Xlinker -e _NSExtensionMain -framework QuickLookUI` 直接出 appex，Swift 6 下需 `@MainActor` 隔离一致性。
14. **SQLite 封装若走 prepare/step 就只执行单条语句**：一个 `exec` 里塞两条建表语句，只有第一条生效，症状是后续报「no such table」。
15. **`qlmanage -p` 不会走第三方预览扩展**（系统内建图像预览器接管 `public.image`），判断扩展是否被识别要看 Finder 日志里的 `discovered extensions`。
16. **本地化审计只扫 `L10n.t("字面量")`**：用变量/计算属性拼文案会逃过审计，新增文案要写成字面量入参。

## 六、子代理协作经验

1. 子代理 prompt 必须写明「开工 5 分钟内落盘第一个文件」，出现空转立即发硬指令。
2. 僵死判定：回合冻结 + 最后活动 >3 分钟 + 无落盘。
3. 多子代理共用工作树时，`main.swift` 测试注册表由主会话统一合并，代理只提供注册行文本。
4. 加枚举 case 会让别处 switch 失去穷尽性，并行开工前先约定谁补。
5. UI 变更主会话必须自己截图验收，不把肉眼验收甩给用户。

## 七、已知限制

- 未做 Apple 签名与公证（需开发者账号）；分发为未签名 DMG，首次需右键打开。
- 插件仅支持从文件 / 直链 URL 安装，不抓取第三方市场页面。
- 以图片为主；视频、音频仅基础预览；RAW/PSD/3D 等需 Format 型插件扩展。
- 单库；无云同步。

## 七之三、v0.3.0 后续（2026-12-03）

| 项 | 状态 |
|---|---|
| 竞品横评 | `docs/competitive-analysis.md`（Lap / TagStudio / Hydrus，功能矩阵 + v0.3.x 路线） |
| 层级标签 / XMP / 智能相册 | 已交付（`8af0148`） |
| 以图搜图（视觉） | **真推理已验（2026-12-05）**：371.8 MB 视觉塔实下载 + SHA-256 通过，dim=768，约 1.06 s/张（CoreML EP）；同内容 0.9823 > 换内容 0.7922 |
| 真推理修出的缺陷 | ① 多输出模型取「第一个输出」拿到 patch 特征（`[1,196,768]`）→ 改为按名取 `pooler_output`；② 清单路径带子目录导致装好也报未安装 → 新增按清单解析的 `installedFileURL` |
| 文搜图 | 未做。模型已确定（SigLIP2，Apache-2.0，text 塔 539MB fp16）；缺 Swift 端 tokenizer 实现 |
| 自导出中文 CLIP | 大概率不需要（SigLIP2 现成双编码器且多语言） |

语义模型：`siglip2-vision-b16-224`（`onnx-community/siglip2-base-patch16-224-ONNX`，底层 Apache-2.0，sha256 已钉版）。

## 七之二、发布状态（2026-12-05 更新）

| 项 | 值 |
|---|---|
| 仓库 | https://github.com/town7788/inspire（public） |
| 分支 | `release` 跟踪 `origin/main`；本地 `feature/*` 历史未推送 |
| 最新发行 | `v0.3.7`（`38ec3fa`）https://github.com/town7788/inspire/releases/tag/v0.3.7 |
| 发行资产 | `Inspire-0.3.7-unsigned.dmg`（13.2 MB，macOS 14+ / Apple Silicon，含 ONNX 与 Quick Look 扩展） |
| 历史发行 | `v0.2.0`，资产 `Inspire-0.2.0-unsigned.dmg`（约 12MB） |
| 许可 | Apache-2.0（LICENSE 已随仓库） |
| 已知待补 | 正式签名与公证待开发者账号；演示截图未附图；v0.3.6/v0.3.8 已并入 v0.3.7，不再单独发布 |
| 兼容性 | **v0.3.3 起放弃 macOS 10.x / 11–13，且仅支持 Apple Silicon**：legacy 通用二进制与 `INSPIRE_LEGACY` 分支已移除；`make-app.sh` 增加架构闸门，产物非 arm64 单切片即拒绝出包 |

发布流程（可复用）：

```bash
bash scripts/make-app.sh            # 含 ONNX 构建 + 本地自签
bash scripts/make-dmg.sh            # 产出 build/Inspire-<ver>-unsigned.dmg
gh release create v<ver> build/Inspire-<ver>-unsigned.dmg --title "..." --notes "..."
```

## 七之四、v0.3.7 交付与遗留（2026-12-05）

### 已交付

| 批次 | 内容 |
|---|---|
| v0.3.0–0.3.2 | 层级标签、XMP 互操作、智能相册、以图搜图（SigLIP2 真推理 1.06 s/张、dim=768）、五语言、分栏可调、设置六分区、侧栏标签分区 + 英文标签中文化（一词多译） |
| v0.3.3–0.3.5 | 仅 Apple Silicon 收敛（打包架构闸门）、文案 247 键、搜索谓词（tag:/size:/−ext:/\|）、配色导出（HEX/CSS/ASE）、重复合并三态 + UI、Quick Look 扩展、索引按模型指纹自愈 |
| v0.3.7 | 三项反馈修复合并发布：① 主窗高度死锁（三栏冗余 `heightAnchor == split.heightAnchor` 与 NSSplitView 冲突，导致只能左右缩放、全屏黑边）② 搜索未覆盖标签（FTS 只索引名称/注释/链接）③ 颜色筛选过松且不排序（改「色差 ≤0.06 且占比 ≥2%」双条件 + 按占比降序） |

`v0.3.6`（窗口修复）与 `v0.3.8`（颜色修复）已并入 `v0.3.7`，不再单独发布。

### 验收基线

`swift run TestMain` **439 条全绿**；`swift build` 零 warning（除 CLT 既有的 ld 搜索路径告警）；
`python3 scripts/audit-localization.py --strict` 五语言 247 键零缺译、零占位符错配。

### 遗留（未验证 / 未做）

1. **界面点击链路未真机走查**：搜索、颜色点击、重复合并按钮三处只有索引层实测 + 单测背书，自动化点击坐标不稳且重建 App 会触发 keychain 授权弹窗。
2. **全屏黑边未实机复核**：由「高度死锁已移除」推得。
3. **仓库 Topics 为空**：`gh repo edit` 因 token 缺 `administration` 权限 403，需网页手动填。
4. 视频抽帧/内置播放器、多库切换、人脸聚类（竞品建议的 P2 项）未排期。

### 传输环境备注

本机访问 `github.com` 的 **HTTP/2 链路不可用**（`20.205.243.166:443` 超时），HTTP/1.1 可用。
仓库已固化 `git config --local http.version HTTP/1.1`；`gh` 的 Go 客户端可用 `GODEBUG=http2client=0` 绕过。

## 八、常用命令

```bash
swift build                          # 构建
swift run TestMain                   # 全量测试（406 条）
INSPIRE_PERF=1 swift run TestMain    # 追加大库性能基准
bash scripts/make-app.sh             # 产出 build/Inspire.app（含 ONNX + 签名）
bash scripts/make-dmg.sh             # 产出未签名 DMG
bash scripts/make-icon.sh            # 由 assets/AppIcon-1024.png 重新生成 icns
bash scripts/setup-dev-signing.sh    # 一次准备本地自签证书（免重复文件夹授权）
```
