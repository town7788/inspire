import Foundation
#if !INSPIRE_ONNX_DISABLED
import OnnxRuntimeBindings
#endif

// MARK: - ONNX 运行时封装（S2.3）

public enum OnnxRuntimeError: Error, Equatable, CustomStringConvertible {
    /// 依赖未接入/编译降级（`INSPIRE_ONNX_DISABLED`）。
    case runtimeUnavailable(String)
    case sessionCreationFailed(String)
    case inferenceFailed(String)
    case invalidInput(String)

    public var description: String {
        switch self {
        case .runtimeUnavailable(let d): "ONNX runtime unavailable: \(d)"
        case .sessionCreationFailed(let d): "ONNX session creation failed: \(d)"
        case .inferenceFailed(let d): "ONNX inference failed: \(d)"
        case .invalidInput(let d): "ONNX invalid input: \(d)"
        }
    }
}

/// 编译期运行时可用性：UI 用它区分「模型文件在但运行时降级」，
/// 避免设置面板把不可用的本地模型报成「可用」。
public enum OnnxRuntimeAvailability {
    public static var isCompiledIn: Bool {
        #if INSPIRE_ONNX_DISABLED
            false
        #else
            true
        #endif
    }
}

/// 推理抽象：LocalTaggerBackend 依赖此协议而非具体运行时，测试可注入固定输出。
public protocol OnnxInferring: Sendable {
    /// input：NCHW Float32 展平；shape：各维尺寸。返回展平输出 logits。
    func run(input: [Float], shape: [Int]) throws -> [Float]
}

/// 形状感知推理：embedding 的维度必须取自输出形状（模型换代改维度时不得静默截断），
/// 而 `OnnxInferring.run` 只给展平值，故单列一条入口。
public protocol OnnxShapedInferring: Sendable {
    /// 返回展平输出及其真实形状（视觉塔通常为 `[1, dim]`）。
    /// `outputName` 为 nil 时取模型声明顺序的第一个输出；多输出模型必须显式指定
    /// （siglip2 视觉塔同时暴露 `last_hidden_state [1,196,768]` 与 `pooler_output [1,768]`，
    /// 取「第一个」拿到的是 patch 特征，不是图像向量）。
    func runShaped(
        input: [Float], shape: [Int], outputName: String?
    ) throws -> (values: [Float], shape: [Int])
}

extension OnnxShapedInferring {
    public func runShaped(input: [Float], shape: [Int]) throws
        -> (values: [Float], shape: [Int])
    {
        try runShaped(input: input, shape: shape, outputName: nil)
    }
}

/// ONNX 会话封装：EP 优先级 CoreML → CPU（S2.3）。
/// `INSPIRE_ONNX_DISABLED`（依赖拉取/编译不过时的降级开关）下为 stub，
/// init/run 均抛 `runtimeUnavailable`，管线语义回落 API。
public struct OnnxSession: OnnxInferring, OnnxShapedInferring {
    public enum ExecutionProvider: String, Sendable {
        case coreML = "CoreML"
        case cpu = "CPU"
    }

    /// EP 探测顺序：CoreML 优先，失败回落 CPU。
    public static let epPriority: [ExecutionProvider] = [.coreML, .cpu]

    public let modelPath: String
    /// 成功注册的 EP（首个 init 成功的 preferredEP）；降级编译下为 nil。
    /// ORT 内部是否再静默回落无法从绑定层观测。
    public let activeEP: ExecutionProvider?

    #if !INSPIRE_ONNX_DISABLED
    /// ORT ObjC 句柄非 Sendable；会话 run 线程安全（ORT C API 合同），打包桥接。
    private struct RuntimeBox: @unchecked Sendable {
        let env: ORTEnv
        let session: ORTSession
    }

    private let box: RuntimeBox

