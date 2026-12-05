# Inspire

开源、原生的 macOS 设计师图片灵感库。

Swift 6 + AppKit 真原生，Apple Silicon 专属，**素材原件只读**、SHA-256 锚定、本地 AI 打标无需 API key；支持导入通用素材库目录与 zip 素材包。

---

## 最近更新（v0.3.7）

- **窗口可自由缩放**：修复「只能左右拉、全屏上下黑边」（三栏冗余等高约束与 NSSplitView 打架）。
- **搜索覆盖标签**：以前搜「海报」永远 0 命中——全文索引不含标签，现在补上标签子串匹配。
- **颜色筛选更准**：要求「色差 ≤ 0.06 且该色占比 ≥ 2%」，并按占比降序排列，越接近目标色越靠前。
- **Quick Look 预览**：访达里选中素材按空格即可预览（首次需激活，见下文）。
- **重复合并三态**：查重窗可标记「保留 / 真重复 / 误报」，合并时把标签与星级并入保留项，再软删，可撤销。
- **搜索谓词**：搜索框直接写 `tag:海报 size:>1MB -ext:gif`、`tag:红 | tag:蓝`。
- **配色板导出**：HEX / CSS 变量 / Adobe ASE 三种格式。

## 功能

**素材库与导入**
- Finder 拖入 / 菜单 / 剪贴板导入，导入即算 SHA-256，重复内容自动跳过
- 导入通用素材库目录或 zip 素材包（全字段映射、文件夹树重映射、源库只读）
- 缩略图管线（取消/预取/并发）、完整性巡检（SHA 校验 + 缺失/损坏统计）

**浏览**
- 四种布局：瀑布流 / 网格 / 自适应（等高铺满）/ 列表（五列可点表头排序）
- 缩放滑杆 80–320、面包屑前进后退、侧栏计数徽标、最近使用、随机排序
- 空格快速预览（滚轮缩放）、F5 全屏简报（方向键/空格翻页、Esc 退出）、悬停大图预览

**整理**
- 标签 chips、标签组、批量重命名/合并/删除标签（带使用次数）
- 文件夹多归属、星级、备注、链接、标题内联编辑
- 回收站、撤销/重做、创建副本

**搜索与筛选**
- FTS5 全文 + 拼音搜索、⌘K 快速切换
- 按色筛选：10 主色（OKLab），检查器里点色块即全库重排
- 多维度筛选：格式、尺寸、宽高比、形状（横/竖/方）、颜色、评分、标签 AND/OR、文件夹、时间、注释/链接、排除扩展名/排除标签

**AI**
- 本地 WD14 tagger（ONNX/CoreML）优先，API 仅补缺；无 API key 也能打标
- 五维结构化：物品 / 风格 / 节日 / 图中字体（相似推荐）
- 导入即排队；空闲时间自动补打未打标素材（按导入时间升序、失败两轮放弃）
- 重复素材扫描：dHash + LSH 分桶，后台进度、可取消

**插件**
- 通用规范 `.inspireplugin`（zip 打包），也接受任意 `.zip` 插件包
- 四种类型：Window / Inspector / Format / Background
- 权限门禁（`library.read` / `library.write` 等），写库走串行写门
- 从文件安装、从 URL 安装、更新检查

**其他**：窗口置顶开关、黑白预览、分场景空态文案、偏好设置

---

## Quick Look 预览扩展

安装后首次需要在终端跑一次，让系统收录扩展（自签应用必需）：

```bash
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f /Applications/Inspire.app
```

必要时再重启一次「访达」。

## 系统要求

- macOS 14 Sonoma 或更高
- **仅 Apple Silicon（M1 及后续芯片）**：产物为 arm64 单架构，Intel Mac 不支持

（v0.3.3 起不再提供 macOS 10.x / 11–13 的兼容构建，也不再产出通用二进制。）

## 安装（未签名 DMG）

```bash
bash scripts/make-dmg.sh
```

产出 `build/Inspire-<version>-unsigned.dmg`。打开后把 **Inspire** 拖进 **Applications**。

因为没有 Apple 开发者签名与公证，首次启动需要在「访达」里**右键 → 打开**；或执行：

```bash
xattr -dr com.apple.quarantine /Applications/Inspire.app
```

## 从源码构建

```bash
swift build                        # 编译
bash scripts/make-app.sh           # 打包 build/Inspire.app（含 ONNX 运行时，自动签名）
bash scripts/make-dmg.sh           # 生成未签名 DMG
```

