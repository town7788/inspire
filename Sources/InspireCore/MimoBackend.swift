import Foundation
import Security

// MARK: - KeychainStore 协议

public protocol KeychainStore: Sendable {
    func setSecret(_ value: String, account: String) throws
    func getSecret(account: String) throws -> String?
    func deleteSecret(account: String) throws
}

public enum KeychainError: Error, Equatable, CustomStringConvertible {
    case osStatus(OSStatus)
    case unexpectedData

    public var description: String {
        switch self {
        case .osStatus(let s): "Keychain OSStatus \(s)"
        case .unexpectedData: "Keychain returned unexpected data"
        }
    }
}

/// 真实 SecItem 实现（service = bundle/固定名，account 区分 key 等）。
public struct SecItemKeychainStore: KeychainStore {
    public let service: String

    public init(service: String = "com.inspire.ai") {
        self.service = service
    }

    public func setSecret(_ value: String, account: String) throws {
        let data = Data(value.utf8)
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let update: [String: Any] = [kSecValueData as String: data]
        var status = SecItemUpdate(base as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var add = base
            add[kSecValueData as String] = data
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError.osStatus(status) }
    }

    public func getSecret(account: String) throws -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainError.osStatus(status) }
        guard let data = item as? Data, let secret = String(data: data, encoding: .utf8)
        else {
            throw KeychainError.unexpectedData
        }
        return secret
    }

    public func deleteSecret(account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.osStatus(status)
        }
    }
}

/// 内存假件（测试 / 离线开发）。
public final class InMemoryKeychainStore: KeychainStore, @unchecked Sendable {
    private let lock = NSLock()
    private var secrets: [String: String] = [:]

    public init() {}

    public func setSecret(_ value: String, account: String) throws {
        lock.lock()
        defer { lock.unlock() }
        secrets[account] = value
    }

    public func getSecret(account: String) throws -> String? {
        lock.lock()
        defer { lock.unlock() }
        return secrets[account]
    }

    public func deleteSecret(account: String) throws {
        lock.lock()
        defer { lock.unlock() }
        secrets.removeValue(forKey: account)
    }
}

// MARK: - 请求/解析纯函数（S2.1 可测）

public enum MimoBackendError: Error, Equatable, CustomStringConvertible {
    case notConfigured(String)
    case httpStatus(Int, body: String)
    case emptyResponse
    case invalidJSON(String)
    case missingMessageContent
    case invalidImageData(String)
    case osUnsupported(String)

    public var description: String {
        switch self {
        case .notConfigured(let what): "MimoBackend not configured: \(what)"
        case .httpStatus(let code, let body): "HTTP \(code): \(body)"
        case .emptyResponse: "Empty response body"
        case .invalidJSON(let detail): "Invalid JSON: \(detail)"
        case .missingMessageContent: "Response missing message content"
        case .invalidImageData(let detail): "Image encode failed: \(detail)"
        case .osUnsupported(let what): "Cloud tagging unsupported: \(what)"
        }
    }
}

public struct ChatRequest: Equatable, Sendable {
    public var model: String
    public var messages: [[String: AnyCodableValue]]
    public var temperature: Double?

    public init(model: String, messages: [[String: AnyCodableValue]], temperature: Double? = nil) {
        self.model = model
        self.messages = messages
        self.temperature = temperature
    }

    public func toJSON() -> [String: AnyCodableValue] {
        var obj: [String: AnyCodableValue] = [
            "model": .string(model),
            "messages": .array(messages.map { .object($0) }),
        ]
        if let temperature {
            obj["temperature"] = .number(temperature)
        }
        return obj
    }
}

/// 轻量 JSON 值（请求构造用；AIAnalysis 仍走 Codable）。
public enum AnyCodableValue: Equatable, Sendable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case array([AnyCodableValue])
    case object([String: AnyCodableValue])
    case null

    public func encode() -> Any {
        switch self {
        case .string(let s): return s
        case .number(let n): return n
        case .bool(let b): return b
        case .array(let a): return a.map { $0.encode() }
        case .object(let o): return o.mapValues { $0.encode() }
        case .null: return NSNull()
        }
    }

    public static func from(_ any: Any) -> AnyCodableValue {
        switch any {
        case let s as String: return .string(s)
        case let n as NSNumber:
            // NSNumber 桥接 Bool 也是 NSNumber；优先按 Bool 解。
            if CFGetTypeID(n) == CFBooleanGetTypeID() {
                return .bool(n.boolValue)
            }
            return .number(n.doubleValue)
        case let a as [Any]: return .array(a.map { AnyCodableValue.from($0) })
        case let o as [String: Any]: return .object(o.mapValues { AnyCodableValue.from($0) }
        )
        case is NSNull: return .null
        default: return .null
        }
    }
}

