import Foundation

public enum MessageRole: String, Codable, Sendable {
    case user
    case assistant
    case system
}

public enum MessageStatus: Codable, Sendable, Equatable {
    case sending
    case streaming
    case completed
    case stopped
    case error(String)
}

/// Work a reply does before it starts answering, shown in its place until the first word.
public enum ReplyActivity: String, Codable, Sendable {
    case searching, reading, watching, drawing
}

public struct ChatMessage: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public let role: MessageRole
    public var content: String
    public let timestamp: Date
    public var attachments: [ChatAttachment]?
    public var attachmentNames: [String]?
    public var status: MessageStatus
    public var sourceMessageID: String?
    /// The model that wrote this reply (the web's per-message `model`), and why Auto chose it (`route`).
    public var modelID: String?
    public var route: String?
    /// A thinking model's reasoning before its answer (the web's `thinking`).
    public var thinking: String?
    /// The pages the reply used, numbered as its [n] marks (the web's `sources`).
    public var sources: [WebSource]?
    /// What the reply is doing before its first word. Kept on this iPhone only.
    public var activity: ReplyActivity?
    /// You asked for deep research (the web's `deepResearch`), and the research behind this reply (`research`).
    public var deepResearch: Bool?
    public var research: ResearchProgress?
    /// The picture this reply made, and what was asked for (the web's `imagePrompt`).
    public var imagePrompt: String?
    /// The parts of the project's files this reply was given.
    public var knowledgeSources: [KnowledgeSource]?
    /// Short notes under the reply, such as a tool step that was skipped (the web's `notices`).
    public var notices: [String]?

    public init(
        id: String = UUID().uuidString,
        role: MessageRole,
        content: String,
        timestamp: Date = Date(),
        attachmentNames: [String]? = nil,
        status: MessageStatus = .completed,
        sourceMessageID: String? = nil,
        attachments: [ChatAttachment]? = nil
    ) {
        self.id = id
        self.role = role
        self.content = content
        self.timestamp = timestamp
        self.attachments = attachments
        self.attachmentNames = attachmentNames ?? attachments?.map(\.name)
        self.status = status
        self.sourceMessageID = sourceMessageID
    }
}
