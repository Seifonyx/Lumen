import Foundation
import Observation

public struct HistoryLoadTicket: Sendable {
    fileprivate let session: UUID
    fileprivate let chatID: String
    fileprivate let version: UInt64
}

@MainActor @Observable public final class ChatEngine {
    public var currentConversation = Conversation()
    public private(set) var savedConversations: [Conversation] = []
    public private(set) var selectedModel: AIModel?
    public private(set) var isStreaming = false
    public private(set) var contextOmittedMessageCount = 0
    /// Number of historical file references left out of the most recent provider request.
    public private(set) var contextOmittedAttachmentCount = 0
    public private(set) var isTemporary = false
    @ObservationIgnored private var temporaryVersions: [Conversation] = []
    @ObservationIgnored private var regularSelectedID: String?
    public var errorMessage: String?
    /// Each project's instructions, by project ID, sent ahead of every message in that project's chats.
    public var projectInstructions: [String: String] = [:]
    /// Project names by ID, for the memory note in a project's chats.
    public var projectNames: [String: String] = [:]
    /// The sidebar sections you made, in order.
    public private(set) var sections: [ChatSection] = []
    /// Called after you change the sections here, so they can be saved with the account.
    @ObservationIgnored public var onSectionsChanged: (([ChatSection]) -> Void)?
    /// The account's personalization. Memory is off until an account's settings arrive: a device without an
    /// account has nowhere to keep memories.
    public var personalization: Personalization = { var value = Personalization(); value.memory = false; return value }()
    /// The account's memories, newest first.
    public var memories: [Memory] = []
    /// Called when a finished reply remembers or forgets something; the cloud sync saves it.
    /// A reply finished on its own (not stopped): the app tells you if you'd left it meanwhile.
    @ObservationIgnored public var onReplyFinished: ((ReplyFinished) -> Void)?
    @ObservationIgnored public var onMemoryOperations: ((MemoryRules.Operations, _ chatID: String, _ projectID: String?) -> Void)?
    /// Counts replies that changed memory, so the chat can say "Memory updated".
    public private(set) var memoryUpdates = 0
    public private(set) var accountID = "device"
    public private(set) var pendingMessages: [String: Set<String>] = [:]
    public private(set) var pendingDeletions: Set<String> = []
    public private(set) var pendingMetadata: [String: [ChatMetadataPatch]] = [:]
    @ObservationIgnored public var onChange: (() -> Void)?
    /// What this iPhone has learned about each model's speed and reliability; Auto reads it and replies teach it.
    @ObservationIgnored public var health: ModelHealth?
    /// How long a reply may take to start before Auto moves on, and when it races a backup.
    @ObservationIgnored public var timings = ReplyTimings()
    /// Built-in tools: searching the web, reading linked pages and watching linked videos when a message needs it.
    @ObservationIgnored public var webTools = false
    /// A connected Gemini model that can search and watch for a model that can't, when there is one.
    @ObservationIgnored public var webHelper: (@MainActor () -> ReplyAttempt?)?
    /// Searches the web for any model, when a search key is saved.
    @ObservationIgnored public var webSearcher: (@MainActor () -> WebSearcher?)?
    /// A quick model with plenty of free messages, for shortening long chats.
    @ObservationIgnored public var recapHelper: (@MainActor () -> ReplyAttempt?)?
    /// Gives a new chat a proper name after its first answer (the account's "Name chats automatically").
    @ObservationIgnored public var namesChats = false
    /// How often naming a chat was tried, so a model that can't isn't asked after every reply.
    @ObservationIgnored private var namingTries: [String: Int] = [:]
    @ObservationIgnored public private(set) var namingTask: Task<Void, Never>?
    @ObservationIgnored public var linkReader = LinkReader()
    /// Makes the picture a message asks for, with the image provider you connected. Nil when none is connected.
    /// The parts of a project's files that fit a question. Nil without project files.
    @ObservationIgnored public var knowledge: (@Sendable (_ accountID: String, _ projectID: String, _ question: String) async -> [KnowledgeHit])?
    @ObservationIgnored public var imageMaker: (@MainActor () -> (@Sendable (String) async throws -> ChatAttachment)?)?
    @ObservationIgnored private let client: any AIStreamingClient
    @ObservationIgnored private let attachmentStore: any AttachmentStore
    @ObservationIgnored private var volatileAttachments: [String: ChatAttachment] = [:]
    @ObservationIgnored private let store: any ConversationStore
    /// Saves run here, one at a time and in order, so a slow save never holds up the screen and an older one never
    /// lands after a newer one.
    @ObservationIgnored private let saveQueue = DispatchQueue(label: "lumen.chat-save", qos: .userInitiated)
    @ObservationIgnored private var streamingSaveInFlight = false
    @ObservationIgnored private var savesDeferred = 0
    @ObservationIgnored private var saveWaiting = false
    @ObservationIgnored private var streamingTask: Task<Void, Never>?
    @ObservationIgnored private var generation: UUID?
    @ObservationIgnored private var cacheReadable = true
    @ObservationIgnored private var lastWriteSucceeded = true
    @ObservationIgnored private var cacheSession = UUID()
    @ObservationIgnored private var mutationVersions: [String: UInt64] = [:]

    public init(client: any AIStreamingClient = OpenAICompatibleStreamingClient(),
                store: any ConversationStore = FileConversationStore(), attachmentStore: any AttachmentStore = FileAttachmentStore()) {
        self.client = client
        self.store = store
        self.attachmentStore = attachmentStore
        loadAccount()
    }

    @discardableResult public func checkpoint() -> Bool { saveCurrent() }

    public func switchAccount(to id: String) {
        guard accountID != id else { return }
        stopStreaming()
        accountID = id
        loadAccount()
    }

    public func selectModel(_ model: AIModel) {
        selectedModel = model
        currentConversation.selectedModelId = model.id
        currentConversation.selectedProviderId = model.providerId
        _ = saveCurrent()
    }

    public func clearSelectedModel() {
        selectedModel = nil
        _ = write()
    }

    /// One visible history item per conversation, including its immutable earlier versions.
    public var historyConversations: [Conversation] {
        var latest: [String: Conversation] = [:]
        for chat in savedConversations {
            let root = chat.lineageRootID ?? chat.id
            if latest[root] == nil || latest[root]!.createdAt < chat.createdAt { latest[root] = chat }
        }
        if !isTemporary, !currentConversation.messages.isEmpty {
            latest[currentConversation.lineageRootID ?? currentConversation.id] = currentConversation
        }
        return latest.values.sorted {
            ($0.pinned == true) == ($1.pinned == true) ? $0.updatedAt > $1.updatedAt : $0.pinned == true
        }
    }

    public func versions(for chatID: String) -> [Conversation] {
        let source = isTemporary ? temporaryVersions : savedConversations
        guard let chat = source.first(where: { $0.id == chatID }) else { return [] }
        let root = chat.lineageRootID ?? chat.id
        return source.filter { ($0.lineageRootID ?? $0.id) == root }.sorted {
            $0.createdAt == $1.createdAt ? $0.id < $1.id : $0.createdAt < $1.createdAt
        }
    }

    /// Where this chat's versions part ways: its first message that not every version shares, which is where the
    /// version switcher sits (the edited question or the new answer). Nil with one version.
    public func branchMessageID(for chatID: String) -> String? {
        let all = versions(for: chatID)
        guard all.count > 1 else { return nil }
        let current = chatID == currentConversation.id ? currentConversation : all.first { $0.id == chatID }
        guard let messages = current?.messages.filter({ $0.role != .system }), !messages.isEmpty else { return nil }
        let others = all.filter { $0.id != chatID }.map { $0.messages.filter { $0.role != .system }.map(\.id) }
        var index = 0
        while index < messages.count, others.allSatisfy({ index < $0.count && $0[index] == messages[index].id }) { index += 1 }
        return messages[min(index, messages.count - 1)].id
    }

    public func searchConversations(query: String, scope: HistoryScope = .active) -> [ConversationSearchResult] {
        ConversationSearch.results(query: query, scope: scope, conversations: savedConversations, visible: historyConversations)
    }

    @discardableResult public func renameConversation(id: String, title: String) -> Bool {
        let value = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.count <= 120 else {
            errorMessage = "Use a conversation name between 1 and 120 characters."
            return false
        }
        return updateMetadata(id: id, patch: ChatMetadataPatch(title: value))
    }

    @discardableResult public func setPinned(id: String, pinned: Bool) -> Bool {
        updateMetadata(id: id, patch: ChatMetadataPatch(pinned: pinned))
    }

    @discardableResult public func setArchived(id: String, archived: Bool) -> Bool {
        updateMetadata(id: id, patch: ChatMetadataPatch(archived: archived))
    }

    /// Moves a chat (all its versions) into a project, or out of any project with nil.
    @discardableResult public func moveConversation(id: String, toProject projectID: String?) -> Bool {
        updateMetadata(id: id, patch: ChatMetadataPatch(project: ProjectAssignment(projectID: projectID)))
    }

    /// Moves a chat (all its versions) into a sidebar section, or out of any section with nil.
    @discardableResult public func moveConversation(id: String, toSection sectionID: String?) -> Bool {
        if let sectionID, !sections.contains(where: { $0.id == sectionID }) { return false }
        return updateMetadata(id: id, patch: ChatMetadataPatch(section: SectionAssignment(sectionID: sectionID)))
    }

    @discardableResult public func addSection(name: String, symbol: String = ChatSection.symbols[0]) -> ChatSection? {
        guard let name = ChatSection.cleanName(name) else {
            errorMessage = "Use a section name between 1 and \(ChatSection.maximumNameLength) characters."
            return nil
        }
        let section = ChatSection(name: name, symbol: ChatSection.symbols.contains(symbol) ? symbol : ChatSection.symbols[0])
        guard setSections(sections + [section]) else { return nil }
        return section
    }

