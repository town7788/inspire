import Foundation

public enum PluginRemoteError: Error, Equatable, CustomStringConvertible {
    case invalidURL(String)
    case notHTTPS(String)
    case unsupportedPackage(String)
    case httpStatus(url: String, status: Int)
    case tooLarge(limitBytes: Int64)
    case network(String)
    case io(String)
    case install(String)
    case noSourceURL(String)

    public var description: String {
        switch self {
        case .invalidURL(let raw): "Invalid plugin URL: \(raw)"
        case .notHTTPS(let raw): "Only https plugin URLs are allowed: \(raw)"
        case .unsupportedPackage(let what): "Unsupported plugin package: \(what)"
        case .httpStatus(let url, let status): "HTTP \(status) for \(url)"
        case .tooLarge(let limit):
            "Plugin package exceeds \(limit / (1024 * 1024))MB limit"
        case .network(let what): "Plugin download network failed: \(what)"
        case .io(let what): "Plugin download I/O failed: \(what)"
        case .install(let what): "Plugin install failed: \(what)"
        case .noSourceURL(let id): "Plugin has no update source: \(id)"
        }
    }
}

/// 版本比较结果：`older` = 左边小，`same` = 相等，`newer` = 左边大。
public enum PluginVersionOrder: Sendable, Equatable {
    case older
    case same
    case newer
}

/// 更新检查三态（spec S4）。
public enum PluginUpdateStatus: Equatable, Sendable {
    case updateAvailable(version: String)
    case upToDate(version: String)
    case cannotCheck(reason: String)
}

/// 从 https 直链安装/更新插件（spec S3/S4）：下载到临时目录 → 交给 `PluginStore.install`。
public final class PluginRemoteInstaller: @unchecked Sendable {
    public static let maxPackageBytes: Int64 = 200 * 1024 * 1024
    public static let requestTimeout: TimeInterval = 60

    /// `@unchecked Sendable` 的理由与 ModelBundleManager 相同：存储项全为 let，
    /// 唯一非 Sendable 的是 URLSessionConfiguration 配置对象（构造后只读）；
    /// PluginStore 每次调用现建，不跨调用共享可变状态。
    private let root: URL
    private let tempRoot: URL
    private let sessionConfiguration: URLSessionConfiguration
    /// 体积上限（测试注入小值验证中止路径）。
    private let maxPackageBytes: Int64

    public init(
        root: URL = PluginStore.defaultRoot,
        tempRoot: URL = FileManager.default.temporaryDirectory,
        sessionConfiguration: URLSessionConfiguration = PluginRemoteInstaller.defaultConfiguration,
        maxPackageBytes: Int64 = PluginRemoteInstaller.maxPackageBytes
    ) {
        self.root = root
        self.tempRoot = tempRoot
        self.sessionConfiguration = sessionConfiguration
        self.maxPackageBytes = maxPackageBytes
    }

    public static var defaultConfiguration: URLSessionConfiguration {
        let config = URLSessionConfiguration.default
        // 两个超时都钉 60s：request 管等响应，resource 管整包传输（卡住的连接必须整段掐掉）。
        config.timeoutIntervalForRequest = requestTimeout
        config.timeoutIntervalForResource = requestTimeout
        return config
    }

    // MARK: - 安装 / 更新

    @discardableResult
    public func install(from urlString: String) async throws -> PluginRecord {
        let download = try await download(urlString)
        defer { Self.removeTree(download.container) }
        return try installPackage(download.package, sourceURL: urlString)
    }

    @discardableResult
    public func update(_ record: PluginRecord) async throws -> PluginRecord {
        guard let raw = Self.sourceURLString(record) else {
            throw PluginRemoteError.noSourceURL(record.manifest.id)
        }
        return try await install(from: raw)
    }

    // MARK: - 更新检查

