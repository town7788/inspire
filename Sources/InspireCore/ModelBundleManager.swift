import Foundation
import CryptoKit

// MARK: - models.json 清单（S2.1，钉版 + license 门禁字段）

public struct ModelFileEntry: Codable, Equatable, Sendable {
    public var path: String
    public var sha256: String
    public var size: Int

    public init(path: String, sha256: String, size: Int) {
        self.path = path
        self.sha256 = sha256
        self.size = size
    }
}

public struct ModelBundleEntry: Codable, Equatable, Sendable {
    public var id: String
    public var repo: String
    public var revision: String
    public var files: [ModelFileEntry]
    public var license: String
    public var task: String

    public init(
        id: String, repo: String, revision: String, files: [ModelFileEntry],
        license: String, task: String
    ) {
        self.id = id
        self.repo = repo
        self.revision = revision
        self.files = files
        self.license = license
        self.task = task
    }
}

public struct ModelManifest: Codable, Equatable, Sendable {
    public var models: [ModelBundleEntry]

    public init(models: [ModelBundleEntry]) {
        self.models = models
    }

    /// 接受 `[{...}]` 顶层数组或 `{"models":[...]}` 包装。
    public static func parse(_ data: Data) throws -> ModelManifest {
        let trimmed = data
        if let array = try? JSONDecoder().decode([ModelBundleEntry].self, from: trimmed) {
            return ModelManifest(models: array)
        }
        if let wrapped = try? JSONDecoder().decode(ModelManifest.self, from: trimmed) {
            return wrapped
        }
        throw ModelBundleError.malformedManifest("unsupported models.json shape")
    }
}

public enum ModelBundleError: Error, Equatable, CustomStringConvertible {
    case malformedManifest(String)
    case missingLicense(id: String)
    case invalidSHA256(id: String, path: String)
    case invalidSize(id: String, path: String)
    case duplicateID(String)
    case notInstalled(id: String, path: String)
    case hashMismatch(id: String, path: String, expected: String, actual: String)
    case sizeMismatch(id: String, path: String, expected: Int, actual: Int)
    case pathTraversal(String)
    case io(String)

    public var description: String {
        switch self {
        case .malformedManifest(let d): "Malformed models.json: \(d)"
        case .missingLicense(let id): "Missing license for model \(id)"
        case .invalidSHA256(let id, let path): "Invalid sha256 for \(id)/\(path)"
        case .invalidSize(let id, let path): "Invalid size for \(id)/\(path)"
        case .duplicateID(let id): "Duplicate model id \(id)"
        case .notInstalled(let id, let path): "Not installed: \(id) @ \(path)"
        case .hashMismatch(let id, let path, let e, let a):
            "Hash mismatch \(id)/\(path): expected \(e) got \(a)"
        case .sizeMismatch(let id, let path, let e, let a):
            "Size mismatch \(id)/\(path): expected \(e) got \(a)"
        case .pathTraversal(let p): "Path escapes install root: \(p)"
        case .io(let what): "I/O failed: \(what)"
        }
    }
}

// MARK: - 校验

public enum ModelManifestValidator {
    /// 64 位 hex（不依赖静态 Regex，避免并发共享问题）。
    static func isValidSHA256(_ s: String) -> Bool {
        guard s.count == 64 else { return false }
        return s.unicodeScalars.allSatisfy {
            CharacterSet(charactersIn: "0123456789abcdefABCDEF").contains($0)
        }
    }

    /// 必填 license、sha256 格式、size>0、id 唯一。
    public static func validate(_ manifest: ModelManifest) throws {
        var seen = Set<String>()
        for model in manifest.models {
            guard !model.license.trimmingCharacters(in: .whitespaces).isEmpty else {
                throw ModelBundleError.missingLicense(id: model.id)
            }
            guard seen.insert(model.id).inserted else {
                throw ModelBundleError.duplicateID(model.id)
            }
            for file in model.files {
                guard isValidSHA256(file.sha256) else {
                    throw ModelBundleError.invalidSHA256(id: model.id, path: file.path)
                }
                guard file.size > 0 else {
                    throw ModelBundleError.invalidSize(id: model.id, path: file.path)
                }
            }
        }
    }
}

// MARK: - 安装目录约定 + verify 钩子（不实现下载）

public struct ModelInstallation: Equatable, Sendable {
    public var bundle: ModelBundleEntry
    public var rootURL: URL

