import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct AIModel: Identifiable, Codable, Sendable, Equatable, Hashable {
    public let id: String
    public let name: String
    public let providerId: String
    public let description: String
    /// What the provider's model list says, when it says it. Unknown values are inferred from the name.
    public var contextWindow: Int?
    public var vision: Bool?
    public var thinking: Bool?
    public var search: Bool?
    public var preview: Bool?
    /// The model's own API base, for providers whose endpoint depends on the account (Cloudflare, Alibaba).
    public var endpoint: String?
    /// Release time from the provider's list (seconds), newest first within a provider.
    public var created: Int?
    /// For models you added (`CustomModel`): what they can do, whether they're uncensored, and whose endpoint.
    public var tools: Bool?
    public var streaming: Bool?
    public var uncensored: Bool?
    public var addedByHand: Bool?
    public var endpointName: String?

    public init(id: String, name: String, providerId: String, description: String = "", contextWindow: Int? = nil,
                vision: Bool? = nil, thinking: Bool? = nil, search: Bool? = nil, preview: Bool? = nil,
                endpoint: String? = nil, created: Int? = nil) {
        self.id = id
        self.name = name
        self.providerId = providerId
        self.description = description
        self.contextWindow = contextWindow
        self.vision = vision
        self.thinking = thinking
        self.search = search
        self.preview = preview
        self.endpoint = endpoint
        self.created = created
    }

    /// One key per model across providers ("groq:llama-3.3-70b-versatile"), for health and favourites.
    public var key: String { providerId + ":" + id }
    public var provider: AIProviderID? { AIProviderID(rawValue: providerId) }

    public static let defaults: [AIModel] = [
        AIModel(id: "gemini-2.5-flash", name: "Gemini 2.5 Flash", providerId: "gemini", description: "Fast, intelligent, multimodal"),
        AIModel(id: "gemini-2.5-pro", name: "Gemini 2.5 Pro", providerId: "gemini", description: "Complex reasoning and code"),
        AIModel(id: "llama-3.3-70b", name: "Llama 3.3 70B", providerId: "groq", description: "Ultra-fast inference via Groq"),
        AIModel(id: "gpt-4o-mini", name: "GPT-4o mini", providerId: "openai", description: "Affordable fast intelligence"),
        AIModel(id: "claude-3-5-haiku", name: "Claude 3.5 Haiku", providerId: "anthropic", description: "Quick, articulate responses")
    ]
}

/// A piece of a reply: the answer itself, or a thinking model's reasoning before it.
public enum ReplyChunk: Sendable, Equatable {
    case text(String)
    case reasoning(String)
    /// The pages a searching model used, and which parts of its answer each one backs.
    case sources([WebSource], [WebCitation])
    /// The server is busy but still has the message in its queue.
    case waiting(QueuePlace)
    /// The reply ended at the server's length limit, not where the model meant to stop.
    case cutOff
}

public protocol AIStreamingClient: Sendable {
    func stream(messages: [ChatMessage], model: AIModel, apiKey: String) async throws -> AsyncThrowingStream<String, Error>
    /// The reply with any reasoning kept apart. Clients that only stream text get this for free.
    func streamChunks(messages: [ChatMessage], model: AIModel, apiKey: String) async throws -> AsyncThrowingStream<ReplyChunk, Error>
    /// The same, with tools such as web search where the model has them. Clients without tools ignore them.
    func streamChunks(messages: [ChatMessage], model: AIModel, apiKey: String, tools: ReplyTools) async throws -> AsyncThrowingStream<ReplyChunk, Error>
    /// Opens connections to these models' servers ahead of a message, so the reply starts sooner. Optional.
    func warm(_ models: [AIModel])
}

