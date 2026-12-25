import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Reads each provider's list of models with the user's key, keeping chat models only, with what the list says
/// about context size, images and reasoning. The filters match the web's (`src/lib/ai/providers.js`).
public struct ProviderCatalog: Sendable {
    private let configuration: URLSessionConfiguration
    private let baseURL: URL?
    public init(urlSession: URLSession = .shared, baseURL: URL? = nil) { configuration = urlSession.configuration; self.baseURL = baseURL }

    public func models(provider: AIProviderID, apiKey: String) async throws -> [AIModel] {
        try await models(provider: provider, credential: ProviderCredential(key: apiKey))
    }

    public func models(provider: AIProviderID, credential: ProviderCredential) async throws -> [AIModel] {
        if let fixed = provider.fixedModels, baseURL == nil { return fixed }
        guard let apiBase = credential.base(for: provider) else { throw ProviderRequestError.missingSetup(provider.name) }
        let config = configuration.copy() as! URLSessionConfiguration
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 30
        let session = URLSession(configuration: config, delegate: NoProviderRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let key = credential.key

        func fetch(_ path: String, base: String? = nil) async throws -> [String: Any] {
            let root = baseURL?.absoluteString ?? base ?? apiBase
            var request = URLRequest(url: URL(string: root + path)!)
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            switch provider.wire {
            case .gemini: request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
            case .anthropic:
                request.setValue(key, forHTTPHeaderField: "x-api-key")
                request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            case .openAI: request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            }
            let (data, response) = try await session.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200...299).contains(code) else { throw ProviderRequestError.http(code, provider.name) }
            guard data.count < 8_000_000, let json = try? JSONSerialization.jsonObject(with: data) else { throw ProviderRequestError.invalidResponse }
            if let list = json as? [[String: Any]] { return ["data": list] } // Together answers with a bare list.
            guard let object = json as? [String: Any] else { throw ProviderRequestError.invalidResponse }
            return object
        }

        var items: [[String: Any]] = []
        switch provider {
        case .gemini:
            var token = ""
            for _ in 0..<20 {
                let page = try await fetch("/models?pageSize=1000" + (token.isEmpty ? "" : "&pageToken=" + token))
                items += page["models"] as? [[String: Any]] ?? []
                token = (page["nextPageToken"] as? String)?.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
                if token.isEmpty { break }
            }
        case .cohere:
            var token = ""
            for _ in 0..<20 {
                let page = try await fetch("/models?endpoint=chat" + (token.isEmpty ? "" : "&page_token=" + token), base: "https://api.cohere.ai/v1")
                items += page["models"] as? [[String: Any]] ?? []
                token = (page["next_page_token"] as? String)?.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
                if token.isEmpty { break }
            }
        case .cloudflare:
            // The model search lives beside the OpenAI-style endpoint, under the same account.
            let search = apiBase.replacingOccurrences(of: "/ai/v1", with: "/ai")
            for page in 1...20 {
                let json = try await fetch("/models/search?per_page=100&page=\(page)", base: search)
                items += json["result"] as? [[String: Any]] ?? []
                let total = ((json["result_info"] as? [String: Any])?["total_pages"] as? Int) ?? 1
                if page >= total { break }
            }
        case .anthropic:
            var after = ""
            for _ in 0..<20 {
                let page = try await fetch("/models?limit=100" + (after.isEmpty ? "" : "&after_id=" + after))
                let data = page["data"] as? [[String: Any]] ?? []
                items += data
                guard page["has_more"] as? Bool == true, let last = (page["last_id"] as? String) ?? (data.last?["id"] as? String) else { break }
                after = last
            }
        default:
            items = try await fetch("/models")["data"] as? [[String: Any]] ?? []
        }
        let endpoint = provider == .cloudflare || provider == .alibaba ? apiBase : nil
        let models = items.compactMap { Self.model($0, provider: provider, endpoint: endpoint) }
        guard !models.isEmpty else { throw ProviderRequestError.emptyResponse }
        var seen = Set<String>()
        return ModelLineup.current(models.filter { seen.insert($0.id).inserted })
            .sorted { ($0.created ?? 0, $1.name) > ($1.created ?? 0, $0.name) }
    }

    private static let skip = #"whisper|tts|playai|orpheus|guard|safeguard|distil|compound|embed|rerank|transcribe|realtime|moderation|-audio|image-gen|dall-e|sora"#
    private static let openAISkip = #"realtime|audio|transcribe|tts|image|search-api|instruct|-pro\b|codex|deep-research|computer-use|moderation|embedding"#
    private static let nvidiaSkip = #"content-safety|video-detector|ising-calibration|nemotron-parse|nvclip|deplot|(^|/)riva-|(^|[-/])reward(-|$)"#
    private static let geminiSkip = #"tts|decision|embed|image|imagen|embedding|aqa|veo|lyria|robotics|computer-use|transcribe|antigravity|deep-research|live|audio|nano-banana|omni"#

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func active(_ item: [String: Any]) -> Bool {
        if item["active"] as? Bool == false || item["disabled"] as? Bool == true || item["archived"] as? Bool == true
            || item["is_deprecated"] as? Bool == true { return false }
        if let status = item["status"] as? String, ["disabled", "retired", "deprecated", "unavailable"].contains(status) { return false }
        return true
    }

