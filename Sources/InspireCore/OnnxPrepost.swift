import Foundation

// MARK: - 预/后处理纯函数（S2.3，headless 可测）

public enum OnnxPrepostError: Error, Equatable, CustomStringConvertible {
    case invalidImage(String)
    case invalidShape(String)
    case labelScoreMismatch(labels: Int, scores: Int)
    case invalidTopK(Int)

    public var description: String {
        switch self {
        case .invalidImage(let d): "Invalid image input: \(d)"
        case .invalidShape(let d): "Invalid tensor shape: \(d)"
        case .labelScoreMismatch(let l, let s): "Labels \(l) != scores \(s)"
        case .invalidTopK(let k): "top-k must be > 0, got \(k)"
        }
    }
}

/// RGBA8 → NCHW Float32：双线性 resize → x/255 → (x-mean)/std。
/// 纯函数：不触盘、不依赖 ImageIO/CG，任意平台可测。
public enum OnnxImagePreprocessor {
    public static func preprocess(
        rgba: [UInt8],
        width: Int, height: Int,
        targetWidth: Int, targetHeight: Int,
        mean: [Float] = [0.485, 0.456, 0.406],
        std: [Float] = [0.229, 0.224, 0.225]
    ) throws -> [Float] {
        guard width > 0, height > 0 else {
            throw OnnxPrepostError.invalidImage("source \(width)x\(height)")
        }
        guard targetWidth > 0, targetHeight > 0 else {
            throw OnnxPrepostError.invalidImage("target \(targetWidth)x\(targetHeight)")
        }
        guard rgba.count == width * height * 4 else {
            throw OnnxPrepostError.invalidImage(
                "rgba \(rgba.count) bytes for \(width)x\(height)")
        }
        guard mean.count == 3, std.count == 3 else {
            throw OnnxPrepostError.invalidImage("mean/std must have 3 channels")
        }
        guard std.allSatisfy({ $0 != 0 }) else {
            throw OnnxPrepostError.invalidImage("std must be non-zero")
        }

        var out = [Float](repeating: 0, count: 3 * targetHeight * targetWidth)
        let plane = targetHeight * targetWidth
        for ty in 0..<targetHeight {
            // half-pixel 对齐：目标像素中心映射回源坐标后双线性采样。
            let sy = (Float(ty) + 0.5) * Float(height) / Float(targetHeight) - 0.5
            let y0 = Int(floor(sy))
            let y1 = min(max(y0 + 1, 0), height - 1)
            let y0c = min(max(y0, 0), height - 1)
            let fy = sy - Float(y0)
            for tx in 0..<targetWidth {
                let sx = (Float(tx) + 0.5) * Float(width) / Float(targetWidth) - 0.5
                let x0 = Int(floor(sx))
                let x1 = min(max(x0 + 1, 0), width - 1)
                let x0c = min(max(x0, 0), width - 1)
                let fx = sx - Float(x0)
                let base = ty * targetWidth + tx
                for c in 0..<3 {
                    func sample(_ px: Int, _ py: Int) -> Float {
                        Float(rgba[(py * width + px) * 4 + c]) / 255.0
                    }
                    let top = sample(x0c, y0c) * (1 - fx) + sample(x1, y0c) * fx
                    let bottom = sample(x0c, y1) * (1 - fx) + sample(x1, y1) * fx
                    let v = top * (1 - fy) + bottom * fy
                    out[c * plane + base] = (v - mean[c]) / std[c]
                }
            }
        }
        return out
    }

    /// NCHW → NHWC 转置（JAX 系模型输入）。纯函数。
    public static func nchwToNhwc(_ nchw: [Float], size: Int) throws -> [Float] {
        guard size > 0, nchw.count == 3 * size * size else {
            throw OnnxPrepostError.invalidShape(
                "nchw \(nchw.count) floats does not match 3x\(size)x\(size)")
        }
        var out = [Float](repeating: 0, count: nchw.count)
        let plane = size * size
        for c in 0..<3 {
            let offset = c * plane
            for i in 0..<plane {
                out[i * 3 + c] = nchw[offset + i]
            }
        }
        return out
    }
}

public enum OnnxActivation: String, Sendable {
    case sigmoid
    case softmax
}

/// 模型输入张量布局：PyTorch/Paddle 系导出为 NCHW，JAX 系（SmilingWolf WD tagger）
/// 为 NHWC——喂错布局 ORT 会报 invalid dimensions。
public enum OnnxInputLayout: String, Sendable {
    case nchw
    case nhwc

    public func shape(batch: Int, size: Int) -> [Int] {
        switch self {
        case .nchw: [batch, 3, size, size]
        case .nhwc: [batch, size, size, 3]
        }
    }
}

/// 模型输出 logits → 激活 → 阈值过滤 → top-k。
public enum OnnxLabelPostprocessor {
    public static func sigmoid(_ x: Float) -> Float {
        1.0 / (1.0 + exp(-x))
    }

    public static func softmax(_ logits: [Float]) -> [Float] {
        guard let maxLogit = logits.max() else { return [] }
        let exps = logits.map { exp($0 - maxLogit) }
        let sum = exps.reduce(0, +)
        guard sum > 0 else { return [Float](repeating: 1.0 / Float(logits.count), count: logits.count) }
        return exps.map { $0 / sum }
    }

    /// 按激活方式打分，阈值过滤后按分数降序取 top-k。
    public static func select(
        labels: [String],
        logits: [Float],
        activation: OnnxActivation,
        threshold: Float,
        topK: Int
    ) throws -> [AIObject] {
        guard labels.count == logits.count else {
            throw OnnxPrepostError.labelScoreMismatch(labels: labels.count, scores: logits.count)
        }
        guard topK > 0 else { throw OnnxPrepostError.invalidTopK(topK) }
        let scores: [Float]
        switch activation {
        case .sigmoid: scores = logits.map { sigmoid($0) }
        case .softmax: scores = softmax(logits)
        }
        var paired = zip(labels, scores).map { AIObject(label: $0, confidence: Double($1)) }
        paired = paired.filter { $0.confidence >= Double(threshold) }
        paired.sort { lhs, rhs in
            if lhs.confidence != rhs.confidence { return lhs.confidence > rhs.confidence }
            return lhs.label < rhs.label
        }
        return Array(paired.prefix(topK))
    }
}