`make-app.sh` 会强制 `INSPIRE_ONNX=1` 并校验二进制里存在 ONNX Runtime 符号——缺了本地推理会静默降级成 stub，脚本会拒绝出包。

**开发签名（建议）**：未签名 App 每次重建都会被 macOS 当成「另一个 App」，重复询问文件夹访问权。跑一次下面这步生成固定自签证书后，授权可跨重建保留：

```bash
bash scripts/setup-dev-signing.sh
```

## 测试

```bash
swift run TestMain                    # 全量 366 条
INSPIRE_PERF=1 swift run TestMain     # 追加 5 万素材性能基准
INSPIRE_SMOKE=1 INSPIRE_SMOKE_TAGGER=1 INSPIRE_SMOKE_INSTALL=1 INSPIRE_ONNX=1 \
  swift run TestMain                  # 真实模型下载 + 推理冒烟
```

## 本地 AI 模型

模型清单在 `models.json`（均为审计通过、可再分发的许可）：

| id | 用途 | 许可 |
|---|---|---|
| `wd-convnext-tagger-v3` | 物品 / 风格标签 | Apache-2.0 |
| `pp-ocrv6-det-small` / `pp-ocrv6-rec-small` | 图中文字检测/识别 | Apache-2.0 |

在「AI 设置」里下载即可离线打标；模型校验结果会缓存到安装目录的 `.verify-cache.json`，避免每次启动重算 395MB 哈希。

## 插件开发

最小示例：`examples/hello-plugin/`（读取当前选中素材并展示）。

```json
{
  "schema": 1,
  "id": "com.example.hello",
  "name": "Hello",
  "version": "1.0.0",
  "entry": "index.html",
  "type": "window",
  "permissions": ["library.read"]
}
```

把目录打成 zip 并改后缀 `.inspireplugin`，在插件中心「从文件安装…」安装。

`window.inspire` 提供的能力：

| API | 说明 |
|---|---|
| `inspire.app.getVersion()` | App 版本 |
| `inspire.library.get()` | `{name, path, itemCount}` |
| `inspire.item.getSelected()` / `inspire.item.get(ids)` | 素材列表 |
| `inspire.folder.getAll()` / `inspire.tag.getAll()` | 文件夹 / 标签 |
| `inspire.file.getCurrent()` | Format 型：待预览文件 `{path,name,ext,size}` |
| `inspire.item.addTags/removeTags/setAnnotation/setStar` | 写操作，需 `library.write` |
| `inspire.folder.create()` | 建文件夹，需 `library.write` |
| `inspire.clipboard.writeText()` / `inspire.notification()` / `inspire.log()` | 系统交互 |

`inspector` 型插件出现在检查器底部「插件」分区；`format` 型通过 `formats: ["psd"]` 声明可预览扩展名，双击对应素材时接管；`background` 型随 App 启动在离屏 WebView 中常驻（最多 8 个）。

## 数据与隐私

- **原件只读**：导入后永不改写原文件；派生数据只写 `inspire.json`、`*_thumbnail.png`、`inspire/index.sqlite`
- **格式兼容**：`metadata.json` 保持通用素材库字段纯净，扩展数据全部在 `inspire.json` 命名空间
- **索引只是缓存**：`index.sqlite` 可随时全量重建，不是事实源
- 插件运行在 WKWebView 沙箱，只授予插件自身目录读权限，读写库必须显式声明权限
- 除「模型下载 / 可选 API 打标 / 插件自身联网」外，App 不发起网络请求

## 已知限制

- 未做 Apple 签名与公证，首次启动需右键打开
- 插件只支持「从文件 / 直链 URL」安装，不抓取第三方市场页面
- 以图片为主；视频、音频仅基础预览
- 单库；无云同步
- RAW / PSD / 3D 等格式需通过 Format 型插件扩展

## 目录结构

```
Sources/InspireCore/   库格式/完整性/导入/搜索/索引/AI 管线/插件/扫描（纯逻辑，headless 可测）
Sources/InspireApp/    AppKit 壳：三栏主窗/网格/检查器/预览/各类面板
Sources/TestKit/       自研断言库（本机无 XCTest）
Tests/InspireCoreTests/ 366 条测试 + 手动注册表
scripts/               make-app.sh / make-dmg.sh / make-icon.sh / setup-dev-signing.sh
docs/compose/spec/     设计规格与各批次交付记录
research/              模型许可审计
examples/hello-plugin/ 最小插件示例
```

## 许可

[Apache-2.0](LICENSE)
