import Foundation
import Testing
@testable import LumenCore

/// Answers chats, and requests for a name with whatever each model is told to say.
private final class NamingClient: AIStreamingClient, @unchecked Sendable {
    private let lock = NSLock()
    private var asked: [String] = []
    let names: [String: String]
    init(_ names: [String: String]) { self.names = names }
    var namers: [String] { lock.withLock { asked } }
    func stream(messages: [ChatMessage], model: AIModel, apiKey: String) async throws -> AsyncThrowingStream<String, Error> {
        let naming = messages.last?.content.hasPrefix("Write a short title") == true
        if naming { lock.withLock { asked.append(model.id) } }
        guard !naming || names[model.id] != nil else { throw ProviderRequestError.http(429, "x") }
        let text = naming ? names[model.id]! : "An answer."
        return AsyncThrowingStream { $0.yield(text); $0.finish() }
    }
}

@MainActor @Suite struct ChatTitleTests {
    private let groq = AIModel(id: "llama", name: "Llama", providerId: "groq")
    private let light = AIModel(id: "gemini-flash-lite", name: "Flash-Lite", providerId: "gemini")

    private func engine(_ client: NamingClient, names: Bool = true, helper: Bool = true) -> ChatEngine {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let engine = ChatEngine(client: client, store: FileConversationStore(directory: folder, legacyDefaults: nil),
                                attachmentStore: FileAttachmentStore(directory: folder.appendingPathComponent("A")))
        engine.namesChats = names
        let light = self.light
        if helper { engine.recapHelper = { ReplyAttempt(model: light, apiKey: "k") } }
        engine.selectModel(groq)
        return engine
    }

    @Test func aNewChatIsNamedAfterItsFirstAnswer() async {
        let client = NamingClient([light.id: "**Loan repayment formula**.\n"])
        let engine = engine(client)
        await engine.send(prompt: "What would I pay each month on a loan of 12,000?", apiKey: "k")
        #expect(engine.currentConversation.title == "What would I pay each month on a loan of")
        await engine.namingTask?.value
        #expect(engine.currentConversation.title == "Loan repayment formula")
        #expect(engine.savedConversations.first?.title == "Loan repayment formula")
        #expect(engine.pendingMetadata[engine.currentConversation.id]?.last?.title == "Loan repayment formula")
        #expect(client.namers == [light.id])
        await engine.send(prompt: "And over 48 months?", apiKey: "k")
        await engine.namingTask?.value
        #expect(client.namers.count == 1)
    }

    @Test func yourOwnNameIsNeverReplaced() async {
        let client = NamingClient([light.id: "Something else"])
        let engine = engine(client)
        await engine.send(prompt: "Plan a week of dinners for four people", apiKey: "k")
        engine.renameConversation(id: engine.currentConversation.id, title: "Dinners")
        await engine.namingTask?.value
        #expect(engine.currentConversation.title == "Dinners")
    }

    @Test func theAnsweringModelNamesItWhenTheLightOneCannot() async {
        let client = NamingClient([groq.id: "Weekly dinner plan"])
        let engine = engine(client)
        await engine.send(prompt: "Plan a week of dinners for four people", apiKey: "k")
        await engine.namingTask?.value
        #expect(engine.currentConversation.title == "Weekly dinner plan")
        #expect(client.namers == [light.id, groq.id])
    }

    @Test func aChatWithYourOwnServerIsNamedOnlyThere() async {
        let client = NamingClient([light.id: "Leaked", "custom:pc/m": "Private plans"])
        let engine = engine(client)
        engine.selectModel(AIModel(id: "custom:pc/m", name: "M", providerId: "custom"))
        await engine.send(prompt: "Something I only tell my own server", apiKey: "k")
        await engine.namingTask?.value
        #expect(client.namers == ["custom:pc/m"])
        #expect(engine.currentConversation.title == "Private plans")
    }

    @Test func namingGivesUpQuietlyAndHellosWait() async {
        let client = NamingClient([:])
        let engine = engine(client)
        await engine.send(prompt: "hi", apiKey: "k")
        #expect(client.namers.isEmpty)
        for text in ["What is a good book on sleep?", "And another?", "One more?"] { await engine.send(prompt: text, apiKey: "k"); await engine.namingTask?.value }
        #expect(client.namers.count == 4)
        #expect(engine.currentConversation.title == "hi")
        #expect(engine.errorMessage == nil)
        let off = NamingClient([light.id: "Name"]), quiet = self.engine(off, names: false)
        await quiet.send(prompt: "What is a good book on sleep?", apiKey: "k")
        #expect(off.namers.isEmpty)
    }

    @Test func namesAreTidy() {
        #expect(ChatTitle.snippet("## Plan\nmore") == "Plan")
        #expect(ChatTitle.snippet("What is the speed of light?") == "What is the speed of light?")
        #expect(ChatTitle.snippet(String(repeating: "x", count: 90)).count == 40)
        #expect(ChatTitle.snippet("  \n ") == "")
        #expect(ChatTitle.clean("Title: \"Trip to Aswan\"") == "Trip to Aswan")
        #expect(ChatTitle.clean("<think>hm\nok</think>\nTrip to Aswan") == "Trip to Aswan")
        #expect(ChatTitle.clean("«خطة السفر إلى أسوان»") == "خطة السفر إلى أسوان")
        #expect(ChatTitle.clean("Sure! Here is an answer to your question about books, sleep and other things you may like.") == nil)
        #expect(ChatTitle.clean("\n \n") == nil)
        let first = ChatMessage(role: .user, content: "What would I pay each month on a loan of 12,000?")
        #expect(ChatTitle.isAutomatic("What would I pay each month on a", first: first)) // as versions before 0.14 cut it
        #expect(!ChatTitle.isAutomatic("Loans", first: first))
    }
}
