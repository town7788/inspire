import Foundation
import TestKit

@testable import InspireCore

// MARK: - URLProtocol stub（不打真网）

final class DownloadStubURLProtocol: URLProtocol, @unchecked Sendable {
    enum Action: Sendable {
        case respond(status: Int, chunks: [Data])
        /// 发送 chunks 后模拟传输中断。
        case interruptAfter(chunks: [Data])
    }

    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var action: Action = .respond(status: 200, chunks: [])
        /// 命中这些 host 的请求一律 500（模拟主源不可达）。
        var rejectHosts: Set<String> = []
        var requestCount = 0
        var requestedHosts: [String] = []
    }

    private static let state = State()

    static func reset(action: Action, rejectHosts: Set<String> = []) {
        state.lock.lock()
        defer { state.lock.unlock() }
        state.action = action
        state.rejectHosts = rejectHosts
        state.requestCount = 0
        state.requestedHosts = []
    }

    static var requestCount: Int {
        state.lock.lock()
        defer { state.lock.unlock() }
        return state.requestCount
    }

    static var requestedHosts: [String] {
        state.lock.lock()
        defer { state.lock.unlock() }
        return state.requestedHosts
    }

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.state.lock.lock()
        Self.state.requestCount += 1
        Self.state.requestedHosts.append(request.url?.host ?? "")
        let action = Self.state.action
        let rejected = Self.state.rejectHosts.contains(request.url?.host ?? "")
        Self.state.lock.unlock()

        if rejected {
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 500,
                httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/plain"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }

        switch action {
        case .respond(let status, let chunks):
            let response = HTTPURLResponse(
                url: request.url!, statusCode: status,
                httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/octet-stream"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            for chunk in chunks {
                client?.urlProtocol(self, didLoad: chunk)
            }
            client?.urlProtocolDidFinishLoading(self)
        case .interruptAfter(let chunks):
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 200,
                httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/octet-stream"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            for chunk in chunks {
                client?.urlProtocol(self, didLoad: chunk)
            }
            client?.urlProtocol(
                self, didFailWithError: NSError(
                    domain: NSURLErrorDomain, code: NSURLErrorNetworkConnectionLost))
        }
    }

    override func stopLoading() {}
}

// MARK: - Tests（S2.2）

