import Foundation
import Observation
import LumenCore

@MainActor @Observable final class LumenRuntime {
    let composer: DraftState
    let engine: ChatEngine
    let auth: AuthEngine
    let connections: ProviderConnections
    let sync: CloudChatSync
    let dictation = Dictation()
    let readAloud = ReadAloud()
    let notifier = ReplyNotifier()
    let updater: AppUpdater
    let knowledge = KnowledgeStore(folder: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Knowledge", isDirectory: true))
    private var activeAccount: String?

    init() {
        #if DEBUG && targetEnvironment(simulator)
        if DebugIntegration.enabled {
            let keys = KeychainProviderKeys(service: "io.github.seifonyx.lumen.integration-keys")
            composer = DraftState(store: FileDraftStore(directory: DebugIntegration.directory().appendingPathComponent("Drafts")), defaults: UserDefaults(suiteName: "lumen.integration")!)
            engine = ChatEngine(client: OpenAICompatibleStreamingClient(baseURL: DebugIntegration.providerURL),
                                store: FileConversationStore(directory: DebugIntegration.directory(), legacyDefaults: nil),
                                attachmentStore: FileAttachmentStore(directory: DebugIntegration.directory().appendingPathComponent("Attachments")))
            auth = AuthEngine(client: FirebaseSession(credentialSource: DebugIntegration.credential))
            connections = ProviderConnections(keyStore: keys, catalog: ProviderCatalog(baseURL: DebugIntegration.providerURL),
                                              cache: FileModelCatalogCache(directory: DebugIntegration.directory().appendingPathComponent("Models")),
                                              customStore: FileCustomModelsStore(directory: DebugIntegration.directory()))
            engine.health = ModelHealth(store: FileModelHealthStore(directory: DebugIntegration.directory()))
        } else {
            let keys = KeychainProviderKeys()
            keys.migrateLegacyKey()
            composer = DraftState()
            engine = ChatEngine()
            auth = AuthEngine(client: FirebaseSession())
            connections = ProviderConnections(keyStore: keys, cache: FileModelCatalogCache(), customStore: FileCustomModelsStore())
            engine.health = ModelHealth(store: FileModelHealthStore())
        }
        #else
        let keys = KeychainProviderKeys()
        keys.migrateLegacyKey()
        composer = DraftState()
        engine = ChatEngine()
        auth = AuthEngine(client: FirebaseSession())
        connections = ProviderConnections(keyStore: keys, cache: FileModelCatalogCache(), customStore: FileCustomModelsStore())
        engine.health = ModelHealth(store: FileModelHealthStore())
        #endif
        connections.onKeyChanged = { [weak engine] provider in engine?.health?.forgiveProvider(provider) }
        #if DEBUG && targetEnvironment(simulator)
        engine.webTools = !DebugIntegration.enabled // UI tests never reach the real web
        #else
        engine.webTools = true
        #endif
        engine.namesChats = engine.webTools
        engine.webHelper = { [weak connections, weak engine] in
            guard let connections else { return nil }
            return Self.webHelper(connections, health: engine?.health?.snapshot() ?? .empty)
        }
        engine.webSearcher = { [weak connections] in
            guard let key = connections?.searchKey, !key.isEmpty else { return nil }
            return WebSearcher(key: key)
        }
        engine.recapHelper = { [weak connections, weak engine] in
            guard let connections else { return nil }
            // Google's light models allow the most free messages a day and read a long chat whole.
            let health = engine?.health?.snapshot() ?? .empty
            let light = connections.usableModels.filter { $0.providerId == "gemini" && $0.id.contains("flash-lite") && !health.isCooling($0) }.max { $0.id < $1.id }
            guard let light, let key = connections.key(for: light) else { return nil }
            return ReplyAttempt(model: light, apiKey: key)
        }
        let knowledge = self.knowledge
        engine.knowledge = { account, project, question in
            await knowledge.search(question, project: KnowledgeStore.key(account: account, project: project))
        }
        engine.imageMaker = { [weak connections] in
            guard let connections else { return nil }
            return ImageMaker.maker(connections)
        }
        sync = CloudChatSync(engine: engine)
        updater = Self.makeUpdater()
        notifier.attach(to: engine)
        connections.onCustomChanged = { [weak sync] custom in sync?.saveCustom(custom) }
        sync.receiveCustom = { [weak connections] uid, fields in
            guard let connections, connections.accountID == uid else { return }
            connections.receiveCustom(fields)
        }
        sync.customSaved = { [weak connections] uid, custom in
            guard let connections, connections.accountID == uid else { return }
            connections.customWasSaved(custom)
        }
        sync.receiveKeys = { [weak connections] uid, keys in
            Task { @MainActor [weak connections] in
                #if DEBUG && targetEnvironment(simulator)
                DebugIntegration.record("cloud-key-import", fields: ["accountMatches": String(connections?.accountID == uid), "count": String(keys.count)])
                #endif
                guard let connections, connections.accountID == uid else { return }
                await connections.importAccountKeys(keys)
                #if DEBUG && targetEnvironment(simulator)
                DebugIntegration.record("cloud-import-complete", fields: ["modelCount": String(connections.models.count), "errorCount": String(connections.errors.count)])
                #endif
            }
        }
    }

    /// The Gemini model that searches and watches for models that can't: a current Flash (fast, and on Google's free
    /// plan), else any Gemini model with a key.
    static func webHelper(_ connections: ProviderConnections, health: ModelHealthSnapshot = .empty) -> ReplyAttempt? {
        let gemini = connections.usableModels.filter { !health.isCooling($0) && ModelLineup.isFree($0) }.filter {
            let id = $0.id.lowercased()
            return $0.providerId == "gemini" && id.hasPrefix("gemini-") && !id.contains("image") && !id.contains("tts")
        }
        let ranked = gemini.sorted { lhs, rhs in
            func rank(_ model: AIModel) -> Int {
                let id = model.id.lowercased()
                if id == "gemini-flash-latest" { return 0 }
                if id.contains("flash") && !id.contains("lite") { return 1 }
                if id.contains("flash") { return 2 }
                return 3
            }
            return rank(lhs) == rank(rhs) ? lhs.id > rhs.id : rank(lhs) < rank(rhs)
        }
        guard let model = ranked.first, let key = connections.key(for: model) else { return nil }
        return ReplyAttempt(model: model, apiKey: key)
    }

    private static func makeUpdater() -> AppUpdater {
        #if DEBUG && targetEnvironment(simulator)
        if DebugIntegration.enabled { return AppUpdater.integration() }
        #endif
        return AppUpdater()
    }

    func start() async {
        await auth.start()
        accountChanged()
    }

    func accountChanged() {
        let id = auth.currentUser?.id ?? "device"
        guard activeAccount != id else { return }
        activeAccount = id
        connections.activateAccount(to: id)
        sync.connect(userID: auth.currentUser?.id)
        composer.synchronize(accountID: id, conversationID: engine.currentConversation.id, temporary: engine.isTemporary)
        Task { await connections.refresh() }
    }
}
