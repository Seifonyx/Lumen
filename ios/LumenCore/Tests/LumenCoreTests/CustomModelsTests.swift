import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import LumenCore

/// Stands in for servers of your own, by host: "ollama.test", "lmstudio.test", "vllm.test", a dead tunnel, and one
/// that never answers.
private final class ServerProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let host = request.url!.host!, path = request.url!.path
        let models = #"{"object":"list","data":[{"id":"dolphin3:8b"},{"id":"nomic-embed-text"}]}"#
        switch (host, path) {
        case ("gone.test", _): client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
        case ("tunnel.test", _): answer(530, "error code: 1033")
        case ("key.test", _): answer(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture" ? 200 : 401, models)
        case ("slow.test", "/v1/chat/completions"): break // the model is still loading
        case ("silent.test", "/v1/chat/completions"): break
        case ("silent.test", _): client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
        case ("whole.test", "/v1/chat/completions"):
            answer(200, #"{"choices":[{"message":{"role":"assistant","content":"<think>Hm</think>Hello"}}]}"#)
        case ("ollama.test", "/api/show"):
            answer(200, #"{"capabilities":["completion","tools","vision"],"model_info":{"llama.context_length":131072}}"#)
        case ("queue.test", "/v1/chat/completions"), ("openrouter.ai", _):
            answer(200, ": horde queue_position=7 wait_time=77\n\ndata: {\"choices\":[{\"delta\":{\"content\":\"Hello\"},\"finish_reason\":\"length\"}]}\n\ndata: [DONE]\n\n")
        case ("lmstudio.test", "/api/v0/models"):
            answer(200, #"{"data":[{"id":"dolphin3:8b","type":"llm","capabilities":["tool_use"],"max_context_length":32768}]}"#)
        case ("vllm.test", "/v1/models"): answer(200, #"{"data":[{"id":"org/dolphin","max_model_len":8192}]}"#)
        case (_, "/v1/models"): answer(200, models)
        case (_, "/v1/chat/completions"): answer(200, "data: {\"choices\":[{\"delta\":{\"content\":\"Hello\"}}]}\n\ndata: [DONE]\n\n")
        default: answer(404, "")
        }
    }
    override func stopLoading() {}
    private func answer(_ status: Int, _ body: String) {
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private final class MemoryKeys: ProviderKeyStore {
    var keys: [String: String] = [:]
    func key(providerID: String, accountID: String) throws -> String? { keys[accountID + ":" + providerID] }
    func setKey(_ key: String?, providerID: String, accountID: String) throws { keys[accountID + ":" + providerID] = key }
}
private final class MemoryCustomStore: CustomModelsStore, @unchecked Sendable {
    private let lock = NSLock()
    private var saved: [String: Data] = [:]
    func load(accountID: String) -> Data? { lock.withLock { saved[accountID] } }
    func save(_ data: Data, accountID: String) { lock.withLock { saved[accountID] = data } }
}
private struct FixedCatalog: ModelCatalogClient {
    let list: [AIModel]
    func models(provider: AIProviderID, apiKey: String) async throws -> [AIModel] { list.filter { $0.providerId == provider.rawValue } }
}

@Suite struct CustomModelsTests {
    private var session: URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ServerProtocol.self]
        return URLSession(configuration: config)
    }
    private func model(on host: String, endpoint: String = "kaggle01", streaming: Bool = true) -> AIModel {
        var custom = CustomModel(id: "dolphin3:8b")
        custom.streaming = streaming
        return CustomModels(endpoints: [CustomEndpoint(id: endpoint, name: "Kaggle", baseURL: "https://\(host)/v1", models: [custom])])
            .applied(to: [], connected: [])[0]
    }

    @Test func addressesAreTidiedAndPlainHTTPStaysHome() throws {
        #expect(try CustomEndpoint.address(" my-tunnel.trycloudflare.com ") == "https://my-tunnel.trycloudflare.com/v1")
        #expect(try CustomEndpoint.address("https://a.test/v1/") == "https://a.test/v1")
        #expect(try CustomEndpoint.address("https://a.test/v1/chat/completions") == "https://a.test/v1")
        #expect(try CustomEndpoint.address("192.168.1.20:11434") == "http://192.168.1.20:11434/v1")
        #expect(try CustomEndpoint.address("http://localhost:1234/v1") == "http://localhost:1234/v1")
        for bad in ["", "http://example.com/v1", "ftp://a.test", "https://user:pass@a.test/v1", "http://10.evil.com"] {
            #expect(throws: CustomEndpoint.AddressProblem.self) { try CustomEndpoint.address(bad) }
        }
    }

    @Test func theAccountCopyRoundTripsAndTheLocalOneHasNoKeys() throws {
        var mark = CustomModel(id: "meta/llama", uncensored: true)
        mark.markOnly = true
        let custom = CustomModels(endpoints: [CustomEndpoint(id: "kaggle01", name: "Kaggle", baseURL: "https://a.test/v1", key: "fixture-secret",
                                                             models: [CustomModel(id: "a/b:8b", tools: true, vision: true, streaming: false, contextLength: 4096, uncensored: false)])],
                                  models: ["openrouter:org/x": CustomModel(id: "org/x"), "openrouter:meta/llama": mark])
        #expect(CustomModels(fields: custom.fields(withKeys: true)) == custom)
        let local = String(decoding: try JSONSerialization.data(withJSONObject: custom.fields(withKeys: false)), as: UTF8.self)
        #expect(!local.contains("fixture-secret"))
    }

    @Test func anEndpointModelKeepsItsNameOnTheServer() {
        let model = model(on: "a.test")
        #expect(model.key == "custom:kaggle01/dolphin3:8b")
        #expect(model.requestID == "dolphin3:8b")
        #expect(model.source == "custom:kaggle01")
        #expect(model.providerName == "Kaggle")
        #expect(model.isUncensored)
    }

    @Test func autoNeverPicksUncensoredOrPaidModelsAddedByID() throws {
        let plain = AIModel(id: "llama-3.3-70b-versatile", name: "Llama", providerId: "groq")
        let dolphin = AIModel(id: "cognitivecomputations/dolphin-mistral-24b-venice-edition:free", name: "Dolphin", providerId: "openrouter")
        var paid = AIModel(id: "anthropic/claude-opus-4.5", name: "Opus", providerId: "openrouter")
        paid.addedByHand = true
        let mine = model(on: "a.test")
        for text in ["hello", "Prove step by step that this code is correct"] {
            let plan = try #require(AutoRouter.plan(text: text, hasImage: false, conversationCharacters: 0, models: [dolphin, paid, mine, plain]))
            #expect(plan.model == plain)
            #expect(plan.fallbacks.isEmpty)
        }
        #expect(AutoRouter.plan(text: "hi", hasImage: false, conversationCharacters: 0, models: [dolphin, paid, mine]) == nil)
        var cleared = mine
        cleared.uncensored = false
        #expect(AutoRouter.plan(text: "hi", hasImage: false, conversationCharacters: 0, models: [cleared])?.model == cleared)
    }

    @Test func marksApplyAndOnlyAddedModelsJoinTheList() {
        let listed = [AIModel(id: "org/free:free", name: "Free", providerId: "openrouter")]
        var mark = CustomModel(id: "org/free:free", uncensored: true)
        mark.markOnly = true
        let custom = CustomModels(models: ["openrouter:org/free:free": mark, "openrouter:org/paid": CustomModel(id: "org/paid")])
        let models = custom.applied(to: listed, connected: ["openrouter"])
        #expect(models.map(\.id) == ["org/free:free", "org/paid"])
        #expect(models[0].isUncensored && models[0].isFree)
        #expect(!models[1].isFree)
        #expect(custom.applied(to: [], connected: ["openrouter"]).map(\.id) == ["org/paid"])
        #expect(custom.applied(to: [], connected: []).isEmpty)
    }

    @Test func testingReadsWhatEachServerSays() async throws {
        let tester = EndpointTester(urlSession: session)
        let ollama = try await tester.models(at: "ollama.test", key: "", name: "Home")
        #expect(ollama == [CustomModel(id: "dolphin3:8b", tools: true, vision: true, contextLength: 131_072)])
        let studio = try await tester.models(at: "https://lmstudio.test/v1", key: "", name: "PC")
        #expect(studio == [CustomModel(id: "dolphin3:8b", tools: true, contextLength: 32_768)])
        let vllm = try await tester.models(at: "https://vllm.test/v1", key: "", name: "GPU")
        #expect(vllm == [CustomModel(id: "org/dolphin", contextLength: 8192)])
        #expect(try await tester.models(at: "key.test", key: "fixture", name: "K").count == 1)
    }

    @Test func testingSaysWhatIsWrong() async {
        let tester = EndpointTester(urlSession: session)
        for host in ["gone.test", "tunnel.test"] {
            await #expect(performing: { try await tester.models(at: host, key: "", name: "Kaggle") },
                          throws: { ReplyFailure.classify($0) == .offline })
        }
        await #expect(performing: { try await tester.models(at: "key.test", key: "wrong", name: "K") },
                      throws: { ReplyFailure.classify($0) == .keyRefused })
        await #expect(performing: { try await tester.models(at: "https://a.test/other", key: "", name: "K") },
                      throws: { if case ProviderRequestError.noModelList = $0 { true } else { false } })
    }

    private func reply(_ model: AIModel) async throws -> [ReplyChunk] {
        let client = OpenAICompatibleStreamingClient(urlSession: session)
        var chunks: [ReplyChunk] = []
        for try await chunk in try await client.streamChunks(messages: [ChatMessage(role: .user, content: "Hi")], model: model, apiKey: "") { chunks.append(chunk) }
        return chunks
    }

    @Test func repliesStreamOrArriveWhole() async throws {
        #expect(try await reply(model(on: "a.test")) == [.text("Hello")])
        #expect(try await reply(model(on: "whole.test", streaming: false)) == [.reasoning("Hm"), .text("Hello")])
        let body = try ProviderInput.body(messages: [ChatMessage(role: .user, content: "Hi")], model: model(on: "a.test"))
        #expect(body["model"] as? String == "dolphin3:8b")
    }

    @Test func aQueueIsReportedAndACutOffReplySaysSo() async throws {
        #expect(QueuePlace(comment: "horde queue_position=7 wait_time=77") == QueuePlace(ahead: 7, seconds: 77))
        #expect(QueuePlace(comment: "horde queue_position=0 wait_time=0") == QueuePlace())
        #expect(QueuePlace(comment: "keep-alive").label == "Waiting for a free server")
        #expect(QueuePlace(ahead: 7, seconds: 45).label == "In line, 7 ahead, about 45 s")
        #expect(QueuePlace(ahead: 2, seconds: 100).label == "In line, 2 ahead, about 2 min")
        let chunks = try await reply(model(on: "queue.test"))
        #expect(chunks.contains(.text("Hello")) && chunks.last == .cutOff)
        // Another provider's comment isn't a queue: its time limits stay as they are.
        let other = try await reply(AIModel(id: "a/b:free", name: "B", providerId: "openrouter"))
        #expect(other == [.text("Hello"), .cutOff])
    }

    @Test(.timeLimit(.minutes(1)), arguments: ["gone.test", "tunnel.test", "silent.test"])
    func anOfflineServerFailsFast(_ host: String) async {
        await #expect(performing: { try await reply(model(on: host)) }, throws: { ReplyFailure.classify($0) == .offline })
    }

    @Test func aModelStillLoadingIsNotOffline() async throws {
        let client = OpenAICompatibleStreamingClient(urlSession: session)
        let stream = try await client.streamChunks(messages: [ChatMessage(role: .user, content: "Hi")], model: model(on: "slow.test"), apiKey: "")
        let ended = await withTaskGroup(of: Bool.self) { group in
            group.addTask { do { for try await _ in stream {} } catch {}; return true }
            group.addTask { try? await Task.sleep(for: .milliseconds(600)); return false }
            let first = await group.next()!
            group.cancelAll()
            return first
        }
        #expect(!ended)
    }

    @Test @MainActor func anOfflineEndpointIsSkippedForAWhile() {
        let health = ModelHealth(), now = Date()
        let kaggle = model(on: "gone.test"), home = model(on: "a.test", endpoint: "homepc01")
        let groq = AIModel(id: "llama", name: "Llama", providerId: "groq")
        let layout = ModelLayout(name: "Uncensored", models: [kaggle.key, groq.key, home.key])
        let all = [kaggle, groq, home]
        health.noteFailure(kaggle, .offline, at: now)
        #expect(layout.reachable(in: all, health: health.snapshot(at: now), now: now) == [groq, home])
        #expect(ModelLayout(name: "One", models: [kaggle.key]).reachable(in: all, health: health.snapshot(at: now), now: now) == [kaggle])
        #expect(layout.reachable(in: all, health: health.snapshot(at: now + 121), now: now + 121) == all)
        health.forgiveProvider(kaggle.source)
        #expect(layout.reachable(in: all, health: health.snapshot(at: now), now: now) == all)
        // A model missing from your server isn't hidden like a retired one: you may load it any minute.
        health.noteFailure(kaggle, .retired, at: now)
        #expect(health.snapshot(at: now).unavailable.isEmpty)
    }

    @Test @MainActor func endpointsAreKeptWithTheirKeysInKeychainOnly() async {
        let keys = MemoryKeys(), store = MemoryCustomStore()
        let catalog = FixedCatalog(list: [AIModel(id: "org/free:free", name: "Free", providerId: "openrouter")])
        func connections() -> ProviderConnections { ProviderConnections(keyStore: keys, catalog: catalog, customStore: store) }
        let first = connections()
        first.activateAccount(to: "me")
        var sent: [CustomModels] = []
        first.onCustomChanged = { sent.append($0) }
        first.updateCustom { $0.endpoints = [CustomEndpoint(id: "kaggle01", name: "Kaggle", baseURL: "https://a.test/v1", key: "fixture-secret", models: [CustomModel(id: "d")])] }
        #expect(sent.count == 1)
        #expect(first.key(for: first.usableModels.first) == "fixture-secret")
        #expect(!String(decoding: store.load(accountID: "me")!, as: UTF8.self).contains("fixture-secret"))

        // Opened again before it reached the account: this iPhone's version goes up, it isn't replaced.
        let again = connections()
        again.activateAccount(to: "me")
        #expect(again.custom == first.custom)
        var resent = 0
        again.onCustomChanged = { _ in resent += 1 }
        again.receiveCustom(["endpoints": [], "models": []])
        #expect(resent == 1 && again.custom.endpoints.count == 1)
        again.customWasSaved(again.custom)

        // A new address from the web keeps the models and gives the endpoint another chance.
        var forgiven: [String] = []
        again.onKeyChanged = { forgiven.append($0) }
        var moved = again.custom
        moved.endpoints[0].baseURL = "https://b.test/v1"
        again.receiveCustom(moved.fields(withKeys: true))
        #expect(again.usableModels.first?.endpoint == "https://b.test/v1")
        #expect(forgiven == ["custom:kaggle01"])

        // Another account sees none of it, and removing the endpoint removes its key.
        again.activateAccount(to: "someone")
        #expect(again.custom.isEmpty && again.models.isEmpty)
        again.activateAccount(to: "me")
        again.updateCustom { $0.endpoints = [] }
        #expect(keys.keys.isEmpty)
    }

    @Test @MainActor func anEndpointWithoutAKeyIsUsable() {
        let connections = ProviderConnections(keyStore: MemoryKeys())
        connections.updateCustom { $0.endpoints = [CustomEndpoint(id: "homepc01", name: "PC", baseURL: "http://localhost:11434/v1", models: [CustomModel(id: "d")])] }
        #expect(connections.key(for: connections.models.first) == "")
        connections.setUncensored(false, for: connections.models[0])
        #expect(connections.models.first?.isUncensored == false)
    }

    @Test func layoutsShareTheWebsShape() {
        let web: [String: Any] = ["theme": "dark", "layouts": [["id": "w1", "name": "Web", "icon": "code", "description": "Mine", "mode": "auto",
                                                               "models": ["groq:a"], "instructions": "Be brief", "fallback": "enabled"]]]
        var layouts = SharedLayouts.layouts(from: web)!
        #expect(layouts == [ModelLayout(id: "w1", name: "Web", models: ["groq:a"])])
        layouts[0].name = "Renamed"
        layouts = SharedLayouts.merged([ModelLayout(id: "p1", name: "Uncensored", models: ["custom:kaggle01/d", "openrouter:x/y"], moveOnAfter: 5, moveOnFailure: false),
                                        ModelLayout(id: "w1", name: "Old", models: [])], into: layouts)
        let saved = SharedLayouts.apply(layouts, to: web), items = saved["layouts"] as! [[String: Any]]
        #expect(saved["theme"] as? String == "dark")
        #expect(items[0]["name"] as? String == "Renamed" && items[0]["mode"] as? String == "auto" && items[0]["fallback"] as? String == "enabled"
            && items[0]["instructions"] as? String == "Be brief")
        #expect(items[1]["mode"] as? String == "order" && items[1]["fallback"] as? String == "none")
        #expect(SharedLayouts.layouts(from: saved) == layouts)
        #expect(SharedLayouts.layouts(from: [:]) == nil)
    }
}
