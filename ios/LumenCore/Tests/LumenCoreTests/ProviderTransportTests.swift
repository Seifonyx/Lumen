import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import LumenCore

private final class TransportCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [String: URLRequest] = [:]
    private var stopped = false
    func record(_ request: URLRequest) { lock.withLock { requests[request.url!.host!] = request } }
    func read(_ host: String) -> URLRequest? { lock.withLock { requests[host] } }
    func stop() { lock.withLock { stopped = true } }
    func didStop() -> Bool { lock.withLock { stopped } }
}
private final class TransportURLProtocol: URLProtocol {
    static let capture = TransportCapture()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var captured = request
        if captured.httpBody == nil, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(contentsOf: buffer.prefix(count))
            }
            captured.httpBody = data
        }
        Self.capture.record(captured)
        let denied = request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-denied-secret"
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: denied ? 401 : 200, httpVersion: nil, headerFields: ["Content-Type": "text/event-stream"])!, cacheStoragePolicy: .notAllowed)
        if denied {
            client?.urlProtocol(self, didLoad: Data("fixture-denied-secret echoed by server".utf8))
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let host = request.url!.host!
        let mode = request.value(forHTTPHeaderField: "Authorization") ?? request.value(forHTTPHeaderField: "x-api-key")
            ?? request.value(forHTTPHeaderField: "x-goog-api-key") ?? ""
        var events: [String]
        if host == "generativelanguage.googleapis.com" {
            events = [#"{"candidates":[{"content":{"parts":[{"text":"Hello 👋"}]}}]}"#]
            if mode.hasSuffix("fixture-thought") { events.insert(#"{"candidates":[{"content":{"parts":[{"text":"Pondering","thought":true}]}}]}"#, at: 0) }
        } else if host == "api.anthropic.com" {
            events = [#"{"type":"content_block_delta","delta":{"type":"text_delta","text":"Hello 👋"}}"#]
            if mode.hasSuffix("fixture-thought") { events.insert(#"{"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"Pondering"}}"#, at: 0) }
        } else if mode.hasSuffix("fixture-thought") {
            events = [#"{"choices":[{"delta":{"reasoning_content":"Pondering"}}]}"#, #"{"choices":[{"delta":{"content":"Hello 👋"}}]}"#]
        } else if mode.hasSuffix("fixture-think-tags") {
            events = [#"{"choices":[{"delta":{"content":"<thi"}}]}"#, #"{"choices":[{"delta":{"content":"nk>Ponder"}}]}"#,
                      #"{"choices":[{"delta":{"content":"ing</th"}}]}"#, #"{"choices":[{"delta":{"content":"ink>\n\nHello 👋"}}]}"#]
        } else if mode.hasSuffix("fixture-stream-429") {
            events = [#"{"error":{"code":429,"message":"fixture-secret-detail"}}"#]
        } else { events = [#"{"choices":[{"delta":{"content":"Hello 👋"}}]}"#] }
        for event in events { client?.urlProtocol(self, didLoad: Data(("data: " + event + "\r\n\r\n").utf8)) }
        if request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-hold" { return }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { if request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-hold" { Self.capture.stop() } }
}
#if !canImport(FoundationNetworking)
extension TransportURLProtocol: @unchecked Sendable {}
#endif

@Suite(.serialized) struct ProviderTransportTests {
    private func client() -> OpenAICompatibleStreamingClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [TransportURLProtocol.self]
        return OpenAICompatibleStreamingClient(urlSession: URLSession(configuration: config))
    }
    private static let directProviders = AIProviderID.allCases.filter { $0 != .cloudflare }

    @Test(arguments: directProviders) func routesHeadersBodiesAndStreamToTheChosenProvider(_ provider: AIProviderID) async throws {
        let model = AIModel(id: "fixture-model", name: "Fixture", providerId: provider.rawValue)
        let messages = [ChatMessage(role: .system, content: "Instructions"), ChatMessage(role: .user, content: "Question")]
        let stream = try await client().stream(messages: messages, model: model, apiKey: "fixture-key")
        var text = ""
        for try await token in stream { text += token }
        #expect(text == "Hello 👋")
        let base = try #require(URL(string: provider.base))
        let request = try #require(TransportURLProtocol.capture.read(base.host!))
        let data = try #require(request.httpBody)
        let object = try JSONSerialization.jsonObject(with: data)
        let body = try #require(object as? [String: Any])
        switch provider.wire {
        case .gemini:
            #expect(request.value(forHTTPHeaderField: "x-goog-api-key") == "fixture-key")
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            #expect(request.url?.path.hasSuffix("/models/fixture-model:streamGenerateContent") == true)
            #expect(body["systemInstruction"] != nil)
            #expect((body["contents"] as? [[String: Any]])?.count == 1)
        case .anthropic:
            #expect(request.value(forHTTPHeaderField: "x-api-key") == "fixture-key")
            #expect(request.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01")
            #expect(request.url?.path == "/v1/messages")
            #expect(body["system"] as? String == "Instructions")
            #expect((body["messages"] as? [[String: Any]])?.count == 1)
        case .openAI:
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-key")
            #expect(request.url?.path == base.path + "/chat/completions")
            #expect((body["messages"] as? [[String: Any]])?.count == 2)
            #expect(body["model"] as? String == "fixture-model")
        }
    }

    @Test func cloudflareUsesTheAccountsOwnEndpointAndNeedsOne() async throws {
        let credential = ProviderCredential(key: "k", accountID: String(repeating: "a", count: 32))
        let base = try #require(credential.base(for: .cloudflare))
        #expect(base == "https://api.cloudflare.com/client/v4/accounts/" + String(repeating: "a", count: 32) + "/ai/v1")
        #expect(ProviderCredential(key: "k", accountID: "not-an-account").base(for: .cloudflare) == nil)
        let model = AIModel(id: "@cf/meta/llama", name: "Llama", providerId: "cloudflare", endpoint: base)
        var text = ""
        for try await token in try await client().stream(messages: [ChatMessage(role: .user, content: "Hi")], model: model, apiKey: "fixture-key") { text += token }
        #expect(text == "Hello 👋")
        let request = try #require(TransportURLProtocol.capture.read("api.cloudflare.com"))
        #expect(request.url?.path == "/client/v4/accounts/" + String(repeating: "a", count: 32) + "/ai/v1/chat/completions")
        await #expect(throws: ProviderRequestError.self) {
            _ = try await client().stream(messages: [], model: AIModel(id: "m", name: "m", providerId: "cloudflare"), apiKey: "k")
        }
    }

    @Test func alibabaAcceptsOnlyOfficialEndpoints() {
        #expect(ProviderCredential(key: "k").base(for: .alibaba) == AIProviderID.alibaba.base)
        #expect(ProviderCredential(key: "k", endpoint: "https://dashscope-us.aliyuncs.com/compatible-mode/v1").base(for: .alibaba) != nil)
        #expect(ProviderCredential(key: "k", endpoint: "https://evil.example.com/compatible-mode/v1").base(for: .alibaba) == nil)
        #expect(ProviderCredential(key: "k", endpoint: "http://dashscope.aliyuncs.com/compatible-mode/v1").base(for: .alibaba) == nil)
    }

    @Test(arguments: [AIProviderID.groq, .gemini, .anthropic]) func reasoningArrivesApartFromTheAnswer(_ provider: AIProviderID) async throws {
        let model = AIModel(id: provider == .gemini ? "gemini-2.5-flash" : "fixture-model", name: "Fixture", providerId: provider.rawValue)
        var chunks: [ReplyChunk] = []
        for try await chunk in try await client().streamChunks(messages: [ChatMessage(role: .user, content: "Hi")], model: model, apiKey: "fixture-thought") {
            chunks.append(chunk)
        }
        #expect(chunks == [.reasoning("Pondering"), .text("Hello 👋")])
        if provider == .gemini {
            let body = try #require(TransportURLProtocol.capture.read("generativelanguage.googleapis.com")?.httpBody)
            let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
            #expect(((json["generationConfig"] as? [String: Any])?["thinkingConfig"] as? [String: Any])?["includeThoughts"] as? Bool == true)
        }
    }

    @Test func inlineThinkTagsBecomeReasoningEvenAcrossChunks() async throws {
        var reasoning = "", text = ""
        for try await chunk in try await client().streamChunks(messages: [ChatMessage(role: .user, content: "Hi")], model: AIModel.defaults[3], apiKey: "fixture-think-tags") {
            switch chunk { case .reasoning(let r): reasoning += r; case .text(let t): text += t; case .sources, .waiting, .cutOff: break }
        }
        #expect(reasoning == "Pondering")
        #expect(text == "Hello 👋")
    }

    @Test func aLimitReportedInsideTheStreamIsAnHTTPErrorWithoutItsText() async {
        do {
            for try await _ in try await client().stream(messages: [], model: AIModel.defaults[3], apiKey: "fixture-stream-429") {}
            Issue.record("Expected a limit")
        } catch {
            #expect(ReplyFailure.classify(error) == .rateLimited)
            #expect(!error.localizedDescription.contains("fixture-secret-detail"))
        }
    }

    @Test func thinkTagSplitterPassesOrdinaryTextThrough() {
        var splitter = ThinkTagSplitter()
        #expect(splitter.split("<") == [])
        #expect(splitter.split("b>bold") == [.text("<b>bold")])
        #expect(splitter.split(" more") == [.text(" more")])
        var thinking = ThinkTagSplitter()
        #expect(thinking.split("<think>abc</think>Hi") == [.reasoning("abc"), .text("Hi")])
        #expect(thinking.split(" there") == [.text(" there")])
    }

    @Test func httpErrorsNeverEchoTheProviderResponseBody() async {
        do {
            let stream = try await client().stream(messages: [], model: AIModel.defaults[3], apiKey: "fixture-denied-secret")
            for try await _ in stream {}
            Issue.record("Expected rejected key")
        } catch {
            #expect(error.localizedDescription.contains("didn't accept this API key"))
            #expect(!error.localizedDescription.contains("fixture-denied-secret"))
        }
    }
    @Test func cancellingConsumerCancelsTheHTTPTask() async throws {
        let stream = try await client().stream(messages: [], model: AIModel.defaults[3], apiKey: "fixture-hold")
        let consumer = Task { for try await _ in stream {} }
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while TransportURLProtocol.capture.read("api.openai.com")?.value(forHTTPHeaderField: "Authorization") != "Bearer fixture-hold", ContinuousClock.now < deadline { await Task.yield() }
        consumer.cancel()
        _ = await consumer.result
        while !TransportURLProtocol.capture.didStop(), ContinuousClock.now < deadline { await Task.yield() }
        #expect(TransportURLProtocol.capture.didStop())
    }
}
