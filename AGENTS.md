# AGENTS.md — Inspire 编码规范

> 新代码进仓库前先读本文件。与本文件冲突的旧习惯一律以本文件为准。

## 技术栈

- Swift 6（SwiftPM 多 target），macOS 14+ / arm64 专属，最低系统不随意上调。
- Target 分层：`InspireCore`（纯逻辑，禁 UI 依赖）→ `InspireAI`（模型/API）→ `InspireApp`（UI 壳）。
- 本机只有 CommandLineTools（无 XCTest / swift-testing 宏）：测试走 `TestKit` + `swift run TestMain`，禁再造轮子换框架。

## 工程红线（产品级，改架构前先看 spec）

- **原件只读**：导入后永不改写原文件；一切派生数据（缩略图/元数据/索引）落在 `inspire.json`、`*_thumbnail.png`、`inspire/index.sqlite`。
- **SHA-256 导入锚定**：每个素材必算哈希；重复哈希 = 重复导入，跳过不复制。
- **素材库目录兼容**：`metadata.json` 只写该目录格式的 15 字段，我方数据一律进 `inspire.json` 命名空间。
- **索引只是缓存**：`index.sqlite` 可随时 `rebuild()` 全量重建，禁止把它当事实源。

## 代码规范

1. **import 全部在文件顶部**，禁止函数内 import、禁止 `__import__` 式动态导入。
2. **SQL 一律 prepared statement + 参数绑定**，禁止字符串拼接/插值构造 SQL（含转义也不行）。
3. **错误处理**：用显式 `enum XxxError: Error`；禁止裸 `catch {}`、禁止 `try?` 吞掉需要上报的失败；错误要么向上传播，要么落日志并有测试覆盖。
4. **不重复代码**：同一逻辑（如 hex 解析）只允许存在一份；三处以上使用才建抽象。
5. **命名**：类型 UpperCamelCase、函数/变量 lowerCamelCase；布尔用 `is/has/can` 前缀；`public` 只暴露必要 API。
6. **注释**：只写非显而易见的 WHY（约束、坑、反直觉行为）；不写 WHAT，不写任务/PR 式注释。
7. **文件写入**：元数据一律 `.atomic` 写；JSON 编码统一 `prettyPrinted + sortedKeys`（便于 diff/归档）。
8. **并发**：M1-M2 保持同步 API + 专用队列；引入并发时优先 `actor`，禁 `nonisolated(unsafe)` 掩盖共享可变状态。
9. **资源**：文件句柄/SQLite 语句用完即关；临时文件写入方负责清理。
10. **格式**：4 空格缩进，行宽 ~100；`swift build` 零 warning 是底线（已有 warning 必须有理由）。

## 测试规范

- 每个可 headless 验收的行为（存储/哈希/导入/算法）必须带测试；UI 变更如实声明验证边界。
- 测试命名 `test<条件><结果>`；一个测试只验证一个行为；测试数据自造（临时目录 + 合成图），禁触真实用户数据。
- 断言库 = `TestKit`（`expect*` 系列）。失败即退出码非零，CI/脚本能用。

## 提交规范

- 提交信息说 WHY 不说 WHAT；一次提交只做一件事。
- spec（`docs/compose/spec/`）先行：行为变更先改 spec 再改代码，任务完成勾选对应 Task。
