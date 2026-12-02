import Foundation
import TestKit

@testable import InspireCore

// MARK: - T5 真实下载 + 推理冒烟（网络依赖，可跳过；spec S2.6）

/// 真网冒烟：下载 → SHA-256 verify → OnnxSession 前向。
/// 默认跳过；`INSPIRE_SMOKE=1` 才执行。网络/超时/运行时降级 → 打印 BLOCKED
/// 并正常返回（按 S2.6 记录，不算失败）；哈希不符、前向报错等确定性缺陷 → 失败。
struct LocalModelSmokeTests {
    private enum SmokeError: Error, CustomStringConvertible {
        case timeout(Double)
        var description: String {
            switch self {
            case .timeout(let s): "timed out after \(Int(s))s"
            }
        }
    }

    private static var isEnabled: Bool {
        ProcessInfo.processInfo.environment["INSPIRE_SMOKE"] == "1"
    }

    private static var taggerEnabled: Bool {
        ProcessInfo.processInfo.environment["INSPIRE_SMOKE_TAGGER"] == "1"
    }

    // MARK: 报告辅助

    private static func formatBytes(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
    }

    /// 每跨过 10% 打一行进度（跨线程回调，需加锁）。
    private final class ProgressReporter: @unchecked Sendable {
        private let lock = NSLock()
        private let id: String
        private let total: Int64?
        private let started: Date
        private var lastDecile = -1

        init(id: String, total: Int64?, started: Date) {
            self.id = id
            self.total = total
            self.started = started
        }

        func report(_ p: ModelDownloadProgress) {
            guard let total, total > 0 else { return }
            lock.lock()
            defer { lock.unlock() }
            let decile = Int(p.receivedBytes * 10 / total)
            guard decile != lastDecile else { return }
            lastDecile = decile
            let elapsed = Date().timeIntervalSince(started)
            print(
                "    … \(id) \(decile * 10)% — "
                    + "\(LocalModelSmokeTests.formatBytes(p.receivedBytes)) / "
                    + "\(LocalModelSmokeTests.formatBytes(total)) in "
                    + String(format: "%.1f", elapsed) + "s")
        }
    }

    private static func repoRoot() -> URL {
        URL(fileURLWithPath: "\(#filePath)")
            .deletingLastPathComponent()  // Tests/InspireCoreTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // repo root
    }

    private static func repoModelsData() throws -> Data {
        try Data(contentsOf: repoRoot().appendingPathComponent("models.json"))
    }

    private func loadEntry(id: String, data: Data) throws -> ModelBundleEntry {
        let manifest = try ModelManifest.parse(data)
        return try unwrap(
            manifest.models.first { $0.id == id }, "models.json carries \(id)")
    }

    /// 超时看门狗：到时取消任务；取消与超时都按 timeout 上报。
    private func withTimeout<T: Sendable>(
        _ seconds: TimeInterval,
        _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let task = Task { try await operation() }
        let watchdog = Task {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            task.cancel()
        }
        defer { watchdog.cancel() }
        switch await task.result {
        case .success(let value):
            return value
        case .failure(let error):
            if error is CancellationError { throw SmokeError.timeout(seconds) }
            throw error
        }
    }

    /// S2.6 BLOCKED 白名单：只有网络/HTTP 类算环境阻塞。
    /// `hashMismatch`/`sizeMismatch`/`pathTraversal`/`io` 是确定性缺陷——
    /// 必须让冒烟失败，禁止当网络阻塞跳过（防假绿）。
    static func isBlockedDownload(_ error: ModelDownloadError) -> Bool {
        switch error {
        case .network, .httpStatus: return true
        case .hashMismatch, .sizeMismatch, .pathTraversal, .io: return false
        }
    }