    public init(bundle: ModelBundleEntry, rootURL: URL) {
        self.bundle = bundle
        self.rootURL = rootURL
    }

    /// 解析相对路径；标准化后必须仍在 root 内，越界抛 `pathTraversal`。
    public func fileURL(relativePath: String) throws -> URL {
        let rootPath = rootURL.standardizedFileURL.path
        let resolved = rootURL.appendingPathComponent(relativePath).standardizedFileURL
        guard resolved.path.hasPrefix(rootPath + "/") else {
            throw ModelBundleError.pathTraversal(relativePath)
        }
        return resolved
    }
}

public struct HashMismatch: Codable, Equatable, Sendable {
    public var path: String
    public var expected: String
    public var actual: String
}

public struct SizeMismatch: Codable, Equatable, Sendable {
    public var path: String
    public var expected: Int
    public var actual: Int
}

public enum ModelVerifyStatus: Equatable, Sendable {
    case ok
    case notInstalled(missing: [String])
    case hashMismatch([HashMismatch])
    case sizeMismatch([SizeMismatch])
}

// MARK: - 校验结果缓存（启动加速：395MB 模型不必每次启动重算 SHA-256）

/// 单个文件的 stat 指纹：`size` + 秒级 `mtime`。`-1` 是缺失哨兵——文件出现/消失
/// 同样改变指纹，从而让缓存失效。
struct VerifyFileStamp: Codable, Equatable {
    var path: String
    var size: Int
    var mtime: Int
}

/// `.verify-cache.json` 里单个 modelID 的条目：指纹命中即复用结论。
struct VerifyCacheRecord: Codable, Equatable {
    /// 清单钉版签名（见 `ModelBundleManager.pinSignature`）：models.json 换版本后
    /// 即使文件 stat 不变也必须重新校验。
    var pin: String
    var files: [VerifyFileStamp]
    var status: String
    var missing: [String]?
    var hashMismatches: [HashMismatch]?
    var sizeMismatches: [SizeMismatch]?
}

extension VerifyCacheRecord {
    init(pin: String, files: [VerifyFileStamp], status: ModelVerifyStatus) {
        self.pin = pin
        self.files = files
        switch status {
        case .ok:
            self.status = "ok"
            self.missing = nil
            self.hashMismatches = nil
            self.sizeMismatches = nil
        case .notInstalled(let missing):
            self.status = "notInstalled"
            self.missing = missing
            self.hashMismatches = nil
            self.sizeMismatches = nil
        case .hashMismatch(let mismatches):
            self.status = "hashMismatch"
            self.missing = nil
            self.hashMismatches = mismatches
            self.sizeMismatches = nil
        case .sizeMismatch(let mismatches):
            self.status = "sizeMismatch"
            self.missing = nil
            self.hashMismatches = nil
            self.sizeMismatches = mismatches
        }
    }

    /// 未知 status 标记（缓存被手改或旧版本写的）返回 nil → 当无缓存处理。
    var statusValue: ModelVerifyStatus? {
        switch status {
        case "ok": .ok
        case "notInstalled": .notInstalled(missing: missing ?? [])
        case "hashMismatch": .hashMismatch(hashMismatches ?? [])
        case "sizeMismatch": .sizeMismatch(sizeMismatches ?? [])
        default: nil
        }
    }
}

struct VerifyCacheFile: Codable, Equatable {
    static let currentVersion = 1
    var version: Int
    var entries: [String: VerifyCacheRecord]
}