public extension AIStreamingClient {
    func streamChunks(messages: [ChatMessage], model: AIModel, apiKey: String) async throws -> AsyncThrowingStream<ReplyChunk, Error> {
        let text = try await stream(messages: messages, model: model, apiKey: apiKey)
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await piece in text { continuation.yield(.text(piece)) }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { @Sendable _ in task.cancel() }
        }
    }
    func streamChunks(messages: [ChatMessage], model: AIModel, apiKey: String, tools: ReplyTools) async throws -> AsyncThrowingStream<ReplyChunk, Error> {
        try await streamChunks(messages: messages, model: model, apiKey: apiKey)
    }
    func warm(_ models: [AIModel]) {}
}

public enum ProviderRequestError: Error, LocalizedError, Sendable {
    case unsupportedProvider(String), invalidResponse, emptyResponse, responseTooLarge
    case http(Int, String)
    case missingSetup(String)
    /// Didn't start answering within its limit, or stopped partway.
    case noAnswer(String), stalled(String)
    /// Your own endpoint can't be reached, or answers without a model list.
    case offline(String), noModelList(String)
    /// A limit the provider explained: when it lifts, and whether it's the day's.
    case limited(String, UsageLimit)
    public var errorDescription: String? {
        switch self {
        case .unsupportedProvider: "This provider is not available in this version."
        case .invalidResponse: "The provider returned an unreadable response. Try again."
        case .emptyResponse: "The provider returned no reply. Try another model."
        case .responseTooLarge: "The provider response exceeded the supported size."
        case .missingSetup(let provider): "\(provider) needs more setup. Open it in Settings › Providers."
        case .noAnswer(let provider): "\(provider) didn't start answering in time."
        case .limited(let provider, let limit): limit.message(provider)
        case .offline(let name): "\(name) is offline. Check that its server and tunnel are running and its address is current."
        case .noModelList(let name): "\(name) answered, but there's no model list at this address. Most end in /v1."
        case .stalled(let provider): "\(provider) stopped sending the reply. Try again."
        case .http(let code, let provider):
            switch code {
            case 401, 403: "\(provider) didn't accept this API key. Check that it's complete and still active."
            case 402: "\(provider) says the account is out of credit."
            case 404, 410: "This model is no longer available. Choose another model."
            case 408, 504: "\(provider) took too long to answer. Try again."
            case 429: "\(provider)'s usage limit was reached. Try again later."
            case 500...599: "\(provider) is temporarily unavailable. Try again later."
            default: "\(provider) could not complete the request (\(code))."
            }
        }
    }
}

/// Streams replies from every provider. One long-lived connection pool serves all requests, so a second message
/// to the same provider skips the connection and encryption setup, and `warm` can open it before you send.
public struct OpenAICompatibleStreamingClient: AIStreamingClient {
    private let baseURL: URL?
    private let pool: StreamingPool

    public init(baseURL: URL? = nil, urlSession: URLSession = .shared) {
        self.baseURL = baseURL
        let configuration = urlSession.configuration.copy() as! URLSessionConfiguration
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 600
        configuration.httpMaximumConnectionsPerHost = 6
        pool = StreamingPool(configuration: configuration)
    }