    /// 下载 + verify；网络类失败返回 nil（BLOCKED），确定性缺陷上抛致测试失败。
    /// `entry`/`sessionConfiguration` 为测试注入点（构造坏哈希等确定性场景）。
    private func downloadAndVerify(
        id: String, root: URL, timeout: TimeInterval? = nil,
        entry entryOverride: ModelBundleEntry? = nil,
        sessionConfiguration: URLSessionConfiguration = .default
    ) async throws -> (manager: ModelBundleManager, dir: URL, entry: ModelBundleEntry)? {
        let data = try Self.repoModelsData()
        let manager = ModelBundleManager(
            installRoot: root, sessionConfiguration: sessionConfiguration)
        let entry: ModelBundleEntry
        if let entryOverride {
            entry = entryOverride
            let probe = try JSONEncoder().encode(ModelManifest(models: [entryOverride]))
            _ = try manager.loadManifest(from: probe)
        } else {
            entry = try loadEntry(id: id, data: data)
            _ = try manager.loadManifest(from: data)
        }
        let total = Int64(entry.files.reduce(Int64(0)) { $0 + Int64($1.size) })
        let started = Date()

        // 已装且 verify 通过 → 复用（重跑冒烟不必重复下大文件）。
        if let status = try? manager.verify(modelID: id), case .ok = status {
            print("▸ SMOKE \(id): already installed & verified — reusing \(root.path)")
            return (manager, manager.installationDirectory(for: id), entry)
        }

        print(
            "▸ SMOKE \(id): \(Self.formatBytes(total)) via "
                + "\(ModelBundleManager.defaultResolveBase)")
        let reporter = ProgressReporter(id: id, total: total, started: started)

        let dir: URL
        do {
            if let timeout {
                dir = try await withTimeout(timeout) {
                    try await manager.download(entry: entry) { reporter.report($0) }
                }
            } else {
                dir = try await manager.download(entry: entry) { reporter.report($0) }
            }
        } catch let error as SmokeError {
            print("    ⚠ SMOKE ABANDONED \(id): \(error) — 太慢/超时，不算失败")
            return nil
        } catch is CancellationError {
            print("    ⚠ SMOKE ABANDONED \(id): cancelled — 不算失败")
            return nil
        } catch let error as ModelDownloadError {
            guard Self.isBlockedDownload(error) else {
                // 确定性缺陷（坏哈希/坏尺寸/路径穿越/IO）→ 上抛，测试计失败。
                print("    ✘ SMOKE DETERMINISTIC FAILURE \(id): \(error)")
                throw error
            }
            print(
                "    ⚠ SMOKE BLOCKED \(id): \(error) — 网络/源不可达，"
                    + "按 S2.6 记录不计失败")
            return nil
        } catch {
            // 非网络类失败（如清单/磁盘）属确定性缺陷。
            throw error
        }
        let seconds = Date().timeIntervalSince(started)
        print(
            "    ✓ downloaded in \(String(format: "%.2f", seconds))s "
                + "(\(String(format: "%.1f", Double(total) / max(seconds, 0.001) / 1_000_000)) MB/s)")

        switch try manager.verify(modelID: id) {
        case .ok:
            print("    ✓ SHA-256 verify ok (\(entry.files.count) file(s))")
        case let status:
            fail("verify failed after download: \(describe(status))")
            return nil
        }
        return (manager, dir, entry)
    }

    private func describe(_ status: ModelVerifyStatus) -> String {
        switch status {
        case .ok: "ok"
        case .notInstalled(let missing): "notInstalled: \(missing)"
        case .hashMismatch(let m): "hashMismatch: \(m)"
        case .sizeMismatch(let m): "sizeMismatch: \(m)"
        }
    }

    /// 建会话 + 一次前向；运行时降级 → BLOCKED（不算失败），其余 → 失败。
    private func loadAndForward(
        modelPath: String, shape: [Int], label: String, expectedOutputs: Int? = nil
    ) {
        let started = Date()
        let session: OnnxSession
        do {
            session = try OnnxSession(modelPath: modelPath)
        } catch let error as OnnxRuntimeError {
            if case .runtimeUnavailable = error {
                print(
                    "    ⚠ SMOKE BLOCKED \(label): \(error) — "
                        + "用 INSPIRE_ONNX=1 重构建后再跑前向")
                return
            }
            fail("session creation failed: \(error)")
            return
        } catch {
            fail("session creation failed: \(error)")
            return
        }
        print("    ✓ session up, EP = \(session.activeEP?.rawValue ?? "none")")

        let count = shape.reduce(1, *)
        do {
            let outputs = try session.run(
                input: [Float](repeating: 0, count: count), shape: shape)
            let ms = Date().timeIntervalSince(started) * 1000
            expect(!outputs.isEmpty, "forward produced outputs")
            if let expectedOutputs {
                expectEqual(
                    outputs.count, expectedOutputs,
                    "output dim must match model num_classes")
            }
            print(
                "    ✓ forward \(shape) → \(outputs.count) values in "
                    + String(format: "%.1f", ms) + "ms")
        } catch let error as OnnxRuntimeError {
            if case .runtimeUnavailable = error {
                print("    ⚠ SMOKE BLOCKED \(label): \(error)")
                return
            }
            fail("forward failed: \(error)")
        } catch {
            fail("forward failed: \(error)")
        }
    }

    // MARK: 主冒烟 — pp-ocrv6-det-small（最小实条目）

    func testDownloadPPDetVerifyAndForward() async throws {
        guard Self.isEnabled else {
            print(
                "    ○ SKIP LocalModelSmokeTests.testDownloadPPDetVerifyAndForward "
                    + "(set INSPIRE_SMOKE=1 to run)")
            return
        }
        let root = try TestSupport.tempDir("smoke-det")
        defer { try? FileManager.default.removeItem(at: root) }

        guard let bundle = try await downloadAndVerify(
            id: "pp-ocrv6-det-small", root: root)
        else { return }

        let modelPath = bundle.dir.appendingPathComponent(
            bundle.entry.files[0].path).path
        // det 是动态 H×W（须为 32 的倍数）；任意合法输入形状即可验证 EP 初始化。
        loadAndForward(
            modelPath: modelPath, shape: [1, 3, 320, 320],
            label: "pp-ocrv6-det-small")
    }

    // MARK: 可选加试 — wd-convnext-tagger-v3（395MB，超时/太慢放弃）

