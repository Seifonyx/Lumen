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
    public private(set) var models: [AIModel] = []
    /// The models that can answer now (connected, with a key): kept up to date so screens never work it out per draw.
    public private(set) var usableModels: [AIModel] = []
    @ObservationIgnored private var usableKeys: Set<String> = []
    @ObservationIgnored private var byID: [String: AIModel] = [:]
    @ObservationIgnored private var cacheSave: Task<Void, Never>?
    public private(set) var connected: Set<String> = []
    public private(set) var loading: Set<String> = []
    public private(set) var errors: [String: String] = [:]
    public private(set) var accountID = "device"
    @ObservationIgnored private let keyStore: any ProviderKeyStore
    @ObservationIgnored private let catalog: any ModelCatalogClient
    @ObservationIgnored private let cache: (any ModelCatalogCache)?
    @ObservationIgnored private var credentials: [String: ProviderCredential] = [:]
    @ObservationIgnored private var epoch = UUID()
    @ObservationIgnored private var operations: [String: UUID] = [:]
    /// Called when a provider's key changes, so Auto gives it another chance at once.
    @ObservationIgnored public var onKeyChanged: ((String) -> Void)?

    public init(keyStore: any ProviderKeyStore, catalog: any ModelCatalogClient = ProviderCatalog(), cache: (any ModelCatalogCache)? = nil) {
        self.keyStore = keyStore
        self.catalog = catalog
        self.cache = cache
    }

    public func key(for model: AIModel?) -> String? {
        guard let model, usableKeys.contains(model.key) else { return nil }
        return credentials[model.providerId]?.key
    }
    /// A model by its ID (and provider, when known), without searching the whole list.
    public func model(id: String, provider: String? = nil) -> AIModel? {
        if let provider { return usableKeys.contains(provider + ":" + id) ? byID[provider + ":" + id] : models.first { $0.id == id && $0.providerId == provider } }
        return byID[id]
    }

    /// Call after any change to models, connected or credentials.
    private func reindex() {
        usableModels = models.filter { connected.contains($0.providerId) && credentials[$0.providerId] != nil }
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
            let models = self.models
            await Task.detached(priority: .utility) { cache.save(models, accountID: account) }.value
        }
    }
    public func savedKey(provider: AIProviderID) -> String { credentials[provider.rawValue]?.key ?? "" }
    public func savedAccountID(provider: AIProviderID) -> String { credentials[provider.rawValue]?.accountID ?? "" }
    public func savedEndpoint(provider: AIProviderID) -> String { credentials[provider.rawValue]?.endpoint ?? "" }

    public func activateAccount(to id: String) {
        epoch = UUID()
        accountID = id
        credentials = [:]; models = []; connected = []; loading = []; errors = [:]; operations = [:]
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
            models = ModelLineup.current(cached.filter { credentials[$0.providerId] != nil })
            connected = Set(models.map(\.providerId))
        }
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

    /// Keys saved in the Lumen account (on the web). A key already on this iPhone is kept.
    public func importAccountKeys(_ imported: [String: String]) async {
        let ticket = epoch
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
            var next = models.filter { $0.providerId != id }
            next.append(contentsOf: available)
            models = next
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
                models.removeAll { $0.providerId == id }
                reindex()
            }
        }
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
            models.removeAll { $0.providerId == id }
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