    public func stream(messages: [ChatMessage], model: AIModel, apiKey: String) async throws -> AsyncThrowingStream<String, Error> {
        let chunks = try await streamChunks(messages: messages, model: model, apiKey: apiKey)
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await chunk in chunks { if case .text(let text) = chunk { continuation.yield(text) } }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { @Sendable _ in task.cancel() }
        }
    }

    func apiBase(for model: AIModel) throws -> URL {
        if let baseURL { return baseURL }
        guard let provider = model.provider else { throw ProviderRequestError.unsupportedProvider(model.providerId) }
        if let endpoint = model.endpoint, let url = URL(string: endpoint) { return url }
        if provider == .cloudflare { throw ProviderRequestError.missingSetup(provider.name) }
        return URL(string: provider.base)!
    }

    public func streamChunks(messages: [ChatMessage], model: AIModel, apiKey: String) async throws -> AsyncThrowingStream<ReplyChunk, Error> {
        try await streamChunks(messages: messages, model: model, apiKey: apiKey, tools: .none)
    }

    public func streamChunks(messages: [ChatMessage], model: AIModel, apiKey: String, tools: ReplyTools) async throws -> AsyncThrowingStream<ReplyChunk, Error> {
        guard let provider = model.provider else { throw ProviderRequestError.unsupportedProvider(model.providerId) }
        let base = try apiBase(for: model)
        let name = model.providerName
        var endpoint: URL
        switch provider.wire {
        case .gemini:
            endpoint = base.appendingPathComponent("models").appendingPathComponent(model.id + ":streamGenerateContent")
            var parts = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)!
            parts.queryItems = [URLQueryItem(name: "alt", value: "sse")]
            endpoint = parts.url!
        case .anthropic: endpoint = base.appendingPathComponent("messages")
        case .openAI: endpoint = base.appendingPathComponent("chat/completions")
        }
        let body = try ProviderInput.body(messages: messages, model: model, tools: tools)
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        switch provider.wire {
        case .gemini: request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        case .anthropic:
            request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        // Your own server may need no key.
        case .openAI: if !apiKey.isEmpty { request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
        }
        if provider == .openrouter {
            request.setValue("https://lumen-chat.web.app", forHTTPHeaderField: "HTTP-Referer")
            request.setValue("Lumen", forHTTPHeaderField: "X-Title")
        }
        let finalRequest = request
        let pool = self.pool
        return AsyncThrowingStream { continuation in
            let handler = ProviderStreamHandler(provider: provider, name: name, model: model.id, whole: model.streaming == false, continuation: continuation)
            let task = pool.start(finalRequest, handler: handler)
            // A model on your server may take a while to load, but the server itself answers at once when it's up:
            // asking it alongside the message tells an offline one apart in seconds.
            let check = provider == .custom ? pool.check(base.appendingPathComponent("models"), key: apiKey, of: task, name: name) : nil
            continuation.onTermination = { @Sendable _ in task.cancel(); check?.cancel() }
        }
    }

    public func warm(_ models: [AIModel]) {
        guard baseURL == nil else { return }
        let hosts = models.compactMap { model -> URL? in
            guard let base = try? apiBase(for: model), let host = base.host, let scheme = base.scheme else { return nil }
            return URL(string: scheme + "://" + host + "/")
        }
        for host in Array(Set(hosts)).prefix(3) { pool.warm(host) }
    }
}

