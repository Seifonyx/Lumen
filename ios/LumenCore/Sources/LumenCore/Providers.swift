import Foundation

/// How a provider's chat endpoint speaks. Almost all use the OpenAI format; Google and Anthropic have their own.
public enum ProviderWire: Sendable { case openAI, gemini, anthropic }

/// Every provider the web app connects to, with the same keys and the same names. The iPhone calls each one
/// directly: unlike a browser, it needs no relay to get past a provider that refuses cross-site requests.
public enum AIProviderID: String, CaseIterable, Identifiable, Sendable {
    // Free to start: each has a free plan or free models.
    case gemini, groq, openrouter, sambanova, cloudflare, mistral, cohere, nvidia, huggingface
    case zai, siliconflow, scaleway, ovh
    // Paid per use, or by subscription. (Cerebras: a month's trial credit, after adding a card.)
    case cerebras, openai, anthropic, xai, deepseek, perplexity, moonshot, together, fireworks, deepinfra, novita, hyperbolic
    case nebius, chutes, featherless, venice, baseten, alibaba, aion
    /// The servers you added yourself (`CustomEndpoint`), each with its own address and key.
    case custom

    /// The providers with one key and a fixed address: what every list of providers shows.
    public static let allCases: [AIProviderID] = [
        .gemini, .groq, .openrouter, .sambanova, .cloudflare, .mistral, .cohere, .nvidia, .huggingface,
        .zai, .siliconflow, .scaleway, .ovh, .cerebras, .openai, .anthropic, .xai, .deepseek, .perplexity, .moonshot, .together,
        .fireworks, .deepinfra, .novita, .hyperbolic, .nebius, .chutes, .featherless, .venice, .baseten, .alibaba, .aion,
    ]

    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .gemini: "Google Gemini"
        case .groq: "Groq"
        case .cerebras: "Cerebras"
        case .openrouter: "OpenRouter"
        case .sambanova: "SambaNova"
        case .cloudflare: "Cloudflare Workers AI"
        case .mistral: "Mistral"
        case .cohere: "Cohere"
        case .nvidia: "NVIDIA NIM"
        case .huggingface: "Hugging Face"
        case .zai: "Z.ai (GLM)"
        case .siliconflow: "SiliconFlow"
        case .scaleway: "Scaleway"
        case .ovh: "OVHcloud AI Endpoints"
        case .openai: "OpenAI"
        case .anthropic: "Anthropic (Claude)"
        case .xai: "xAI (Grok)"
        case .deepseek: "DeepSeek"
        case .perplexity: "Perplexity"
        case .moonshot: "Moonshot (Kimi)"
        case .together: "Together AI"
        case .fireworks: "Fireworks AI"
        case .deepinfra: "DeepInfra"
        case .novita: "Novita AI"
        case .hyperbolic: "Hyperbolic"
        case .nebius: "Nebius AI Studio"
        case .chutes: "Chutes"
        case .featherless: "Featherless"
        case .venice: "Venice AI"
        case .baseten: "Baseten"
        case .alibaba: "Alibaba Cloud (Qwen)"
        case .aion: "Aion Labs"
        case .custom: "Custom endpoints"
        }
    }

    /// The API's base, as on the web (`src/lib/ai/provider-config.js`). Cloudflare's depends on the account ID and
    /// Alibaba's on the key's region, so models from those carry their own endpoint.
    public var base: String {
        switch self {
        case .gemini: "https://generativelanguage.googleapis.com/v1beta"
        case .groq: "https://api.groq.com/openai/v1"
        case .cerebras: "https://api.cerebras.ai/v1"
        case .openrouter: "https://openrouter.ai/api/v1"
        case .sambanova: "https://api.sambanova.ai/v1"
        case .cloudflare: "https://api.cloudflare.com/client/v4/accounts"
        case .mistral: "https://api.mistral.ai/v1"
        case .cohere: "https://api.cohere.ai/compatibility/v1"
        case .nvidia: "https://integrate.api.nvidia.com/v1"
        case .huggingface: "https://router.huggingface.co/v1"
        case .zai: "https://api.z.ai/api/paas/v4"
        case .siliconflow: "https://api.siliconflow.com/v1"
        case .scaleway: "https://api.scaleway.ai/v1"
        case .ovh: "https://oai.endpoints.kepler.ai.cloud.ovh.net/v1"
        case .openai: "https://api.openai.com/v1"
        case .anthropic: "https://api.anthropic.com/v1"
        case .xai: "https://api.x.ai/v1"
        case .deepseek: "https://api.deepseek.com"
        case .perplexity: "https://api.perplexity.ai"
        case .moonshot: "https://api.moonshot.ai/v1"
        case .together: "https://api.together.xyz/v1"
        case .fireworks: "https://api.fireworks.ai/inference/v1"
        case .deepinfra: "https://api.deepinfra.com/v1/openai"
        case .novita: "https://api.novita.ai/v3/openai"
        case .hyperbolic: "https://api.hyperbolic.xyz/v1"
        case .nebius: "https://api.studio.nebius.com/v1"
        case .chutes: "https://llm.chutes.ai/v1"
        case .featherless: "https://api.featherless.ai/v1"
        case .venice: "https://api.venice.ai/api/v1"
        case .baseten: "https://inference.baseten.co/v1"
        case .alibaba: "https://dashscope-intl.aliyuncs.com/compatible-mode/v1"
        case .aion: "https://api.aionlabs.ai/v1"
        case .custom: "" // each endpoint has its own
        }
    }

    /// Where to make a key (the web's links).
    public var keyPage: URL {
        let page: String
        switch self {
        case .gemini: page = "https://aistudio.google.com/apikey"
        case .groq: page = "https://console.groq.com/keys"
        case .cerebras: page = "https://cloud.cerebras.ai"
        case .openrouter: page = "https://openrouter.ai/keys"
        case .sambanova: page = "https://cloud.sambanova.ai/apis"
        case .cloudflare: page = "https://dash.cloudflare.com/profile/api-tokens"
        case .mistral: page = "https://console.mistral.ai/api-keys"
        case .cohere: page = "https://dashboard.cohere.com/api-keys"
        case .nvidia: page = "https://build.nvidia.com"
        case .huggingface: page = "https://huggingface.co/settings/tokens"
        case .zai: page = "https://z.ai/manage-apikey/apikey-list"
        case .siliconflow: page = "https://cloud.siliconflow.com/account/ak"
        case .scaleway: page = "https://console.scaleway.com/iam/api-keys"
        case .ovh: page = "https://endpoints.ai.cloud.ovh.net"
        case .openai: page = "https://platform.openai.com/api-keys"
        case .anthropic: page = "https://console.anthropic.com/settings/keys"
        case .xai: page = "https://console.x.ai"
        case .deepseek: page = "https://platform.deepseek.com/api_keys"
        case .perplexity: page = "https://www.perplexity.ai/account/api/keys"
        case .moonshot: page = "https://platform.moonshot.ai/console/api-keys"
        case .together: page = "https://api.together.xyz/settings/api-keys"
        case .fireworks: page = "https://fireworks.ai/account/api-keys"
        case .deepinfra: page = "https://deepinfra.com/dash/api_keys"
        case .novita: page = "https://novita.ai/settings/key-management"
        case .hyperbolic: page = "https://app.hyperbolic.xyz/settings"
        case .nebius: page = "https://studio.nebius.com/settings/api-keys"
        case .chutes: page = "https://chutes.ai/app/api"
        case .featherless: page = "https://featherless.ai/account/api-keys"
        case .venice: page = "https://venice.ai/settings/api"
        case .baseten: page = "https://app.baseten.co/settings/api_keys"
        case .alibaba: page = "https://modelstudio.console.alibabacloud.com"
        case .aion: page = "https://www.aionlabs.ai"
        case .custom: page = "https://docs.ollama.com/api/openai-compatibility"
        }
        return URL(string: page)!
    }

    public var wire: ProviderWire {
        switch self { case .gemini: .gemini; case .anthropic: .anthropic; default: .openAI }
    }

    /// A free plan or free models (OpenRouter is limited to its free models here, as on the web). Only these
    /// are ever raced against a slow first choice, so a backup started early can never cost money.
    public var freeTier: Bool {
        switch self {
        case .gemini, .groq, .openrouter, .sambanova, .cloudflare, .scaleway, .ovh, .siliconflow, .zai: true
        default: false
        }
    }

    /// Typical time to the first word on a short message, in seconds: Auto's starting guess until this iPhone
    /// has timed the model itself.
    public var typicalFirstToken: Double {
        switch self {
        case .cerebras, .groq: 0.35
        case .sambanova: 0.5
        case .gemini, .openai, .fireworks, .deepinfra: 0.8
        case .anthropic, .mistral, .xai, .together, .cohere: 1.0
        case .openrouter, .chutes, .featherless, .hyperbolic: 2.5
        case .huggingface, .nvidia, .cloudflare: 1.5
        default: 1.2
        }
    }

    /// The web keeps the first four keys as their own account fields and the rest under `providerConnections`;
    /// those also need the web's "use this provider" switch (`providerAccess`), because they bill per use.
    public var accountField: String? {
        switch self { case .gemini, .openrouter, .groq, .cerebras: rawValue + "Key"; default: nil }
    }
    public var needsAccountAccess: Bool { accountField == nil }

    /// A provider without a model list: its documented models.
    var fixedModels: [AIModel]? {
        guard self == .perplexity else { return nil }
        return [("sonar", "Sonar"), ("sonar-pro", "Sonar Pro"), ("sonar-reasoning-pro", "Sonar Reasoning Pro")].enumerated().map { index, item in
            AIModel(id: item.0, name: item.1, providerId: rawValue, contextWindow: 128_000, vision: false,
                    thinking: item.0.contains("reason"), search: true, created: 3 - index)
        }
    }

    public static func named(_ id: String) -> AIProviderID? { AIProviderID(rawValue: id) }
}

