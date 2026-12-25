import Foundation

/// The earlier part of a long chat, in short, in the web's shape (`summary` on the chat). The whole chat stays on
/// screen; only what is sent to the model shrinks.
public struct ChatSummary: Codable, Sendable, Equatable {
    public var text: String
    /// The last message it covers; nil when it covers an earlier chat this one continues.
    public var upTo: String?
    public var count: Int
    public var createdAt: Double
    public var model: String?
    public var from: String?

    public init(text: String, upTo: String?, count: Int, createdAt: Double = Date().timeIntervalSince1970 * 1000, model: String? = nil, from: String? = nil) {
        self.text = text; self.upTo = upTo; self.count = count; self.createdAt = createdAt; self.model = model; self.from = from
    }
    init?(fields: Any?) {
        guard let fields = fields as? [String: Any], let text = fields["text"] as? String, !text.isEmpty else { return nil }
        self.init(text: text, upTo: fields["upTo"] as? String, count: (fields["count"] as? NSNumber)?.intValue ?? 0,
                  createdAt: (fields["createdAt"] as? NSNumber)?.doubleValue ?? 0, model: fields["model"] as? String, from: fields["from"] as? String)
    }
    var fields: [String: Any] {
        var fields: [String: Any] = ["text": text, "upTo": upTo ?? NSNull(), "count": count, "saved": 0, "createdAt": createdAt, "auto": true]
        if let model { fields["model"] = model }
        if let from { fields["from"] = from }
        return fields
    }
}

enum Recap {
    /// The newest messages always go word for word.
    static let kept = 6
    static let messageID = "lumen-recap"

    /// The messages a summary hasn't covered, and the summary if it still fits this chat (an edit before its end
    /// makes it stale).
    static func remaining(_ messages: [ChatMessage], summary: ChatSummary?, remoteIDs: [String]?) -> (messages: [ChatMessage], summary: ChatSummary?) {
        guard let summary else { return (messages, nil) }
        guard let upTo = summary.upTo else { return (messages, summary) }
        if let index = messages.lastIndex(where: { $0.id == upTo }) {
            return (messages[...index].filter { $0.role == .system } + messages[(index + 1)...], summary)
        }
        // Everything loaded here is newer than what it covers.
        return remoteIDs?.contains(upTo) == true ? (messages, summary) : (messages, nil)
    }

    static func block(_ summary: ChatSummary) -> ChatMessage {
        let what = summary.upTo == nil ? "This chat continues an earlier conversation" + (summary.from.map { " (“\($0)”)" } ?? "")
            : "The earlier part of this conversation was shortened to save space"
        return ChatMessage(id: messageID, role: .system, content: "# Earlier in this conversation\n\(what). Summary of it:\n\n\(summary.text)\n\nEnd of summary.")
    }

    /// What to shorten: everything but the newest exchange or so, ending before a message of yours.
    static func covered(_ messages: [ChatMessage]) -> [ChatMessage] {
        let talk = messages.filter { $0.role != .system }
        var cut = talk.count - kept
        while cut > 0, talk[cut].role != .user { cut -= 1 }
        return cut >= 2 ? Array(talk[..<cut]) : []
    }

    static func prompt(_ messages: [ChatMessage], previous: ChatSummary?, budget: Int) -> String {
        func short(_ text: String, _ limit: Int) -> String { text.utf8.count > limit ? ContextWindow.clip(text, to: limit) : text }
        // A summarizer with little room reads less of each message, never only some of them.
        let room = max(4_000, budget * 6 / 10), share = max(200, room / max(1, messages.count))
        let whole = messages.reduce(0) { $0 + $1.content.utf8.count + ($1.attachments ?? []).reduce(0) { $0 + min(8_000, $1.text?.utf8.count ?? 0) } }
        let limit = whole <= room ? 12_000 : share
        let text = messages.map { message -> String in
            let files = (message.attachments ?? []).map { file in
                file.text.map { "[Attached file \"\(file.name)\":\n\(short($0, min(8_000, limit)))]" } ?? "[Attached image \"\(file.name)\"]"
            }
            return (message.role == .user ? "USER" : "ASSISTANT") + ":\n" + (files + [short(message.content, limit)]).joined(separator: "\n")
        }.joined(separator: "\n\n---\n\n")
        return """
        You are shortening a long conversation between a user and an AI assistant so it can continue with less text.
        Write a detailed summary that lets the assistant carry on as if it remembered everything. Include:
        - What the user is trying to achieve, and their current task
        - Key facts, names, numbers, dates and figures that came up (exact values)
        - Decisions made, answers given and conclusions reached
        - Files the user attached (name and their important content) and files the assistant made
        - The user's preferences and instructions about style, format and language
        - Anything unfinished, open questions and what was about to happen next
        Use short headings and bullet points. Be specific; do not add anything that was not in the conversation.
        Write the summary in the same language the conversation mostly uses. Reply with the summary only.
        \(previous.map { "\nAn earlier part was already summarized:\n<earlier_summary>\n\($0.text)\n</earlier_summary>\nFold it into your new summary.\n" } ?? "")
        <conversation>
        \(text)
        </conversation>
        """
    }
}