public enum MimoRequestBuilder {
    public static let defaultModel = "mimo-v2.6-flash"
    public static let defaultBaseURL = "https://token-plan-cn.xiaomimimo.com/v1"
    public static let apiKeyAccount = "mimo-api-key"

    /// `data:image/png;base64,...` URL。
    public static func imageDataURL(imageData: Data, mimeType: String = "image/png") throws -> String {
        guard !imageData.isEmpty else {
            throw MimoBackendError.invalidImageData("empty image data")
        }
        return "data:\(mimeType);base64,\(imageData.base64EncodedString())"
    }

    /// chat/completions 端点（baseURL 可带或不带尾斜杠 /v1）。
    public static func endpointURL(baseURL: String) throws -> URL {
        var base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty else { throw MimoBackendError.notConfigured("baseURL") }
        while base.hasSuffix("/") { base.removeLast() }
        // 已含 /chat/completions 时不再拼接。
        if base.hasSuffix("/chat/completions") {
            guard let url = URL(string: base) else {
                throw MimoBackendError.notConfigured("baseURL")
            }
            return url
        }
        let joined = base + "/chat/completions"
        guard let url = URL(string: joined) else {
            throw MimoBackendError.notConfigured("baseURL: \(joined)")
        }
        return url
    }

    /// 构造 messages：user 内容 = [text, image_url]。
    public static func buildMessages(
        prompt: String, imageDataURL: String
    ) -> [[String: AnyCodableValue]] {
        let textPart: [String: AnyCodableValue] = [
            "type": .string("text"),
            "text": .string(prompt),
        ]
        let imagePart: [String: AnyCodableValue] = [
            "type": .string("image_url"),
            "image_url": .object(["url": .string(imageDataURL)]),
        ]
        let message: [String: AnyCodableValue] = [
            "role": .string("user"),
            "content": .array([.object(textPart), .object(imagePart)]),
        ]
        return [message]
    }

    public static func buildRequestBody(
        model: String, prompt: String, imageDataURL: String, temperature: Double? = nil
    ) -> ChatRequest {
        ChatRequest(
            model: model,
            messages: buildMessages(prompt: prompt, imageDataURL: imageDataURL),
            temperature: temperature)
    }

    public static func encodeBody(_ request: ChatRequest) throws -> Data {
        let payload = AnyCodableValue.object(request.toJSON()).encode()
        guard JSONSerialization.isValidJSONObject(payload),
            let data = try? JSONSerialization.data(withJSONObject: payload)
        else {
            throw MimoBackendError.invalidJSON("request not serializable")
        }
        return data
    }
}

// MARK: - 响应解析容错

public enum MimoResponseParser {
    /// 剥离 ```json / ``` 代码块，取首个平衡 JSON 对象。
    public static func extractJSONText(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // 代码块剥离
        if let start = text.range(of: "```") {
            var body = String(text[start.upperBound...])
            if body.lowercased().hasPrefix("json") {
                body = String(body.dropFirst(4))
            }
            if let end = body.range(of: "```") {
                body = String(body[..<end.lowerBound])
            }
            text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // 首个 { 到配对 }
        if let open = text.firstIndex(of: "{") {
            var depth = 0
            var inString = false
            var escape = false
            for i in text.indices {
                if i < open { continue }
                let ch = text[i]
                if escape {
                    escape = false
                    continue
                }
                if ch == "\\" {
                    escape = true
                    continue
                }
                if ch == "\"" {
                    inString.toggle()
                    continue
                }
                if inString { continue }
                if ch == "{" { depth += 1 }
                if ch == "}" {
                    depth -= 1
                    if depth == 0 {
                        return String(text[open...i])
                    }
                }
            }
        }
        return text
    }

    /// 从 OpenAI 兼容 chat 响应抽 content 文本。
    public static func extractContent(fromResponseData data: Data) throws -> String {
        guard !data.isEmpty else { throw MimoBackendError.emptyResponse }
        guard
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let choices = obj["choices"] as? [[String: Any]],
            let first = choices.first
        else {
            let preview = String(decoding: data.prefix(200), as: UTF8.self)
            throw MimoBackendError.invalidJSON("choices missing: \(preview)")
        }
        // content 可能是 string 或 [{type,text}]
        if let message = first["message"] as? [String: Any] {
            if let content = message["content"] as? String {
                return content
            }
            if let parts = message["content"] as? [[String: Any]] {
                let joined = parts.compactMap { $0["text"] as? String }.joined()
                if !joined.isEmpty { return joined }
            }
        }
        if let text = first["text"] as? String { return text }
        throw MimoBackendError.missingMessageContent
    }

    /// 容错解析为 AIAnalysis：代码块剥离 + 字段级缺省；backend 由调用方注入（模型不回写）。
    public static func parseAnalysis(fromContent content: String, backend: String) throws -> AIAnalysis {
        let jsonText = extractJSONText(content)
        let obj: [String: Any]
        do {
            guard let parsed = try JSONSerialization.jsonObject(
                with: Data(jsonText.utf8)) as? [String: Any]
            else {
                throw MimoBackendError.invalidJSON("content is not a JSON object")
            }
            obj = parsed
        } catch let error as MimoBackendError {
            throw error
        } catch {
            throw MimoBackendError.invalidJSON("\(error)")
        }
        var patched = obj
        patched["backend"] = backend
        guard let data = try? JSONSerialization.data(withJSONObject: patched) else {
            throw MimoBackendError.invalidJSON("patch failed")
        }
        do {
            return try JSONDecoder().decode(AIAnalysis.self, from: data)
        } catch {
            throw MimoBackendError.invalidJSON("\(error)")
        }
    }
}

// MARK: - MimoBackend

public struct MimoBackendConfig: Sendable {
    public var baseURL: String
    public var model: String
    public var timeout: TimeInterval

