import Foundation

// MARK: - CompositeBackend（S2.4：本地优先 → API 补缺）

/// 本地优先组合后端：primary 能给出的维度用本地结果，缺失维度走 fallback，
/// 合并成一份 `AIAnalysis`（双后端都配置时 backend 标 composite）。
/// primary=nil 行为 = 纯 fallback；本地不可用（notInstalled/runtimeUnavailable）
/// 时语义回落 fallback，不把「无模型」当失败上报。
public struct CompositeBackend: AIVisionBackend {
    public let primary: (any AIVisionBackend)?
    public let fallback: (any AIVisionBackend)?

    public var backendID: String { "composite" }

    /// 本地 primary 在场 → 批量并发 2；纯 API（primary=nil）串行 1（S2.5）。
    public var batchConcurrency: Int { primary?.batchConcurrency ?? 1 }

    public func warmup() async {
        await primary?.warmup()
    }

    public init(primary: (any AIVisionBackend)?, fallback: (any AIVisionBackend)?) {
        self.primary = primary
        self.fallback = fallback
    }

    public func analyze(imageURL: URL) async throws -> AIAnalysis {
        guard let primary else {
            guard let fallback else { throw TaggingError.noBackend }
            return try await fallback.analyze(imageURL: imageURL)
        }
        let p: AIAnalysis
        do {
            p = try await primary.analyze(imageURL: imageURL)
        } catch {
            // 本地不可用（无模型/运行时降级）→ 语义回落 fallback；其余错误上抛。
            guard Self.isLocalUnavailable(error), let fallback else { throw error }
            return withCompositeBackendID(
                try await fallback.analyze(imageURL: imageURL))
        }
        guard let fallback else { return p }
        if Self.missingDimensions(p).isEmpty {
            var complete = p
            complete.backend = backendID
            return complete
        }
        let f: AIAnalysis
        do {
            f = try await fallback.analyze(imageURL: imageURL)
        } catch let error as MimoBackendError {
            // 无 key（S2.1）：吞掉 notConfigured，保留 primary 已有结果，不丢本地 objects。
            if case .notConfigured = error {
                var kept = p
                kept.backend = backendID
                return kept
            }
            throw error
        }
        var merged = Self.merge(primary: p, fallback: f)
        merged.backend = backendID
        return merged
    }

    private func withCompositeBackendID(_ analysis: AIAnalysis) -> AIAnalysis {
        var result = analysis
        result.backend = backendID
        return result
    }

    /// primary 相对四维结构（objects/style/holiday/fonts）缺哪些。
    static func missingDimensions(_ analysis: AIAnalysis) -> [String] {
        var missing: [String] = []
        if analysis.objects.isEmpty { missing.append("objects") }
        if analysis.style?.labels.isEmpty ?? true { missing.append("style") }
        if analysis.holiday == nil { missing.append("holiday") }
        if analysis.fonts.isEmpty { missing.append("fonts") }
        return missing
    }

    /// 逐维合并：primary 非缺维度优先，缺失维度取 fallback。
    static func merge(primary: AIAnalysis, fallback: AIAnalysis) -> AIAnalysis {
        AIAnalysis(
            schema: primary.schema,
            backend: "composite",
            analyzedAt: primary.analyzedAt,
            status: primary.status,
            objects: primary.objects.isEmpty ? fallback.objects : primary.objects,
            style: (primary.style?.labels.isEmpty ?? true) ? fallback.style : primary.style,
            holiday: primary.holiday ?? fallback.holiday,
            fonts: primary.fonts.isEmpty ? fallback.fonts : primary.fonts,
            error: nil)
    }

    /// 「本地不可用」语义（离线/无模型），回落而非失败。
    static func isLocalUnavailable(_ error: Error) -> Bool {
        switch error {
        case ModelBundleError.notInstalled:
            return true
        case OnnxRuntimeError.runtimeUnavailable:
            return true
        default:
            return false
        }
    }
}