    @discardableResult public func updateSection(id: String, name: String, symbol: String) -> Bool {
        guard let index = sections.firstIndex(where: { $0.id == id }) else { return false }
        guard let name = ChatSection.cleanName(name) else {
            errorMessage = "Use a section name between 1 and \(ChatSection.maximumNameLength) characters."
            return false
        }
        var next = sections
        next[index].name = name
        if ChatSection.symbols.contains(symbol) { next[index].symbol = symbol }
        return setSections(next)
    }

    /// Removes a section. Its chats stay, outside any section.
    @discardableResult public func deleteSection(id: String) -> Bool {
        guard sections.contains(where: { $0.id == id }) else { return false }
        for chat in historyConversations where chat.sectionId == id {
            _ = updateMetadata(id: chat.id, patch: ChatMetadataPatch(section: SectionAssignment(sectionID: nil)))
        }
        return setSections(sections.filter { $0.id != id })
    }

    @discardableResult public func moveSection(id: String, by offset: Int) -> Bool {
        guard let index = sections.firstIndex(where: { $0.id == id }) else { return false }
        let target = index + offset
        guard sections.indices.contains(target) else { return false }
        var next = sections
        next.swapAt(index, target)
        return setSections(next)
    }

    /// The account's sections as saved elsewhere (another device): replaces the list without sending it back.
    public func applyRemoteSections(_ remote: [ChatSection]) {
        guard remote != sections else { return }
        sections = remote
        _ = write()
    }

    private func setSections(_ next: [ChatSection]) -> Bool {
        let before = sections
        sections = next
        guard write() else { sections = before; return false }
        errorMessage = nil
        onSectionsChanged?(next)
        return true
    }

    /// `quiet` for a change you didn't make yourself: it keeps the chat's place in the list and any message on screen.
    private func updateMetadata(id: String, patch: ChatMetadataPatch, quiet: Bool = false) -> Bool {
        guard let target = savedConversations.first(where: { $0.id == id }) else { return false }
        let root = target.lineageRootID ?? target.id
        let members = savedConversations.filter { ($0.lineageRootID ?? $0.id) == root }
        let previous = currentConversation, savedBefore = savedConversations, pendingBefore = pendingMetadata
        for var chat in members {
            if currentConversation.id == chat.id { chat = currentConversation }
            patch.apply(to: &chat)
            if !quiet { chat.updatedAt = Date() }
            pendingMetadata[chat.id, default: []].append(patch)
            upsert(chat)
            if currentConversation.id == chat.id { currentConversation = chat }
        }
        guard write() else {
            currentConversation = previous; savedConversations = savedBefore; pendingMetadata = pendingBefore
            return false
        }
        if !quiet { errorMessage = nil }
        return true
    }

    @discardableResult public func acknowledgeMetadata(chatID: String, operationID: String) -> Bool {
        guard let patches = pendingMetadata[chatID], patches.contains(where: { $0.id == operationID }) else { return true }
        let remaining = patches.filter { $0.id != operationID }
        pendingMetadata[chatID] = remaining.isEmpty ? nil : remaining
        guard write() else { pendingMetadata[chatID] = patches; return false }
        return true
    }

    @discardableResult public func editAndResend(messageID: String, text: String, apiKey: String) -> Task<Void, Never>? {
        revise(messageID: messageID, editedText: text, apiKey: apiKey)
    }

    @discardableResult public func regenerate(messageID: String, apiKey: String) -> Task<Void, Never>? {
        revise(messageID: messageID, editedText: nil, apiKey: apiKey)
    }

    private func revise(messageID: String, editedText: String?, apiKey: String) -> Task<Void, Never>? {
        guard !isStreaming, currentConversation.historyLoaded != false,
              !hasOlderMessages(chatID: currentConversation.id), let model = selectedModel, !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let index = currentConversation.messages.firstIndex(where: { $0.id == messageID }) else { return nil }
        let original = currentConversation
        let selected = original.messages[index]
        guard editedText == nil ? selected.role == .assistant : selected.role == .user else { return nil }
        let text = editedText?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let text, text.isEmpty { return nil }
        var prefix = original.messages.prefix(index).map { message in
            var copy = message
            // Unchanged messages belong to the immediate parent under their current IDs.
            copy.sourceMessageID = nil
            return copy
        }
        if let text {
            prefix.append(ChatMessage(role: .user, content: text, attachmentNames: selected.attachmentNames,
                                      sourceMessageID: selected.id, attachments: selected.attachments))
        }
        guard prefix.contains(where: { $0.role == .user }) else { return nil }
        let savedBefore = savedConversations, pendingBefore = pendingMessages
        var revision = Conversation(title: original.title, messages: prefix, selectedModelId: model.id)
        revision.selectedProviderId = model.providerId
        revision.lineageRootID = original.lineageRootID ?? original.id
        revision.parentConversationID = original.id
        revision.projectId = original.projectId
        revision.sectionId = original.sectionId
        revision.inheritedMessageIDs = Set(prefix.map(\.id))
        revision.revisionLabel = editedText == nil ? "New response" : "Edited message"
        revision.pinned = original.pinned
        revision.archived = original.archived
        revision.historyLoaded = true
        if index == 0, let text, ChatTitle.isAutomatic(original.title, first: selected), !ChatTitle.snippet(text).isEmpty { revision.title = ChatTitle.snippet(text) }
        let context: ReplyContext
        do { context = try prepareReply(for: revision, model: model) }
        catch { errorMessage = error.localizedDescription; return nil }
        var reply = ChatMessage(role: .assistant, content: "", status: .streaming)
        reply.modelID = model.id
        revision.messages.append(reply)
        currentConversation = revision
        if !isTemporary { pendingMessages[revision.id] = Set(prefix.map(\.id)) }
        guard saveCurrent() else {
            currentConversation = original; savedConversations = savedBefore; pendingMessages = pendingBefore
            return nil
        }
        errorMessage = nil
        return startReply(model: model, apiKey: apiKey, replyID: reply.id, context: context)
    }

    @discardableResult public func startNewConversation(id: String? = nil, projectID: String? = nil) -> Bool {
        stopStreaming()
        guard saveCurrent() else { return false }
        isTemporary = false; temporaryVersions = []; volatileAttachments = [:]
        currentConversation = Conversation(id: id ?? UUID().uuidString, selectedModelId: selectedModel?.id)
        currentConversation.selectedProviderId = selectedModel?.providerId
        currentConversation.projectId = projectID
        contextOmittedAttachmentCount = 0
        errorMessage = nil
        return write()
    }

    @discardableResult public func startTemporaryConversation() -> Bool {
        stopStreaming()
        guard saveCurrent() else { return false }
        if !isTemporary { regularSelectedID = currentConversation.id }
        isTemporary = true; temporaryVersions = []; volatileAttachments = [:]
        currentConversation = Conversation(selectedModelId: selectedModel?.id)
        currentConversation.selectedProviderId = selectedModel?.providerId
        contextOmittedAttachmentCount = 0
        errorMessage = nil
        return true
    }

    @discardableResult public func selectConversation(id: String) -> Bool {
        guard ((isTemporary ? temporaryVersions : []).contains { $0.id == id }) ||
              savedConversations.contains(where: { $0.id == id }) else { return false }
        let selectingTemporary = temporaryVersions.contains { $0.id == id }
        stopStreaming()
        guard saveCurrent() else { return false }
        // A stopped reply is checkpointed by stopStreaming. Never reselect the stale
        // pre-stop snapshot: its .streaming assistant cannot be uploaded by the outbox.
        guard let chat = (isTemporary ? temporaryVersions : []).first(where: { $0.id == id }) ??
                savedConversations.first(where: { $0.id == id }) else { return false }
        isTemporary = selectingTemporary
        if !isTemporary { temporaryVersions = []; volatileAttachments = [:] }
        currentConversation = chat
        contextOmittedAttachmentCount = 0
        errorMessage = nil
        return isTemporary || write()
    }

    @discardableResult public func deleteConversation(id: String) -> Bool {
        let target = savedConversations.first(where: { $0.id == id })
        let root = target?.lineageRootID ?? id
        let deleted = Set(savedConversations.filter { ($0.lineageRootID ?? $0.id) == root }.map(\.id)).union([id])
        if deleted.contains(currentConversation.id) { stopStreaming() }
        let previous = currentConversation
        let savedBefore = savedConversations
        let messagesBefore = pendingMessages
        let deletionsBefore = pendingDeletions
        let metadataBefore = pendingMetadata
        savedConversations.removeAll { deleted.contains($0.id) }
        for id in deleted { pendingMessages[id] = nil; pendingMetadata[id] = nil }
        pendingDeletions.formUnion(deleted)
        if deleted.contains(currentConversation.id) {
            currentConversation = Conversation(selectedModelId: selectedModel?.id)
            currentConversation.selectedProviderId = selectedModel?.providerId
        }
        guard write() else {
            currentConversation = previous
            savedConversations = savedBefore
            pendingMessages = messagesBefore
            pendingDeletions = deletionsBefore
            pendingMetadata = metadataBefore
            return false
        }
        for id in deleted { mutationVersions[id, default: 0] &+= 1 }
        return true
    }

    public func nextPendingConversation(excluding blocked: Set<String> = []) -> Conversation? {
        savedConversations.filter { chat in
            guard !blocked.contains(chat.id), !(pendingMessages[chat.id] ?? []).isEmpty, !pendingDeletions.contains(chat.id) else { return false }
            if let parent = chat.parentConversationID, !(pendingMessages[parent] ?? []).isEmpty { return false }
            return true
        }.sorted { $0.createdAt == $1.createdAt ? $0.id < $1.id : $0.createdAt < $1.createdAt }.first
    }

    public func storeAttachment(_ attachment: ChatAttachment) throws {
        try attachment.validate()
        if isTemporary { volatileAttachments[attachment.id] = attachment }
        else { try attachmentStore.save(attachment, accountID: accountID) }
    }

    public func attachment(id: String) throws -> ChatAttachment {
        if isTemporary {
            guard let file = volatileAttachments[id] else { throw AttachmentError.unavailable }
            return file
        }
        return try attachmentStore.load(id: id, accountID: accountID)
    }

