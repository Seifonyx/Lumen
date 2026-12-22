import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// "Test connection": the models a server lists, and what it says they can do.
public struct EndpointTester: Sendable {
    private let configuration: URLSessionConfiguration
    public init(urlSession: URLSession = .shared) { configuration = urlSession.configuration }

    public func models(at address: String, key: String, name: String) async throws -> [CustomModel] {
        let base = try CustomEndpoint.address(address)
        let config = configuration.copy() as! URLSessionConfiguration
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 20
        let session = URLSession(configuration: config, delegate: NoProviderRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)

        @Sendable func ask(_ url: String, model: String? = nil) async throws -> (status: Int, data: Data) {
            guard let url = URL(string: url) else { throw CustomEndpoint.AddressProblem.invalid }
            var request = URLRequest(url: url)
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            if !key.isEmpty { request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
            if let model {
                request.httpMethod = "POST"
                request.httpBody = try JSONSerialization.data(withJSONObject: ["model": model])
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
            let (data, response) = try await session.data(for: request)
            return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
        }
        /// The answer to a question only some servers know.
        @Sendable func optional(_ url: String, model: String? = nil) async -> Data? {
            guard let answer = try? await ask(url, model: model), answer.status == 200, answer.data.count < 8_000_000 else { return nil }
            return answer.data
        }

        let answer: (status: Int, data: Data)
        do { answer = try await ask(base + "/models") } catch {
            throw EndpointHealth.down(error) ? ProviderRequestError.offline(name) : error
        }
        if EndpointHealth.down(answer.status) { throw ProviderRequestError.offline(name) }
        if answer.status == 404 { throw ProviderRequestError.noModelList(name) }
        guard (200...299).contains(answer.status) else { throw ProviderRequestError.http(answer.status, name) }
        guard answer.data.count < 8_000_000, var models = Self.list(answer.data) else { throw ProviderRequestError.noModelList(name) }
        guard let first = models.first else { return [] }

        // What each model can do, from servers that say: Ollama per model, LM Studio in its own list.
        let root = base.hasSuffix("/v1") ? String(base.dropLast(3)) : base
        if let shown = await optional(root + "/api/show", model: first.id) {
            Self.learn(&models[0], ollama: shown)
            let ids = models.map(\.id)
            let rest = await withTaskGroup(of: (Int, Data?).self) { group in
                for index in ids.indices.dropFirst().prefix(30) {
                    group.addTask { (index, await optional(root + "/api/show", model: ids[index])) }
                }
                var found: [Int: Data] = [:]
                for await (index, data) in group { found[index] = data }
                return found
            }
            for (index, data) in rest { Self.learn(&models[index], ollama: data) }
        } else if let listed = await optional(root + "/api/v0/models") {
            Self.learn(&models, lmStudio: listed)
        }
        return models
    }

    /// The chat models in an OpenAI-style list, or nil when it isn't one.
    static func list(_ data: Data) -> [CustomModel]? {
        let json = try? JSONSerialization.jsonObject(with: data)
        guard let items = ((json as? [String: Any])?["data"] as? [[String: Any]]) ?? (json as? [[String: Any]]) else { return nil }
        return items.compactMap { item in
            guard let id = item["id"] as? String, CustomModel.validID(id),
                  id.range(of: "embed|rerank|whisper|(^|[-/])tts", options: [.regularExpression, .caseInsensitive]) == nil else { return nil }
            let context = ["max_model_len", "context_length", "context_window", "max_context_length"].lazy.compactMap { item[$0] as? Int }.first
            return CustomModel(id: id, contextLength: context)
        }
    }

    static func learn(_ model: inout CustomModel, ollama data: Data) {
        guard let shown = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        if let abilities = shown["capabilities"] as? [String] {
            model.tools = abilities.contains("tools")
            model.vision = abilities.contains("vision")
        }
        if let info = shown["model_info"] as? [String: Any],
           let length = info.first(where: { $0.key.hasSuffix(".context_length") })?.value as? Int, length > 0 { model.contextLength = length }
    }

    static func learn(_ models: inout [CustomModel], lmStudio data: Data) {
        guard let items = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["data"] as? [[String: Any]] else { return }
        for index in models.indices {
            guard let item = items.first(where: { $0["id"] as? String == models[index].id }) else { continue }
            models[index].vision = item["type"] as? String == "vlm"
            models[index].tools = (item["capabilities"] as? [String])?.contains("tool_use") ?? false
            models[index].contextLength = (item["loaded_context_length"] as? Int) ?? (item["max_context_length"] as? Int) ?? models[index].contextLength
        }
    }
}