struct ModelDownloadTests {
    private final class SleepRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var _delays: [Double] = []
        var delays: [Double] {
            lock.lock()
            defer { lock.unlock() }
            return _delays
        }
        func append(_ d: Double) {
            lock.lock()
            defer { lock.unlock() }
            _delays.append(d)
        }
    }

    private final class ProgressBox: @unchecked Sendable {
        private let lock = NSLock()
        private var _events: [ModelDownloadProgress] = []
        var events: [ModelDownloadProgress] {
            lock.lock()
            defer { lock.unlock() }
            return _events
        }
        func append(_ p: ModelDownloadProgress) {
            lock.lock()
            defer { lock.unlock() }
            _events.append(p)
        }
    }

    private func makeEntry(payload: Data, shaOverride: String? = nil) -> ModelBundleEntry {
        ModelBundleEntry(
            id: "wd14-tagger", repo: "example/wd14", revision: "rev1",
            files: [
                ModelFileEntry(
                    path: "model.onnx",
                    sha256: shaOverride ?? Integrity.sha256(of: payload),
                    size: payload.count)
            ],
            license: "Apache-2.0", task: "tagging")
    }

    private func makeManager(root: URL, recorder: SleepRecorder) -> ModelBundleManager {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DownloadStubURLProtocol.self]
        return ModelBundleManager(
            installRoot: root, sessionConfiguration: config,
            sleep: { d in recorder.append(d) })
    }

    private func installRootContents(_ root: URL) -> [String] {
        guard let items = try? FileManager.default.contentsOfDirectory(atPath: root.path)
        else { return [] }
        return items.sorted()
    }

    func testDownloadGoodHashInstallsFile() async throws {
        let root = try TestSupport.tempDir()
        DownloadStubURLProtocol.reset(action: .respond(status: 200, chunks: [Data("model-bytes".utf8)]))
        let payload = Data("model-bytes".utf8)
        let entry = makeEntry(payload: payload)
        let manager = makeManager(root: root, recorder: SleepRecorder())

        let dir = try await manager.download(entry: entry)

        expectEqual(dir.path, root.appendingPathComponent("wd14-tagger").path)
        let file = dir.appendingPathComponent("model.onnx")
        expect(FileManager.default.fileExists(atPath: file.path), "installed file exists")
        expectEqual(try Data(contentsOf: file), payload)
        let installation = ModelInstallation(bundle: entry, rootURL: dir)
        expectEqual(manager.verify(installation: installation), .ok)
        // 无临时残留：安装目录外不留下 .staging-*。
        expectEqual(
            installRootContents(root).filter { $0.hasPrefix(".staging-") }, [],
            "no staging residue")
    }

    func testDownloadBadHashRejectsWithoutResidue() async throws {
        let root = try TestSupport.tempDir()
        let payload = Data("model-bytes".utf8)
        DownloadStubURLProtocol.reset(action: .respond(status: 200, chunks: [payload]))
        let wrongSHA = String(repeating: "b", count: 64)
        let entry = makeEntry(payload: payload, shaOverride: wrongSHA)
        let manager = makeManager(root: root, recorder: SleepRecorder())

        do {
            try await manager.download(entry: entry)
            fail("expected hashMismatch")
        } catch let ModelDownloadError.hashMismatch(path, expected, actual) {
            expectEqual(path, "model.onnx")
            expectEqual(expected, wrongSHA)
            expectEqual(actual, Integrity.sha256(of: payload))
        } catch {
            fail("wrong error: \(error)")
        }
        // hashMismatch 不可重试：只允许 1 次 attempt（曾出现同测试多次 attempt 的日志）。
        expectEqual(
            DownloadStubURLProtocol.requestCount, 1,
            "hashMismatch must not be retried")
        expectEqual(
            installRootContents(root), [],
            "no installed file and no staging residue")
    }

    func testDownloadHTTPErrorRetriesTwiceWithBackoff() async throws {
        let root = try TestSupport.tempDir()
        DownloadStubURLProtocol.reset(action: .respond(status: 500, chunks: []))
        let payload = Data("model-bytes".utf8)
        let entry = makeEntry(payload: payload)
        let recorder = SleepRecorder()
        let manager = makeManager(root: root, recorder: recorder)

        do {
            try await manager.download(entry: entry)
            fail("expected httpStatus")
        } catch let ModelDownloadError.httpStatus(url, status) {
            expectEqual(status, 500)
            expect(url.absoluteString.hasSuffix(
                "/example/wd14/resolve/rev1/model.onnx"), "hf resolve url: \(url)")
        } catch {
            fail("wrong error: \(error)")
        }
        // 首次 + 重试 2 次。
        expectEqual(DownloadStubURLProtocol.requestCount, 3)
        // 指数退避 1s、2s。
        expectEqual(recorder.delays, [1, 2])
        expectEqual(installRootContents(root), [], "no residue after HTTP failure")
    }

    func testDownloadProgressMonotonicOnSuccess() async throws {
        let root = try TestSupport.tempDir()
        let part1 = Data(repeating: 0x41, count: 10)
        let part2 = Data(repeating: 0x42, count: 15)
        let part3 = Data(repeating: 0x43, count: 7)
        let payload = part1 + part2 + part3
        DownloadStubURLProtocol.reset(
            action: .respond(status: 200, chunks: [part1, part2, part3]))
        let entry = makeEntry(payload: payload)
        let box = ProgressBox()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DownloadStubURLProtocol.self]
        let manager = ModelBundleManager(
            installRoot: root, sessionConfiguration: config, sleep: { _ in })

        try await manager.download(entry: entry) { p in box.append(p) }

        let events = box.events
        expectGreaterThan(events.count, 1)
        expectEqual(events.first?.receivedBytes, 0)
        expectEqual(events.first?.totalBytes, Int64(payload.count))
        for i in 1..<events.count {
            expectLessThanOrEqual(
                events[i - 1].receivedBytes, events[i].receivedBytes,
                "receivedBytes must be non-decreasing at \(i)")
            expectEqual(events[i].totalBytes, Int64(payload.count))
        }
        expectEqual(events.last?.receivedBytes, Int64(payload.count))
    }

    func testDownloadTransportInterruptCleansTempAndRetries() async throws {
        let root = try TestSupport.tempDir()
        DownloadStubURLProtocol.reset(
            action: .interruptAfter(chunks: [Data(repeating: 0x41, count: 8)]))
        let payload = Data(repeating: 0x41, count: 8)
        let entry = makeEntry(payload: payload)
        let manager = makeManager(root: root, recorder: SleepRecorder())

        do {
            try await manager.download(entry: entry)
            fail("expected network error")
        } catch let ModelDownloadError.network(message) {
            expect(!message.isEmpty, "network error carries detail")
        } catch {
            fail("wrong error: \(error)")
        }
        expectEqual(DownloadStubURLProtocol.requestCount, 3, "interrupt retried twice")
        expectEqual(installRootContents(root), [], "temp cleaned after interrupt")
    }

    func testDownloadBackoffDelayIsExponential() {
        expectEqual(ModelBundleManager.downloadBackoffDelay(attempt: 0), 0)
        expectEqual(ModelBundleManager.downloadBackoffDelay(attempt: 1), 1)
        expectEqual(ModelBundleManager.downloadBackoffDelay(attempt: 2), 2)
        expectEqual(ModelBundleManager.downloadBackoffDelay(attempt: 3), 4)
    }

    // MARK: resolve base 注入与镜像兜底

    func testResolveURLUsesInjectedBase() throws {
        let entry = makeEntry(payload: Data("x".utf8))
        let file = entry.files[0]
        let mirror = try unwrap(
            ModelBundleManager.resolveURL(
                entry: entry, file: file, base: "https://hf-mirror.com"),
            "mirror url")
        expectEqual(mirror.host, "hf-mirror.com")
        expectEqual(
            mirror.path, "/example/wd14/resolve/rev1/model.onnx")
        let official = try unwrap(
            ModelBundleManager.resolveURL(
                entry: entry, file: file, base: "https://huggingface.co/"),
            "official url")
        expectEqual(official.host, "huggingface.co")
        expectEqual(official.path, mirror.path, "base only swaps host")
    }

    func testDefaultResolveBaseIsMirrorWithOfficialFallback() {
        let bases = ModelBundleManager.defaultResolveBases
        expectEqual(bases.count, 2, "primary + one fallback")
        expectEqual(bases[0], ModelBundleManager.defaultResolveBase)
        expect(bases[0].hasPrefix("https://"), "https only: \(bases[0])")
        expectNotEqual(bases[0], bases[1], "fallback must be a different source")
        // 默认（未设 INSPIRE_HF_BASE）主源=镜像、兜底=官方；设了自定义 base 时只校验换源。
        if ModelBundleManager.defaultResolveBase == ModelBundleManager.mirrorBase {
            expectEqual(bases[1], ModelBundleManager.officialBase)
        } else if ModelBundleManager.defaultResolveBase == ModelBundleManager.officialBase {
            expectEqual(bases[1], ModelBundleManager.mirrorBase)
        }
    }

    // MARK: M1 — 目录级事务：第二步切换失败必须回滚，旧安装完好

    func testCommitSecondStepFailureKeepsOldInstall() throws {
        let root = try TestSupport.tempDir("commit-rollback")
        defer { try? FileManager.default.removeItem(at: root) }
        let newOnnx = Data("new-onnx-bytes".utf8)
        let newCsv = Data("new-csv-bytes".utf8)
        let entry = ModelBundleEntry(
            id: "wd14-tagger", repo: "example/wd14", revision: "rev1",
            files: [
                ModelFileEntry(
                    path: "model.onnx", sha256: Integrity.sha256(of: newOnnx),
                    size: newOnnx.count),
                ModelFileEntry(
                    path: "labels.csv", sha256: Integrity.sha256(of: newCsv),
                    size: newCsv.count),
            ],
            license: "Apache-2.0", task: "tagging")
        let manager = makeManager(root: root, recorder: SleepRecorder())

        // 既有安装（旧内容，必须在失败后原样保留）。
        let finalDir = manager.installationDirectory(for: entry.id)
        try FileManager.default.createDirectory(
            at: finalDir, withIntermediateDirectories: true)
        let oldOnnx = Data("old-onnx-bytes".utf8)
        let oldCsv = Data("old-csv-bytes".utf8)
        try oldOnnx.write(to: finalDir.appendingPathComponent("model.onnx"))
        try oldCsv.write(to: finalDir.appendingPathComponent("labels.csv"))

        // staging：整体校验通过的新内容（多文件）。
        let staging = root.appendingPathComponent(".staging-rollback-test")
        try FileManager.default.createDirectory(
            at: staging, withIntermediateDirectories: true)
        try newOnnx.write(to: staging.appendingPathComponent("model.onnx"))
        try newCsv.write(to: staging.appendingPathComponent("labels.csv"))

        var moves = 0
        do {
            try manager.commit(entry: entry, staging: staging) { src, dst in
                moves += 1
                if moves == 2 {
                    throw ModelDownloadError.io("injected: second rename fails")
                }
                try FileManager.default.moveItem(at: src, to: dst)
            }
            fail("expected commit to fail at second rename")
        } catch let ModelDownloadError.io(message) {
            expect(message.contains("injected"), "carries injected cause: \(message)")
        } catch {
            fail("wrong error: \(error)")
        }

        expectEqual(
            try Data(contentsOf: finalDir.appendingPathComponent("model.onnx")),
            oldOnnx, "old install model.onnx intact")
        expectEqual(
            try Data(contentsOf: finalDir.appendingPathComponent("labels.csv")),
            oldCsv, "old install labels.csv intact")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: root.path)
            .filter { $0.hasPrefix(".bak-") }
        expectEqual(leftovers, [], "no .bak residue after rollback")
        expect(
            FileManager.default.fileExists(
                atPath: staging.appendingPathComponent("model.onnx").path),
            "staging kept for caller cleanup")
    }

    func testDownloadFallsBackToMirrorWhenOfficialFails() async throws {
        let root = try TestSupport.tempDir()
        DownloadStubURLProtocol.reset(
            action: .respond(status: 200, chunks: [Data("model-bytes".utf8)]),
            rejectHosts: ["huggingface.co"])
        let payload = Data("model-bytes".utf8)
        let entry = makeEntry(payload: payload)
        let recorder = SleepRecorder()
        let manager = ModelBundleManager(
            installRoot: root,
            sessionConfiguration: {
                let config = URLSessionConfiguration.ephemeral
                config.protocolClasses = [DownloadStubURLProtocol.self]
                return config
            }(),
            resolveBases: ["https://huggingface.co", "https://hf-mirror.com"],
            sleep: { d in recorder.append(d) })

        try await manager.download(entry: entry)

        expectEqual(
            DownloadStubURLProtocol.requestedHosts,
            ["huggingface.co", "hf-mirror.com"],
            "first attempt official → fail, retry on mirror")
        expectEqual(recorder.delays, [1], "one backoff before mirror attempt")
        let file = manager.installationDirectory(for: entry.id)
            .appendingPathComponent("model.onnx")
        expectEqual(try Data(contentsOf: file), payload)
    }
}
