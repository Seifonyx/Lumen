import Foundation
import Testing
@testable import LumenCore

@Suite struct DiagnosticsTests {
    private func directory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("lumen-diagnostics-\(UUID().uuidString)", isDirectory: true)
    }
    private func lines(_ log: Diagnostics) throws -> [[String: Any]] {
        log.flush()
        return try log.files().flatMap { file in
            try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map {
                try #require(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
            }
        }
    }

    @Test func eventsAreWrittenAsOneJSONLinePerEvent() throws {
        let folder = directory()
        let log = Diagnostics(directory: folder)
        log.start(directory: folder)
        log.log(.reply, "first_word", ["model": "groq:llama-3.3-70b-versatile", "ms": 412.5, "hedged": false, "n": 2])
        log.log(.hang, "main_thread", ["ms": Duration.milliseconds(740)], level: .warning)
        let events = try lines(log)
        #expect(events.count == 2)
        #expect(events[0]["a"] as? String == "reply")
        #expect(events[0]["e"] as? String == "first_word")
        #expect(events[0]["model"] as? String == "groq:llama-3.3-70b-versatile", "Model IDs stay readable")
        #expect(events[0]["s"] as? String == log.session)
        #expect(events[1]["ms"] as? Double == 740)
        #expect(events[1]["l"] as? String == "w")
        #expect(log.breadcrumbs == ["reply.first_word", "hang.main_thread"])
    }

    @Test func secretsAndPersonalDetailsNeverReachTheLog() {
        let samples = [
            "Authorization: Bearer sk-proj-abcdefghijklmnop1234567890",
            "gsk_abcdefghijklmnopqrstuvwx12345",
            "AIzaSyA1234567890abcdefghijklmnopqrstu",
            "https://generativelanguage.googleapis.com/v1beta/models?key=AIzaSecret123456789",
            "write to someone@example.com please",
            "token a1b2c3d4e5f6a7b8c9d0e1f2a3b4c5d6e7f8",
        ]
        for sample in samples {
            let clean = Diagnostics.scrub(sample)
            #expect(clean.contains("[redacted]"), "\(sample) → \(clean)")
            #expect(!clean.contains("abcdefghijklmnop") && !clean.contains("Secret") && !clean.contains("example.com"))
        }
        // What the log is for stays readable.
        for keep in ["accounts/fireworks/models/llama-v3p1-405b-instruct", "meta-llama/llama-4-scout-17b-16e-instruct", "http429", "generativelanguage.googleapis.com"] {
            #expect(Diagnostics.scrub(keep) == keep)
        }
        #expect(Diagnostics.scrub(String(repeating: "word ", count: 100)).count <= 161)
    }

    @Test func idsAreHashedStably() {
        #expect(Diagnostics.hash("chat-123") == Diagnostics.hash("chat-123"))
        #expect(Diagnostics.hash("chat-123") != Diagnostics.hash("chat-124"))
        #expect(Diagnostics.hash("chat-123").count <= 8)
    }

    @Test func oldAndOversizedLogsAreRemoved() throws {
        let folder = directory()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("old\n".utf8).write(to: folder.appendingPathComponent("lumen-2001-01-01.jsonl"))
        try Data(repeating: 65, count: 3_000).write(to: folder.appendingPathComponent("lumen-2999-01-01.jsonl"))
        let log = Diagnostics(directory: folder, maxBytes: 2_000, keepDays: 7)
        log.start(directory: folder)
        log.log(.app, "launch")
        log.flush()
        let names = log.files().map(\.lastPathComponent)
        #expect(!names.contains("lumen-2001-01-01.jsonl"), "Older than a week")
        #expect(names.count == 1, "Over the size limit, the oldest files go first: \(names)")
    }

    @Test func exportJoinsEveryDayAndClearRemovesThem() throws {
        let folder = directory()
        let log = Diagnostics(directory: folder)
        log.start(directory: folder)
        log.log(.app, "launch", ["version": "0.7.1"])
        let export = try #require(log.export())
        #expect(try String(contentsOf: export, encoding: .utf8).contains("\"version\":\"0.7.1\""))
        log.clear()
        #expect(log.files().isEmpty)
    }

    @Test func errorKindsCarryNoText() {
        #expect(Diagnostics.kind(ProviderRequestError.http(429, "Groq")) == "http429")
        #expect(Diagnostics.kind(ProviderRequestError.noAnswer("Groq")) == "noAnswer")
        #expect(Diagnostics.kind(URLError(.timedOut)) == "url-1001")
        #expect(Diagnostics.kind(CancellationError()) == "cancelled")
    }
}

