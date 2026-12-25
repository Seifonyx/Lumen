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
    /// Shortening the earlier part of a long chat.
    case recapping
    /// In line for a free server (`QueuePlace`).
    case queued
}

/// Your place in a server's queue, when it says.
public struct QueuePlace: Codable, Sendable, Equatable {
    public var ahead: Int
    public var seconds: Int?
    public init(ahead: Int = 0, seconds: Int? = nil) { self.ahead = ahead; self.seconds = seconds }

    /// AI Horde's stream comment: "horde queue_position=7 wait_time=77". Any other comment only says it's still there.
    init(comment: String) {
        func number(_ name: String) -> Int? {
            guard let found = comment.range(of: name + "=[0-9]{1,6}", options: .regularExpression) else { return nil }
            return Int(comment[found].dropFirst(name.count + 1))
        }
        ahead = number("queue_position") ?? 0
        seconds = number("wait_time").flatMap { $0 > 0 ? $0 : nil }
    }

    public var label: String {
        guard ahead > 0 else { return "Waiting for a free server" }
        return "In line, \(ahead) ahead" + (seconds.map { $0 < 60 ? ", about \($0) s" : ", about \(($0 + 30) / 60) min" } ?? "")
    }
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
    public var queue: QueuePlace?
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