    public init(modelPath: String, preferredEP: [ExecutionProvider] = OnnxSession.epPriority)
        throws
    {
        guard FileManager.default.fileExists(atPath: modelPath) else {
            throw OnnxRuntimeError.sessionCreationFailed("missing model \(modelPath)")
        }
        self.modelPath = modelPath
        let env: ORTEnv
        do {
            env = try ORTEnv(loggingLevel: .warning)
        } catch {
            throw OnnxRuntimeError.sessionCreationFailed("env: \(error)")
        }

        // EP 优先级：按 preferredEP 顺序注册；全部失败回落 CPU（ORT 默认 EP）。
        var lastError: Error?
        for ep in preferredEP {
            do {
                let options = try ORTSessionOptions()
                switch ep {
                case .coreML:
                    guard ORTIsCoreMLExecutionProviderAvailable() else {
                        throw OnnxRuntimeError.sessionCreationFailed("CoreML EP unavailable")
                    }
                    try options.appendCoreMLExecutionProvider(
                        with: ORTCoreMLExecutionProviderOptions())
                case .cpu:
                    break  // CPU 为默认 EP，无需注册。
                }
                let session = try ORTSession(
                    env: env, modelPath: modelPath, sessionOptions: options)
                self.box = RuntimeBox(env: env, session: session)
                self.activeEP = ep
                return
            } catch {
                lastError = error
            }
        }
        throw OnnxRuntimeError.sessionCreationFailed(
            "\(lastError.map { "\($0)" } ?? "no EP registered")")
    }

    public func run(input: [Float], shape: [Int]) throws -> [Float] {
        try runShaped(input: input, shape: shape, outputName: nil).values
    }

    public func runShaped(input: [Float], shape: [Int], outputName: String? = nil) throws
        -> (values: [Float], shape: [Int])
    {
        guard !shape.isEmpty, shape.reduce(1, *) == input.count else {
            throw OnnxRuntimeError.invalidInput(
                "shape \(shape) does not match \(input.count) floats")
        }
        do {
            let inputNames = try box.session.inputNames()
            guard let inputName = inputNames.first else {
                throw OnnxRuntimeError.inferenceFailed("model has no inputs")
            }
            let buffer = NSMutableData(length: input.count * MemoryLayout<Float>.size)!
            input.withUnsafeBufferPointer { buf in
                guard let base = buf.baseAddress else { return }
                buffer.replaceBytes(
                    in: NSRange(location: 0, length: buf.count * MemoryLayout<Float>.size),
                    withBytes: base, length: buf.count * MemoryLayout<Float>.size)
            }
            let tensor = try ORTValue(
                tensorData: buffer, elementType: .float,
                shape: shape.map { NSNumber(value: $0) })
            // 输出按名字取（outputNames 顺序稳定），不依赖字典迭代顺序。
            let declared = try box.session.outputNames()
            let primary: String
            if let outputName {
                guard declared.contains(outputName) else {
                    throw OnnxRuntimeError.inferenceFailed(
                        "model has no output \(outputName); declared: "
                            + declared.joined(separator: ","))
                }
                primary = outputName
            } else {
                guard let first = declared.first else {
                    throw OnnxRuntimeError.inferenceFailed("model has no outputs")
                }
                primary = first
            }
            let outputs = try box.session.run(
                withInputs: [inputName: tensor],
                outputNames: [primary], runOptions: nil)
            guard let first = outputs[primary] else {
                throw OnnxRuntimeError.inferenceFailed(
                    "declared primary output \(primary) missing from run result")
            }
            let info = try first.tensorTypeAndShapeInfo()
            guard info.elementType == .float else {
                throw OnnxRuntimeError.inferenceFailed(
                    "non-float32 output element type \(info.elementType.rawValue)")
            }
            let outputShape = info.shape.map { $0.intValue }
            let outData = Data(referencing: try first.tensorData())
            let values = outData.withUnsafeBytes { raw in
                raw.bindMemory(to: Float.self).map { $0 }
            }
            return (values, outputShape)
        } catch let error as OnnxRuntimeError {
            throw error
        } catch {
            throw OnnxRuntimeError.inferenceFailed("\(error)")
        }
    }
    #else
    public init(modelPath: String, preferredEP: [ExecutionProvider] = OnnxSession.epPriority)
        throws
    {
        self.modelPath = modelPath
        self.activeEP = nil
        throw OnnxRuntimeError.runtimeUnavailable(
            "compiled without ONNX runtime (INSPIRE_ONNX_DISABLED)")
    }

    public func run(input: [Float], shape: [Int]) throws -> [Float] {
        try runShaped(input: input, shape: shape, outputName: nil).values
    }

    public func runShaped(input: [Float], shape: [Int], outputName: String? = nil) throws
        -> (values: [Float], shape: [Int])
    {
        throw OnnxRuntimeError.runtimeUnavailable(
            "compiled without ONNX runtime (INSPIRE_ONNX_DISABLED)")
    }
    #endif
}