@Suite @MainActor struct ProviderIndexTests {
    final class Keys: ProviderKeyStore {
        var values: [String: String] = [:]
        var reads = 0
        var listed: Set<String>?
        func key(providerID: String, accountID: String) throws -> String? { reads += 1; return values[accountID + ":" + providerID] }
        func setKey(_ key: String?, providerID: String, accountID: String) throws { values[accountID + ":" + providerID] = key }
        func savedProviderIDs(accountID: String) -> Set<String>? { listed }
    }
    struct Catalog: ModelCatalogClient {
        func models(provider: AIProviderID, apiKey: String) async throws -> [AIModel] {
            if apiKey == "refused" { throw ProviderRequestError.http(401, provider.name) }
            return (0..<3).map { AIModel(id: "\(provider.rawValue)-model-\($0)", name: "M\($0)", providerId: provider.rawValue) }
        }
    }

    @Test func usableModelsAndKeysFollowConnections() async {
        let keys = Keys()
        let connections = ProviderConnections(keyStore: keys, catalog: Catalog())
        connections.activateAccount(to: "u")
        await connections.connect(provider: .groq, key: "k1")
        await connections.connect(provider: .gemini, key: "k2")
        #expect(connections.usableModels.count == 6)
        let groq = AIModel(id: "groq-model-1", name: "M1", providerId: "groq")
        #expect(connections.key(for: groq) == "k1")
        #expect(connections.model(id: "gemini-model-2")?.providerId == "gemini")
        #expect(connections.key(for: AIModel(id: "groq-model-1", name: "M1", providerId: "gemini")) == nil, "Same ID, other provider")
        connections.disconnect(provider: .groq)
        #expect(connections.key(for: groq) == nil)
        #expect(connections.usableModels.count == 3)
    }

    @Test func onlyKeysThatExistAreReadAtLaunch() async {
        let keys = Keys()
        keys.values = ["u:groq": "k1"]
        keys.listed = ["groq"]
        let connections = ProviderConnections(keyStore: keys, catalog: Catalog())
        connections.activateAccount(to: "u")
        #expect(keys.reads == 1, "One look-up for the list, one read per saved key, not one per provider")
        #expect(connections.savedKey(provider: .groq) == "k1")
        keys.listed = nil
        keys.reads = 0
        connections.activateAccount(to: "u")
        #expect(keys.reads == AIProviderID.allCases.count + 1, "each provider, and the web search key")
    }

    @Test func refreshingAnUnchangedKeyDoesNotRewriteKeychain() async {
        final class CountingKeys: ProviderKeyStore {
            var writes = 0
            var values: [String: String] = [:]
            func key(providerID: String, accountID: String) throws -> String? { values[accountID + ":" + providerID] }
            func setKey(_ key: String?, providerID: String, accountID: String) throws { writes += 1; values[accountID + ":" + providerID] = key }
        }
        let keys = CountingKeys()
        let connections = ProviderConnections(keyStore: keys, catalog: Catalog())
        connections.activateAccount(to: "u")
        await connections.connect(provider: .groq, key: "k1")
        #expect(keys.writes == 1)
        await connections.refresh()
        #expect(keys.writes == 1)
    }
}

@Suite @MainActor struct SavingTests {
    final class CountingStore: ConversationStore {
        var saves = 0
        var last: ChatSnapshot?
        func load(accountID: String) throws -> ChatSnapshot { ChatSnapshot() }
        func save(_ snapshot: ChatSnapshot, accountID: String) throws { saves += 1; last = snapshot }
    }

    @Test func manyCloudChangesAreSavedOnce() {
        let store = CountingStore()
        let engine = ChatEngine(store: store)
        let before = store.saves
        engine.batchingSaves {
            for n in 0..<200 {
                engine.applyRemoteMetadata(Conversation(id: "chat-\(n)", messages: [ChatMessage(role: .user, content: "Q\(n)")]))
            }
            engine.applyRemoteDeletion(chatID: "chat-3")
        }
        #expect(store.saves == before + 1, "The first sync after launch must not save the whole history once per chat")
        #expect(store.last?.conversations.count == 199)
    }

    @Test func savesOutsideABatchStillHappenAtOnce() {
        let store = CountingStore()
        let engine = ChatEngine(store: store)
        let before = store.saves
        engine.applyRemoteMetadata(Conversation(id: "one", messages: [ChatMessage(role: .user, content: "Q")]))
        #expect(store.saves == before + 1)
    }
}

@Suite struct SpeedTests {
    @Test func autoPicksQuicklyFromHundredsOfModels() {
        let families = ["llama-3.3-70b-versatile", "gemma-4-31b-it", "qwen3-235b-a22b", "deepseek-r1-distill", "mistral-small-latest", "gpt-oss-120b", "command-r7b"]
        let providers = ["groq", "gemini", "openrouter", "cloudflare", "huggingface", "cohere"]
        let models = (0..<300).map { n in
            AIModel(id: "\(families[n % families.count])-\(n)", name: "Model \(n)", providerId: providers[n % providers.count])
        }
        _ = AutoRouter.plan(text: "warm", hasImage: false, conversationCharacters: 0, models: models)
        let clock = ContinuousClock()
        let took = clock.measure {
            for text in ["hi", "Fix this Swift function", "اكتب رسالة", "Prove it step by step"] {
                _ = AutoRouter.plan(text: text, hasImage: false, conversationCharacters: 2_000, models: models)
            }
        }
        // On the phone this was 104 ms for one message with 200 models, while the keyboard animated.
        #expect(took < .milliseconds(80), "Four plans over 300 models took \(took)")
    }

