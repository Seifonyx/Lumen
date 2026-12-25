import Foundation
import Observation

@MainActor public protocol ProviderKeyStore {
    func key(providerID: String, accountID: String) throws -> String?
    func setKey(_ key: String?, providerID: String, accountID: String) throws
    /// Which keys exist for the account, found in one look-up. Nil means look each one up.
    func savedProviderIDs(accountID: String) -> Set<String>?
}

public extension ProviderKeyStore {
    func savedProviderIDs(accountID: String) -> Set<String>? { nil }
}
public protocol ModelCatalogClient: Sendable {
    func models(provider: AIProviderID, apiKey: String) async throws -> [AIModel]
    func models(provider: AIProviderID, credential: ProviderCredential) async throws -> [AIModel]
}
public extension ModelCatalogClient {
    func models(provider: AIProviderID, credential: ProviderCredential) async throws -> [AIModel] {
        try await models(provider: provider, apiKey: credential.key)
    }
}
extension ProviderCatalog: ModelCatalogClient {}

/// The last model lists, kept so Auto and the model menu are ready the moment Lumen opens, before any provider
/// answers. Model names only; keys stay in Keychain.
public protocol ModelCatalogCache: Sendable {
    func load(accountID: String) -> [AIModel]?
    func save(_ models: [AIModel], accountID: String)
}
public struct FileModelCatalogCache: ModelCatalogCache {
    let directory: URL
    public init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LumenModels", isDirectory: true)
    }
    private func file(_ account: String) -> URL {
        let safe = account.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? String($0) : "_" }.joined()
        return directory.appendingPathComponent("models-" + safe + ".json")
    }
    public func load(accountID: String) -> [AIModel]? {
        (try? Data(contentsOf: file(accountID))).flatMap { try? JSONDecoder().decode([AIModel].self, from: $0) }
    }
    public func save(_ models: [AIModel], accountID: String) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(models) { try? data.write(to: file(accountID), options: .atomic) }
    }
}

@MainActor @Observable public final class ProviderConnections {
    /// Every model, with yours: `listed` as the providers gave it, then `custom` applied.
    public private(set) var models: [AIModel] = []
    @ObservationIgnored private var listed: [AIModel] = []
    /// Your endpoints and the models you added or marked, with the endpoints' keys.
    public private(set) var custom = CustomModels()
    /// Changed here and not yet saved to the account: this iPhone's version wins until it is.
    @ObservationIgnored private var customPending = false
    @ObservationIgnored private let customStore: (any CustomModelsStore)?
    /// Called to save your endpoints and models with the account.
    @ObservationIgnored public var onCustomChanged: ((CustomModels) -> Void)?
    /// The models that can answer now (connected, with a key): kept up to date so screens never work it out per draw.
    public private(set) var usableModels: [AIModel] = []
    @ObservationIgnored private var usableKeys: Set<String> = []
    @ObservationIgnored private var byID: [String: AIModel] = [:]
    @ObservationIgnored private var cacheSave: Task<Void, Never>?
    public private(set) var connected: Set<String> = []
    public private(set) var loading: Set<String> = []
    public private(set) var errors: [String: String] = [:]
    public private(set) var accountID = "device"
    /// The Tavily key, for web search with any model. Empty when there is none.
    public private(set) var searchKey = ""
    @ObservationIgnored private let keyStore: any ProviderKeyStore
    @ObservationIgnored private let catalog: any ModelCatalogClient
    @ObservationIgnored private let cache: (any ModelCatalogCache)?
    @ObservationIgnored private var credentials: [String: ProviderCredential] = [:]
    @ObservationIgnored private var epoch = UUID()
    @ObservationIgnored private var operations: [String: UUID] = [:]
    /// Called when a provider's key changes, so Auto gives it another chance at once.
    @ObservationIgnored public var onKeyChanged: ((String) -> Void)?

    public init(keyStore: any ProviderKeyStore, catalog: any ModelCatalogClient = ProviderCatalog(), cache: (any ModelCatalogCache)? = nil, customStore: (any CustomModelsStore)? = nil) {
        self.keyStore = keyStore
        self.customStore = customStore
        self.catalog = catalog
        self.cache = cache
    }