    public func pruneAttachments(keepingDraftIDs: Set<String>) throws {
        guard cacheReadable, lastWriteSucceeded else { return }
        let referenced = Set(savedConversations.flatMap { $0.messages }.flatMap { $0.attachments ?? [] }.map(\.id))
        try attachmentStore.prune(keeping: referenced.union(keepingDraftIDs), accountID: accountID)
    }

    public func attachmentForSync(id: String) throws -> ChatAttachment { try attachmentStore.load(id: id, accountID: accountID) }
    public func cacheAttachment(_ file: ChatAttachment) throws { try attachmentStore.save(file, accountID: accountID) }

    /// Returns a task only after the accepted turn and outbox are durable. The caller can then clear its draft.
    /// Sends a message. With Auto, `route` says why `selectedModel` was chosen and `fallbacks` are tried in order
    /// when the chosen provider fails before replying (a rate limit, an outage, a retired model). With a layout,
    /// `order` says how to move along its models instead.
    @discardableResult public func submit(prompt: String, attachmentIDs: [String] = [], apiKey: String,
                                          fallbacks: [ReplyAttempt] = [], route: String? = nil, pace: ReplyPace = .normal,
                                          order: ReplyOrder? = nil, research: Bool = false) -> Task<Void, Never>? {
        guard !isStreaming else { return nil }
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !attachmentIDs.isEmpty else { return nil }
        guard currentConversation.historyLoaded != false else {
            errorMessage = "Wait for this conversation to finish loading before sending."
            return nil
        }
        guard let model = selectedModel else { errorMessage = "Choose a connected model first."; return nil }
        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            errorMessage = "Connect this model's provider in Settings › Providers before sending."
            return nil
        }
        if research && webSearcher?() == nil && !model.isGemini && webHelper?() == nil {
            errorMessage = "Deep research needs web search. Add a free Tavily key in Settings › Providers."
            return nil
        }
        let before = currentConversation
        var next = before
        next.selectedModelId = model.id
        next.selectedProviderId = model.providerId
        var user = next.appendUserMessage(text)
        if research { user.deepResearch = true }
        let files: [ChatAttachment]
        let context: ReplyContext
        do {
            guard attachmentIDs.count <= 4 else { throw AttachmentError.tooMany }
            files = try attachmentIDs.map { id in
                let file = try attachment(id: id)
                try file.validate()
                if file.kind == .image, !model.supportsImages { throw AttachmentError.modelCannotReadImages }
                return file
            }
            guard files.reduce(0, { $0 + ($1.text?.utf8.count ?? 0) }) <= ChatAttachment.maximumMessageText else { throw AttachmentError.tooLarge }
            user.attachments = files
            user.attachmentNames = files.isEmpty ? nil : files.map(\.name)
            next.messages[next.messages.count - 1] = user
            context = try prepareReply(for: next, model: model, newMessageID: user.id)
        } catch { errorMessage = error.localizedDescription; return nil }

