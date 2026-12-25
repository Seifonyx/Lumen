import Foundation

public enum ContextWindowError: Error, LocalizedError, Sendable {
    case latestTurnTooLarge
    public var errorDescription: String? { "The latest message and its files are too large for this reply. Shorten the message or split the attachments." }
}

public extension AIModel {
    /// How much text to send this model at once, in bytes: its own window, less room for the answer, and no more than
    /// the provider's free plan takes in a minute.
    var textBudget: Int {
        // Groq's free plan takes 8,000 tokens a minute, whatever the model could read.
        if providerId == "groq" { return 20_000 }
        guard let window = contextWindow, window > 0 else { return isOnOwnEndpoint ? 24_000 : 48_000 }
        return min(providerId == "gemini" ? 600_000 : 300_000, max(6_000, window * 2))
    }
    internal var messageLimit: Int { min(300, max(20, textBudget / 1_200)) }
    internal var imageLimit: Int { providerId == "gemini" ? 10 : 4 }
}

public struct ContextWindow: Sendable {
    public let messages: [ChatMessage]
    public let omittedCount: Int
    /// The newest turns that fit, with the files in the newest one shortened when they're too long by themselves.
    /// `cut` names those files.
    static func fit(_ messages: [ChatMessage], budget: Int, maximumMessages: Int, maximumImages: Int) throws -> (window: ContextWindow, cut: [String]) {
        var messages = messages, cut: [String] = []
        if let last = messages.lastIndex(where: { $0.role == .user }) {
            let system = messages.filter { $0.role == .system }.reduce(0) { $0 + $1.content.utf8.count }
            let typed = messages[last...].filter { $0.role != .system }.reduce(0) { $0 + $1.content.utf8.count }
            var files = (messages[last].attachments ?? []).indices.map { (index: $0, bytes: messages[last].attachments![$0].text?.utf8.count ?? 0) }
            var over = system + typed + files.reduce(0) { $0 + $1.bytes } - budget
            files.sort { $0.bytes > $1.bytes }
            for file in files where over > 0 && file.bytes > 2_000 {
                let keep = max(1_500, file.bytes - over - 200)
                let name = messages[last].attachments![file.index].name
                messages[last].attachments![file.index].text = clip(messages[last].attachments![file.index].text!, to: keep)
                over -= file.bytes - keep
                cut.append(name)
            }
        }
        return (try select(messages: messages, maximumMessages: maximumMessages, maximumTextBytes: budget, maximumImages: maximumImages), cut)
    }

    /// The same request for a model that takes less: the pages and findings added to it are shortened first, then the
    /// oldest turns go.
    static func trimmed(_ messages: [ChatMessage], for model: AIModel) -> [ChatMessage] {
        func bytes(_ message: ChatMessage) -> Int { message.content.utf8.count + (message.attachments ?? []).reduce(0) { $0 + ($1.text?.utf8.count ?? 0) } }
        let budget = model.textBudget + 4_000 // the app's own instructions come on top
        var messages = messages, over = messages.reduce(0) { $0 + bytes($1) } - budget
        guard over > 0 else { return messages }
        let kinds = ["lumen-page", "lumen-video", "lumen-search", "lumen-knowledge", Recap.messageID]
        let added = messages.indices.filter { index in messages[index].role == .system && kinds.contains { messages[index].id.hasPrefix($0) } }
        for index in added.sorted(by: { bytes(messages[$0]) > bytes(messages[$1]) }) where over > 0 && bytes(messages[index]) > 3_000 {
            let before = bytes(messages[index])
            messages[index].content = clip(messages[index].content, to: max(3_000, before - over))
            over -= before - bytes(messages[index])
        }
        return (try? fit(messages, budget: budget, maximumMessages: model.messageLimit + added.count + 4, maximumImages: model.imageLimit))?.window.messages ?? messages
    }

    static func clip(_ text: String, to bytes: Int) -> String {
        guard text.utf8.count > bytes else { return text }
        return String(decoding: text.utf8.prefix(bytes), as: UTF8.self).trimmingCharacters(in: CharacterSet(charactersIn: "\u{FFFD}")) + "\n[… the rest was too long for this model]"
    }

    public static func select(messages: [ChatMessage], maximumMessages: Int = 40, maximumTextBytes: Int = 48_000, maximumImages: Int = 4) throws -> ContextWindow {
        let system = messages.filter { $0.role == .system }
        var turns: [[ChatMessage]] = []
        for message in messages where message.role != .system {
            if message.role == .user || turns.isEmpty { turns.append([message]) }
            else { turns[turns.count - 1].append(message) }
        }
        func bytes(_ values: [ChatMessage]) -> Int { values.reduce(0) { $0 + $1.content.utf8.count + ($1.attachments ?? []).reduce(0) { $0 + ($1.text?.utf8.count ?? 0) } } }
        func photos(_ values: [ChatMessage]) -> Int { values.flatMap { $0.attachments ?? [] }.filter { $0.kind == .image }.count }
        var chosen: [ChatMessage] = [], used = bytes(system), count = system.count, images = photos(system)
        guard used <= maximumTextBytes else { throw ContextWindowError.latestTurnTooLarge }
        for turn in turns.reversed() {
            let fits = used + bytes(turn) <= maximumTextBytes && count + turn.count <= maximumMessages && images + photos(turn) <= maximumImages
            if !fits {
                if chosen.isEmpty { throw ContextWindowError.latestTurnTooLarge }
                break
            }
            chosen.insert(contentsOf: turn, at: 0); used += bytes(turn); count += turn.count; images += photos(turn)
        }
        let selected = system + chosen
        return ContextWindow(messages: selected, omittedCount: messages.count - selected.count)
    }
}
