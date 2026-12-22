import Foundation

/// What a model you added can do. Tools stay off until a test says otherwise.
public struct CustomModel: Identifiable, Equatable, Hashable, Sendable {
    public var id: String
    public var name: String?
    public var tools: Bool
    public var vision: Bool
    public var streaming: Bool
    public var contextLength: Int?
    public var uncensored: Bool
    /// Only a mark on a model its provider lists: it isn't added when the provider stops listing it.
    public var markOnly = false

    public init(id: String, name: String? = nil, tools: Bool = false, vision: Bool = false, streaming: Bool = true,
                contextLength: Int? = nil, uncensored: Bool = true) {
        self.id = id; self.name = name; self.tools = tools; self.vision = vision
        self.streaming = streaming; self.contextLength = contextLength; self.uncensored = uncensored
    }

    /// Letters, digits and the marks model IDs use, as on the web (`parseModelId`).
    public static func validID(_ id: String) -> Bool {
        id.count <= 200 && id.range(of: #"^[A-Za-z0-9_.@/:~-]+$"#, options: .regularExpression) != nil
            && !id.split(separator: "/").contains { $0 == "." || $0 == ".." }
    }

    var fields: [String: Any] {
        var fields: [String: Any] = ["id": id, "tools": tools, "vision": vision, "streaming": streaming, "uncensored": uncensored]
        if let name { fields["name"] = name }
        if let contextLength { fields["context"] = contextLength }
        if markOnly { fields["mark"] = true }
        return fields
    }
    init?(fields: [String: Any]) {
        guard let id = fields["id"] as? String, Self.validID(id) else { return nil }
        let context = (fields["context"] as? NSNumber)?.intValue
        self.init(id: id, name: (fields["name"] as? String)?.nilIfEmpty, tools: fields["tools"] as? Bool ?? false,
                  vision: fields["vision"] as? Bool ?? false, streaming: fields["streaming"] as? Bool ?? true,
                  contextLength: context.flatMap { $0 > 0 ? $0 : nil }, uncensored: fields["uncensored"] as? Bool ?? true)
        markOnly = fields["mark"] as? Bool ?? false
    }
}

/// A server of yours that speaks the OpenAI format: Ollama, LM Studio, vLLM, or a notebook behind a tunnel.
/// Its ID never changes, so a new address keeps its models, layouts and chats.
public struct CustomEndpoint: Identifiable, Equatable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var baseURL: String
    public var key: String
    public var models: [CustomModel]

    public init(id: String = CustomEndpoint.newID(), name: String, baseURL: String, key: String = "", models: [CustomModel] = []) {
        self.id = id; self.name = name; self.baseURL = baseURL; self.key = key; self.models = models
    }

    public static func newID() -> String { String(UUID().uuidString.lowercased().filter { $0 != "-" }.prefix(8)) }

    public enum AddressProblem: Error, LocalizedError {
        case invalid, insecure
        public var errorDescription: String? {
            switch self {
            case .invalid: "Enter the server's address, like https://my-tunnel.trycloudflare.com."
            case .insecure: "Use https for a server on the internet. Plain http works only on your own network."
            }
        }
    }

    /// The API base from whatever was pasted: "my-tunnel.trycloudflare.com" → "https://my-tunnel.trycloudflare.com/v1".
    /// Plain http is only for your own network, so a key never crosses the internet unencrypted.
    public static func address(_ text: String) throws -> String {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 2048 else { throw AddressProblem.invalid }
        if !text.contains("://") {
            let host = text.split(whereSeparator: { $0 == "/" || $0 == ":" }).first.map(String.init) ?? ""
            text = (isLocal(host) ? "http://" : "https://") + text
        }
        guard var parts = URLComponents(string: text), let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil else { throw AddressProblem.invalid }
        guard scheme == "https" || isLocal(host) else { throw AddressProblem.insecure }
        parts.scheme = scheme
        parts.query = nil
        parts.fragment = nil
        var path = parts.path
        while path.hasSuffix("/") { path.removeLast() }
        for ending in ["/chat/completions", "/models"] where path.hasSuffix(ending) { path.removeLast(ending.count) }
        parts.path = path.isEmpty ? "/v1" : path
        guard let result = parts.string else { throw AddressProblem.invalid }
        return result
    }

    static func isLocal(_ host: String) -> Bool {
        let host = host.lowercased()
        return host == "localhost" || host.hasSuffix(".local")
            || host.range(of: #"^(127|10)\.\d+\.\d+\.\d+$|^192\.168\.\d+\.\d+$|^172\.(1[6-9]|2\d|3[01])\.\d+\.\d+$"#, options: .regularExpression) != nil
    }

    func fields(withKey: Bool) -> [String: Any] {
        var fields: [String: Any] = ["id": id, "name": name, "baseUrl": baseURL, "models": models.map(\.fields)]
        if withKey { fields["key"] = key }
        return fields
    }
    init?(fields: [String: Any]) {
        guard let id = fields["id"] as? String, id.range(of: "^[a-z0-9]{4,32}$", options: .regularExpression) != nil,
              let address = (fields["baseUrl"] as? String).flatMap({ try? Self.address($0) }) else { return nil }
        self.init(id: id, name: (fields["name"] as? String)?.nilIfEmpty ?? "Custom endpoint", baseURL: address, key: fields["key"] as? String ?? "",
                  models: (fields["models"] as? [[String: Any]] ?? []).compactMap(CustomModel.init(fields:)))
    }
}

/// Everything you added yourself: your endpoints, and models added by ID or marked by hand under the built-in
/// providers. One field of the account document (`customModels`), the same on the web.
public struct CustomModels: Equatable, Sendable {
    public var endpoints: [CustomEndpoint]
    /// Keyed as "provider:model" (`AIModel.key`).
    public var models: [String: CustomModel]