        let savedBefore = savedConversations
        let pendingBefore = pendingMessages
        user.attachments = files.map(\.metadata)
        next.messages[next.messages.count - 1] = user
        if text.isEmpty, let first = files.first { next.title = String(first.name.prefix(32)) }
        var reply = ChatMessage(role: .assistant, content: "", status: .streaming)
        reply.modelID = model.id
        reply.route = route
        if research { reply.research = ResearchProgress() }
        next.messages.append(reply)
        currentConversation = next
        if !isTemporary { pendingMessages[currentConversation.id, default: []].insert(user.id) }
        guard saveCurrent() else {
            currentConversation = before
            savedConversations = savedBefore
            pendingMessages = pendingBefore
            return nil
        }
        errorMessage = nil
        return startReply(model: model, apiKey: apiKey, replyID: reply.id, context: context, fallbacks: fallbacks,
                          pace: research ? .heavy : pace, order: order, research: research)
    }

    /// The user's custom instructions, the project's instructions and the memory section, in the web's order.
    func leadInstructions(for chat: Conversation) -> ChatMessage? {
        var parts: [String] = []
        let custom = personalization.customInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty { parts.append(custom) }
        if let project = chat.projectId,
           let instructions = projectInstructions[project]?.trimmingCharacters(in: .whitespacesAndNewlines), !instructions.isEmpty {
            parts.append(instructions)
        }
        if personalization.memory && !isTemporary {
            parts.append(MemoryRules.instructions(memories: memories, autoSave: personalization.memoryAuto, projectID: chat.projectId,
                                                  projectName: chat.projectId.flatMap { projectNames[$0] }, aboutMe: personalization.aboutMe))
        }
        guard !parts.isEmpty else { return nil }
        return ChatMessage(id: "lumen-instructions", role: .system, content: parts.joined(separator: "\n\n"))
    }

    /// Include old instructions without displaying them in the paged transcript. Firestore
    /// does not guarantee query order, so system instructions follow authoritative IDs.
    private func messagesForContext(_ chat: Conversation) -> [ChatMessage] {
        let visible = Set(chat.messages.map(\.id))
        let ordered = chat.remoteMessageIDs
        let order = Dictionary((ordered ?? []).enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
        let hydrated = (chat.hydratedSystemMessages ?? []).filter {
            $0.role == .system && !visible.contains($0.id) &&
            (ordered == nil || order[$0.id] != nil)
        }
        let systems = (hydrated + chat.messages.filter { $0.role == .system }).enumerated()
            .sorted { lhs, rhs in
                let left = order[lhs.element.id] ?? Int.max, right = order[rhs.element.id] ?? Int.max
                return left == right ? lhs.offset < rhs.offset : left < right
            }.map(\.element)
        return systems + chat.messages.filter { $0.role != .system }
    }

    private struct ReplyContext {
        let messages: [ChatMessage]
        let omittedMessages: Int
        let omittedAttachments: Int
        /// Files this model could only be given part of.
        var cutFiles: [String] = []
        /// The part of the chat to shorten, when some of it no longer fits.
        var toShorten: [ChatMessage] = []
    }

    /// Prepare the request before the caller commits the turn or clears its draft.
    private func prepareReply(for chat: Conversation, model: AIModel, newMessageID: String? = nil) throws -> ReplyContext {
        let remaining = Recap.remaining(messagesForContext(chat), summary: chat.summary, remoteIDs: chat.remoteMessageIDs)
        let messages = remaining.messages.filter {
            // Keep file-only assistant turns from web history.
            if $0.role != .assistant { return true }
            if case .error = $0.status { return false }
            return !$0.content.isEmpty || $0.attachments?.isEmpty == false || $0.attachmentNames?.isEmpty == false
        }
        // Cap the candidate count before reading originals. Apply byte and image
        // budgets after removing unavailable historical files.
        var candidates = try ContextWindow.select(messages: messages, maximumMessages: model.messageLimit, maximumTextBytes: .max, maximumImages: .max).messages
        var omittedByMessage: [String: Int] = [:]
        for index in candidates.indices where candidates[index].id != newMessageID {
            let references = candidates[index].attachments ?? []
            let referenceCount = max(references.count, candidates[index].attachmentNames?.count ?? 0)
            guard referenceCount > 0 else { continue }
            let acceptsImages = candidates[index].role == .user && model.supportsImages
            let available = references.compactMap { reference -> ChatAttachment? in
                guard reference.kind != .unsupported, reference.kind != .image || acceptsImages else { return nil }
                do {
                    let file = reference.kind == .text ? reference : try attachment(id: reference.id)
                    try file.validate()
                    return file
                } catch { return nil }
            }
            let omitted = referenceCount - available.count
            omittedByMessage[candidates[index].id] = omitted
            candidates[index].attachments = available.isEmpty ? nil : available
            if omitted > 0, available.isEmpty, candidates[index].content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                candidates[index].content = "[Earlier attachment unavailable.]"
            }
        }
        if let summary = remaining.summary { candidates.insert(Recap.block(summary), at: 0) }
        let (window, cutFiles) = try ContextWindow.fit(candidates, budget: model.textBudget, maximumMessages: model.messageLimit + 1, maximumImages: model.imageLimit)
        let sent = Set(window.messages.map(\.id))
        let dropped = messages.contains { $0.role != .system && !sent.contains($0.id) }
        let loadedIDs = Set(chat.messages.map(\.id) + window.messages.map(\.id))
        let unloadedCount = chat.remoteMessageIDs?.filter { !loadedIDs.contains($0) }.count ?? 0
        // Instructions lead every request, as on the web: added after choosing the recent messages, so a long chat
        // never pushes them out. They are sent, never stored in the chat.
        let lead = leadInstructions(for: chat).map { [$0] } ?? []
        return ReplyContext(messages: lead + window.messages, omittedMessages: messages.filter { !sent.contains($0.id) }.count + (remaining.summary == nil ? unloadedCount : 0),
                            omittedAttachments: window.messages.reduce(0) { $0 + (omittedByMessage[$1.id] ?? 0) },
                            cutFiles: cutFiles, toShorten: dropped ? Recap.covered(messages) : [])
    }

    private func startReply(model: AIModel, apiKey: String, replyID: String, context: ReplyContext,
                            fallbacks: [ReplyAttempt] = [], pace: ReplyPace = .normal, order: ReplyOrder? = nil,
                            research: Bool = false) -> Task<Void, Never> {
        let chatID = currentConversation.id
        let account = accountID
        let projectID = currentConversation.projectId
        contextOmittedMessageCount = context.omittedMessages
        contextOmittedAttachmentCount = context.omittedAttachments
        let ticket = UUID()
        generation = ticket
        isStreaming = true
        let attempts = [ReplyAttempt(model: model, apiKey: apiKey)] + fallbacks
        streamingTask = Task { [weak self] in
            guard let self else { return }
            let outcome: RaceOutcome?
            if !research, webTools, let picture = await drawIfAsked(context.messages, replyID: replyID, ticket: ticket, chatID: chatID, account: account) {
                outcome = picture
            } else {
            var request = context.messages
            if !context.cutFiles.isEmpty { note(Self.cutFile(context.cutFiles), on: replyID) }
            if !context.toShorten.isEmpty, let recap = await shorten(context.toShorten, for: attempts[0], replyID: replyID, ticket: ticket, chatID: chatID, account: account) {
                request.removeAll { $0.id == Recap.messageID }
                request.insert(recap, at: 0)
            }
            guard owns(ticket, chatID: chatID, account: account) else { return }
            if webTools { request.insert(ChatMessage(id: "lumen-abilities", role: .system, content: ReplyAbilities.instructions()), at: 0) }
            if let projectID, let knowledge, let last = request.lastIndex(where: { $0.role == .user }) {
                let hits = await knowledge(account, projectID, request[last].content)
                guard owns(ticket, chatID: chatID, account: account) else { return }
                if !hits.isEmpty {
                    request.insert(ChatMessage(id: "lumen-knowledge", role: .system, content: KnowledgeIndex.context(hits)), at: last)
                    if let i = currentConversation.messages.firstIndex(where: { $0.id == replyID }) {
                        currentConversation.messages[i].knowledgeSources = Array(hits.map(\.source).prefix(6))
                    }
                    Diagnostics.log(.reply, "knowledge", ["reply": Diagnostics.hash(replyID), "parts": hits.count])
                }
            }
            var prepared: (messages: [ChatMessage], tools: ReplyTools)
            if research {
                let helper = model.isGemini || webSearcher?() != nil ? ReplyAttempt(model: model, apiKey: apiKey) : webHelper?()
                var brief: [ChatMessage]?
                if let helper {
                    brief = await runResearch(messages: request, helper: helper, replyID: replyID, ticket: ticket,
                                              chatID: chatID, account: account)
                } else { note(Self.skippedResearch, on: replyID) }
                prepared = (brief ?? request, .none)
            } else {
                prepared = await prepareTools(messages: request, model: model, replyID: replyID, ticket: ticket,
                                              chatID: chatID, account: account)
            }
            guard owns(ticket, chatID: chatID, account: account) else { return }
            outcome = await race(attempts, messages: prepared.messages, tools: prepared.tools, replyID: replyID, pace: pace, order: order,
                                 ticket: ticket, chatID: chatID, account: account)
            }
            guard let outcome, owns(ticket, chatID: chatID, account: account),
                  let i = currentConversation.messages.firstIndex(where: { $0.id == replyID }) else { return }
            currentConversation.messages[i].activity = nil
            if currentConversation.messages[i].research != nil {
                if case .success = outcome { currentConversation.messages[i].research?.phase = .done }
                else { currentConversation.messages[i].research?.phase = .failed }
            }
            switch outcome {
            case .success:
                currentConversation.messages[i].status = .completed
                // The reply's hidden memory lines become saved memories, as on the web.
                if personalization.memory && !isTemporary {
                    let operations = MemoryRules.operations(in: currentConversation.messages[i].content)
                    if !operations.isEmpty {
                        currentConversation.messages[i].content = operations.text
                        memoryUpdates += 1
                        onMemoryOperations?(operations, chatID, currentConversation.projectId)
                    }
                }
            case .failure(let message):
                currentConversation.messages[i].status = .error(message)
                errorMessage = message
            }
            guard generation == ticket else { return }
            generation = nil
            streamingTask = nil
            isStreaming = false
            currentConversation.updatedAt = Date()
            if !isTemporary { pendingMessages[chatID, default: []].insert(replyID) }
            _ = saveCurrent()
            if let reply = currentConversation.messages.first(where: { $0.id == replyID }) {
                var failed = false
                if case .error = reply.status { failed = true }
                onReplyFinished?(ReplyFinished(accountID: account, chatID: chatID, title: currentConversation.title,
                                               text: reply.content, failed: failed, temporary: isTemporary))
                if !failed { nameChat(answeredBy: attempts.first { $0.model.id == reply.modelID } ?? attempts[0]) }
            }
        }
        return streamingTask!
    }

    private enum RaceOutcome { case success, failure(String) }
    private enum RaceEvent: Sendable { case chunk(Int, ReplyChunk), done(Int), failed(Int, any Error), tick }
    private struct RunningAttempt {
        let attempt: ReplyAttempt
        let task: Task<Void, Never>
        let started: ContinuousClock.Instant
        var deadline: ContinuousClock.Instant
        var hedgeAt: ContinuousClock.Instant?
    }

    /// Runs the reply. With Auto's backups, the first model to say anything wins:
    /// - a model that fails before answering (a limit, an outage, a refused key, a retired model, the network) is
    ///   dropped at once and the next one starts, skipping every model of a provider that refused the key;
    /// - a model that hasn't started by the time it usually would gets a free backup from another provider raced
    ///   against it, and whichever starts first answers while the other is cancelled;
    /// - a model that doesn't start within its limit (set from how fast it usually is) counts as failed.
    /// Without backups the chosen model just gets a generous limit. With a layout's `order`, its models go in its
    /// order: each one that hasn't started after the layout's wait gets the next one raced against it, and a
    /// failure moves on only if the layout says so. Nil when the reply was stopped or replaced.
    private func race(_ attempts: [ReplyAttempt], messages: [ChatMessage], tools: ReplyTools = .none, replyID: String, pace: ReplyPace, order: ReplyOrder? = nil,
                      ticket: UUID, chatID: String, account: String) async -> RaceOutcome? {
        let clock = ContinuousClock()
        let start = clock.now
        let auto = attempts.count > 1
        let health = self.health
        let snapshot = health?.snapshot() ?? .empty
        let timings = self.timings
        let client = self.client
        let (events, sink) = AsyncStream<RaceEvent>.makeStream()
        var queue = attempts[...]
        var running: [Int: RunningAttempt] = [:]
        var serial = 0
        var launched = 0
        var winner: Int?
        var failures: [(model: AIModel, error: Error)] = []
        var deadProviders = Set<String>()
        var hedged = false
        var lastProgress = start
        var checkpoint = Date.distantPast
        var replyBytes = 0
        var outcome: RaceOutcome?
        var chunks = 0
        var lastChunk: ContinuousClock.Instant?
        var slowestGap = Duration.zero
        var firstWordAt: Duration?
        var retried = false
        var searchDropped = false
        /// Time in a server's queue isn't time without an answer.
        var patience = start
        var citations: [WebCitation] = []
        let reply = Diagnostics.hash(replyID)
        Diagnostics.log(.reply, "start", ["reply": reply, "auto": auto, "layout": order != nil, "pace": "\(pace)", "first": attempts[0].model.key,
                                         "backups": attempts.dropFirst().map(\.model.key), "messages": messages.count])

        func seconds(_ duration: Duration) -> Double {
            Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
        }
        func firstWordLimit(_ model: AIModel) -> Duration {
            guard auto else { return timings.manualFirstWord }
            // A layout's slow model keeps its chance to answer while the next one races it.
            if order != nil { return model.reasonsBeforeAnswering ? timings.heavyFirstWord : timings.normalFirstWord }
            let base = pace == .quick ? timings.quickFirstWord : pace == .heavy ? timings.heavyFirstWord : timings.normalFirstWord
            var limit = base
            if let measured = snapshot.measured(model) { limit = min(base, max(timings.shortestFirstWord, .milliseconds(Int((measured * 3 + 2) * 1000)))) }
            if model.reasonsBeforeAnswering { limit = max(limit, timings.heavyFirstWord) }
            return limit
        }
        func hedgeDelay(_ model: AIModel) -> Duration {
            if let order { return order.moveOnAfter }
            let cap = pace == .quick ? timings.quickHedge : pace == .heavy ? timings.heavyHedge : timings.normalHedge
            let expected = snapshot.expectedFirstToken(model) + (model.reasonsBeforeAnswering ? 4 : 0)
            return min(cap, max(timings.shortestHedge, .milliseconds(Int((expected * 2.5 + 0.5) * 1000))))
        }
        func launch(_ attempt: ReplyAttempt, why: String, plain: Bool = false) {
            let tools = plain ? ReplyTools.none : tools
            let messages = ContextWindow.trimmed(messages, for: attempt.model)
            serial += 1
            launched += 1
            let id = serial
            Diagnostics.log(.reply, "attempt", ["reply": reply, "n": launched, "model": attempt.model.key, "why": why,
                                               "afterMs": clock.now - start, "limitMs": firstWordLimit(attempt.model)])
            let task = Task {
                do {
                    let stream = try await client.streamChunks(messages: messages, model: attempt.model, apiKey: attempt.apiKey, tools: tools)
                    for try await chunk in stream { sink.yield(.chunk(id, chunk)) }
                    sink.yield(.done(id))
                } catch { sink.yield(.failed(id, error)) }
            }
            let now = clock.now
            running[id] = RunningAttempt(attempt: attempt, task: task, started: now, deadline: now + firstWordLimit(attempt.model),
                                         hedgeAt: auto ? now + hedgeDelay(attempt.model) : nil)
        }
        // Plain loops, not closures: the release compiler treats closures over these locals as sending them.
        func usable(_ attempt: ReplyAttempt) -> Bool {
            if deadProviders.contains(attempt.model.source) { return false }
            for failure in failures where failure.model == attempt.model { return false }
            return true
        }
        func launchNext() -> Bool {
            while let next = queue.popFirst() {
                guard launched < timings.maxAttempts else { return false }
                if usable(next) && !running.values.contains(where: { $0.attempt.model == next.model }) { launch(next, why: launched == 0 ? "first" : "next"); return true }
            }
            return false
        }
        /// A free backup from a provider not already running, for racing a slow start.
        func launchHedge() {
            let busy = Set(running.values.map(\.attempt.model.source))
            guard launched < timings.maxAttempts else { return }
            var pick: Int?
            for index in queue.indices {
                let candidate = queue[index]
                if usable(candidate) && candidate.model.isFree && !busy.contains(candidate.model.source) { pick = index; break }
            }
            guard let index = pick else { return }
            let attempt = queue.remove(at: index)
            hedged = true
            launch(attempt, why: "hedge")
        }
        func failureMessage() -> String {
            guard let first = failures.first else { return ProviderRequestError.emptyResponse.localizedDescription }
            if failures.count == 1 { return first.error.localizedDescription }
            let who = order.map { "in \($0.name)" } ?? "Auto tried"
            return "None of the \(failures.count) models \(who) could answer. \(first.model.name): \(first.error.localizedDescription)"
        }
        func failBeforeAnswer(_ id: Int, _ error: Error) {
            guard let run = running.removeValue(forKey: id) else { return }
            let kind = ReplyFailure.classify(error)
            if kind == .cancelled && Task.isCancelled { return }
            // Google's free plan refuses its own web search with a limit error: the model itself can still answer.
            if kind == .rateLimited, tools.search, !searchDropped, run.attempt.model.isGemini {
                searchDropped = true
                note(Self.skippedSearch, on: replyID)
                launch(run.attempt, why: "without search", plain: true)
                return
            }
            health?.noteFailure(run.attempt.model, kind)
            if case ProviderRequestError.limited(_, let limit) = error {
                health?.noteLimit(run.attempt.model, limit)
                if limit.wholeProvider { deadProviders.insert(run.attempt.model.source) }
            }
            Diagnostics.log(.reply, "attempt_failed", ["reply": reply, "model": run.attempt.model.key, "kind": "\(kind)",
                                                      "error": Diagnostics.kind(error), "afterMs": clock.now - run.started], level: .warning)
            failures.append((run.attempt.model, error))
            if kind.affectsWholeProvider { deadProviders.insert(run.attempt.model.source) }
            for (other, sibling) in running where kind.affectsWholeProvider && sibling.attempt.model.source == run.attempt.model.source {
                sibling.task.cancel()
                running[other] = nil
            }
            guard running.isEmpty else { return }
            // The model you chose gets one more go, on a new request without the web tools: a dropped connection or
            // a search that went wrong (Gemini sometimes thinks and never answers) usually works the second time.
            if !auto, !retried, [.overloaded, .network, .timedOut, .empty, .rejected].contains(kind) {
                retried = true
                launch(run.attempt, why: "retry", plain: true)
                return
            }
            guard auto, order?.moveOnFailure ?? true, clock.now - patience < timings.noAnswerBudget, launchNext() else {
                outcome = .failure(failureMessage()); return
            }
        }
        func markSwitched(to model: AIModel, slowStart: Bool) {
            guard let i = currentConversation.messages.firstIndex(where: { $0.id == replyID }) else { return }
            currentConversation.messages[i].modelID = model.id
            if model != attempts[0].model {
                let why = slowStart && failures.isEmpty ? "the first choice was slow to start" : "the first choice was unavailable"
                currentConversation.messages[i].route = order.map { $0.name + ": " + why } ?? why
            }
        }

        _ = launchNext()
        let ticker = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: timings.tick)
                sink.yield(.tick)
            }
        }
        defer {
            ticker.cancel()
            for run in running.values { run.task.cancel() }
            sink.finish()
        }
        for await event in events {
            guard owns(ticket, chatID: chatID, account: account),
                  let i = currentConversation.messages.firstIndex(where: { $0.id == replyID }) else { return nil }
            switch event {
            case .chunk(let id, .waiting(let place)):
                guard winner == nil, let run = running[id], clock.now - run.started < timings.queue else { break }
                patience = clock.now
                running[id]?.deadline = max(run.deadline, clock.now + timings.stall)
                currentConversation.messages[i].activity = .queued
                currentConversation.messages[i].queue = place
            case .chunk(let id, let chunk):
                if winner == nil {
                    guard let run = running[id] else { break }
                    winner = id
                    let waited = seconds(clock.now - run.started)
                    firstWordAt = clock.now - start
                    Diagnostics.log(.reply, "first_word", ["reply": reply, "model": run.attempt.model.key, "ms": clock.now - run.started,
                                                          "sinceStartMs": clock.now - start, "hedged": hedged, "racing": running.count])
                    // Only ordinary messages teach Auto a model's speed: long or heavy ones are slower for every model.
                    if pace != .heavy { health?.noteFirstToken(run.attempt.model, seconds: waited) }
                    for (other, loser) in running where other != id { loser.task.cancel() }
                    running = [id: run]
                    markSwitched(to: run.attempt.model, slowStart: hedged)
                }
                guard id == winner else { break }
                lastProgress = clock.now
                switch chunk {
                case .text(let text):
                    replyBytes += text.utf8.count
                    guard replyBytes <= 240_000 else { outcome = .failure(ProviderRequestError.responseTooLarge.localizedDescription); break }
                    currentConversation.messages[i].content += text
                case .reasoning(let text):
                    let thinking = currentConversation.messages[i].thinking ?? ""
                    if thinking.count < 100_000 { currentConversation.messages[i].thinking = thinking + text }
                case .sources(let found, let cites):
                    currentConversation.messages[i].sources = found
                    citations = cites
                case .cutOff:
                    currentConversation.messages[i].notices = (currentConversation.messages[i].notices ?? []) + [Self.cutOff]
                case .waiting: break
                }
                if currentConversation.messages[i].activity == .queued { currentConversation.messages[i].activity = nil }
                if case .text = chunk, currentConversation.messages[i].activity != nil { currentConversation.messages[i].activity = nil }
                chunks += 1
                if let last = lastChunk { slowestGap = max(slowestGap, clock.now - last) }
                lastChunk = clock.now
                if Date().timeIntervalSince(checkpoint) >= 2 {
                    saveWhileStreaming()
                    checkpoint = Date()
                }
            case .done(let id):
                if id == winner {
                    if let run = running[id] { health?.noteSuccess(run.attempt.model) }
                    if !citations.isEmpty, let count = currentConversation.messages[i].sources?.count {
                        currentConversation.messages[i].content = Citations.mark(currentConversation.messages[i].content, with: citations, sourceCount: count)
                    }
                    outcome = .success
                } else if winner == nil, running[id] != nil {
                    // Finished without a word. With nowhere else to go, an empty reply is still the reply.
                    failBeforeAnswer(id, ProviderRequestError.emptyResponse)
                }
            case .failed(let id, let error):
                if id == winner {
                    // Thinking but no answer yet: another model can still give one from the start.
                    if (auto && (order?.moveOnFailure ?? true) || !auto && !retried) && currentConversation.messages[i].content.isEmpty
                        && ReplyFailure.classify(error) != .cancelled {
                        winner = nil
                        currentConversation.messages[i].thinking = nil
                        citations = []
                        failBeforeAnswer(id, error)
                    } else { outcome = .failure(error.localizedDescription) }
                } else if winner == nil {
                    failBeforeAnswer(id, error)
                }
            case .tick:
                let now = clock.now
                if winner == nil {
                    for (id, run) in running where now >= run.deadline {
                        run.task.cancel()
                        failBeforeAnswer(id, ProviderRequestError.noAnswer(run.attempt.model.providerName))
                    }
                    if outcome == nil, order != nil {
                        // A layout: when the newest model hasn't started after the wait, the next one joins in.
                        var newest: (id: Int, run: RunningAttempt)?
                        for (id, run) in running where newest == nil || run.started > newest!.run.started { newest = (id, run) }
                        if let newest, let at = newest.run.hedgeAt, now >= at {
                            running[newest.id]?.hedgeAt = nil
                            if launchNext() { hedged = true }
                        }
                    } else if outcome == nil, !hedged, running.count == 1, let (id, run) = running.first, let at = run.hedgeAt, now >= at {
                        running[id]?.hedgeAt = nil
                        launchHedge()
                    }
                    if outcome == nil, auto, now - patience >= timings.noAnswerBudget { outcome = .failure(failureMessage()) }
                } else if now - lastProgress >= timings.stall, let run = running.values.first {
                    outcome = .failure(ProviderRequestError.stalled(run.attempt.model.providerName).localizedDescription)
                }
            }
            if outcome != nil { break }
        }
        var summary: [String: Any] = ["reply": reply, "attempts": launched, "failures": failures.count, "ms": clock.now - start,
                                      "chunks": chunks, "slowestGapMs": slowestGap, "hedged": hedged]
        if let firstWordAt { summary["firstWordMs"] = firstWordAt }
        if let i = currentConversation.messages.firstIndex(where: { $0.id == replyID }) {
            summary["chars"] = currentConversation.messages[i].content.count
            summary["thinkingChars"] = currentConversation.messages[i].thinking?.count ?? 0
            summary["model"] = currentConversation.messages[i].modelID ?? ""
        }
        switch outcome {
        case .success: Diagnostics.log(.reply, "done", summary)
        case .failure(let message): summary["message"] = message; Diagnostics.log(.reply, "failed", summary, level: .error)
        case nil: Diagnostics.log(.reply, "abandoned", summary)
        }
        return outcome
    }

    // MARK: Built-in tools

    static let cutOff = "The reply reached the server's length limit. Say “continue” for the rest."
    static let skippedSearch = "Answered without searching the web. Add a free Tavily key in Settings › Providers."
    static let failedSearch = "Answered without searching the web: "
    static let skippedVideo = "Answered without watching the video. That needs a Gemini key in Settings › Providers."
    static let skippedResearch = "Answered without researching the web. That needs a Gemini key in Settings › Providers."

    private static func cutFile(_ names: [String]) -> String {
        "This model could read only the first part of \(names.joined(separator: " and ")). Auto or Gemini can read more of it."
    }

    /// Shortens the earlier part of a long chat, keeps the summary with the chat, and returns it for this request.
    /// Nil when it couldn't: the reply then goes on with the newest messages, as before.
    private func shorten(_ messages: [ChatMessage], for attempt: ReplyAttempt, replyID: String, ticket: UUID, chatID: String, account: String) async -> ChatMessage? {
        guard let last = messages.last else { return nil }
        if let i = currentConversation.messages.firstIndex(where: { $0.id == replyID }) { currentConversation.messages[i].activity = .recapping }
        // What you say to your own or an uncensored model isn't passed to another one.
        let own = attempt.model.isOnOwnEndpoint || attempt.model.isUncensored
        let helper = own ? attempt : recapHelper?() ?? attempt
        let start = ContinuousClock.now
        let prompt = Recap.prompt(messages, previous: currentConversation.summary, budget: helper.model.textBudget)
        let text = (try? await collect(helper, prompt: prompt, tools: .none, limit: .seconds(40)))?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard owns(ticket, chatID: chatID, account: account) else { return nil }
        if let i = currentConversation.messages.firstIndex(where: { $0.id == replyID }) { currentConversation.messages[i].activity = nil }
        Diagnostics.log(.reply, "recap", ["reply": Diagnostics.hash(replyID), "messages": messages.count, "made": !text.isEmpty, "ms": ContinuousClock.now - start])
        guard text.count > 40 else { return nil }
        let summary = ChatSummary(text: String(text.prefix(20_000)), upTo: last.id, count: (currentConversation.summary?.count ?? 0) + messages.count,
                                  model: helper.model.providerId + ":" + helper.model.id, from: currentConversation.summary?.from)
        currentConversation.summary = summary
        contextOmittedMessageCount = 0
        return Recap.block(summary)
    }

    /// Names this chat from what it is about, unless you already did. Work in the background: the next message never
    /// waits for it, and when it fails the chat keeps the beginning of its first message.
    private func nameChat(answeredBy attempt: ReplyAttempt) {
        let chat = currentConversation, account = accountID
        guard namesChats, !isTemporary, namingTries[chat.id, default: 0] < 2, let first = chat.messages.first(where: { $0.role == .user }),
              ChatTitle.isAutomatic(chat.title, first: first), let prompt = ChatTitle.prompt(chat) else { return }
        namingTries[chat.id, default: 0] += 1
        // What you say to your own or an uncensored model isn't passed to another one.
        let own = attempt.model.isOnOwnEndpoint || attempt.model.isUncensored
        let helpers = own ? [attempt] : [recapHelper?(), attempt].compactMap { $0 }
        namingTask = Task { [weak self] in
            for helper in helpers {
                guard let self else { return }
                let reply = try? await collect(helper, prompt: prompt, tools: .none, limit: .seconds(25)).text
                guard accountID == account else { return }
                let title = reply.flatMap(ChatTitle.clean)
                Diagnostics.log(.reply, "named", ["chat": Diagnostics.hash(chat.id), "model": helper.model.providerId + ":" + helper.model.id, "made": title != nil])
                guard let title else { continue }
                // Renamed or deleted meanwhile: leave it.
                let now = currentConversation.id == chat.id ? currentConversation : savedConversations.first { $0.id == chat.id }
                guard now?.title == chat.title, !pendingDeletions.contains(chat.id) else { return }
                _ = updateMetadata(id: chat.id, patch: ChatMetadataPatch(title: title), quiet: true)
                return
            }
        }
    }

    private func note(_ text: String, on replyID: String) {
        guard let i = currentConversation.messages.firstIndex(where: { $0.id == replyID }) else { return }
        currentConversation.messages[i].notices = (currentConversation.messages[i].notices ?? []) + [text]
    }

    /// What the latest message needs before the model answers, done without asking: pages it links are read,
    /// a YouTube video it links is watched, and a question about the present is searched. A Gemini model does
    /// the searching and watching itself; for any other model a connected Gemini model does it first and its
    /// findings, with numbered sources, are given to the model that answers.
    private func prepareTools(messages: [ChatMessage], model: AIModel, replyID: String, ticket: UUID, chatID: String,
                              account: String) async -> (messages: [ChatMessage], tools: ReplyTools) {
        guard webTools, let lastUser = messages.lastIndex(where: { $0.role == .user }) else { return (messages, .none) }
        let text = messages[lastUser].content
        let links = WebIntent.links(in: text)
        let video = links.lazy.compactMap { WebIntent.youtube($0) }.first
        let pages = Array(links.filter { WebIntent.youtube($0) == nil }.prefix(3))
        let search = WebIntent.needsSearch(text)
        guard !pages.isEmpty || video != nil || search else { return (messages, .none) }
        let start = ContinuousClock.now
        var tools = ReplyTools()
        var context: [ChatMessage] = []
        func show(_ activity: ReplyActivity?) {
            guard owns(ticket, chatID: chatID, account: account),
                  let i = currentConversation.messages.firstIndex(where: { $0.id == replyID }) else { return }
            currentConversation.messages[i].activity = activity
        }
        let helper = model.isGemini ? nil : webHelper?()
        let searcher = search ? webSearcher?() : nil
        if !model.isGemini && helper == nil {
            if video != nil { note(Self.skippedVideo, on: replyID) } else if search && searcher == nil { note(Self.skippedSearch, on: replyID) }
        }

        if !pages.isEmpty {
            show(.reading)
            let reader = linkReader
            let read = await withTaskGroup(of: (Int, String?).self) { group in
                for (index, page) in pages.enumerated() { group.addTask { (index, try? await reader.read(page)) } }
                var texts = [String?](repeating: nil, count: pages.count)
                for await (index, text) in group { texts[index] = text }
                return texts
            }
            for (index, page) in pages.enumerated() {
                if let body = read[index] { context.append(ChatMessage(id: "lumen-page-\(index)", role: .system, content: Citations.page(page, text: body))) }
            }
            Diagnostics.log(.reply, "pages_read", ["links": pages.count, "read": read.compactMap { $0 }.count])
        }
        if let video {
            if model.isGemini { tools.video = video }
            else if let helper {
                show(.watching)
                let prompt = "Watch this video and write detailed notes on what it says and shows, with timestamps (m:ss) for the main points, so someone who hasn't seen it can answer questions about it. The viewer asked: \(text)"
                if let notes = try? await collect(helper, prompt: prompt, tools: ReplyTools(video: video)), !notes.text.isEmpty {
                    context.append(ChatMessage(id: "lumen-video", role: .system,
                                               content: "# Linked video\nNotes on \(video.absoluteString), from watching it just now:\n\n\(notes.text)\n\nEnd of video notes."))
                }
            }
        }
        var searched = false
        if let searcher {
            show(.searching)
            let previous = messages[..<lastUser].last { $0.role == .user }?.content
            do {
                let results = try await searcher.search(WebSearcher.query(text, previous: previous))
                searched = true
                context.append(ChatMessage(id: "lumen-search", role: .system, content: Citations.brief(notes: WebSearcher.notes(results), sources: results.map(\.source))))
                if owns(ticket, chatID: chatID, account: account), let i = currentConversation.messages.firstIndex(where: { $0.id == replyID }) {
                    currentConversation.messages[i].sources = results.map(\.source)
                }
            } catch WebSearcher.Failure.nothingFound {
                searched = true
            } catch {
                Diagnostics.log(.reply, "search_failed", ["error": Diagnostics.kind(error)], level: .warning)
                // Without Gemini to search instead, the reply says why it didn't.
                if !model.isGemini && helper == nil, owns(ticket, chatID: chatID, account: account) {
                    note(Self.failedSearch + ((error as? WebSearcher.Failure) ?? .unavailable(0)).localizedDescription, on: replyID)
                }
            }
        }
        if search && !searched {
            if model.isGemini { tools.search = true; show(.searching) }
            else if let helper {
                show(.searching)
                let prompt = "Search the web and write concise factual notes that answer this, with dates, figures and names where they matter. Notes only, no introduction.\n\nQuestion: \(text)"
                if let found = try? await collect(helper, prompt: prompt, tools: ReplyTools(search: true)), !found.sources.isEmpty {
                    context.append(ChatMessage(id: "lumen-search", role: .system, content: Citations.brief(notes: found.text, sources: found.sources)))
                    if owns(ticket, chatID: chatID, account: account), let i = currentConversation.messages.firstIndex(where: { $0.id == replyID }) {
                        currentConversation.messages[i].sources = found.sources
                    }
                }
            }
        }
        if !tools.search { show(nil) }
        Diagnostics.log(.reply, "tools", ["reply": Diagnostics.hash(replyID), "search": search, "pages": pages.count, "video": video != nil,
                                           "helper": helper?.model.key ?? "", "ms": ContinuousClock.now - start])
        var next = messages
        next.insert(contentsOf: context, at: lastUser)
        return (next, tools)
    }

    /// Deep research: Gemini plans a few searches, runs them three at a time with Google Search, and the model you
    /// chose writes the report from their notes, citing the numbered sources. Returns the request for the report, or
    /// nil when the reply was stopped or replaced.
    private func runResearch(messages: [ChatMessage], helper: ReplyAttempt, replyID: String, ticket: UUID, chatID: String,
                             account: String) async -> [ChatMessage]? {
        guard let lastUser = messages.lastIndex(where: { $0.role == .user }) else { return nil }
        let question = messages[lastUser].content
        let start = ContinuousClock.now
        func update(_ change: (inout ResearchProgress) -> Void) {
            guard owns(ticket, chatID: chatID, account: account),
                  let i = currentConversation.messages.firstIndex(where: { $0.id == replyID }) else { return }
            var progress = currentConversation.messages[i].research ?? ResearchProgress()
            change(&progress)
            currentConversation.messages[i].research = progress
        }
        let plan = (try? await collect(helper, prompt: ResearchPlan.planPrompt(question), tools: .none, limit: .seconds(30)))?.text ?? ""
        guard owns(ticket, chatID: chatID, account: account) else { return nil }
        let queries = ResearchPlan.parse(plan, question: question)
        let searcher = webSearcher?()
        update { $0.phase = .searching; $0.steps = queries.map { ResearchStep(query: $0) } }
        let parallel = 3
        await withTaskGroup(of: (Int, (text: String, sources: [WebSource])?).self) { group in
            var next = 0
            func search(_ index: Int) -> @Sendable () async -> (Int, (text: String, sources: [WebSource])?) {
                let query = queries[index], gemini = helper.model.isGemini
                let prompt = ResearchPlan.searchPrompt(question, query: query)
                return { [weak self] in
                    guard let self else { return (index, nil) }
                    if let searcher, let results = try? await searcher.search(query, thorough: true) {
                        return (index, (WebSearcher.notes(results, numbered: false), results.map(\.source)))
                    }
                    guard gemini else { return (index, nil) }
                    return (index, try? await self.collect(helper, prompt: prompt, tools: ReplyTools(search: true), limit: .seconds(75)))
                }
            }
            while next < min(parallel, queries.count) {
                let index = next
                update { $0.steps[index].status = .searching }
                group.addTask(operation: search(index))
                next += 1
            }
            for await (index, result) in group {
                update {
                    guard index < $0.steps.count else { return }
                    if let result, !result.text.isEmpty {
                        $0.steps[index].status = .done
                        $0.steps[index].notes = String(result.text.prefix(12_000))
                        $0.steps[index].sources = Array(result.sources.prefix(12))
                    } else { $0.steps[index].status = .failed }
                }
                saveWhileStreaming()
                guard owns(ticket, chatID: chatID, account: account) else { group.cancelAll(); continue }
                if next < queries.count {
                    let index = next
                    update { $0.steps[index].status = .searching }
                    group.addTask(operation: search(index))
                    next += 1
                }
            }
        }
        guard owns(ticket, chatID: chatID, account: account),
              let i = currentConversation.messages.firstIndex(where: { $0.id == replyID }),
              let steps = currentConversation.messages[i].research?.steps else { return nil }
        let sources = ResearchPlan.numbered(steps)
        currentConversation.messages[i].sources = sources.isEmpty ? nil : sources
        update { $0.phase = .writing }
        Diagnostics.log(.reply, "research_searched", ["reply": Diagnostics.hash(replyID), "queries": queries.count,
                                                      "done": steps.filter { $0.status == .done }.count, "sources": sources.count,
                                                      "ms": ContinuousClock.now - start])
        var request = messages
        request[lastUser].content = ResearchPlan.brief(question, steps: steps)
        return request
    }

    /// A message asking for a picture gets one, made by the connected image provider, instead of a written reply.
    /// Nil when the message isn't asking for one or no image provider is connected: the model answers as usual.
    private func drawIfAsked(_ messages: [ChatMessage], replyID: String, ticket: UUID, chatID: String, account: String) async -> RaceOutcome? {
        guard let last = messages.last(where: { $0.role == .user }), last.attachments?.isEmpty != false,
              let prompt = ImageIntent.prompt(last.content), let make = imageMaker?() else { return nil }
        func reply(_ change: (inout ChatMessage) -> Void) {
            guard owns(ticket, chatID: chatID, account: account),
                  let i = currentConversation.messages.firstIndex(where: { $0.id == replyID }) else { return }
            change(&currentConversation.messages[i])
        }
        reply { $0.activity = .drawing; $0.imagePrompt = prompt; $0.modelID = "FLUX.1 schnell"; $0.route = nil }
        let start = ContinuousClock.now
        do {
            let file = try await make(prompt)
            guard owns(ticket, chatID: chatID, account: account) else { return nil }
            try file.validate()
            try attachmentStore.save(file, accountID: accountID)
            reply { $0.attachments = [file.metadata]; $0.attachmentNames = [file.name]; $0.activity = nil }
            Diagnostics.log(.reply, "image_made", ["reply": Diagnostics.hash(replyID), "bytes": file.size, "ms": ContinuousClock.now - start])
            return .success
        } catch {
            guard owns(ticket, chatID: chatID, account: account) else { return nil }
            Diagnostics.log(.reply, "image_failed", ["reply": Diagnostics.hash(replyID), "error": Diagnostics.kind(error)], level: .warning)
            return .failure(error.localizedDescription)
        }
    }

    /// One helper request, read whole: its text and the pages it found. Gives up after `limit`.
    private func collect(_ attempt: ReplyAttempt, prompt: String, tools: ReplyTools, limit: Duration = .seconds(30)) async throws -> (text: String, sources: [WebSource]) {
        let client = self.client
        return try await withThrowingTaskGroup(of: (text: String, sources: [WebSource]).self) { group in
            group.addTask {
                var text = "", sources: [WebSource] = []
                let stream = try await client.streamChunks(messages: [ChatMessage(role: .user, content: prompt)], model: attempt.model,
                                                           apiKey: attempt.apiKey, tools: tools)
                for try await chunk in stream {
                    switch chunk {
                    case .text(let piece): if text.count < 40_000 { text += piece }
                    case .sources(let found, _): sources = found
                    case .reasoning, .waiting, .cutOff: break
                    }
                }
                return (text, sources)
            }
            group.addTask {
                try await Task.sleep(for: limit)
                throw ProviderRequestError.noAnswer(attempt.model.providerName)
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw ProviderRequestError.emptyResponse }
            return first
        }
    }

    /// Opens connections to these models' servers while you type, so the reply starts sooner.
    public func warm(_ models: [AIModel]) { client.warm(models) }

    public func send(prompt: String, apiKey: String) async { await submit(prompt: prompt, apiKey: apiKey)?.value }

    private func owns(_ ticket: UUID, chatID: String, account: String) -> Bool {
        !Task.isCancelled && generation == ticket && currentConversation.id == chatID && accountID == account
    }

    public func stopStreaming() {
        if isStreaming { Diagnostics.log(.reply, "stopped_by_user") }
        generation = nil
        streamingTask?.cancel()
        streamingTask = nil
        isStreaming = false
        if let i = currentConversation.messages.indices.last, currentConversation.messages[i].status == .streaming {
            currentConversation.messages[i].status = .stopped
            currentConversation.messages[i].activity = nil
            if let phase = currentConversation.messages[i].research?.phase, phase != .done { currentConversation.messages[i].research?.phase = .stopped }
            if !isTemporary { pendingMessages[currentConversation.id, default: []].insert(currentConversation.messages[i].id) }
            currentConversation.updatedAt = Date()
        }
        _ = saveCurrent()
    }

    public func applyRemoteMetadata(_ remote: Conversation) {
        guard !pendingDeletions.contains(remote.id) else { return }
        var merged = remote
        if let local = savedConversations.first(where: { $0.id == remote.id }) {
            merged.messages = local.messages
            // These values are local-only: Firestore metadata cannot reconstruct a partially uploaded fork
            // or the instruction messages fetched independently of the visible page.
            merged.inheritedMessageIDs = local.inheritedMessageIDs
            merged.hydratedSystemMessages = local.hydratedSystemMessages
            if let summary = local.summary, summary.createdAt > (remote.summary?.createdAt ?? 0) { merged.summary = summary }
            let existingIDs = local.remoteMessageIDs
            merged.historyLoaded = existingIDs == remote.remoteMessageIDs && local.remoteRevision == remote.remoteRevision ? local.historyLoaded : false
            if !(pendingMessages[remote.id] ?? []).isEmpty || pendingMetadata[remote.id] != nil {
                merged.updatedAt = max(local.updatedAt, remote.updatedAt)
            }
        }
        for patch in pendingMetadata[remote.id] ?? [] { patch.apply(to: &merged) }
        upsert(merged)
        if !isTemporary, currentConversation.id == merged.id {
            // Never replace an active generation with an asynchronous snapshot.
            if !isStreaming { currentConversation = merged }
            else {
                currentConversation.remoteMessageIDs = merged.remoteMessageIDs
                currentConversation.remoteRevision = merged.remoteRevision
                currentConversation.historyLoaded = merged.historyLoaded
            }
        }
        _ = write()
    }

    public func historyLoadTicket(chatID: String) -> HistoryLoadTicket? {
        guard savedConversations.contains(where: { $0.id == chatID }) else { return nil }
        return HistoryLoadTicket(session: cacheSession, chatID: chatID, version: mutationVersions[chatID] ?? 0)
    }

    public func hasOlderMessages(chatID: String) -> Bool {
        guard let chat = savedConversations.first(where: { $0.id == chatID }), let ids = chat.remoteMessageIDs else { return false }
        let loaded = Set(chat.messages.map(\.id))
        return ids.contains { !loaded.contains($0) }
    }

    @discardableResult public func applyRemoteMessages(chatID: String, messages: [ChatMessage], orderedIDs: [String],
                                                       ticket: HistoryLoadTicket, revision: Double?) -> Bool {
        applyRemotePage(chatID: chatID, messages: messages, orderedIDs: orderedIDs, ticket: ticket, revision: revision, reset: true)
    }

    @discardableResult public func applyRemotePage(chatID: String, messages: [ChatMessage], orderedIDs: [String],
                                                   ticket: HistoryLoadTicket, revision: Double?, reset: Bool,
                                                   systemMessages: [ChatMessage]? = nil) -> Bool {
        guard ticket.session == cacheSession, ticket.chatID == chatID,
              ticket.version == mutationVersions[chatID] ?? 0,
              var chat = savedConversations.first(where: { $0.id == chatID }), !pendingDeletions.contains(chatID),
              Set(orderedIDs).count == orderedIDs.count, Set(messages.map(\.id)).isSubset(of: Set(orderedIDs)) else { return false }
        if let systemMessages {
            guard Set(systemMessages.map(\.id)).count == systemMessages.count,
                  systemMessages.allSatisfy({ $0.role == .system && orderedIDs.contains($0.id) }) else { return false }
        }
        let retained = pendingMessages[chatID] ?? []
        let local = !isTemporary && currentConversation.id == chatID ? currentConversation.messages : chat.messages
        // Keep already loaded older pages across a metadata refresh. Only retain IDs
        // still in the authoritative transcript; fetched pages overwrite cached content.
        let authoritative = Set(orderedIDs)
        var remote = Dictionary(local.filter { authoritative.contains($0.id) }
            .map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        let instructionsByID = systemMessages.map { Dictionary(uniqueKeysWithValues: $0.map { ($0.id, $0) }) }
        if let instructionsByID {
            for message in local where authoritative.contains(message.id) {
                if let fresh = instructionsByID[message.id] { remote[message.id] = fresh }
                else if message.role == .system { remote[message.id] = nil }
            }
        }
        for message in messages { remote[message.id] = message }
        for message in local where retained.contains(message.id) || message.status == .streaming { remote[message.id] = message }
        var merged = orderedIDs.compactMap { remote[$0] }
        for message in local where retained.contains(message.id) || message.status == .streaming {
            if !merged.contains(where: { $0.id == message.id }) { merged.append(message) }
        }
        chat.messages = merged; chat.remoteMessageIDs = orderedIDs; chat.remoteRevision = revision
        // A complete refresh replaces stale instructions; older pages preserve a prior hydration.
        chat.hydratedSystemMessages = instructionsByID.map { instructions in orderedIDs.compactMap { instructions[$0] } }
            ?? (reset ? nil : chat.hydratedSystemMessages)
        chat.historyLoaded = orderedIDs.last.map { last in
            messages.contains(where: { $0.id == last }) || (!reset && chat.historyLoaded == true && remote[last] != nil)
        } ?? true
        upsert(chat)
        if !isTemporary, currentConversation.id == chatID { currentConversation = chat }
        _ = write()
        return true
    }

    public func applyRemoteDeletion(chatID: String) {
        if !isTemporary, currentConversation.id == chatID { stopStreaming(); currentConversation = Conversation(selectedModelId: selectedModel?.id) }
        savedConversations.removeAll { $0.id == chatID }
        pendingMessages[chatID] = nil
        pendingMetadata[chatID] = nil
        // Our tombstone listener must not acknowledge unfinished remote content cleanup.
        mutationVersions[chatID, default: 0] &+= 1
        _ = write()
    }

    public func acknowledge(chatID: String, messageIDs: Set<String>) {
        pendingMessages[chatID]?.subtract(messageIDs)
        if pendingMessages[chatID]?.isEmpty == true { pendingMessages[chatID] = nil }
        _ = write()
    }

    public func acknowledgeDeletion(chatID: String) { pendingDeletions.remove(chatID); _ = write() }

    private func upsert(_ chat: Conversation) {
        if let i = savedConversations.firstIndex(where: { $0.id == chat.id }) {
            if savedConversations[i] != chat { mutationVersions[chat.id, default: 0] &+= 1 }
            savedConversations[i] = chat
        } else { savedConversations.append(chat); mutationVersions[chat.id, default: 0] &+= 1 }
        savedConversations.sort {
            ($0.pinned == true) == ($1.pinned == true) ? $0.updatedAt > $1.updatedAt : $0.pinned == true
        }
    }

    @discardableResult private func saveCurrent() -> Bool {
        if isTemporary {
            if let index = temporaryVersions.firstIndex(where: { $0.id == currentConversation.id }) { temporaryVersions[index] = currentConversation }
            else if !currentConversation.messages.isEmpty { temporaryVersions.append(currentConversation) }
            return true
        }
        if !currentConversation.messages.isEmpty { upsert(currentConversation) }
        return write()
    }

    private func snapshot() -> ChatSnapshot {
        ChatSnapshot(conversations: savedConversations, selectedModel: selectedModel,
                     pendingMessages: pendingMessages, pendingDeletions: pendingDeletions,
                     pendingMetadata: pendingMetadata, selectedConversationID: isTemporary ? regularSelectedID : currentConversation.id,
                     sections: sections)
    }

    /// While a reply is written: saved every couple of seconds away from the main thread, skipping a save while the
    /// previous one is still running. The reply's final save (write) waits for it and writes the newest state.
    private func saveWhileStreaming() {
        guard !isTemporary, cacheReadable, let saver = store.backgroundSaver(accountID: accountID) else { _ = saveCurrent(); return }
        guard !streamingSaveInFlight else { return }
        if !currentConversation.messages.isEmpty { upsert(currentConversation) }
        let snapshot = snapshot()
        let chats = savedConversations.count
        streamingSaveInFlight = true
        saveQueue.async { [weak self] in
            let started = ContinuousClock.now
            var failure: String?
            do { try saver(snapshot) } catch { failure = Diagnostics.kind(error) }
            let took = ContinuousClock.now - started
            if took > .milliseconds(80) { Diagnostics.log(.store, "save_slow", ["ms": took, "chats": chats, "background": true], level: .warning) }
            if let failure { Diagnostics.log(.store, "save_failed", ["error": failure, "background": true], level: .error) }
            Task { @MainActor [weak self] in self?.streamingSaveInFlight = false }
        }
    }

    /// Applies many changes with one save at the end. The cloud's first sync delivers every chat at once, and
    /// saving the whole history after each one froze the screen.
    public func batchingSaves(_ body: () -> Void) {
        savesDeferred += 1
        body()
        savesDeferred -= 1
        if savesDeferred == 0 && saveWaiting {
            saveWaiting = false
            _ = write()
        }
    }

    @discardableResult private func write() -> Bool {
        guard cacheReadable else { errorMessage = "The saved chat cache could not be read. Free storage and reopen Lumen before sending."; return false }
        if savesDeferred > 0 { saveWaiting = true; return true }
        do {
            let snapshot = snapshot()
            let started = ContinuousClock.now
            if let saver = store.backgroundSaver(accountID: accountID) { try saveQueue.sync { try saver(snapshot) } }
            else { try store.save(snapshot, accountID: accountID) }
            let took = ContinuousClock.now - started
            if took > .milliseconds(16) { Diagnostics.log(.store, "save_slow", ["ms": took, "chats": savedConversations.count], level: .warning) }
            lastWriteSucceeded = true
            onChange?()
            return true
        } catch {
            Diagnostics.log(.store, "save_failed", ["error": Diagnostics.kind(error)], level: .error)
            lastWriteSucceeded = false
            errorMessage = "This iPhone could not save the chat. Check available storage and try again. Your draft has been kept."
            return false
        }
    }

    private func loadAccount() {
        isTemporary = false; temporaryVersions = []; volatileAttachments = [:]; regularSelectedID = nil
        cacheSession = UUID()
        mutationVersions = [:]
        currentConversation = Conversation()
        savedConversations = []
        pendingMessages = [:]
        pendingDeletions = []
        pendingMetadata = [:]
        sections = []
        selectedModel = nil
        contextOmittedMessageCount = 0
        contextOmittedAttachmentCount = 0
        errorMessage = nil
        cacheReadable = true; lastWriteSucceeded = true
        do {
            let started = ContinuousClock.now
            let snapshot = try store.load(accountID: accountID)
            let messages = snapshot.conversations.reduce(0) { $0 + $1.messages.count }
            Diagnostics.log(.store, "loaded", ["ms": ContinuousClock.now - started, "chats": snapshot.conversations.count, "messages": messages])
            savedConversations = snapshot.conversations
            selectedModel = snapshot.selectedModel
            pendingMessages = snapshot.pendingMessages
            pendingDeletions = snapshot.pendingDeletions
            pendingMetadata = snapshot.pendingMetadata ?? [:]
            sections = snapshot.sections ?? []
            for ci in savedConversations.indices {
                // Older caches had names without an attachment field. A decoded empty
                // list already records that the web references could not be used here.
                if savedConversations[ci].messages.contains(where: { $0.attachmentNames?.isEmpty == false && $0.attachments == nil }) {
                    savedConversations[ci].historyLoaded = false
                }
                for mi in savedConversations[ci].messages.indices where savedConversations[ci].messages[mi].status == .streaming {
                    savedConversations[ci].messages[mi].status = .stopped
                    pendingMessages[savedConversations[ci].id, default: []].insert(savedConversations[ci].messages[mi].id)
                }
            }
            if let selectedID = snapshot.selectedConversationID {
                currentConversation = savedConversations.first { $0.id == selectedID } ?? Conversation(id: selectedID, selectedModelId: selectedModel?.id)
            }
            if currentConversation.messages.isEmpty {
                currentConversation.selectedModelId = selectedModel?.id
                currentConversation.selectedProviderId = selectedModel?.providerId
            }
            regularSelectedID = currentConversation.id
        } catch {
            cacheReadable = false
            errorMessage = "Lumen could not read this account's saved chats. Reopen the app before sending; the existing cache has been kept."
        }
    }

    deinit { streamingTask?.cancel() }
}

