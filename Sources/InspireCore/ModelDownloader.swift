import CryptoKit
import Foundation

// MARK: - 下载器（S2.2）

public struct ModelDownloadProgress: Equatable, Sendable {
    /// 本次尝试已收字节（跨文件累计；每次重试从 0 重新计）。
    public var receivedBytes: Int64
    /// 清单声明的总字节数（files[].size 之和）；清单缺失时为 nil。
    public var totalBytes: Int64?

    public init(receivedBytes: Int64, totalBytes: Int64?) {
        self.receivedBytes = receivedBytes
        self.totalBytes = totalBytes
    }
}

public enum ModelDownloadError: Error, Equatable, CustomStringConvertible {
    case httpStatus(url: URL, status: Int)
    case hashMismatch(path: String, expected: String, actual: String)
    case sizeMismatch(path: String, expected: Int, actual: Int)
    case network(String)
    case io(String)
    case pathTraversal(String)
    case osUnsupported(String)

    public var description: String {
        switch self {
        case .httpStatus(let url, let status): "HTTP \(status) for \(url.absoluteString)"
        case .hashMismatch(let path, let e, let a):
            "Download hash mismatch \(path): expected \(e) got \(a)"
        case .sizeMismatch(let path, let e, let a):
            "Download size mismatch \(path): expected \(e) got \(a)"
        case .network(let what): "Network failed: \(what)"
        case .io(let what): "Download I/O failed: \(what)"
        case .pathTraversal(let p): "Path escapes staging root: \(p)"
        case .osUnsupported(let what): "Download unsupported: \(what)"
        }
    }
}

extension ModelBundleManager {
    /// 失败重试次数（首次之外），指数退避 1s/2s。
    public static let downloadRetryLimit = 2

    public static func downloadBackoffDelay(attempt: Int) -> Double {
        guard attempt > 0 else { return 0 }
        return pow(2, Double(attempt - 1))
    }

    /// 官方源；本机可能无法直连（curl HTTP 000），镜像为可用兜底。
    public static let officialBase = "https://huggingface.co"
    public static let mirrorBase = "https://hf-mirror.com"
    /// 主源：`INSPIRE_HF_BASE` 可覆盖（如 `https://huggingface.co`），默认镜像。
    public static let defaultResolveBase: String = {
        let env = ProcessInfo.processInfo.environment["INSPIRE_HF_BASE"]?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !env.isEmpty else { return mirrorBase }
        return env.hasSuffix("/") ? String(env.dropLast()) : env
    }()
    /// 主源失败后的兜底序列：主源 + 另一个源。
    public static var defaultResolveBases: [String] {
        [defaultResolveBase,
         defaultResolveBase == officialBase ? mirrorBase : officialBase]
    }

    /// HuggingFace resolve 地址（repo/revision 钉版下载），base 可注入。
    public static func resolveURL(
        entry: ModelBundleEntry, file: ModelFileEntry,
        base: String = ModelBundleManager.defaultResolveBase
    ) -> URL? {
        let root = base.hasSuffix("/") ? String(base.dropLast()) : base
        guard var components = URLComponents(string: root) else { return nil }
        // URLComponents 要求带 host 时 path 必须为空或以 "/" 开头，否则 .url 为 nil。
        var prefix = components.path
        if prefix.hasSuffix("/") { prefix.removeLast() }
        components.path =
            prefix + "/\(entry.repo)/resolve/\(entry.revision)/\(file.path)"
        return components.url
    }

    /// 流式下载 entry 的全部文件：边下边算 SHA-256 → 校验 → 原子改名入
    /// `<installRoot>/<id>/`。失败清理临时文件；网络/HTTP/哈希类错误重试
    /// `downloadRetryLimit` 次（1s/2s 退避），每次重试轮换到下一个 resolve base
    /// （主源失败自动兜底镜像）；不支持断点续传（整文件重下）。
    /// 返回安装目录。
    @discardableResult
    public func download(
        entry: ModelBundleEntry,
        progress: (@Sendable (ModelDownloadProgress) -> Void)? = nil
    ) async throws -> URL {
        var lastError: Error = ModelDownloadError.network("download not attempted")
        for attempt in 0...Self.downloadRetryLimit {
            if attempt > 0 {
                await sleep(Self.downloadBackoffDelay(attempt: attempt))
            }
            let base = resolveBases[min(attempt, resolveBases.count - 1)]
            // 临时目录落在 installRoot 内：同卷 rename 才是原子改名。
            let staging = installRoot.appendingPathComponent(
                ".staging-\(UUID().uuidString)", isDirectory: true)
            do {
                try await downloadOnce(
                    entry: entry, staging: staging, base: base, progress: progress)
                try commit(entry: entry, staging: staging)
                try? FileManager.default.removeItem(at: staging)
                return installationDirectory(for: entry.id)
            } catch {
                try? FileManager.default.removeItem(at: staging)
                // 每次尝试单独留痕：兜底源的错误会覆盖 lastError，避免误诊。
                NSLog("download attempt %d via %@ failed: %@", attempt + 1, base, "\(error)")
                lastError = error
                if !Self.isRetryable(error) { break }
            }
        }
        throw lastError
    }

    /// 可重试：瞬时传输/HTTP/内容问题；不可重试：取消、清单路径错、磁盘错。
    static func isRetryable(_ error: Error) -> Bool {
        if error is CancellationError { return false }
        guard let e = error as? ModelDownloadError else { return true }
        switch e {
        // 内容寻址（清单钉 sha256）下重下拿到的还是同一份字节，哈希/尺寸不符
        // 重试无意义；IO/路径错同理确定性。
        case .hashMismatch, .sizeMismatch, .io, .pathTraversal, .osUnsupported: return false
        case .httpStatus, .network: return true
        }
    }