/// 模型包管理器骨架：清单解析/校验、安装目录、完整性 verify 钩子。下载留 M3b。
public final class ModelBundleManager: @unchecked Sendable {
    public static let defaultInstallRoot: URL = {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Inspire/models",
                                    isDirectory: true)
    }()

    public let installRoot: URL
    public private(set) var manifest: ModelManifest?
    /// 下载网络层注入点（测试经 protocolClasses 装 URLProtocol 桩，不打真网）。
    let sessionConfiguration: URLSessionConfiguration
    /// 重试退避注入点（测试传 no-op，避免真实 sleep）。
    let sleep: @Sendable (Double) async -> Void
    /// resolve 主源 → 兜底镜像，按序轮换（注入点：测试可传单个 base）。
    let resolveBases: [String]

    public init(
        installRoot: URL = ModelBundleManager.defaultInstallRoot,
        sessionConfiguration: URLSessionConfiguration = .default,
        resolveBases: [String]? = nil,
        sleep: @escaping @Sendable (Double) async -> Void = { seconds in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        }
    ) {
        self.installRoot = installRoot
        self.sessionConfiguration = sessionConfiguration
        let bases = resolveBases?.filter { !$0.isEmpty } ?? []
        self.resolveBases = bases.isEmpty ? Self.defaultResolveBases : bases
        self.sleep = sleep
    }

    /// 解析并校验 manifest（内存态）。
    public func loadManifest(from data: Data) throws -> ModelManifest {
        let m = try ModelManifest.parse(data)
        try ModelManifestValidator.validate(m)
        manifest = m
        return m
    }

    public func loadManifest(at url: URL) throws -> ModelManifest {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw ModelBundleError.io("\(error)")
        }
        return try loadManifest(from: data)
    }

    /// 安装目录：`<installRoot>/<model.id>/`
    public func installationDirectory(for id: String) -> URL {
        installRoot.appendingPathComponent(id, isDirectory: true)
    }

    public func installation(for id: String) throws -> ModelInstallation {
        guard let manifest, let bundle = manifest.models.first(where: { $0.id == id })
        else {
            throw ModelBundleError.malformedManifest("unknown model id \(id)")
        }
        return ModelInstallation(
            bundle: bundle, rootURL: installationDirectory(for: id))
    }

    /// 按文件名定位已装文件。
    /// 清单里的相对路径可能带子目录（如 `onnx/vision_model.onnx`），
    /// 调用方只认文件名，不能让它们自己拼安装根，否则永远拼不到真实位置。
    public func installedFileURL(modelID: String, fileName: String) throws -> URL {
        let installation = try installation(for: modelID)
        guard
            let match = installation.bundle.files.first(where: {
                ($0.path as NSString).lastPathComponent == fileName
            })
        else {
            throw ModelBundleError.malformedManifest(
                "\(modelID) declares no file named \(fileName)")
        }
        return try installation.fileURL(relativePath: match.path)
    }

    /// 校验缓存文件：与模型同卷放在安装根目录，安装目录整体 rename 不影响它。
    static let verifyCacheFileName = ".verify-cache.json"

    /// 校验缓存路径（可读以便排障/测试）。
    var verifyCacheURL: URL {
        installRoot.appendingPathComponent(Self.verifyCacheFileName, isDirectory: false)
    }

    /// 完整性校验钩子：本地文件存在 → 校验 size + sha256；任一缺失 → notInstalled。
    ///
    /// 加速：全部文件的 stat 指纹（path+size+mtime）与清单钉版签名都未变时直接返回
    /// 缓存结论，不重算哈希。启动路径上 395MB `model.onnx` 的全量 SHA-256 是启动
    /// 耗时主因；指纹是缓存 key，任一文件改动/换清单版本即失效走真实哈希并回写。
    public func verify(installation: ModelInstallation) -> ModelVerifyStatus {
        var observations: [ModelFileObservation] = []
        observations.reserveCapacity(installation.bundle.files.count)
        for file in installation.bundle.files {
            observations.append(observe(file: file, installation: installation))
        }
        let stamps = observations.map(\.stamp)
        let pin = Self.pinSignature(of: installation.bundle)
        let cacheURL = verifyCacheURL
        var cache = Self.loadVerifyCache(at: cacheURL)
        if let cached = cache[installation.bundle.id], cached.pin == pin,
            cached.files == stamps, let status = cached.statusValue
        {
            return status
        }

        let status = Self.computeStatus(observations: observations)
        cache[installation.bundle.id] =
            VerifyCacheRecord(pin: pin, files: stamps, status: status)
        Self.writeVerifyCache(cache, to: cacheURL)
        return status
    }

    public func verify(modelID: String) throws -> ModelVerifyStatus {
        try verify(installation: installation(for: modelID))
    }

    /// 清掉某 modelID 的校验缓存条目（下载/重装/删除模型后调用）。
    /// 文件指纹变化本就会失效，这里是显式兜底：不依赖 mtime 秒级粒度。
    public func invalidateVerifyCache(modelID: String) {
        let cacheURL = verifyCacheURL
        var cache = Self.loadVerifyCache(at: cacheURL)
        guard cache.removeValue(forKey: modelID) != nil else { return }
        Self.writeVerifyCache(cache, to: cacheURL)
    }

    // MARK: 校验缓存实现

    /// 单个清单文件的 stat 结果：`url == nil` = 路径越界，`size == nil` = 读不出。
    private struct ModelFileObservation {
        var file: ModelFileEntry
        var url: URL?
        var size: Int?
        var stamp: VerifyFileStamp
    }

    private func observe(
        file: ModelFileEntry, installation: ModelInstallation
    ) -> ModelFileObservation {
        let url: URL
        do {
            url = try installation.fileURL(relativePath: file.path)
        } catch {
            // 越界路径无法安全解析 → 视为缺失，不读 root 外文件。
            return ModelFileObservation(
                file: file, url: nil, size: nil, stamp: .missing(path: file.path))
        }
        let attrs: [FileAttributeKey: Any]
        do {
            attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        } catch {
            // 不存在与不可读同归「缺失」：verify 的语义是读不出即不可用。
            return ModelFileObservation(
                file: file, url: url, size: nil, stamp: .missing(path: file.path))
        }
        let size = attrs[.size] as? Int
        let mtime = (attrs[.modificationDate] as? Date).map { Int($0.timeIntervalSince1970) }
        return ModelFileObservation(
            file: file, url: url, size: size,
            stamp: VerifyFileStamp(path: file.path, size: size ?? -1, mtime: mtime ?? -1))
    }

    private static func computeStatus(
        observations: [ModelFileObservation]
    ) -> ModelVerifyStatus {
        var missing: [String] = []
        var hashMismatches: [HashMismatch] = []
        var sizeMismatches: [SizeMismatch] = []

        for observation in observations {
            guard let url = observation.url, let actualSize = observation.size else {
                missing.append(observation.file.path)
                continue
            }
            if actualSize != observation.file.size {
                sizeMismatches.append(
                    SizeMismatch(
                        path: observation.file.path, expected: observation.file.size,
                        actual: actualSize))
                continue
            }
            let digest: String
            do {
                digest = try Integrity.sha256(ofFile: url)
            } catch {
                // 读失败（权限/坏道）按缺失处理，但留痕，不静默吞。
                NSLog("model verify: cannot hash %@: %@", url.path, "\(error)")
                missing.append(observation.file.path)
                continue
            }
            if digest.lowercased() != observation.file.sha256.lowercased() {
                hashMismatches.append(
                    HashMismatch(
                        path: observation.file.path,
                        expected: observation.file.sha256.lowercased(),
                        actual: digest.lowercased()))
            }
        }

        if !missing.isEmpty { return .notInstalled(missing: missing) }
        if !hashMismatches.isEmpty { return .hashMismatch(hashMismatches) }
        if !sizeMismatches.isEmpty { return .sizeMismatch(sizeMismatches) }
        return .ok
    }

    /// 清单钉版签名：换模型版本（sha256/尺寸变）→ 缓存失效。
    static func pinSignature(of bundle: ModelBundleEntry) -> String {
        let lines = bundle.files.map { "\($0.path)|\($0.sha256.lowercased())|\($0.size)" }
        return Integrity.sha256(of: Data(lines.joined(separator: "\n").utf8))
    }

    /// 读缓存：缺失/损坏/版本不符一律当「无缓存」。缓存问题绝不能改变 verify 结论
    /// （尤其不能把已装模型误判成未安装）。
    static func loadVerifyCache(at url: URL) -> [String: VerifyCacheRecord] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        do {
            let data = try Data(contentsOf: url)
            let file = try JSONDecoder().decode(VerifyCacheFile.self, from: data)
            guard file.version == VerifyCacheFile.currentVersion else {
                NSLog("model verify cache version %d unsupported, ignoring", file.version)
                return [:]
            }
            return file.entries
        } catch {
            NSLog("model verify cache unreadable at %@, ignoring: %@", url.path, "\(error)")
            return [:]
        }
    }

    /// 写缓存（atomic）：失败只落日志——缓存只是加速，退回每次全量哈希即可。
    static func writeVerifyCache(_ entries: [String: VerifyCacheRecord], to url: URL) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            let data = try encoder.encode(
                VerifyCacheFile(version: VerifyCacheFile.currentVersion, entries: entries))
            try data.write(to: url, options: .atomic)
        } catch {
            NSLog("model verify cache write failed at %@: %@", url.path, "\(error)")
        }
    }
}

extension VerifyFileStamp {
    /// 缺失/读不出的哨兵指纹。
    static func missing(path: String) -> VerifyFileStamp {
        VerifyFileStamp(path: path, size: -1, mtime: -1)
    }
}