/// One URLSession for every reply; each task's events go to that task's handler.
final class StreamingPool: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var handlers: [Int: ProviderStreamHandler] = [:]
    private var warmed: [String: Date] = [:]
    private var session: URLSession!

    init(configuration: URLSessionConfiguration) {
        super.init()
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
    }
    deinit { session.invalidateAndCancel() }

    func start(_ request: URLRequest, handler: ProviderStreamHandler) -> URLSessionDataTask {
        let task = session.dataTask(with: request)
        lock.withLock { handlers[task.taskIdentifier] = handler }
        task.resume()
        return task
    }

    /// Fails `task` as offline when its server doesn't answer a plain question in time.
    func check(_ url: URL, key: String, of task: URLSessionDataTask, name: String) -> URLSessionDataTask {
        var request = URLRequest(url: url)
        request.timeoutInterval = EndpointHealth.patience
        if !key.isEmpty { request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
        let id = task.taskIdentifier
        let probe = session.dataTask(with: request) { [weak self] _, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard let self, error.map({ EndpointHealth.down($0) }) ?? EndpointHealth.down(status) else { return }
            self.session.delegateQueue.addOperation { [weak self] in
                guard let self, let handler = self.lock.withLock({ self.handlers[id] }), !handler.responded else { return }
                handler.complete(ProviderRequestError.offline(name))
                task.cancel()
            }
        }
        probe.resume()
        return probe
    }

    /// A bare request to the host's root, without a key: its only purpose is the open connection it leaves behind.
    func warm(_ host: URL) {
        let now = Date()
        let due = lock.withLock { () -> Bool in
            if let last = warmed[host.absoluteString], now.timeIntervalSince(last) < 45 { return false }
            warmed[host.absoluteString] = now
            return true
        }
        guard due else { return }
        var request = URLRequest(url: host)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 10
        session.dataTask(with: request).resume()
    }

    private func handler(_ task: URLSessionTask) -> ProviderStreamHandler? { lock.withLock { handlers[task.taskIdentifier] } }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        // A warm-up request has no handler: let it finish normally, so its connection stays open for reuse.
        guard let handler = handler(dataTask) else { completionHandler(.allow); return }
        completionHandler(handler.receive(response) ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        handler(dataTask)?.receive(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let handler = lock.withLock { handlers.removeValue(forKey: task.taskIdentifier) }
        handler?.complete(error)
    }

    /// How each request spent its time: a new connection or a reused one, and how long name lookup, connecting,
    /// encryption and the first byte took. This is what shows whether a slow start was the network or the model.
    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        guard let last = metrics.transactionMetrics.last else { return }
        func ms(_ from: Date?, _ to: Date?) -> Int? {
            guard let from, let to else { return nil }
            return Int((to.timeIntervalSince(from) * 1000).rounded())
        }
        var fields: [String: Any] = [
            "host": task.originalRequest?.url?.host ?? "",
            "warm": task.originalRequest?.httpMethod == "HEAD",
            "reused": last.isReusedConnection,
            "protocol": last.networkProtocolName ?? "",
            "totalMs": Int((metrics.taskInterval.duration * 1000).rounded()),
            "status": (last.response as? HTTPURLResponse)?.statusCode ?? 0,
            "received": Int(task.countOfBytesReceived),
        ]
        if let value = ms(last.domainLookupStartDate, last.domainLookupEndDate) { fields["dnsMs"] = value }
        if let value = ms(last.connectStartDate, last.connectEndDate) { fields["connectMs"] = value }
        if let value = ms(last.secureConnectionStartDate, last.secureConnectionEndDate) { fields["tlsMs"] = value }
        if let value = ms(last.requestStartDate, last.responseStartDate) { fields["firstByteMs"] = value }
        if let error = task.error { fields["error"] = Diagnostics.kind(error) }
        Diagnostics.log(.net, "request", fields)
    }
}

/// Reads one provider's event stream into reply chunks. Called only on the pool's serial delegate queue.
final class ProviderStreamHandler: @unchecked Sendable {
    private let provider: AIProviderID
    private let name: String
    private let model: String
    /// The reply comes as one JSON answer, from a server that doesn't stream.
    private let whole: Bool
    private var body = Data()
    private(set) var responded = false
    /// A 429's response: its body, read next, says when the limit lifts.
    private var refusal: HTTPURLResponse?
    private let started = Date()
    private var events = 0
    private let continuation: AsyncThrowingStream<ReplyChunk, Error>.Continuation
    private var decoder = SSEDecoder()
    private var delivered = false
    /// Words of the answer itself: a stream of reasoning alone, as Gemini sometimes ends with, is no answer.
    private var answered = false
    private var finished = false
    private var thinkTags = ThinkTagSplitter()

    init(provider: AIProviderID, name: String, model: String, whole: Bool = false, continuation: AsyncThrowingStream<ReplyChunk, Error>.Continuation) {
        self.provider = provider
        self.name = name
        self.model = model
        self.whole = whole
        self.continuation = continuation
    }

    func receive(_ response: URLResponse) -> Bool {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        responded = true
        if (200...299).contains(status) { return true }
        if status == 429 { refusal = response as? HTTPURLResponse; return true }
        finish(provider == .custom && EndpointHealth.down(status) ? ProviderRequestError.offline(name) : ProviderRequestError.http(status, name))
        return false
    }

    func receive(_ data: Data) {
        guard !finished else { return }
        if refusal != nil { if body.count < 65_536 { body.append(data) }; return }
        if whole {
            body.append(data)
            if body.count > 8_000_000 { finish(ProviderRequestError.responseTooLarge) }
            return
        }
        do {
            try consume(decoder.append(data))
            // Only your own endpoints are waited for: other providers' comments don't mean a queue.
            if let comment = decoder.takeComment(), provider == .custom, !delivered { emit([.waiting(QueuePlace(comment: comment))]) }
        } catch { finish(error) }
    }

