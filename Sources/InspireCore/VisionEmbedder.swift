import Foundation

// MARK: - 视觉塔 embedding（v0.3.1 S4.1 以图搜图）

public enum VisionEmbedderError: Error, Equatable, CustomStringConvertible {
    case emptyOutput
    case zeroNorm(dim: Int)
    case unexpectedOutputShape(String)

    public var description: String {
        switch self {
        case .emptyOutput: "embedding output is empty"
        case .zeroNorm(let dim): "embedding of \(dim) dims has zero norm"
        case .unexpectedOutputShape(let d): "unexpected embedding output shape: \(d)"
        }
    }
}

/// SigLIP2 视觉塔：图 → 正方形 resize(224) → rescale 1/255、mean/std 0.5 → NCHW →
/// ONNX → 取首行并 L2 归一化。维度取自输出形状，不硬编码 768。
public struct VisionEmbedder: Sendable {
    /// models.json 的条目 id（371MB 视觉塔）。
    public static let defaultModelID = "siglip2-vision-b16-224"
    /// 清单内该条目的模型文件名。
    public static let modelFileName = "vision_model.onnx"
    /// 视觉塔的图像向量输出名。该导出同时给 `last_hidden_state [1,196,768]`（patch 特征）
    /// 与 `pooler_output [1,768]`（MAP 池化后的图像向量），必须点名取后者。
    public static let defaultOutputName = "pooler_output"
    public static let defaultInputSize = 224
    public static let defaultMean: [Float] = [0.5, 0.5, 0.5]
    public static let defaultStd: [Float] = [0.5, 0.5, 0.5]

    public let modelURL: URL
    /// 对应 models.json 的条目 id；未安装错误用它定位。
    public let modelID: String
    /// 输入边长（SigLIP 惯例：直接 resize 到正方形，不中心裁剪）。
    public let inputSize: Int
    /// 取哪个输出作为图像向量。
    public let outputName: String
    public let mean: [Float]
    public let std: [Float]
    /// nil = 默认走 OnnxSession；测试注入假会话。
    private let sessionProvider: (@Sendable (URL) throws -> any OnnxShapedInferring)?
    private let sessionSlot: SessionSlot

    public init(
        modelURL: URL,
        modelID: String = VisionEmbedder.defaultModelID,
        inputSize: Int = VisionEmbedder.defaultInputSize,
        outputName: String = VisionEmbedder.defaultOutputName,
        mean: [Float] = VisionEmbedder.defaultMean,
        std: [Float] = VisionEmbedder.defaultStd,
        sessionProvider: (@Sendable (URL) throws -> any OnnxShapedInferring)? = nil
    ) {
        self.modelURL = modelURL
        self.modelID = modelID
        self.inputSize = inputSize
        self.outputName = outputName
        self.mean = mean
        self.std = std
        self.sessionProvider = sessionProvider
        self.sessionSlot = SessionSlot()
    }

    public func embed(imageURL: URL) throws -> [Float] {
        guard FileManager.default.fileExists(atPath: modelURL.path) else {
            throw ModelBundleError.notInstalled(id: modelID, path: modelURL.path)
        }
        let session = try makeSession()
        // 解码复用 LocalTaggerBackend 的 ImageIO 约定（EXIF 方向 + 长边封顶）：
        // 同一逻辑只留一份，且全尺寸解码再缩到 224 是纯浪费。
        let rgba = try LocalTaggerBackend.loadRGBA(url: imageURL, inputSize: inputSize)
        let nchw = try OnnxImagePreprocessor.preprocess(
            rgba: rgba.pixels, width: rgba.width, height: rgba.height,
            targetWidth: inputSize, targetHeight: inputSize, mean: mean, std: std)
        let output = try session.runShaped(
            input: nchw, shape: [1, 3, inputSize, inputSize], outputName: outputName)
        let row = try Self.firstRow(values: output.values, shape: output.shape)
        return try Self.l2Normalized(row)
    }

    // MARK: 输出整形

    /// 输出形状 → 首行向量：视觉塔为 `[1, dim]`；`[dim]` 兼容动态 batch 导出。
    /// 多行（batch > 1）属喂错输入，报错而非默默取第一行。
    static func firstRow(values: [Float], shape: [Int]) throws -> [Float] {
        guard let dim = shape.last else {
            throw VisionEmbedderError.unexpectedOutputShape("empty shape")
        }
        let rows = shape.dropLast().reduce(1, *)
        guard rows == 1 else {
            throw VisionEmbedderError.unexpectedOutputShape(
                "shape \(shape) has \(rows) rows, expected one embedding")
        }
        guard dim > 0, values.count == dim else {
            throw VisionEmbedderError.unexpectedOutputShape(
                "shape \(shape) does not match \(values.count) floats")
        }
        return values
    }

    /// L2 归一化：存库与查询两侧共用，之后相似度即点积。
    static func l2Normalized(_ vector: [Float]) throws -> [Float] {
        guard !vector.isEmpty else { throw VisionEmbedderError.emptyOutput }
        let norm = (vector.reduce(0.0) { $0 + Double($1) * Double($1) }).squareRoot()
        guard norm.isFinite, norm > 0 else {
            throw VisionEmbedderError.zeroNorm(dim: vector.count)
        }
        return vector.map { Float(Double($0) / norm) }
    }

    // MARK: session 缓存

    /// 单槽会话缓存：indexMissing 会用同一实例算成百上千张图，每图重建 ORT 会话
    /// （含 CoreML EP 注册）是量级浪费；安装变更（mtime/size 变）即重建。
    private func makeSession() throws -> any OnnxShapedInferring {
        let attrs = try? FileManager.default.attributesOfItem(atPath: modelURL.path)
        let stamp =
            "\((attrs?[.modificationDate] as? Date) ?? .distantPast)"
            + "/\(attrs?[.size] as? Int ?? -1)"
        if let hit = sessionSlot.session(stamp: stamp) { return hit }
        let provider =
            sessionProvider
            ?? { (url: URL) throws -> any OnnxShapedInferring in
                try OnnxSession(modelPath: url.path)
            }
        let built = try provider(modelURL)
        sessionSlot.store(built, stamp: stamp)
        return built
    }

    /// 加锁的单槽：Swift 6 下静态/共享可变状态的合规封装。
    private final class SessionSlot: @unchecked Sendable {
        private let lock = NSLock()
        private var cached: (any OnnxShapedInferring)?
        private var stamp: String?

        func session(stamp: String) -> (any OnnxShapedInferring)? {
            lock.lock()
            defer { lock.unlock() }
            guard self.stamp == stamp else { return nil }
            return cached
        }

        func store(_ session: any OnnxShapedInferring, stamp: String) {
            lock.lock()
            cached = session
            self.stamp = stamp
            lock.unlock()
        }
    }
}