    public init(endpoints: [CustomEndpoint] = [], models: [String: CustomModel] = [:]) {
        self.endpoints = endpoints; self.models = models
    }
    public static let field = "customModels"
    public var isEmpty: Bool { endpoints.isEmpty && models.isEmpty }

    static func provider(of key: String) -> String { String(key.prefix { $0 != ":" }) }

    /// `withKeys` only for the account document, where every other provider's key is kept too.
    public func fields(withKeys: Bool) -> [String: Any] {
        let marked = models.sorted { $0.key < $1.key }.map { key, model -> [String: Any] in
            var fields = model.fields
            fields["provider"] = Self.provider(of: key)
            return fields
        }
        return ["endpoints": endpoints.map { $0.fields(withKey: withKeys) }, "models": marked]
    }
    public init(fields: [String: Any]) {
        var seen = Set<String>()
        endpoints = (fields["endpoints"] as? [[String: Any]] ?? []).compactMap(CustomEndpoint.init(fields:)).filter { seen.insert($0.id).inserted }
        models = [:]
        for item in fields["models"] as? [[String: Any]] ?? [] {
            guard let id = item["provider"] as? String, let provider = AIProviderID(rawValue: id), provider != .custom,
                  let model = CustomModel(fields: item) else { continue }
            models[id + ":" + model.id] = model
        }
    }

    /// The providers' own lists with what you added: marks applied, missing models added, endpoints' models last.
    func applied(to listed: [AIModel], connected: Set<String>) -> [AIModel] {
        func made(_ model: CustomModel, id: String, provider: String, endpoint: String? = nil) -> AIModel {
            var made = AIModel(id: id, name: model.name ?? ProviderCatalog.prettyName(model.id), providerId: provider,
                               contextWindow: model.contextLength, vision: model.vision, endpoint: endpoint)
            made.tools = model.tools
            made.streaming = model.streaming
            made.uncensored = model.uncensored
            return made
        }
        var left = models
        var result = listed.map { model -> AIModel in
            guard let mark = left.removeValue(forKey: model.key) else { return model }
            var model = model
            model.uncensored = mark.uncensored
            return model
        }
        for (key, model) in left.sorted(by: { $0.key < $1.key }) where !model.markOnly && connected.contains(Self.provider(of: key)) {
            var added = made(model, id: model.id, provider: Self.provider(of: key))
            added.addedByHand = true
            result.append(added)
        }
        for endpoint in endpoints {
            for model in endpoint.models {
                var added = made(model, id: endpoint.id + "/" + model.id, provider: AIProviderID.custom.rawValue, endpoint: endpoint.baseURL)
                added.endpointName = endpoint.name
                result.append(added)
            }
        }
        return result
    }
}

public extension AIModel {
    /// The name its provider goes by: your endpoint's own name for a custom one.
    var providerName: String { endpointName ?? provider?.name ?? providerId }
    internal var isOnOwnEndpoint: Bool { providerId == AIProviderID.custom.rawValue }
    /// The ID the server knows it by, without the endpoint in front.
    var requestID: String { isOnOwnEndpoint ? id.split(separator: "/", maxSplits: 1).last.map(String.init) ?? id : id }
    /// What fails together: a provider, or one endpoint of yours.
    var source: String { isOnOwnEndpoint ? providerId + ":" + id.prefix { $0 != "/" } : providerId }
    /// Marked by you, else known by its name.
    var isUncensored: Bool {
        uncensored ?? ModelProfileCache.value(self, "uncensored") {
            id.range(of: "dolphin|uncensored|abliterat|heretic|venice-edition", options: [.regularExpression, .caseInsensitive]) != nil
        }
    }
    /// Auto never picks an uncensored model, nor one added by ID that costs money. Both answer only when you
    /// choose them, or a layout that has them.
    var allowedInAuto: Bool { !isUncensored && (addedByHand != true || isFree) }
}

/// Your endpoints as kept on this iPhone, without their keys (those are in Keychain).
public protocol CustomModelsStore: Sendable {
    func load(accountID: String) -> Data?
    func save(_ data: Data, accountID: String)
}
public struct FileCustomModelsStore: CustomModelsStore {
    let directory: URL
    public init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Lumen", isDirectory: true)
    }
    private func file(_ account: String) -> URL {
        let safe = account.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? String($0) : "_" }.joined()
        return directory.appendingPathComponent("CustomModels-" + safe + ".json")
    }
    public func load(accountID: String) -> Data? { try? Data(contentsOf: file(accountID)) }
    public func save(_ data: Data, accountID: String) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: file(accountID), options: .atomic)
    }
}

/// When an endpoint of yours counts as offline.
enum EndpointHealth {
    /// How long a server gets to say it's there. The model itself may take longer to start.
    static let patience: TimeInterval = 4
    /// What a tunnel or proxy answers when nothing is behind it (Cloudflare's 52x and 530).
    static func down(_ status: Int) -> Bool { status == 502 || status == 504 || (520...530).contains(status) }
    static func down(_ error: any Error) -> Bool {
        guard let error = error as? URLError else { return false }
        return ![.cancelled, .notConnectedToInternet, .dataNotAllowed].contains(error.code)
    }
}
