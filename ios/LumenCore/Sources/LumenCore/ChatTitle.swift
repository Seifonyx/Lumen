import Foundation

/// A chat's name. It starts as the beginning of the first message, and once there is an answer a quick model gives
/// it a proper short one, as on the web. A name you typed is never replaced.
public enum ChatTitle {
    static let limit = 40

    /// The first line of a message in whole words, without Markdown marks.
    public static func snippet(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).lazy
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "#>*-` \t")) }.first { !$0.isEmpty } ?? ""
        let words = line.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard words.count > limit else { return words }
        let cut = words.prefix(limit + 1)
        if let space = cut.lastIndex(of: " "), cut.distance(from: cut.startIndex, to: space) >= 12 { return String(cut[..<space]) }
        return String(words.prefix(limit))
    }

    /// Whether the name is still one Lumen took from the first message or file (or an earlier version did).
    static func isAutomatic(_ title: String, first: ChatMessage) -> Bool {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if title.isEmpty || title == "New conversation" { return true }
        let text = first.content.trimmingCharacters(in: .whitespacesAndNewlines)
        var names = [snippet(text), String(text.prefix(32))]
        if let file = first.attachmentNames?.first ?? first.attachments?.first?.name { names.append(String(file.prefix(32))) }
        return names.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines) == title }
    }

    /// What to ask for a name, or nil while there is nothing to name ("hi").
    static func prompt(_ chat: Conversation) -> String? {
        let asked = chat.messages.filter { $0.role == .user }.prefix(3)
        var parts = asked.map { message in
            message.content.isEmpty ? "Files: " + (message.attachmentNames ?? []).joined(separator: ", ") : String(message.content.prefix(1_200))
        }
        guard parts.reduce(0, { $0 + $1.count }) >= 12 else { return nil }
        if let answer = chat.messages.first(where: { $0.role == .assistant && $0.status == .completed })?.content, !answer.isEmpty {
            parts.append("Answer: " + String(answer.prefix(500)))
        }
        return """
        Write a short title (2 to 6 words) for the chat below. Say what it is about, in the language the user writes in. \
        Reply with the title only: no quotes, no Markdown and no punctuation at the end.

        <chat>
        \(parts.joined(separator: "\n\n"))
        </chat>
        """
    }

    /// The name in a model's reply, or nil when it isn't one.
    static func clean(_ reply: String) -> String? {
        var text = reply
        if let end = text.range(of: "</think>", options: .backwards) { text = String(text[end.upperBound...]) }
        guard let line = text.split(whereSeparator: \.isNewline).first(where: { !$0.allSatisfy(\.isWhitespace) }) else { return nil }
        var title = String(line).replacingOccurrences(of: #"^\s*(?:#+\s*)?(?:\*\*)?(?:chat )?title\s*:\s*"#, with: "", options: [.regularExpression, .caseInsensitive])
        title = title.trimmingCharacters(in: CharacterSet(charactersIn: " \t\"'“”‘’«»*#`_.。:")).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        // A sentence back means the model answered the chat instead of naming it.
        guard title.count >= 2, title.count <= 80, title.split(separator: " ").count <= 12 else { return nil }
        return title
    }
}