    /// 单插件检查：重新下载包读 manifest version 与已装版本比。
    public func checkUpdate(for record: PluginRecord) async -> PluginUpdateStatus {
        guard let raw = Self.sourceURLString(record) else {
            return .cannotCheck(reason: "本地安装，无更新源")
        }
        do {
            let available = try await remoteVersion(from: raw)
            let installed = record.manifest.version
            switch Self.compareVersion(available, installed) {
            case .newer: return .updateAvailable(version: available)
            // 远端比已装旧（回滚过的包）按「已是最新」呈现：不提示降级。
            case .same, .older: return .upToDate(version: installed)
            }
        } catch {
            return .cannotCheck(reason: "\(error)")
        }
    }

    /// 批量检查（spec S4：对所有带 `sourceURL` 的插件逐个查）；按插件 id 返回。
    public func checkUpdates(for records: [PluginRecord]) async -> [String: PluginUpdateStatus] {
        var results: [String: PluginUpdateStatus] = [:]
        for record in records where Self.sourceURLString(record) != nil {
            results[record.manifest.id] = await checkUpdate(for: record)
        }
        return results
    }

    private func remoteVersion(from urlString: String) async throws -> String {
        let download = try await download(urlString)
        defer { Self.removeTree(download.container) }
        return try readPackageVersion(download.package)
    }

    /// 用一次性临时 PluginStore 走完整安装校验再读版本：包根定位 / 解包 / symlink 拒绝
    /// 只有 PluginStore 一份实现，更新检查不为读一个 version 再写一套解包器
    /// （代价是多一次临时落盘）。
    private func readPackageVersion(_ package: URL) throws -> String {
        let probeRoot = tempRoot.appendingPathComponent(
            "inspire-plugin-probe-\(UUID().uuidString)", isDirectory: true)
        defer { Self.removeTree(probeRoot) }
        do {
            return try PluginStore(root: probeRoot).install(package: package).manifest.version
        } catch let error as PluginStoreError {
            throw PluginRemoteError.install("\(error)")
        }
    }

    private func installPackage(_ package: URL, sourceURL: String) throws -> PluginRecord {
        do {
            return try PluginStore(root: root).install(
                package: package, replace: true, sourceURL: sourceURL)
        } catch let error as PluginStoreError {
            switch error {
            case .unsupportedPackage, .unzipFailed:
                // 临时文件名是内部路径，报给人看的是用户输入的直链（非 zip / 解不开）。
                throw PluginRemoteError.unsupportedPackage("\(sourceURL): \(error)")
            default:
                throw PluginRemoteError.install("\(error)")
            }
        }
    }

    // MARK: - 下载

    private struct Download {
        let package: URL
        let container: URL
    }

    private func download(_ urlString: String) async throws -> Download {
        let url = try Self.validatedURL(urlString)
        let pathExtension = url.pathExtension.lowercased()
        // 包扩展名白名单由 PluginStore.install 单一判定（这里不复制一份），
        // 只挡没有扩展名的直链，避免白下 200MB 才被拒。
        guard !pathExtension.isEmpty else {
            throw PluginRemoteError.unsupportedPackage(urlString)
        }
        let container = tempRoot.appendingPathComponent(
            "inspire-plugin-dl-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
        } catch {
            throw PluginRemoteError.io("create \(container.path): \(error)")
        }
        let package = container.appendingPathComponent("package.\(pathExtension)")
        do {
            try await stream(url, to: package)
        } catch {
            Self.removeTree(container)
            throw error
        }
        return Download(package: package, container: container)
    }