    public func key(for model: AIModel?) -> String? {
        guard let model, usableKeys.contains(model.key) else { return nil }
        // Your own server may need no key: an empty one is still an answer.
        if model.isOnOwnEndpoint { return custom.endpoints.first { $0.id + "/" == model.id.prefix($0.id.count + 1) }?.key }
        return credentials[model.providerId]?.key
    }
    /// A model by its ID (and provider, when known), without searching the whole list.
    public func model(id: String, provider: String? = nil) -> AIModel? {
        if let provider { return usableKeys.contains(provider + ":" + id) ? byID[provider + ":" + id] : models.first { $0.id == id && $0.providerId == provider } }
        return byID[id]
    }

    /// Call after any change to models, connected or credentials.
    private func reindex() {
        models = custom.applied(to: listed, connected: connected)
        usableModels = models.filter { $0.isOnOwnEndpoint || connected.contains($0.providerId) && credentials[$0.providerId] != nil }
        usableKeys = Set(usableModels.map(\.key))
        var index: [String: AIModel] = [:]
        for model in models {
            index[model.key] = model
            if index[model.id] == nil { index[model.id] = model }
        }
        byID = index
    }

    /// Saving every provider's models takes a moment: done once things settle, away from the main thread.
    private func saveCacheSoon() {
        guard let cache else { return }
        cacheSave?.cancel()
        let account = accountID
        cacheSave = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled, let self else { return }
            let models = self.listed
            await Task.detached(priority: .utility) { cache.save(models, accountID: account) }.value
        }
    }
    public func savedKey(provider: AIProviderID) -> String { credentials[provider.rawValue]?.key ?? "" }
    public func savedAccountID(provider: AIProviderID) -> String { credentials[provider.rawValue]?.accountID ?? "" }
    public func savedEndpoint(provider: AIProviderID) -> String { credentials[provider.rawValue]?.endpoint ?? "" }

    public func activateAccount(to id: String) {
        epoch = UUID()
        accountID = id
        credentials = [:]; listed = []; models = []; custom = CustomModels(); customPending = false; searchKey = ""; connected = []; loading = []; errors = [:]; operations = [:]
        let started = ContinuousClock.now
        let saved = keyStore.savedProviderIDs(accountID: id)
        for provider in AIProviderID.allCases {
            if let saved, !saved.contains(provider.rawValue) { continue }
            do {
                if let key = try keyStore.key(providerID: provider.rawValue, accountID: id), !key.isEmpty {
                    credentials[provider.rawValue] = ProviderCredential(
                        key: key,
                        accountID: provider == .cloudflare ? try keyStore.key(providerID: ProviderCredential.accountSlot(provider), accountID: id) : nil,
                        endpoint: provider == .alibaba ? try keyStore.key(providerID: ProviderCredential.endpointSlot(provider), accountID: id) : nil)
                }
            } catch { errors[provider.rawValue] = "The saved key could not be read from Keychain. Unlock your iPhone and try again." }
        }
        // Last time's models, so Auto works before the providers answer. A refresh replaces them.
        let keysRead = ContinuousClock.now
        if let cached = cache?.load(accountID: id) {
            listed = ModelLineup.current(cached.filter { credentials[$0.providerId] != nil })
            connected = Set(listed.map(\.providerId))
        }
        loadCustom()
        if saved?.contains(WebSearcher.slot) != false { searchKey = (try? keyStore.key(providerID: WebSearcher.slot, accountID: id)) ?? "" }
        reindex()
        Diagnostics.log(.catalog, "account_loaded", ["keys": credentials.count, "cachedModels": models.count,
                                                    "keychainMs": keysRead - started, "cacheMs": ContinuousClock.now - keysRead])
    }

    public func switchAccount(to id: String) async {
        activateAccount(to: id)
        await refresh()
    }

    /// Every saved provider at once: the slowest one no longer holds up the rest.
    public func refresh() async {
        let saved = AIProviderID.allCases.compactMap { provider in credentials[provider.rawValue].map { (provider, $0) } }
        await withTaskGroup(of: Void.self) { group in
            for (provider, credential) in saved {
                group.addTask { await self.connect(provider: provider, credential: credential) }
            }
        }
    }

    /// Saves the web search key in Keychain, or removes it when empty.
    @discardableResult public func setSearchKey(_ key: String) -> Bool {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        do { try keyStore.setKey(key.nilIfEmpty, providerID: WebSearcher.slot, accountID: accountID) } catch { return false }
        searchKey = key
        return true
    }

    /// Keys saved in the Lumen account (on the web). A key already on this iPhone is kept.
    public func importAccountKeys(_ imported: [String: String]) async {
        let ticket = epoch
        if searchKey.isEmpty, let key = imported[WebSearcher.slot] { setSearchKey(key) }
        let fresh = AIProviderID.allCases.compactMap { provider -> (AIProviderID, ProviderCredential)? in
            guard credentials[provider.rawValue] == nil, let key = imported[provider.rawValue] else { return nil }
            return (provider, ProviderCredential(key: key, accountID: imported[ProviderCredential.accountSlot(provider)],
                                                 endpoint: imported[ProviderCredential.endpointSlot(provider)]))
        }
        guard ticket == epoch else { return }
        await withTaskGroup(of: Void.self) { group in
            for (provider, credential) in fresh {
                group.addTask { await self.connect(provider: provider, credential: credential) }
            }
        }
    }

    public func connect(provider: AIProviderID, key: String, accountID extraAccount: String? = nil, endpoint: String? = nil) async {
        await connect(provider: provider, credential: ProviderCredential(key: key, accountID: extraAccount, endpoint: endpoint))
    }

    public func connect(provider: AIProviderID, credential input: ProviderCredential) async {
        let id = provider.rawValue
        var credential = input
        credential.key = credential.key.trimmingCharacters(in: .whitespacesAndNewlines)
        credential.accountID = credential.accountID?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        credential.endpoint = credential.endpoint?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        guard !credential.key.isEmpty else { errors[id] = "Enter your \(provider.name) API key."; return }
        if provider == .cloudflare && credential.base(for: provider) == nil {
            errors[id] = "Enter your Cloudflare account ID: 32 letters and numbers, from the Workers AI dashboard."
            return
        }
        if provider == .alibaba && credential.base(for: provider) == nil {
            errors[id] = "Use an official Model Studio endpoint that ends in /compatible-mode/v1."
            return
        }
        let ticket = epoch
        let operation = UUID()
        operations[id] = operation
        loading.insert(id)
        errors[id] = nil
        defer { if epoch == ticket, operations[id] == operation { loading.remove(id) } }
        let started = ContinuousClock.now
        do {
            let available = try await catalog.models(provider: provider, credential: credential)
            guard epoch == ticket, operations[id] == operation else { return }
            // Refreshing an unchanged key needn't write Keychain again.
            if credentials[id] != credential {
                do {
                    try keyStore.setKey(credential.key, providerID: id, accountID: accountID)
                    if provider == .cloudflare { try keyStore.setKey(credential.accountID, providerID: ProviderCredential.accountSlot(provider), accountID: accountID) }
                    if provider == .alibaba { try keyStore.setKey(credential.endpoint, providerID: ProviderCredential.endpointSlot(provider), accountID: accountID) }
                } catch {
                    Diagnostics.log(.catalog, "keychain_failed", ["provider": id], level: .error)
                    errors[id] = "This key could not be saved in Keychain. Unlock your iPhone and try again."
                    return
                }
                onKeyChanged?(id)
            }
            credentials[id] = credential
            connected.insert(id)
            var next = listed.filter { $0.providerId != id }
            next.append(contentsOf: available)
            listed = next
            reindex()
            saveCacheSoon()
            Diagnostics.log(.catalog, "provider_ready", ["provider": id, "models": available.count, "ms": ContinuousClock.now - started])
        } catch {
            guard epoch == ticket, operations[id] == operation else { return }
            Diagnostics.log(.catalog, "provider_failed", ["provider": id, "error": Diagnostics.kind(error), "ms": ContinuousClock.now - started], level: .warning)
            errors[id] = (error as? ProviderRequestError)?.errorDescription ?? "Could not connect to \(provider.name). Check your connection and API key."
            // A refused key can't answer either: drop last time's models. A network failure keeps them.
            if case .keyRefused = ReplyFailure.classify(error), credentials[id] == credential {
                connected.remove(id)
                listed.removeAll { $0.providerId == id }
                reindex()
            }
        }
    }

    // MARK: Your endpoints and models

    private static func slot(_ endpoint: String) -> String { "custom." + endpoint }

    private func loadCustom() {
        guard let data = customStore?.load(accountID: accountID),
              let saved = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        custom = CustomModels(fields: saved)
        customPending = saved["pending"] as? Bool ?? false
        for index in custom.endpoints.indices {
            let id = custom.endpoints[index].id
            custom.endpoints[index].key = (try? keyStore.key(providerID: Self.slot(id), accountID: accountID)) ?? ""
        }
    }

    private func keepCustom() {
        var fields = custom.fields(withKeys: false)
        fields["pending"] = customPending
        if let data = try? JSONSerialization.data(withJSONObject: fields) { customStore?.save(data, accountID: accountID) }
    }

    private func adopt(_ next: CustomModels) {
        let old = custom
        for endpoint in next.endpoints {
            let before = old.endpoints.first { $0.id == endpoint.id }
            guard before?.key != endpoint.key || before?.baseURL != endpoint.baseURL else { continue }
            if before?.key != endpoint.key {
                do { try keyStore.setKey(endpoint.key.isEmpty ? nil : endpoint.key, providerID: Self.slot(endpoint.id), accountID: accountID) }
                catch { Diagnostics.log(.catalog, "keychain_failed", ["provider": "custom"], level: .error) }
            }
            // A new address or key gets another chance at once.
            onKeyChanged?(AIProviderID.custom.rawValue + ":" + endpoint.id)
        }
        for endpoint in old.endpoints where !next.endpoints.contains(where: { $0.id == endpoint.id }) {
            try? keyStore.setKey(nil, providerID: Self.slot(endpoint.id), accountID: accountID)
        }
        custom = next
        reindex()
    }

    /// Saves a change made on this iPhone, here and with the account.
    public func updateCustom(_ change: (inout CustomModels) -> Void) {
        var next = custom
        change(&next)
        guard next != custom else { return }
        adopt(next)
        customPending = accountID != "device"
        keepCustom()
        Diagnostics.log(.catalog, "custom_saved", ["endpoints": custom.endpoints.count, "models": custom.models.count])
        if customPending { onCustomChanged?(custom) }
    }

    /// Marks a model as uncensored or not, wherever it comes from.
    public func setUncensored(_ value: Bool, for model: AIModel) {
        updateCustom { custom in
            if model.isOnOwnEndpoint {
                for e in custom.endpoints.indices {
                    for m in custom.endpoints[e].models.indices where custom.endpoints[e].id + "/" + custom.endpoints[e].models[m].id == model.id {
                        custom.endpoints[e].models[m].uncensored = value
                    }
                }
            } else {
                var mark = custom.models[model.key] ?? { var new = CustomModel(id: model.id); new.markOnly = true; return new }()
                mark.uncensored = value
                custom.models[model.key] = mark
            }
        }
    }

    /// The account's copy, nil when it has none. A change still waiting to be saved from here goes first.
    public func receiveCustom(_ fields: [String: Any]?) {
        if customPending || fields == nil && !custom.isEmpty { onCustomChanged?(custom); return }
        guard let fields else { return }
        let next = CustomModels(fields: fields)
        guard next != custom else { return }
        adopt(next)
        keepCustom()
    }

    /// The account has this version now.
    public func customWasSaved(_ saved: CustomModels) {
        guard customPending, saved == custom else { return }
        customPending = false
        keepCustom()
    }

    public func disconnect(provider: AIProviderID) {
        let id = provider.rawValue
        do {
            try keyStore.setKey(nil, providerID: id, accountID: accountID)
            try? keyStore.setKey(nil, providerID: ProviderCredential.accountSlot(provider), accountID: accountID)
            try? keyStore.setKey(nil, providerID: ProviderCredential.endpointSlot(provider), accountID: accountID)
            operations[id] = UUID()
            credentials[id] = nil
            connected.remove(id)
            loading.remove(id)
            listed.removeAll { $0.providerId == id }
            reindex()
            errors[id] = nil
            saveCacheSoon()
            Diagnostics.log(.catalog, "provider_removed", ["provider": id])
        } catch { errors[id] = "Keychain could not remove this key. Unlock your iPhone and try again." }
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
