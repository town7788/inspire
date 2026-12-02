import CoreGraphics
import Foundation
import ImageIO

// MARK: - LocalTaggerBackend（S2.4 最小实装）

/// 本地 tagger 后端：图 → 预处理 → OnnxSession → 标签后处理 → objects。
/// style 由模型决定，当前最小实装留空（nil）。无模型文件抛 `notInstalled`。
public struct LocalTaggerBackend: AIVisionBackend {
    /// 接线的 models.json 实条目 id（审计通过的最小 tagger）。
    public static let defaultModelID = "wd-convnext-tagger-v3"

    public let modelURL: URL
    /// 对应 models.json 的条目 id；未安装错误与安装目录都用它定位。
    public let modelID: String
    public let labels: [String]
    /// 模型输入边长（方形）。
    public let inputSize: Int
    /// 输入张量布局（JAX 系模型为 nhwc，见 OnnxInputLayout）。
    public let layout: OnnxInputLayout
    public let mean: [Float]
    public let std: [Float]
    public let threshold: Float
    public let topK: Int
    /// nil = 默认走 OnnxSession；测试注入计数/假会话。
    private let sessionProvider: (@Sendable (URL) throws -> any OnnxInferring)?
    /// 缓存身份：默认 provider 全局共享；注入 provider 按实例隔离（同实例复用）。
    private let providerToken: String

    public var backendID: String { modelID }

    /// 本地 ONNX Run 线程安全：批量并发 4（v0.1.3 S1.2）。
    /// 若 CoreML/ORT 争用让单张 analyze 变慢，回退到 2（判据是耗时而非并发数）。
    public var batchConcurrency: Int { 4 }

    /// 首图前预热 session（S2.5）：失败只落日志，analyze 时还会再建/再报错。
    public func warmup() async {
        guard FileManager.default.fileExists(atPath: modelURL.path) else { return }
        do {
            _ = try makeSession()
        } catch {
            NSLog("tagging: local warmup failed: \(error)")
        }
    }

    public init(
        modelURL: URL,
        modelID: String = LocalTaggerBackend.defaultModelID,
        labels: [String],
        inputSize: Int = 448,
        layout: OnnxInputLayout = .nchw,
        mean: [Float] = [0.5, 0.5, 0.5],
        std: [Float] = [0.5, 0.5, 0.5],
        threshold: Float = 0.35,
        topK: Int = 10,
        sessionProvider: (@Sendable (URL) throws -> any OnnxInferring)? = nil
    ) {
        self.modelURL = modelURL
        self.modelID = modelID
        self.labels = labels
        self.inputSize = inputSize
        self.layout = layout
        self.mean = mean
        self.std = std
        self.threshold = threshold
        self.topK = topK
        self.sessionProvider = sessionProvider
        self.providerToken = sessionProvider == nil ? "default" : UUID().uuidString
    }

    public func analyze(imageURL: URL) async throws -> AIAnalysis {
        guard FileManager.default.fileExists(atPath: modelURL.path) else {
            throw ModelBundleError.notInstalled(id: modelID, path: modelURL.path)
        }
        let session = try makeSession()
        let rgba = try Self.loadRGBA(url: imageURL, inputSize: inputSize)
        let nchw = try OnnxImagePreprocessor.preprocess(
            rgba: rgba.pixels, width: rgba.width, height: rgba.height,
            targetWidth: inputSize, targetHeight: inputSize,
            mean: mean, std: std)
        let input =
            if layout == .nhwc {
                try OnnxImagePreprocessor.nchwToNhwc(nchw, size: inputSize)
            } else {
                nchw
            }
        let logits = try session.run(
            input: input, shape: layout.shape(batch: 1, size: inputSize))
        let objects = try OnnxLabelPostprocessor.select(
            labels: labels, logits: logits,
            activation: .sigmoid, threshold: threshold, topK: topK)
        return AIAnalysis(backend: backendID, status: .done, objects: objects)
    }

    // MARK: session memoize（M3）

    /// 会话缓存：按 modelID+安装路径+mtime/size 戳+provider 身份。
    /// 安装变更（重装改 mtime/size）即换 key → 旧条目驱逐、新会话重建；
    /// 同实例两次 analyze 只建一次 session。
    private func makeSession() throws -> any OnnxInferring {
        let attrs = try? FileManager.default.attributesOfItem(atPath: modelURL.path)
        let stamp =
            "\((attrs?[.modificationDate] as? Date) ?? .distantPast)"
            + "/\(attrs?[.size] as? Int ?? -1)"
        let prefix = "\(modelID)|\(modelURL.path)|"
        let key = prefix + stamp + "|" + providerToken
        if let hit = Self.sessionCache.get(key) { return hit }
        let provider =
            sessionProvider
            ?? { (url: URL) throws -> any OnnxInferring in
                try OnnxSession(modelPath: url.path)
            }
        let built = try provider(modelURL)
        Self.sessionCache.store(key: key, prefix: prefix, session: built)
        return built
    }