    private func downloadOnce(
        entry: ModelBundleEntry,
        staging: URL,
        base: String,
        progress: (@Sendable (ModelDownloadProgress) -> Void)?
    ) async throws {
        guard #available(macOS 12.0, *) else {
            throw ModelDownloadError.osUnsupported(PlatformGate.requiresMacOS12)
        }
        let stagingInstall = ModelInstallation(bundle: entry, rootURL: staging)
        let totalBytes = entry.files.reduce(Int64(0)) { $0 + Int64($1.size) }
        let session = URLSession(configuration: sessionConfiguration)
        defer { session.finishTasksAndInvalidate() }

        var attemptReceived: Int64 = 0
        progress?(ModelDownloadProgress(receivedBytes: 0, totalBytes: totalBytes))

        for file in entry.files {
            guard let url = Self.resolveURL(entry: entry, file: file, base: base) else {
                throw ModelDownloadError.io("cannot build url for \(file.path)")
            }
            let dest: URL
            do {
                dest = try stagingInstall.fileURL(relativePath: file.path)
            } catch {
                throw ModelDownloadError.pathTraversal(file.path)
            }
            try FileManager.default.createDirectory(
                at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)

            let bytes: URLSession.AsyncBytes
            let response: URLResponse
            do {
                (bytes, response) = try await session.bytes(for: URLRequest(url: url))
            } catch let error as CancellationError {
                throw error
            } catch {
                throw ModelDownloadError.network("\(error)")
            }
            guard let http = response as? HTTPURLResponse else {
                throw ModelDownloadError.network("non-HTTP response")
            }
            guard (200..<300).contains(http.statusCode) else {
                throw ModelDownloadError.httpStatus(url: url, status: http.statusCode)
            }

            guard FileManager.default.createFile(atPath: dest.path, contents: nil),
                let handle = try? FileHandle(forWritingTo: dest)
            else {
                throw ModelDownloadError.io("open \(dest.path)")
            }
            var hasher = SHA256()
            var fileReceived: Int64 = 0
            // AsyncBytes 逐字节产出，攒 64KB 再落盘/喂哈希，避免单字节 I/O。
            var buffer: [UInt8] = []
            buffer.reserveCapacity(64 * 1024)
            func flushBuffer() throws {
                guard !buffer.isEmpty else { return }
                let data = Data(buffer)
                do {
                    try handle.write(contentsOf: data)
                } catch {
                    throw ModelDownloadError.io("write \(dest.path): \(error)")
                }
                hasher.update(data: data)
                fileReceived += Int64(data.count)
                attemptReceived += Int64(data.count)
                buffer.removeAll(keepingCapacity: true)
                progress?(
                    ModelDownloadProgress(
                        receivedBytes: attemptReceived, totalBytes: totalBytes))
            }
            do {
                for try await byte in bytes {
                    buffer.append(byte)
                    if buffer.count >= 64 * 1024 {
                        try flushBuffer()
                    }
                }
                try flushBuffer()
            } catch let error as CancellationError {
                try? handle.close()
                throw error
            } catch let error as ModelDownloadError {
                try? handle.close()
                throw error
            } catch {
                try? handle.close()
                // 传输中断：报错并由上层清理临时文件。
                throw ModelDownloadError.network("\(error)")
            }
            do {
                try handle.close()
            } catch {
                throw ModelDownloadError.io("close \(dest.path): \(error)")
            }

            let actual = hasher.finalize().map { String(format: "%02x", $0) }.joined()
            guard actual == file.sha256.lowercased() else {
                throw ModelDownloadError.hashMismatch(
                    path: file.path, expected: file.sha256.lowercased(), actual: actual)
            }
            guard fileReceived == Int64(file.size) else {
                throw ModelDownloadError.sizeMismatch(
                    path: file.path, expected: file.size, actual: Int(fileReceived))
            }
        }
    }

    /// 目录级事务提交：staging 全部文件已校验通过，整体一次 rename 切换安装目录。
    /// 顺序：旧安装 rename → `<installRoot>/.bak-<uuid>` → staging rename → 安装目录
    /// → 删 .bak；步骤 1/2 任一失败即回滚（.bak 改回安装目录），失败路径不破坏既有安装。
    /// `move` 是切换步骤的注入点（测试注入第二步失败验证回滚）。
    func commit(
        entry: ModelBundleEntry, staging: URL,
        move: (URL, URL) throws -> Void = { src, dst in
            try FileManager.default.moveItem(at: src, to: dst)
        }
    ) throws {
        let fm = FileManager.default
        let finalDir = installationDirectory(for: entry.id)
        var backup: URL?
        do {
            if fm.fileExists(atPath: finalDir.path) {
                let bak = finalDir.deletingLastPathComponent()
                    .appendingPathComponent(".bak-\(UUID().uuidString)")
                try move(finalDir, bak)
                backup = bak
            }
            try move(staging, finalDir)
        } catch {
            // 回滚：rename 原子，step2 失败时安装位必空 → .bak 改回即恢复旧安装。
            if let backup, !fm.fileExists(atPath: finalDir.path) {
                do {
                    try fm.moveItem(at: backup, to: finalDir)
                } catch {
                    NSLog("model commit rollback failed, old install at %@: %@", backup.path, "\(error)")
                }
            }
            throw ModelDownloadError.io("\(error)")
        }
        // 切换已完成：清理旧备份失败不回滚（回滚会丢弃已验证的新安装），仅留痕。
        if let backup {
            do {
                try fm.removeItem(at: backup)
            } catch {
                NSLog("model commit backup cleanup failed: %@", "\(error)")
            }
        }
    }
}
