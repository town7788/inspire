import Foundation
import TestKit

@testable import InspireCore

// MARK: - URLProtocol stub

final class MimoURLProtocol: URLProtocol, @unchecked Sendable {
    struct Stub {
        var statusCode: Int = 200
        var body: Data = Data()
        var error: Error?
    }

    /// 加锁状态盒（与 TestKit 同模式，避免裸全局可变）。
    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var stub = Stub()
        var lastRequest: URLRequest?
        var lastBody: Data?
    }

    private static let state = State()

    static var stub: Stub {
        get {
            state.lock.lock()
            defer { state.lock.unlock() }
            return state.stub
        }
        set {
            state.lock.lock()
            defer { state.lock.unlock() }
            state.stub = newValue
        }
    }

    static var lastRequest: URLRequest? {
        state.lock.lock()
        defer { state.lock.unlock() }
        return state.lastRequest
    }

    static var lastBody: Data? {
        state.lock.lock()
        defer { state.lock.unlock() }
        return state.lastBody
    }

    static func reset() {
        state.lock.lock()
        defer { state.lock.unlock() }
        state.stub = Stub()
        state.lastRequest = nil
        state.lastBody = nil
    }

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        // URLSession 常把 httpBody 转成 stream，URLProtocol 侧需自行读取。
        var bodyData = request.httpBody
        if bodyData == nil, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = Data()
            let bufferSize = 4096
            var temp = [UInt8](repeating: 0, count: bufferSize)
            while stream.hasBytesAvailable {
                let read = stream.read(&temp, maxLength: bufferSize)
                if read <= 0 { break }
                buffer.append(temp, count: read)
            }
            bodyData = buffer
        }

        Self.state.lock.lock()
        Self.state.lastRequest = request
        Self.state.lastBody = bodyData
        let stub = Self.state.stub
        Self.state.lock.unlock()

        if let error = stub.error {
            client?.urlProtocol(self, didFailWithError: error)
            return
        }
        let response = HTTPURLResponse(
            url: request.url!, statusCode: stub.statusCode,
            httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: stub.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

enum MimoTestSupport {
    static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MimoURLProtocol.self]
        return URLSession(configuration: config)
    }

    static func chatResponse(content: String) -> Data {
        let obj: [String: Any] = [
            "choices": [
                ["message": ["role": "assistant", "content": content]]
            ]
        ]
        return try! JSONSerialization.data(withJSONObject: obj)
    }

    static func makeBackend(
        baseURL: String = "https://mimo.example/v1",
        model: String = "mimo-v2.6-flash",
        key: String? = "test-key"
    ) throws -> MimoBackend {
        let keychain = InMemoryKeychainStore()
        if let key {
            try keychain.setSecret(key, account: MimoRequestBuilder.apiKeyAccount)
        }
        return MimoBackend(
            config: MimoBackendConfig(baseURL: baseURL, model: model, timeout: 5),
            keychain: keychain,
            session: makeSession())
    }

    static func tempImage() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mimo-img-\(UUID().uuidString).png")
        try TestSupport.solidPNGData(width: 8, height: 8, r: 10, g: 20, b: 30)
            .write(to: url)
        return url
    }
}

// MARK: - 纯函数测试

struct MimoRequestTests {
    func testDefaultBaseURLIsMiMoPlatformEndpoint() {
        expectEqual(
            MimoRequestBuilder.defaultBaseURL,
            "https://token-plan-cn.xiaomimimo.com/v1")
        expectEqual(MimoRequestBuilder.defaultModel, "mimo-v2.6-flash")
        expectEqual(SettingsStore.defaultBaseURL, MimoRequestBuilder.defaultBaseURL)
    }

    func testEndpointURLAppendsChatCompletions() throws {
        let a = try MimoRequestBuilder.endpointURL(baseURL: "https://api.example.com/v1")
        expectEqual(a.absoluteString, "https://api.example.com/v1/chat/completions")
        let b = try MimoRequestBuilder.endpointURL(baseURL: "https://api.example.com/v1/")
        expectEqual(b.absoluteString, "https://api.example.com/v1/chat/completions")
        let c = try MimoRequestBuilder.endpointURL(
            baseURL: "https://api.example.com/v1/chat/completions")
        expectEqual(c.absoluteString, "https://api.example.com/v1/chat/completions")
    }

