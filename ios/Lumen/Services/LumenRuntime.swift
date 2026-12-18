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
                                              cache: FileModelCatalogCache(directory: DebugIntegration.directory().appendingPathComponent("Models")))
            engine.health = ModelHealth(store: FileModelHealthStore(directory: DebugIntegration.directory()))
        } else {
            let keys = KeychainProviderKeys()
            keys.migrateLegacyKey()
            composer = DraftState()
            engine = ChatEngine()
            auth = AuthEngine(client: FirebaseSession())
            connections = ProviderConnections(keyStore: keys, cache: FileModelCatalogCache())
            engine.health = ModelHealth(store: FileModelHealthStore())
        }
        #else
        let keys = KeychainProviderKeys()
        keys.migrateLegacyKey()
        composer = DraftState()
        engine = ChatEngine()
        auth = AuthEngine(client: FirebaseSession())
        connections = ProviderConnections(keyStore: keys, cache: FileModelCatalogCache())
        engine.health = ModelHealth(store: FileModelHealthStore())
        #endif
        connections.onKeyChanged = { [weak engine] provider in engine?.health?.forgiveProvider(provider) }
        sync = CloudChatSync(engine: engine)
        updater = Self.makeUpdater()
        notifier.attach(to: engine)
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