    func complete(_ error: (any Error)?) {
        guard !finished else { return }
        if let refusal {
            let limit = UsageLimit.read(provider, body: try? JSONSerialization.jsonObject(with: body)) { refusal.value(forHTTPHeaderField: $0) }
            finish(limit.map { ProviderRequestError.limited(name, $0) } ?? ProviderRequestError.http(429, name))
            return
        }
        if let error {
            finish(provider == .custom && !responded && EndpointHealth.down(error) ? ProviderRequestError.offline(name) : error)
            return
        }
        if whole { finishWhole(); return }
        do {
            try consume(decoder.finish())
            emit(thinkTags.flush())
            if !finished { finish(answered ? nil : ProviderRequestError.emptyResponse) }
        } catch { finish(error) }
    }

    private func finishWhole() {
        guard let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let message = (json["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any] else {
            finish(ProviderRequestError.invalidResponse)
            return
        }
        if let reasoning = (message["reasoning_content"] as? String) ?? (message["reasoning"] as? String) { emit([.reasoning(reasoning)]) }
        if let text = message["content"] as? String {
            emit(thinkTags.split(text))
            emit(thinkTags.flush())
        }
        finish(answered ? nil : ProviderRequestError.emptyResponse)
    }

    private func consume(_ events: [SSEEvent]) throws {
        for event in events where !finished {
            if event.data.isEmpty { continue }
            self.events += 1
            if event.data == "[DONE]" || event.name == "message_stop" {
                emit(thinkTags.flush())
                finish(answered ? nil : ProviderRequestError.emptyResponse)
                return
            }
            guard let bytes = event.data.data(using: .utf8),
                  let json = try JSONSerialization.jsonObject(with: bytes) as? [String: Any] else {
                throw ProviderRequestError.invalidResponse
            }
            if let failure = json["error"] {
                // OpenRouter and others report a limit or outage inside the stream: keep its status, never its text.
                if let limit = UsageLimit.read(provider, body: json), ((failure as? [String: Any])?["code"] as? Int) == 429 {
                    throw ProviderRequestError.limited(name, limit)
                }
                let code = ((failure as? [String: Any])?["code"] as? Int) ?? ((failure as? [String: Any])?["status"] as? Int)
                throw code.map { ProviderRequestError.http($0, name) } ?? ProviderRequestError.invalidResponse
            }
            if event.name == "error" { throw ProviderRequestError.invalidResponse }
            switch provider.wire {
            case .gemini:
                let candidates = json["candidates"] as? [[String: Any]]
                let content = candidates?.first?["content"] as? [String: Any]
                for part in content?["parts"] as? [[String: Any]] ?? [] {
                    guard let text = part["text"] as? String, !text.isEmpty else { continue }
                    emit([part["thought"] as? Bool == true ? .reasoning(text) : .text(text)])
                }
                if let grounding = candidates?.first?["groundingMetadata"] as? [String: Any], let found = Self.sources(grounding) {
                    emit([.sources(found.0, found.1)])
                }
            case .anthropic:
                let delta = json["delta"] as? [String: Any]
                if let text = delta?["text"] as? String { emit([.text(text)]) }
                else if let thinking = delta?["thinking"] as? String { emit([.reasoning(thinking)]) }
            case .openAI:
                let delta = ((json["choices"] as? [[String: Any]])?.first?["delta"] as? [String: Any]) ?? [:]
                if let reasoning = (delta["reasoning_content"] as? String) ?? (delta["reasoning"] as? String), !reasoning.isEmpty {
                    emit([.reasoning(reasoning)])
                }
                if let text = delta["content"] as? String, !text.isEmpty { emit(thinkTags.split(text)) }
                if (json["choices"] as? [[String: Any]])?.first?["finish_reason"] as? String == "length", answered { emit([.cutOff]) }
            }
        }
    }

    private func emit(_ chunks: [ReplyChunk]) {
        for chunk in chunks where !finished {
            switch chunk {
            case .text(let text), .reasoning(let text): if text.isEmpty { continue }
            case .sources(let found, _): if found.isEmpty { continue }
            case .waiting: continuation.yield(chunk); continue
            case .cutOff: break
            }
            delivered = true
            if case .text = chunk { answered = true }
            continuation.yield(chunk)
        }
    }

    /// Gemini's grounding: the pages it searched (each a redirect link titled by its site) and the parts of the
    /// answer each one supports.
    static func sources(_ grounding: [String: Any]) -> ([WebSource], [WebCitation])? {
        let chunks = grounding["groundingChunks"] as? [[String: Any]] ?? []
        let sources = chunks.compactMap { chunk -> WebSource? in
            guard let web = chunk["web"] as? [String: Any], let uri = web["uri"] as? String, uri.hasPrefix("https://") else { return nil }
            let title = (web["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return WebSource(title: title?.isEmpty == false ? String(title!.prefix(200)) : uri, url: String(uri.prefix(2048)))
        }
        guard !sources.isEmpty, sources.count == chunks.count else { return sources.isEmpty ? nil : (sources, []) }
        let supports = grounding["groundingSupports"] as? [[String: Any]] ?? []
        let citations = supports.compactMap { support -> WebCitation? in
            guard let text = (support["segment"] as? [String: Any])?["text"] as? String,
                  let indices = support["groundingChunkIndices"] as? [Int] else { return nil }
            return WebCitation(text: text, sources: indices)
        }
        return (Array(sources.prefix(30)), citations)
    }

    private func finish(_ error: (any Error)?) {
        guard !finished else { return }
        finished = true
        var fields: [String: Any] = ["provider": provider.rawValue, "model": model, "events": events, "delivered": delivered,
                                     "ms": Int((Date().timeIntervalSince(started) * 1000).rounded())]
        if let error { fields["error"] = Diagnostics.kind(error) }
        Diagnostics.log(.net, "stream_end", fields, level: error == nil || error is CancellationError || (error as? URLError)?.code == .cancelled ? .info : .warning)
        if let error { continuation.finish(throwing: error) } else { continuation.finish() }
    }
}

/// Some open models (DeepSeek R1 distills, Qwen) put their reasoning inline as `<think>…</think>` before the
/// answer. This moves it to the reasoning side, across chunk boundaries.
struct ThinkTagSplitter {
    private enum State { case start, thinking, answering }
    private var state = State.start
    private var pending = ""

    mutating func split(_ text: String) -> [ReplyChunk] {
        switch state {
        case .answering: return [.text(text)]
        case .start:
            pending += text
            let trimmed = pending.drop { $0.isWhitespace }
            if trimmed.isEmpty { return [] }
            if "<think>".hasPrefix(trimmed) { return [] }
            if trimmed.hasPrefix("<think>") {
                state = .thinking
                let rest = String(trimmed.dropFirst("<think>".count))
                pending = ""
                return split(rest)
            }
            state = .answering
            defer { pending = "" }
            return [.text(pending)]
        case .thinking:
            pending += text
            if let close = pending.range(of: "</think>") {
                let thought = String(pending[..<close.lowerBound])
                var answer = String(pending[close.upperBound...])
                state = .answering
                pending = ""
                answer = String(answer.drop { $0 == "\n" })
                return [.reasoning(thought), .text(answer)]
            }
            // Hold back what might be the start of the closing tag.
            let keep = min(pending.count, "</think>".count - 1)
            let ready = String(pending.dropLast(keep))
            pending = String(pending.suffix(keep))
            return [.reasoning(ready)]
        }
    }

    mutating func flush() -> [ReplyChunk] {
        defer { pending = "" }
        switch state {
        case .thinking: return [.reasoning(pending)]
        default: return pending.isEmpty ? [] : [.text(pending)]
        }
    }
}