    func testEndpointURLEmptyBaseThrows() {
        do {
            _ = try MimoRequestBuilder.endpointURL(baseURL: "  ")
            fail("expected notConfigured")
        } catch {
            expectEqual(error as? MimoBackendError, .notConfigured("baseURL"))
        }
    }

    func testImageDataURLIsBase64() throws {
        let data = Data([0x89, 0x50, 0x4E, 0x47])
        let url = try MimoRequestBuilder.imageDataURL(imageData: data, mimeType: "image/png")
        expect(
            url.hasPrefix("data:image/png;base64,"),
            "data URL mime prefix")
        let b64 = String(url.dropFirst("data:image/png;base64,".count))
        expectEqual(Data(base64Encoded: b64), data)
    }

    func testRequestBodyContainsImageURLAndPrompt() throws {
        let request = MimoRequestBuilder.buildRequestBody(
            model: "mimo-v2.6-flash",
            prompt: "输出 JSON",
            imageDataURL: "data:image/png;base64,QUJD")
        let data = try MimoRequestBuilder.encodeBody(request)
        let obj = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        expectEqual(obj["model"] as? String, "mimo-v2.6-flash")
        let messages = obj["messages"] as! [[String: Any]]
        expectEqual(messages.count, 1)
        expectEqual(messages[0]["role"] as? String, "user")
        let content = messages[0]["content"] as! [[String: Any]]
        expectEqual(content.count, 2)
        expectEqual(content[0]["type"] as? String, "text")
        expectEqual(content[0]["text"] as? String, "输出 JSON")
        expectEqual(content[1]["type"] as? String, "image_url")
        let imageUrl = content[1]["image_url"] as! [String: Any]
        expectEqual(imageUrl["url"] as? String, "data:image/png;base64,QUJD")
    }

    func testParseAnalysisStripsJSONCodeBlock() throws {
        let content = """
            ```json
            {"objects":[{"label":"灯笼","confidence":0.9}],
             "style":{"labels":["国潮"],"mood":"喜庆"},
             "holiday":{"isHoliday":true,"name":"春节","evidence":["灯笼"]},
             "fonts":[{"name":"思源宋体","confidence":0.6,"note":"相似推荐"}]}
            ```
            """
        let analysis = try MimoResponseParser.parseAnalysis(
            fromContent: content, backend: "mimo-v2.6-flash")
        expectEqual(analysis.objects.first?.label, "灯笼")
        expectEqual(analysis.style?.labels, ["国潮"])
        expectEqual(analysis.holiday?.name, "春节")
        expectEqual(analysis.fonts.first?.name, "思源宋体")
        expectEqual(analysis.backend, "mimo-v2.6-flash")
    }

    func testParseAnalysisFieldLevelDefaults() throws {
        let content = #"{"objects":[{"label":"猫","confidence":0.5}]}"#
        let analysis = try MimoResponseParser.parseAnalysis(
            fromContent: content, backend: "mock")
        expectEqual(analysis.schema, 1)
        expect(analysis.style == nil, "style optional")
        expectEqual(analysis.fonts.count, 0)
        expectEqual(analysis.status, .pending, "status default pending until service sets done")
    }

    func testParseAnalysisNonJSONThrowsStructured() {
        do {
            _ = try MimoResponseParser.parseAnalysis(
                fromContent: "抱歉，我无法完成", backend: "mock")
            fail("expected invalidJSON")
        } catch let MimoBackendError.invalidJSON(detail) {
            expect(!detail.isEmpty, "detail present")
        } catch {
            fail("wrong error type: \(error)")
        }
    }

    func testExtractContentHandlesStringAndParts() throws {
        let withString = MimoTestSupport.chatResponse(content: "hello")
        expectEqual(
            try MimoResponseParser.extractContent(fromResponseData: withString), "hello")

        let parts: [String: Any] = [
            "choices": [
                ["message": ["content": [
                    ["type": "text", "text": "part1"],
                    ["type": "text", "text": "part2"],
                ]]]
            ]
        ]
        let data = try JSONSerialization.data(withJSONObject: parts)
        expectEqual(
            try MimoResponseParser.extractContent(fromResponseData: data), "part1part2")
    }

