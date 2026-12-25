import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import LumenCore

/// Stands in for Tavily, by key, and for providers at their limit, by host.
private final class LimitProtocol: URLProtocol {
    nonisolated(unsafe) static var queries: [[String: Any]] = []
    static let lock = NSLock()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable { let n = stream.read(&buffer, maxLength: 4096); if n <= 0 { break }; body.append(contentsOf: buffer.prefix(n)) }
        }
        let key = request.value(forHTTPHeaderField: "Authorization") ?? ""
        switch (request.url!.host!, key) {
        case ("api.tavily.com", "Bearer good"):
            Self.lock.withLock { Self.queries.append((try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]) }
            answer(200, #"{"results":[{"title":"Cairo news","url":"https://news.test/a","content":"The bridge opened on Friday."},{"title":"","url":"https://b.test/x","content":"It is 2 km long."},{"title":"Bad","url":"javascript:alert(1)","content":"no"},{"title":"Empty","url":"https://c.test","content":" "}]}"#)
        case ("api.tavily.com", "Bearer empty"): answer(200, #"{"results":[]}"#)
        case ("api.tavily.com", "Bearer spent"): answer(432, "{}")
        case ("api.tavily.com", "Bearer down"): answer(500, "")
        case ("api.tavily.com", _): answer(401, "{}")
        case ("generativelanguage.googleapis.com", _):
            answer(429, #"{"error":{"code":429,"message":"You exceeded your current quota","status":"RESOURCE_EXHAUSTED","details":[{"@type":"type.googleapis.com/google.rpc.QuotaFailure","violations":[{"quotaId":"GenerateRequestsPerDayPerProjectPerModel-FreeTier","quotaValue":"20"}]},{"@type":"type.googleapis.com/google.rpc.RetryInfo","retryDelay":"34s"}]}}"#)
        case ("api.groq.com", _): answer(429, #"{"error":{"message":"Rate limit reached for model on requests per day (RPD): Limit 100, Used 100. Please try again in 14m24s."}}"#)
        default: answer(429, "busy")
        }
    }
    override func stopLoading() {}
    private func answer(_ status: Int, _ body: String) {
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
private func session() -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [LimitProtocol.self]
    return URLSession(configuration: config)
}

/// Answers every request, keeping what it was sent. Google's own search is refused as its free plan does.
private final class Recorder: AIStreamingClient, @unchecked Sendable {
    struct Call { let model: String, messages: [ChatMessage], search: Bool }
    private let lock = NSLock()
    private var log: [Call] = []
    var calls: [Call] { lock.withLock { log } }
    func stream(messages: [ChatMessage], model: AIModel, apiKey: String) async throws -> AsyncThrowingStream<String, Error> { fatalError() }
    func streamChunks(messages: [ChatMessage], model: AIModel, apiKey: String, tools: ReplyTools) async throws -> AsyncThrowingStream<ReplyChunk, Error> {
        lock.withLock { log.append(Call(model: model.id, messages: messages, search: tools.search)) }
        let shortening = messages.last?.content.contains("You are shortening a long conversation") == true
        let planning = messages.last?.content.contains("You are planning web research") == true
        return AsyncThrowingStream { continuation in
            if tools.search { continuation.finish(throwing: ProviderRequestError.http(429, "Google Gemini")); return }
            continuation.yield(.text(shortening ? "SUMMARY: the user is planning a trip to Aswan in March with four people." : planning ? #"["bridge opening date", "bridge length"]"# : "ok"))
            continuation.finish()
        }
    }
}

@Suite(.serialized) @MainActor struct ReliableAnswersTests {
    private let gemini = AIModel(id: "gemini-helium", name: "Gemini Helium", providerId: "gemini", contextWindow: 1_048_576)
    private let small = AIModel(id: "small", name: "Small", providerId: "mistral", contextWindow: 8_000)

    private func engine(_ client: Recorder, _ model: AIModel, search key: String? = nil) -> ChatEngine {
        let engine = ChatEngine(client: client, store: MemoryConversationStore(), attachmentStore: MemoryAttachmentStore())
        engine.health = ModelHealth()
        engine.webTools = true
        if let key { let shared = session(); engine.webSearcher = { WebSearcher(key: key, session: shared) } }
        engine.selectModel(model)
        return engine
    }

    // MARK: Models

    @Test func todaysFreeGeminiModelsAreKnown() throws {
        func gemini(_ id: String) -> AIModel { AIModel(id: id, name: id, providerId: "gemini", contextWindow: 1_048_576) }
        for id in ["gemini-helium", "gemini-4-hydrogen", "gemini-3.8-flash", "gemini-3.5-flash-lite"] { #expect(gemini(id).isFree, "\(id)"); #expect(gemini(id).thinks, "\(id)") }
        for id in ["gemini-4-neon", "gemini-4-carbon", "gemini-3.1-pro-preview"] { #expect(!gemini(id).isFree, "\(id)") }
        #expect(!AIModel(id: "gpt-oss-120b", name: "", providerId: "cerebras").isFree)
        #expect(!AIProviderID.cerebras.freeTier)
        let models = ["gemini-3.8-flash", "gemini-helium", "gemini-4-hydrogen", "gemini-3.5-flash-lite"].map(gemini)
        let hard = try #require(AutoRouter.plan(text: "Prove step by step that the square root of 2 is irrational", hasImage: false, conversationCharacters: 0, models: models))
        #expect(hard.model.id == "gemini-helium")
        // Small talk doesn't spend the few free messages of the strongest models.
        let quick = try #require(AutoRouter.plan(text: "hello", hasImage: false, conversationCharacters: 0, models: models))
        #expect(quick.model.id == "gemini-3.5-flash-lite")
    }

    // MARK: Limits

    private func body(_ text: String) -> Any? { try? JSONSerialization.jsonObject(with: Data(text.utf8)) }

    @Test func limitsSayWhenTheyLift() throws {
        let now = Date(timeIntervalSince1970: 1_798_200_000) // 2026-12-25 12:00 UTC, 04:00 Pacific
        let google = try #require(UsageLimit.read(.gemini, body: body(#"{"error":{"message":"quota","details":[{"violations":[{"quotaId":"GenerateRequestsPerDayPerProjectPerModel-FreeTier"}]},{"retryDelay":"34s"}]}}"#), now: now))
        #expect(google.daily && google.until == now.addingTimeInterval(20 * 3600))
        let minute = try #require(UsageLimit.read(.gemini, body: body(#"{"error":{"message":"quota","details":[{"violations":[{"quotaId":"GenerateRequestsPerMinutePerProjectPerModel"}]},{"retryDelay":"34.5s"}]}}"#), now: now))
        #expect(!minute.daily && minute.until == now.addingTimeInterval(34.5))
        let groq = try #require(UsageLimit.read(.groq, body: body(#"{"error":{"message":"Limit on tokens per day (TPD). Please try again in 1h2m3.5s. Need more?"}}"#), now: now))
        #expect(groq.daily && groq.until == now.addingTimeInterval(3723.5))
        let router = try #require(UsageLimit.read(.openrouter, body: body(#"{"error":{"message":"Rate limit exceeded: free-models-per-day","metadata":{"headers":{"X-RateLimit-Reset":"1798243200000"}}}}"#), now: now))
        #expect(router.daily && router.wholeProvider && router.until == Date(timeIntervalSince1970: 1_798_243_200))
        #expect(UsageLimit.read(.mistral, body: body("{}"), header: { $0 == "retry-after" ? "9" : nil }, now: now)?.until == now.addingTimeInterval(9))
        #expect(UsageLimit.read(.mistral, body: nil, now: now) == nil)
    }

    @Test func aUsedUpModelIsSkippedUntilItsLimitLiftsEvenAfterRelaunch() throws {
        final class Store: ModelHealthStore, @unchecked Sendable { var data: Data?; func load() -> Data? { data }; func save(_ data: Data) { self.data = data } }
        let store = Store(), now = Date(), later = now.addingTimeInterval(5 * 3600)
        let groq = AIModel(id: "llama", name: "Llama", providerId: "groq")
        ModelHealth(store: store).noteLimit(gemini, UsageLimit(until: later, daily: true), at: now)
        let health = ModelHealth(store: store), snapshot = health.snapshot(at: now)
        #expect(snapshot.isCooling(gemini, at: now) && snapshot.limitedUntil(gemini, at: now) == later)
        #expect(!snapshot.isCooling(AIModel(id: "gemini-3.8-flash", name: "", providerId: "gemini"), at: now), "another model has its own allowance")
        let layout = ModelLayout(name: "L", models: [gemini.key, groq.key])
        #expect(layout.reachable(in: [gemini, groq], health: snapshot, now: now) == [groq])
        #expect(health.snapshot(at: later + 1).limitedUntil(gemini, at: later + 1) == nil)
        // OpenRouter's free models share one allowance; a new key clears it.
        let free = AIModel(id: "a/b:free", name: "", providerId: "openrouter"), other = AIModel(id: "c/d:free", name: "", providerId: "openrouter")
        health.noteLimit(free, UsageLimit(until: later, daily: true, wholeProvider: true), at: now)
        #expect(health.snapshot(at: now).isCooling(other, at: now))
        health.forgiveProvider("openrouter")
        #expect(!health.snapshot(at: now).isCooling(other, at: now))
    }

    @Test func aLimitErrorIsReadFromTheAnswer() async {
        let client = OpenAICompatibleStreamingClient(urlSession: session())
        for (model, daily) in [(gemini, true), (AIModel(id: "llama", name: "L", providerId: "groq"), true)] {
            await #expect(performing: { for try await _ in try await client.streamChunks(messages: [ChatMessage(role: .user, content: "Hi")], model: model, apiKey: "k") {} },
                          throws: { if case ProviderRequestError.limited(_, let limit) = $0 { limit.daily == daily && limit.until > Date() } else { false } })
        }
        await #expect(performing: { for try await _ in try await client.streamChunks(messages: [ChatMessage(role: .user, content: "Hi")], model: small, apiKey: "k") {} },
                      throws: { if case ProviderRequestError.http(429, _) = $0 { true } else { false } })
    }

    // MARK: Web search

    @Test func tavilySearchesForEveryModel() async throws {
        for model in [small, gemini] {
            LimitProtocol.lock.withLock { LimitProtocol.queries = [] }
            let client = Recorder(), engine = engine(client, model, search: "good")
            await engine.submit(prompt: "What's the latest news in Cairo today?", apiKey: "k")?.value
            let call = try #require(client.calls.first)
            #expect(client.calls.count == 1 && !call.search, "no other model is needed")
            let brief = try #require(call.messages.first { $0.id == "lumen-search" }?.content)
            #expect(brief.contains("[1] Cairo news\nThe bridge opened on Friday.") && brief.contains("[2] https://b.test/x"))
            #expect(engine.currentConversation.messages.last?.sources?.map(\.url) == ["https://news.test/a", "https://b.test/x"])
            #expect(engine.currentConversation.messages.last?.notices == nil)
            let query = try #require(LimitProtocol.lock.withLock { LimitProtocol.queries.first })
            #expect(query["query"] as? String == "What's the latest news in Cairo today?")
        }
        #expect(WebSearcher.query("and tomorrow?", previous: "Weather in Cairo today") == "Weather in Cairo today and tomorrow?")
        #expect(WebSearcher.query(String(repeating: "word ", count: 200), previous: "x").count <= 380)
    }

    @Test func aFailedSearchStillAnswersAndSaysSo() async {
        for (key, words) in [("spent", "used up"), ("down", "reached"), ("wrong", "key")] {
            let client = Recorder(), engine = engine(client, small, search: key)
            await engine.submit(prompt: "latest news today", apiKey: "k")?.value
            #expect(engine.currentConversation.messages.last?.content == "ok")
            #expect(engine.currentConversation.messages.last?.notices?.first?.contains(words) == true, "\(key)")
        }
    }

    @Test func withoutAKeyGeminiAnswersEvenWhenItsSearchIsRefused() async {
        let client = Recorder(), engine = engine(client, gemini)
        await engine.submit(prompt: "latest news today", apiKey: "k")?.value
        #expect(client.calls.map(\.search) == [true, false])
        #expect(engine.currentConversation.messages.last?.content == "ok")
        #expect(engine.currentConversation.messages.last?.notices?.first?.contains("Tavily") == true)
        #expect(engine.health?.snapshot().isCooling(gemini) == false, "the model itself isn't at its limit")
    }

    @Test func researchWorksWithAnyModel() async throws {
        LimitProtocol.lock.withLock { LimitProtocol.queries = [] }
        let client = Recorder(), engine = engine(client, AIModel(id: "big", name: "Big", providerId: "mistral", contextWindow: 128_000), search: "good")
        await engine.submit(prompt: "Tell me about the bridge", apiKey: "k", research: true)?.value
        let reply = try #require(engine.currentConversation.messages.last)
        #expect(reply.research?.phase == .done && reply.research?.steps.map(\.status) == [.done, .done])
        #expect(reply.sources?.count == 2)
        let brief = try #require(client.calls.last?.messages.last?.content)
        #expect(brief.contains("From https://news.test/a\nThe bridge opened on Friday.") && brief.contains("[1] Cairo news — https://news.test/a"))
        #expect(LimitProtocol.lock.withLock { LimitProtocol.queries.map { $0["search_depth"] as? String } } == ["advanced", "advanced"])
        #expect(!client.calls.contains { $0.search })
    }

    // MARK: Long files and chats

    @Test func eachModelGetsAsMuchAsItCanRead() async throws {
        #expect(gemini.textBudget == 600_000 && small.textBudget == 16_000)
        #expect(AIModel(id: "gpt-oss-120b", name: "", providerId: "groq", contextWindow: 131_072).textBudget == 20_000)
        let file = ChatAttachment(name: "book.txt", kind: .text, mime: "text/plain", text: String(repeating: "كتاب ", count: 30_000))
        for (model, whole) in [(gemini, true), (small, false)] {
            let client = Recorder(), engine = engine(client, model)
            try engine.storeAttachment(file)
            await engine.submit(prompt: "Summarize this", attachmentIDs: [file.id], apiKey: "k")?.value
            let sent = try #require(client.calls.first?.messages.last?.attachments?.first?.text)
            #expect((sent == file.text) == whole)
            #expect(sent.utf8.count <= model.textBudget && !sent.contains("\u{FFFD}"))
            #expect((engine.currentConversation.messages.last?.notices?.first?.contains("book.txt") == true) == !whole)
            #expect(engine.currentConversation.messages.first?.attachments?.first?.text == file.text, "the chat keeps the whole file")
        }
        #expect(ChatAttachment.fitting(String(repeating: "é", count: 300_000)).utf8.count <= ChatAttachment.maximumText + 200)
    }

    @Test func aSmallerBackupGetsAShorterRequest() {
        let long = (0..<20).flatMap { [ChatMessage(id: "u\($0)", role: .user, content: String(repeating: "a", count: 2_000)), ChatMessage(id: "a\($0)", role: .assistant, content: String(repeating: "b", count: 2_000))] }
        let messages = [ChatMessage(id: "lumen-page-0", role: .system, content: String(repeating: "p", count: 50_000))] + long + [ChatMessage(id: "last", role: .user, content: "And now?")]
        #expect(ContextWindow.trimmed(messages, for: gemini) == messages)
        let short = ContextWindow.trimmed(messages, for: small)
        #expect(short.last?.id == "last" && short.first?.id == "lumen-page-0")
        #expect(short.reduce(0) { $0 + $1.content.utf8.count } <= small.textBudget + 4_000)
    }

    @Test func aLongChatIsShortenedOnceAndRemembered() async throws {
        let client = Recorder(), engine = engine(client, small)
        for turn in 0..<9 { await engine.submit(prompt: "Turn \(turn) " + String(repeating: "x", count: 1_700), apiKey: "k")?.value }
        #expect(!client.calls.contains { $0.messages.last?.content.contains("shortening") == true })
        await engine.submit(prompt: "Turn 9 " + String(repeating: "x", count: 1_700), apiKey: "k")?.value
        let shortened = client.calls.filter { $0.messages.last?.content.contains("shortening a long conversation") == true }
        #expect(shortened.count == 1)
        #expect(shortened.first?.messages.last?.content.contains("Turn 0") == true)
        let summary = try #require(engine.currentConversation.summary)
        #expect(summary.text.contains("Aswan"))
        #expect(client.calls.last?.messages.contains { $0.id == Recap.messageID && $0.content.contains("Aswan") } == true)
        #expect(engine.currentConversation.messages.count == 20, "the chat itself stays whole")
        // The next message uses the same summary, and only what came after it.
        await engine.submit(prompt: "Next", apiKey: "k")?.value
        let next = try #require(client.calls.last)
        #expect(client.calls.filter { $0.messages.last?.content.contains("shortening a long conversation") == true }.count == 1)
        #expect(next.messages.contains { $0.id == Recap.messageID } && !next.messages.contains { $0.content.hasPrefix("Turn 0") })
        #expect(next.messages.contains { $0.content.hasPrefix("Turn 9") })
    }

    @Test func summariesAreSharedWithTheWebAndGoStaleAfterAnEdit() throws {
        let fields: [String: Any] = ["text": "Earlier talk", "upTo": "m2", "count": 2, "saved": 900, "createdAt": 5]
        let chat = try WebChatCodec.conversation(id: "c", fields: ["title": "T", "ids": ["m1", "m2", "m3"], "summary": fields])
        let summary = try #require(chat.summary)
        #expect(summary.upTo == "m2")
        let messages = ["m1", "m2", "m3"].map { ChatMessage(id: $0, role: .user, content: $0) }
        #expect(Recap.remaining(messages, summary: summary, remoteIDs: nil).messages.map(\.id) == ["m3"])
        #expect(Recap.remaining([messages[2]], summary: summary, remoteIDs: ["m1", "m2", "m3"]).summary == summary, "an unloaded beginning is still covered")
        #expect(Recap.remaining([messages[2]], summary: summary, remoteIDs: ["m3"]).summary == nil, "the message it ended at is gone")
        var mine = chat
        mine.summary = ChatSummary(text: "Newer", upTo: "m3", count: 3, createdAt: 9)
        let remote: [String: Any] = ["ids": ["m1", "m2", "m3"], "summary": fields]
        #expect((try WebChatCodec.append(chat: mine, messageIDs: [], remote: remote, existingMessages: [:]).metadata["summary"] as? [String: Any])?["text"] as? String == "Newer")
        #expect(try WebChatCodec.append(chat: chat, messageIDs: [], remote: remote, existingMessages: [:]).metadata["summary"] == nil)
    }
}