    /// 加锁的引用类型：Swift 6 下静态共享可变状态的合规封装。
    private final class SessionCache: @unchecked Sendable {
        private let lock = NSLock()
        private var map: [String: any OnnxInferring] = [:]

        func get(_ key: String) -> any OnnxInferring? {
            lock.lock()
            defer { lock.unlock() }
            return map[key]
        }

        /// 写入并驱逐同 modelID+路径 的旧条目（安装变更后旧会话失效释放）。
        func store(key: String, prefix: String, session: any OnnxInferring) {
            lock.lock()
            defer { lock.unlock() }
            for existing in map.keys where existing.hasPrefix(prefix) && existing != key {
                map.removeValue(forKey: existing)
            }
            map[key] = session
        }
    }

    private static let sessionCache = SessionCache()

    /// 解码图片为 RGBA8 像素；EXIF orientation 经 ImageIO thumbnail+transform
    /// 应用（竖拍图宽高互换），否则喂给模型的方向是错的。
    ///
    /// 解码尺寸按模型输入边长封顶（v0.1.3 S1.1）：模型只吃 `inputSize` 见方的图，
    /// 全尺寸解码（4000px 照片解成 4000×3000 再缩到 448）纯属浪费，是单张耗时主项。
    /// `maxPixelSize` 是长边上限且不放大，小图仍按原尺寸解出。
    static func loadRGBA(url: URL, inputSize: Int = 448) throws
        -> (pixels: [UInt8], width: Int, height: Int)
    {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw OnnxPrepostError.invalidImage("cannot decode \(url.lastPathComponent)")
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(inputSize, 448),
        ]
        guard
            let image = CGImageSourceCreateThumbnailAtIndex(
                source, 0, options as CFDictionary)
        else {
            throw OnnxPrepostError.invalidImage("cannot decode \(url.lastPathComponent)")
        }
        let width = image.width
        let height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let rendered = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard
                let ctx = CGContext(
                    data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: width * 4, space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard rendered else {
            throw OnnxPrepostError.invalidImage("cannot rasterize \(url.lastPathComponent)")
        }
        return (pixels, width, height)
    }

    // MARK: selected_tags.csv + 安装态构造

    /// `tag_id,name,category,count` 逐行解析；首列非纯数字的行（表头）跳过。
    /// Danbooru 标签名不含逗号，按逗号切分取第二列即可（config.json num_classes
    /// 与 CSV 行数一致：10861）。
    public static func parseSelectedTags(_ csv: String) -> [String] {
        csv.split(separator: "\n", omittingEmptySubsequences: true).compactMap { line in
            let fields = line.split(
                separator: ",", maxSplits: 3, omittingEmptySubsequences: false)
            guard fields.count >= 2, !fields[0].isEmpty,
                fields[0].allSatisfy({ $0.isNumber })
            else { return nil }
            return String(fields[1])
        }
    }

    public static func loadLabels(at url: URL) throws -> [String] {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw ModelBundleError.io("read \(url.lastPathComponent): \(error)")
        }
        guard let csv = String(data: data, encoding: .utf8) else {
            throw ModelBundleError.io("\(url.lastPathComponent) is not UTF-8")
        }
        let labels = parseSelectedTags(csv)
        guard !labels.isEmpty else {
            throw ModelBundleError.io("no labels in \(url.lastPathComponent)")
        }
        return labels
    }

    /// 本地 tagger 安装态（消 M3b 残余④）：区分「未安装」与「标签文件损坏」——
    /// 后者模型在但 selected_tags.csv 读不出，属数据问题（应落日志排查），
    /// 不与「没装」混为一谈。
    public enum InstallState {
        case ready(LocalTaggerBackend)
        case notInstalled
        case labelsCorrupt(String)
    }

    /// 清单已登记且 verify==ok 时构造可用后端；否则按 notInstalled/labelsCorrupt 区分。
    public static func inspectInstalled(manager: ModelBundleManager) -> InstallState {
        let id = defaultModelID
        guard let manifest = manager.manifest,
            manifest.models.contains(where: { $0.id == id })
        else { return .notInstalled }
        guard let status = try? manager.verify(modelID: id), case .ok = status else {
            return .notInstalled
        }
        let dir = manager.installationDirectory(for: id)
        let tagsURL = dir.appendingPathComponent("selected_tags.csv")
        do {
            let labels = try loadLabels(at: tagsURL)
            return .ready(
                LocalTaggerBackend(
                    modelURL: dir.appendingPathComponent("model.onnx"), modelID: id,
                    labels: labels,
                    // SmilingWolf 系为 JAX 导出，ORT 实测要求 NHWC（T5 冒烟确认）。
                    layout: .nhwc))
        } catch {
            return .labelsCorrupt("\(error)")
        }
    }

    /// 清单已登记且 verify==ok、标签可读时构造可用后端；否则 nil
    /// （Composite primary 缺省，行为回落 API）。模型与标签文件缺一即视为未安装。
    public static func installedBackend(manager: ModelBundleManager) -> LocalTaggerBackend? {
        if case .ready(let backend) = inspectInstalled(manager: manager) {
            return backend
        }
        return nil
    }
}