    func testOptionalTaggerDownloadIfEnabled() async throws {
        guard Self.isEnabled, Self.taggerEnabled else {
            print(
                "    ○ SKIP LocalModelSmokeTests.testOptionalTaggerDownloadIfEnabled "
                    + "(set INSPIRE_SMOKE=1 INSPIRE_SMOKE_TAGGER=1 to run)")
            return
        }
        // INSPIRE_SMOKE_INSTALL=1 → 装进真实安装目录（复用已有安装、供 UI 展示「已装」）。
        let useInstallRoot =
            ProcessInfo.processInfo.environment["INSPIRE_SMOKE_INSTALL"] == "1"
        let root = useInstallRoot
            ? ModelBundleManager.defaultInstallRoot
            : try TestSupport.tempDir("smoke-tagger")
        defer {
            if !useInstallRoot { try? FileManager.default.removeItem(at: root) }
        }

        guard let bundle = try await downloadAndVerify(
            id: LocalTaggerBackend.defaultModelID, root: root, timeout: 600)
        else { return }

        let modelPath = bundle.dir.appendingPathComponent("model.onnx").path
        let labels = try LocalTaggerBackend.loadLabels(
            at: bundle.dir.appendingPathComponent("selected_tags.csv"))
        print("    ✓ labels parsed: \(labels.count)")
        // config.json num_classes=10861 必须与标签数一致，否则后处理必然 mismatch。
        expectEqual(labels.count, 10861, "labels must match model num_classes")
        // SmilingWolf 系为 JAX 导出，输入是 NHWC [1,448,448,3]（实测 ORT 拒 NCHW）。
        loadAndForward(
            modelPath: modelPath, shape: [1, 448, 448, 3],
            label: LocalTaggerBackend.defaultModelID,
            expectedOutputs: labels.count)

        // T5 合同：verify 后对临时合成 PNG 跑 analyze 全链路
        // （loadRGBA → 预处理 → NHWC → 后处理 → objects），status 必须 done。
        guard let backend = LocalTaggerBackend.installedBackend(manager: bundle.manager)
        else {
            fail("installedBackend nil after verify ok")
            return
        }
        let probeDir = try TestSupport.tempDir("smoke-analyze")
        defer { try? FileManager.default.removeItem(at: probeDir) }
        let probe = try TestSupport.makePNG(
            at: probeDir.appendingPathComponent("probe.png"),
            width: 448, height: 448, r: 210, g: 60, b: 40)
        do {
            let analysis = try await backend.analyze(imageURL: probe)
            expectEqual(analysis.status, .done, "analyze full chain must complete")
            expectEqual(analysis.backend, LocalTaggerBackend.defaultModelID)
            expect(!labels.isEmpty, "label map must be non-empty")
            for object in analysis.objects {
                expect(!object.label.isEmpty, "object label must be non-empty")
                expect(
                    object.confidence >= 0 && object.confidence <= 1,
                    "confidence in [0,1]: \(object.confidence)")
            }
            print(
                "    ✓ analyze full chain: status=done objects=\(analysis.objects.count)"
                    + "/threshold \(backend.threshold), labels \(labels.count) non-empty")
        } catch let error as OnnxRuntimeError {
            if case .runtimeUnavailable = error {
                print("    ⚠ SMOKE BLOCKED analyze: \(error) — 用 INSPIRE_ONNX=1 重构建")
            } else {
                fail("analyze failed: \(error)")
            }
        }
    }

    // MARK: C1 — 确定性缺陷必须失败，不得当 BLOCKED 跳过

    /// 注入坏哈希条目（URLProtocol 桩喂本地字节）：downloadAndVerify 必须
    /// 上抛 `hashMismatch`，而不是按网络阻塞返回 nil（假绿）。
    func testSmokeHashMismatchFailsNotSkipped() async throws {
        let root = try TestSupport.tempDir("smoke-hash-probe")
        defer { try? FileManager.default.removeItem(at: root) }
        let payload = Data("deterministic-probe".utf8)
        DownloadStubURLProtocol.reset(
            action: .respond(status: 200, chunks: [payload]))
        let wrongSHA = String(repeating: "b", count: 64)
        let entry = ModelBundleEntry(
            id: "smoke-hash-probe", repo: "example/probe", revision: "rev1",
            files: [ModelFileEntry(
                path: "model.onnx", sha256: wrongSHA, size: payload.count)],
            license: "Apache-2.0", task: "tagging")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DownloadStubURLProtocol.self]

        do {
            let result = try await downloadAndVerify(
                id: entry.id, root: root, entry: entry,
                sessionConfiguration: config)
            fail(
                "hashMismatch was treated as BLOCKED/skip "
                    + "(returned \(result == nil ? "nil" : "install"))")
        } catch let error as ModelDownloadError {
            guard case .hashMismatch(let path, let expected, _) = error else {
                fail("wrong error (not hashMismatch): \(error)")
                return
            }
            expectEqual(path, "model.onnx")
            expectEqual(expected, wrongSHA)
            // hashMismatch 不可重试：只许 1 次 attempt（防重试放大成真网流量）。
            expectEqual(
                DownloadStubURLProtocol.requestCount, 1,
                "hashMismatch must not be retried")
        } catch {
            fail("wrong error type: \(error)")
        }
    }
}
