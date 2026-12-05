# v0.3.0-legacy：macOS Catalina 兼容版

> 状态：实施中 ｜ 前置：v0.3.0（S1–S4.1 已交付）｜ 目标：与 v0.3.0 同批发布的 legacy 发行物
> 需求来源：用户要求「最低支持 macOS Catalina 10.15」，与常规版一起发布。

## 一、兼容矩阵（实测结论，非推测）

| 维度 | 常规版 v0.3.0 | legacy 版 |
|---|---|---|
| 部署目标 | macOS 14.0 | x86_64 → 10.15；arm64 → 11.0（Apple Silicon 无更早系统） |
| 架构 | arm64 | 通用二进制（x86_64 + arm64） |
| 本地模型推理（ONNX） | 有 | **无**（见二.2） |
| 云端 API 打标 | 有 | 有 |
| 其余全部功能 | 有 | 有（经兼容层） |

### 二、三条硬约束及其依据

1. **SwiftPM 不能产出 x86_64 / 10.15 产物**
   本机 SDK 27 + SwiftPM：`--arch x86_64` 恒得 `minos 12.0`，`MACOSX_DEPLOYMENT_TARGET` 与 `--triple x86_64-apple-macosx10.15` 均报
   `range of supported deployment target versions is 12.0 to 27.2.x`（工具链 `SupportedTargets` 限制）。
   直连 `swiftc -target x86_64-apple-macosx10.15` 可正常产出 `minos 10.15` 二进制。
   → **legacy 版必须绕过 SwiftPM，用自建 swiftc 构建脚本**；主版本仍走 SwiftPM。

2. **ONNX 运行时进不了 Catalina**
   预编译 ORT 二进制 `minos = 14.0`，其包 manifest 声明 `macOS(.v14)`；`INSPIRE_ONNX=1` 在低目标下直接报
   `requires minimum platform version 14.0`。且本地模型目录清单 `models.json` 随包分发会让用户误以为可下载即用。
   → legacy 版以 `INSPIRE_ONNX_DISABLED` 编译，**不分发 `models.json`**，设置页显式说明「本版本不含本地推理运行时，打标需配置 API key」。

3. **Lion（10.7）不可行，已放弃并记录**
   `swiftc -target x86_64-apple-macosx10.7` 报 `Swift requires a minimum deployment target of macOS 10.9.0`；
   10.7 无 Swift 运行时、仅 Intel、无 Metal，只能 Objective-C 重写，等于第二个产品。用户已改判为 Catalina。

### 三、兼容层设计

原则：**不散落 `#available`**，把版本差异收进两个文件；调用点只表达意图。

**`Sources/InspireCore/PlatformCompat.swift`**
- `TypeIdentifier`：PNG/JPEG/WebP/zip 等 UTI 字符串常量（UTI 是规范字符串，10.15 上同样有效），替代 `UTType.png.identifier` 一类写法。
- `TypeIdentifier.preferredIdentifier(forExtension:)`：`#available(macOS 11)` 走 `UTType(filenameExtension:)`，否则 `UTTypeCreatePreferredIdentifierForTag`（CoreServices）。
- `HTTPStreamDownload`：把 `session.bytes(for:)`（12.0+）收敛成一个异步"下载到临时文件 + 进度回调"接口；12.0+ 走流式读，旧系统走 `URLSessionDownloadTask` + delegate 进度。

**`Sources/InspireApp/AppCompat.swift`**
- `SymbolImage.make(_:fallbackTitle:)`：11.0+ 用 SF Symbols；否则返回 nil，调用点回落到按钮文字（导航按钮不能留空标题）。
- `NSSavePanel/NSOpenPanel.applyAllowedExtensions(_:)`：11.0+ 用 `allowedContentTypes`，否则 `allowedFileTypes`。
- `NSView.safeTopAnchor`：11.0+ 用 `safeAreaLayoutGuide.topAnchor`，否则用 `topAnchor`（fullSizeContentView 下由动作栏高度自行留白）。

**其它点状修复**
- `ThumbnailCache`：`NSImage` 的 `Sendable` 一致性属 macOS 14+，低目标下跨队列传裸 `NSImage` 是不成立假设 → 引入 `ImageBox: @unchecked Sendable` 只包载荷，`cached(id:)` 仍返回 `NSImage?`。
- `FileHandle.read(upToCount:)` / `write(contentsOf:)`（10.15.4+）：改用 `readData(ofLength:)` / `write(_:)`，把最低系统从 10.15.4 收回 10.15.0。
- `main.swift` 顶层代码在低目标下不是 MainActor 隔离：启动序列包进显式 MainActor 入口。

### 四、验收标准

- [ ] `swift build` 常规版零 warning、`swift run TestMain` 全绿（不因兼容层回归）
- [ ] legacy 构建脚本产出通用二进制：`lipo -info` 含 x86_64 + arm64；`otool -l` 切片 minos 分别 10.15 / 11.0
- [ ] legacy 版在宿主 arm64 上可启动、库能打开、缩略图与导入可用（宿主冒烟）
- [ ] legacy 包 `Info.plist` 的 `LSMinimumSystemVersion = 10.15`
- [ ] 兼容层新增分支有测试或明确标注"仅编译期验证 + 需 Catalina 实机复核"

### 五、验证边界（必须如实记录）

本机无 Catalina 实机，`#available` 的旧系统分支**无法运行时验证**，只能保证：
1. 编译期以 `-target x86_64-apple-macosx10.15` 全量通过（可用性检查是编译器强制的）；
2. 通用二进制 minos 正确；
3. arm64 切片功能冒烟通过。
Catalina 实机回归由用户侧执行，产不出"已在 10.15 跑通"的结论前不得在发行说明中声称。

### 六、任务

- [ ] T1 spec（本文）
- [ ] T2 Core 兼容层
- [ ] T3 App 兼容层
- [ ] T4 通用二进制构建与打包脚本
- [ ] T5 文档与发行物
- [ ] T6 回归验收