/// One model and its key, for Auto's fallbacks.
public struct ReplyAttempt: Sendable, Equatable {
    public let model: AIModel
    public let apiKey: String
    public init(model: AIModel, apiKey: String) { self.model = model; self.apiKey = apiKey }

}

/// Limits for a reply's start. Tests shorten them.
public struct ReplyTimings: Sendable {
    public var quickFirstWord: Duration = .seconds(10)
    public var normalFirstWord: Duration = .seconds(20)
    public var heavyFirstWord: Duration = .seconds(40)
    public var shortestFirstWord: Duration = .seconds(5)
    /// A model chosen by hand has nothing to fall back to, so it gets longer.
    public var manualFirstWord: Duration = .seconds(40)
    public var quickHedge: Duration = .seconds(3)
    public var normalHedge: Duration = .seconds(6)
    public var heavyHedge: Duration = .seconds(12)
    public var shortestHedge: Duration = .milliseconds(1_200)
    /// Auto gives up when no model has said anything in this long.
    public var noAnswerBudget: Duration = .seconds(60)
    /// An answer that stops arriving for this long has stalled.
    public var stall: Duration = .seconds(45)
    /// The longest a server may keep a message in its queue, as long as it keeps saying so.
    public var queue: Duration = .seconds(300)
    public var maxAttempts = 6
    public var tick: Duration = .milliseconds(100)
    public init() {}
}

public struct ReplyFinished: Equatable, Sendable {
    public let accountID: String
    public let chatID: String
    public let title: String
    public let text: String
    public let failed: Bool
    public let temporary: Bool
}