    private func stream(_ url: URL, to package: URL) async throws {
        guard #available(macOS 12.0, *) else {
            throw PluginRemoteError.unsupportedPackage(PlatformGate.requiresMacOS12)
        }
        let session = URLSession(configuration: sessionConfiguration)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: url)
        request.timeoutInterval = Self.requestTimeout
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await session.bytes(for: request)
        } catch {
            throw PluginRemoteError.network("\(url.absoluteString): \(error)")
        }
        guard let http = response as? HTTPURLResponse else {
            throw PluginRemoteError.network("non-HTTP response: \(url.absoluteString)")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw PluginRemoteError.httpStatus(url: url.absoluteString, status: http.statusCode)
        }
        // 声明了长度就先拒，别把明显超限的包整个拖下来。
        if http.expectedContentLength > maxPackageBytes {
            throw PluginRemoteError.tooLarge(limitBytes: maxPackageBytes)
        }
        guard FileManager.default.createFile(atPath: package.path, contents: nil) else {
            throw PluginRemoteError.io("create \(package.path)")
        }
        let handle: FileHandle
        do {
            handle = try FileHandle(forWritingTo: package)
        } catch {
            throw PluginRemoteError.io("open \(package.path): \(error)")
        }

        var received: Int64 = 0
        // AsyncBytes 逐字节产出，攒 64KB 再落盘，避免单字节 I/O。
        var buffer: [UInt8] = []
        buffer.reserveCapacity(64 * 1024)
        func flush() throws {
            guard !buffer.isEmpty else { return }
            let data = Data(buffer)
            received += Int64(data.count)
            guard received <= maxPackageBytes else {
                throw PluginRemoteError.tooLarge(limitBytes: maxPackageBytes)
            }
            do {
                try handle.write(contentsOf: data)
            } catch {
                throw PluginRemoteError.io("write \(package.path): \(error)")
            }
            buffer.removeAll(keepingCapacity: true)
        }

        do {
            for try await byte in bytes {
                buffer.append(byte)
                if buffer.count >= 64 * 1024 {
                    try flush()
                }
            }
            try flush()
        } catch let error as PluginRemoteError {
            Self.closeIgnoringFailure(handle)
            throw error
        } catch {
            Self.closeIgnoringFailure(handle)
            throw PluginRemoteError.network("\(url.absoluteString): \(error)")
        }
        do {
            try handle.close()
        } catch {
            throw PluginRemoteError.io("close \(package.path): \(error)")
        }
    }

    private static func closeIgnoringFailure(_ handle: FileHandle) {
        do {
            try handle.close()
        } catch {
            NSLog("plugin download close failed: %@", "\(error)")
        }
    }

    // MARK: - 校验与比较

    /// 直链校验：只收 https（包即代码，明文直链等于允许中间人换包）。
    public static func validatedURL(_ raw: String) throws -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw PluginRemoteError.invalidURL(raw) }
        guard let url = URL(string: trimmed), let host = url.host, !host.isEmpty else {
            throw PluginRemoteError.invalidURL(trimmed)
        }
        guard url.scheme?.lowercased() == "https" else {
            throw PluginRemoteError.notHTTPS(trimmed)
        }
        return url
    }

    /// 语义化版本比较：逐段（主.次.修订…）比；同一位置两段都是纯数字按**数值**比
    /// （1.10 > 1.2），否则按字符串比；缺失的段按 "0"（1.2 == 1.2.0）。
    public static func compareVersion(_ lhs: String, _ rhs: String) -> PluginVersionOrder {
        let left = segments(lhs)
        let right = segments(rhs)
        for index in 0..<max(left.count, right.count) {
            let a = index < left.count ? left[index] : "0"
            let b = index < right.count ? right[index] : "0"
            let order = compareSegment(a, b)
            if order != .same { return order }
        }
        return .same
    }

    private static func segments(_ version: String) -> [String] {
        version.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: ".", omittingEmptySubsequences: false)
            .map(String.init)
    }

    private static func compareSegment(_ lhs: String, _ rhs: String) -> PluginVersionOrder {
        if let a = Int(lhs), let b = Int(rhs) {
            if a == b { return .same }
            return a < b ? .older : .newer
        }
        if lhs == rhs { return .same }
        return lhs < rhs ? .older : .newer
    }

    private static func sourceURLString(_ record: PluginRecord) -> String? {
        guard let raw = record.sourceURL?.trimmingCharacters(in: .whitespacesAndNewlines),
            !raw.isEmpty
        else { return nil }
        return raw
    }

    private static func removeTree(_ url: URL) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return }
        do {
            try fm.removeItem(at: url)
        } catch {
            NSLog("plugin remote cleanup failed for %@: %@", url.path, "\(error)")
        }
    }
}