    func testExtractContentMissingChoicesThrows() {
        let junk = Data(#"{"foo":1}"#.utf8)
        do {
            _ = try MimoResponseParser.extractContent(fromResponseData: junk)
            fail("expected invalidJSON")
        } catch MimoBackendError.invalidJSON {
            // expected
        } catch {
            fail("wrong error: \(error)")
        }
    }
}

// MARK: - URLProtocol 集成

struct MimoBackendNetworkTests {
    func testRequestEncodesURLHeaderBodyAndParsesResponse() async throws {
        MimoURLProtocol.reset()
        defer { MimoURLProtocol.reset() }

        let content = #"{"objects":[{"label":"灯笼","confidence":0.9}]}"#
        MimoURLProtocol.stub = .init(
            statusCode: 200, body: MimoTestSupport.chatResponse(content: content))

        let backend = try MimoTestSupport.makeBackend()
        let image = try MimoTestSupport.tempImage()
        defer { try? FileManager.default.removeItem(at: image) }

        let analysis = try await backend.analyze(imageURL: image)

        expectEqual(analysis.objects.first?.label, "灯笼")
        expectEqual(analysis.backend, "mimo-v2.6-flash")
        expectEqual(analysis.status, .done)

        let req = try unwrap(MimoURLProtocol.lastRequest)
        expectEqual(
            req.url?.absoluteString,
            "https://mimo.example/v1/chat/completions")
        expectEqual(req.httpMethod, "POST")
        expectEqual(req.value(forHTTPHeaderField: "Content-Type"), "application/json")
        expectEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer test-key")

        let body = try unwrap(MimoURLProtocol.lastBody)
        let obj = try JSONSerialization.jsonObject(with: body) as! [String: Any]
        expectEqual(obj["model"] as? String, "mimo-v2.6-flash")
        let messages = obj["messages"] as! [[String: Any]]
        let contentParts = messages[0]["content"] as! [[String: Any]]
        let imageURLPart = contentParts[1]["image_url"] as! [String: Any]
        let dataURL = imageURLPart["url"] as! String
        expect(dataURL.hasPrefix("data:image/png;base64,"), "image as base64 data URL")
        expect(dataURL.contains("iVBOR") || dataURL.count > 30, "base64 payload present")
    }

    func testHTTPErrorSurfacesStatusAndBody() async throws {
        MimoURLProtocol.reset()
        defer { MimoURLProtocol.reset() }
        MimoURLProtocol.stub = .init(
            statusCode: 401, body: Data(#"{"error":"bad key"}"#.utf8))

        let backend = try MimoTestSupport.makeBackend()
        let image = try MimoTestSupport.tempImage()
        defer { try? FileManager.default.removeItem(at: image) }

        do {
            _ = try await backend.analyze(imageURL: image)
            fail("expected httpStatus")
        } catch let MimoBackendError.httpStatus(code, body) {
            expectEqual(code, 401)
            expect(body.contains("bad key"), "body included")
        } catch {
            fail("wrong error: \(error)")
        }
    }

    func testMissingAPIKeyThrowsNotConfigured() async throws {
        let backend = try MimoTestSupport.makeBackend(key: nil)
        let image = try MimoTestSupport.tempImage()
        defer { try? FileManager.default.removeItem(at: image) }
        do {
            _ = try await backend.analyze(imageURL: image)
            fail("expected notConfigured")
        } catch let MimoBackendError.notConfigured(what) {
            expect(what.contains("api key"), "mentions api key")
        } catch {
            fail("wrong error: \(error)")
        }
    }
}

// MARK: - Keychain 假件

struct KeychainStoreTests {
    func testInMemoryRoundTripAndDelete() throws {
        let store = InMemoryKeychainStore()
        expect(try store.getSecret(account: "a") == nil, "missing → nil")
        try store.setSecret("s3cret", account: "a")
        expectEqual(try store.getSecret(account: "a"), "s3cret")
        try store.deleteSecret(account: "a")
        expect(try store.getSecret(account: "a") == nil, "deleted → nil")
    }

    func testKeychainIsolationByAccount() throws {
        let store = InMemoryKeychainStore()
        try store.setSecret("k1", account: "one")
        try store.setSecret("k2", account: "two")
        expectEqual(try store.getSecret(account: "one"), "k1")
        expectEqual(try store.getSecret(account: "two"), "k2")
    }
}