    @Test func markdownIsParsedOncePerText() {
        let text = "# Title\n\n- one\n- two\n\n```swift\nlet x = 1\n```"
        #expect(MarkdownBlocks.parse(text) == MarkdownBlocks.parseUncached(text))
        #expect(MarkdownBlocks.parse(text) == MarkdownBlocks.parse(text))
    }
}

@MainActor @Suite struct SectionTests {
    private func engine(_ chats: [Conversation] = []) -> ChatEngine {
        let store = MemoryConversationStore()
        store.accounts["device"] = ChatSnapshot(conversations: chats)
        return ChatEngine(store: store)
    }

    @Test func sectionsAreMadeRenamedReorderedAndKept() throws {
        let engine = engine()
        var sent: [[ChatSection]] = []
        engine.onSectionsChanged = { sent.append($0) }
        let work = try #require(engine.addSection(name: "  Work  ", symbol: "briefcase"))
        let study = try #require(engine.addSection(name: "Study", symbol: "not-a-symbol"))
        #expect(work.name == "Work")
        #expect(study.symbol == ChatSection.symbols[0])
        #expect(engine.addSection(name: "   ") == nil)
        #expect(engine.addSection(name: String(repeating: "x", count: 41)) == nil)
        #expect(engine.updateSection(id: work.id, name: "Job", symbol: "house"))
        #expect(engine.moveSection(id: study.id, by: -1))
        #expect(engine.sections.map(\.name) == ["Study", "Job"])
        #expect(!engine.moveSection(id: study.id, by: -1))
        #expect(sent.count == 4)
        #expect(sent.last?.map(\.name) == ["Study", "Job"])
    }

    @Test func chatsMoveIntoSectionsAndLeaveWhenTheSectionGoes() throws {
        let chat = Conversation(title: "Plan", messages: [ChatMessage(role: .user, content: "hi")])
        let engine = engine([chat])
        let section = try #require(engine.addSection(name: "Trips", symbol: "airplane"))
        #expect(engine.moveConversation(id: chat.id, toSection: section.id))
        #expect(engine.savedConversations.first { $0.id == chat.id }?.sectionId == section.id)
        #expect(!engine.moveConversation(id: chat.id, toSection: "missing"))
        let grouped = SectionCodec.group(engine.historyConversations, sections: engine.sections)
        #expect(grouped.bySection[section.id]?.map(\.id) == [chat.id])
        #expect(grouped.loose.isEmpty)
        #expect(engine.deleteSection(id: section.id))
        #expect(engine.savedConversations.first { $0.id == chat.id }?.sectionId == nil)
        #expect(engine.sections.isEmpty)
    }

    @Test func sectionsSyncThroughTheAccountAndChatDocuments() throws {
        let section = ChatSection(id: "s1", name: "Work", symbol: "briefcase", createdAt: Date(timeIntervalSince1970: 10))
        let decoded = SectionCodec.sections(from: SectionCodec.fields([section]) + [["id": "s1", "name": "Duplicate"], ["name": "No id"]])
        #expect(decoded == [section])
        #expect(SectionCodec.sections(from: nil) == nil)
        var patch = ChatMetadataPatch(section: SectionAssignment(sectionID: "s1"))
        let remote: [String: Any] = ["title": "x", "rev": 1.0, "updatedAt": 1.0, "ids": [String]()]
        #expect(try WebChatCodec.metadataPatch(patch, remote: remote)["nativeSection"] as? String == "s1")
        patch = ChatMetadataPatch(section: SectionAssignment(sectionID: nil))
        #expect(try WebChatCodec.metadataPatch(patch, remote: remote)["nativeSection"] is NSNull)
        let chat = try WebChatCodec.conversation(id: "c", fields: ["title": "x", "nativeSection": "s1"])
        #expect(chat.sectionId == "s1")
    }

    @Test func sectionsSurviveRelaunch() throws {
        let store = MemoryConversationStore()
        let first = ChatEngine(store: store)
        _ = first.addSection(name: "Kept")
        let snapshot = try #require(store.accounts["device"])
        store.accounts["device"] = try JSONDecoder().decode(ChatSnapshot.self, from: JSONEncoder().encode(snapshot))
        let second = ChatEngine(store: store)
        #expect(second.sections.map(\.name) == ["Kept"])
        second.switchAccount(to: "other")
        #expect(second.sections.isEmpty)
    }
}