    static func model(_ item: [String: Any], provider: AIProviderID, endpoint: String?) -> AIModel? {
        guard active(item) else { return nil }
        switch provider {
        case .gemini:
            guard (item["supportedGenerationMethods"] as? [String])?.contains("generateContent") == true,
                  let full = item["name"] as? String else { return nil }
            let id = full.hasPrefix("models/") ? String(full.dropFirst(7)) : full
            guard !matches(id, geminiSkip) else { return nil }
            let gemma = id.lowercased().contains("gemma")
            // Everything since 2.5 thinks and can search, whatever it is called: Google names some models without a number.
            let current = !matches(id, #"^gemini-(1\.|2\.0)"#)
            return AIModel(id: id, name: item["displayName"] as? String ?? id, providerId: provider.rawValue,
                           contextWindow: item["inputTokenLimit"] as? Int,
                           vision: !matches(id, #"^gemma-?(2|3-(1b|270m)(-|$))"#), thinking: !gemma && current,
                           search: !gemma && current, preview: matches(id, "preview|exp"))
        case .openrouter:
            // Free models only, as on the web: the key never runs up a bill through Auto.
            guard let id = item["id"] as? String, let pricing = item["pricing"] as? [String: Any],
                  Double("\(pricing["prompt"] ?? "1")") == 0, Double("\(pricing["completion"] ?? "1")") == 0 else { return nil }
            let architecture = item["architecture"] as? [String: Any]
            let output = architecture?["output_modalities"] as? [String] ?? ["text"]
            guard output.contains("text"), !matches(id, #"embed|guard|moderation|content-safety|tts|whisper"#) else { return nil }
            let input = architecture?["input_modalities"] as? [String] ?? ["text"]
            let name = (item["name"] as? String ?? id).replacingOccurrences(of: #"\s*\(free\)\s*$"#, with: "", options: [.regularExpression, .caseInsensitive])
            return AIModel(id: id, name: name, providerId: provider.rawValue, contextWindow: item["context_length"] as? Int,
                           vision: input.contains("image"), thinking: (item["supported_parameters"] as? [String])?.contains("reasoning"),
                           created: item["created"] as? Int)
        default:
            let raw = (provider == .cohere || provider == .cloudflare ? item["name"] : item["id"]) as? String
            guard let id = raw, !id.isEmpty, !matches(id, skip) else { return nil }
            if provider == .mistral, (item["capabilities"] as? [String: Any])?["completion_chat"] as? Bool != true { return nil }
            if provider == .nvidia, matches(id, nvidiaSkip) { return nil }
            if provider == .cohere, (item["endpoints"] as? [String])?.contains("chat") != true { return nil }
            if provider == .cloudflare, !matches((item["task"] as? [String: Any])?["name"] as? String ?? "", "text generation") { return nil }
            if provider == .huggingface, let hosts = item["providers"] as? [[String: Any]], !hosts.isEmpty,
               !hosts.contains(where: { $0["status"] as? String == "live" }) { return nil }
            if let type = item["type"] as? String, !matches(type, #"chat|text|language|llm|^model$"#) { return nil }
            if provider == .openai, !matches(id, #"^(gpt-|o\d|chatgpt-)"#) || matches(id, openAISkip) { return nil }
            let architecture = item["architecture"] as? [String: Any]
            if let output = architecture?["output_modalities"] as? [String], !output.contains("text") { return nil }
            let input = (item["input_modalities"] as? [String]) ?? (architecture?["input_modalities"] as? [String])
            let capabilities = item["capabilities"] as? [String: Any]
            let vision: Bool? = input.map { $0.contains("image") } ?? (capabilities?["vision"] as? Bool)
            let thinking = (item["reasoning"] as? Bool) ?? ((item["reasoning_effort"] as? [String: Any])?["supported"] as? Bool)
            let label = (item["display_name"] as? String) ?? (item["displayName"] as? String)
                ?? (provider == .deepseek || provider == .aion ? item["name"] as? String : nil) ?? prettyName(id)
            let created = (item["created"] as? Int) ?? (item["created_at"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) }.map { Int($0.timeIntervalSince1970) }
            return AIModel(id: id, name: label, providerId: provider.rawValue, contextWindow: context(item), vision: vision,
                           thinking: thinking, endpoint: endpoint, created: created)
        }
    }

    private static func context(_ item: [String: Any]) -> Int? {
        for key in ["max_context_length", "context_window", "context_length", "max_model_len"] {
            if let value = item[key] as? Int, value > 0 { return value }
        }
        // Gateway backends differ: use the smallest advertised live window.
        let windows = (item["providers"] as? [[String: Any]] ?? []).filter { $0["status"] as? String == "live" }.compactMap { $0["context_length"] as? Int }
        return windows.min()
    }

    /// "meta-llama/llama-4-scout-17b-16e-instruct" → "Llama 4 Scout 17B 16E Instruct"
    static func prettyName(_ id: String) -> String {
        let special = ["gpt": "GPT", "oss": "OSS", "qwq": "QwQ", "glm": "GLM", "ai": "AI", "it": "IT"]
        let words = (id.split(separator: "/").last.map(String.init) ?? id)
            .replacingOccurrences(of: #"[-_]+"#, with: " ", options: .regularExpression).split(separator: " ")
        let name = words.map { word -> String in
            let lower = word.lowercased()
            if let fixed = special[lower] { return fixed }
            if lower.range(of: #"^\d+(\.\d+)?[bkm]$|^\d+e$"#, options: .regularExpression) != nil { return lower.uppercased() }
            return word.prefix(1).uppercased() + word.dropFirst()
        }.joined(separator: " ")
        return name.hasPrefix("GPT OSS") ? "GPT-OSS" + name.dropFirst(7) : name
    }
}

final class NoProviderRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) { completionHandler(nil) }
}