/// A provider's key, plus what two providers need besides: Cloudflare's account ID and Alibaba's regional endpoint.
public struct ProviderCredential: Sendable, Equatable {
    public var key: String
    public var accountID: String?
    public var endpoint: String?
    public init(key: String, accountID: String? = nil, endpoint: String? = nil) {
        self.key = key; self.accountID = accountID; self.endpoint = endpoint
    }

    /// Where this provider's chat and model list live for this credential, or nil when something it needs is
    /// missing or not an official endpoint.
    public func base(for provider: AIProviderID) -> String? {
        switch provider {
        case .cloudflare:
            guard let account = accountID?.trimmingCharacters(in: .whitespaces),
                  account.range(of: "^[A-Fa-f0-9]{32}$", options: .regularExpression) != nil else { return nil }
            return provider.base + "/" + account + "/ai/v1"
        case .alibaba:
            guard let endpoint = endpoint?.trimmingCharacters(in: .whitespaces), !endpoint.isEmpty else { return provider.base }
            return Self.validAlibabaEndpoint(endpoint) ? endpoint.trimmingCharacters(in: CharacterSet(charactersIn: "/")) : nil
        default: return provider.base
        }
    }

    /// Model Studio's official endpoints only (the web's `validAlibabaBase`), so a key is never sent elsewhere.
    public static func validAlibabaEndpoint(_ value: String) -> Bool {
        guard let url = URL(string: value.hasSuffix("/") ? String(value.dropLast()) : value), url.scheme == "https",
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil, url.port == nil,
              url.path == "/compatible-mode/v1", let host = url.host?.lowercased() else { return false }
        return host.range(of: #"^dashscope(-intl|-us)?\.aliyuncs\.com$"#, options: .regularExpression) != nil
            || host.range(of: #"^[a-z0-9-]+\.(ap-southeast-1|us-east-1|cn-beijing|cn-hongkong|ap-northeast-1)\.maas\.aliyuncs\.com$"#, options: .regularExpression) != nil
    }

    /// Keychain names for the two extra fields, next to the key itself.
    public static func accountSlot(_ provider: AIProviderID) -> String { provider.rawValue + ".account" }
    public static func endpointSlot(_ provider: AIProviderID) -> String { provider.rawValue + ".endpoint" }
}