    public init(
        baseURL: String = MimoRequestBuilder.defaultBaseURL,
        model: String = MimoRequestBuilder.defaultModel,
        timeout: TimeInterval = 60
    ) {
        self.baseURL = baseURL
        self.model = model
        self.timeout = timeout
    }
}

/// OpenAI 兼容 vision 后端：POST {baseURL}/chat/completions。
/// key 只从 Keychain 读取，不落 UserDefaults。
public struct MimoBackend: AIVisionBackend {
    public let config: MimoBackendConfig
    private let keychain: any KeychainStore
    private let session: URLSession
    private let promptBuilder: @Sendable (URL) throws -> String

    public var backendID: String { config.model }

    public init(
        config: MimoBackendConfig = MimoBackendConfig(),
        keychain: any KeychainStore,
        session: URLSession = .shared,
        promptBuilder: @escaping @Sendable (URL) throws -> String = { url in
            try PromptBuilder.fullPrompt(forImageAt: url)
        }
    ) {
        self.config = config
        self.keychain = keychain
        self.session = session
        self.promptBuilder = promptBuilder
    }

    public func analyze(imageURL: URL) async throws -> AIAnalysis {
        guard #available(macOS 12.0, *) else {
            throw MimoBackendError.osUnsupported(PlatformGate.requiresMacOS12)
        }
        guard let apiKey = try keychain.getSecret(account: MimoRequestBuilder.apiKeyAccount),
            !apiKey.isEmpty
        else {
            throw MimoBackendError.notConfigured("api key")
        }
        let imageData = try Data(contentsOf: imageURL)
        let mime = Self.mimeType(forPath: imageURL.path)
        let dataURL = try MimoRequestBuilder.imageDataURL(imageData: imageData, mimeType: mime)
        let prompt = try promptBuilder(imageURL)
        let body = try MimoRequestBuilder.encodeBody(
            MimoRequestBuilder.buildRequestBody(
                model: config.model, prompt: prompt, imageDataURL: dataURL))

        let endpoint = try MimoRequestBuilder.endpointURL(baseURL: config.baseURL)
        var request = URLRequest(url: endpoint, timeoutInterval: config.timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = body

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw MimoBackendError.httpStatus(-1, body: "non-HTTP response")
        }
        guard (200..<300).contains(http.statusCode) else {
            let text = String(decoding: data.prefix(500), as: UTF8.self)
            throw MimoBackendError.httpStatus(http.statusCode, body: text)
        }
        let content = try MimoResponseParser.extractContent(fromResponseData: data)
        var analysis = try MimoResponseParser.parseAnalysis(
            fromContent: content, backend: config.model)
        analysis.status = .done
        analysis.analyzedAt = Date.nowMs
        return analysis
    }

    private static func mimeType(forPath path: String) -> String {
        let ext = (path as NSString).pathExtension.lowercased()
        switch ext {
        case "jpg", "jpeg": return "image/jpeg"
        case "webp": return "image/webp"
        case "gif": return "image/gif"
        default: return "image/png"
        }
    }
}
