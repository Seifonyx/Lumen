import Foundation

/// A section you make in the sidebar ("Work", "Study") to keep chats together. Separate from web projects:
/// a section only groups chats and adds no instructions. The list is kept with the account
/// (`nativeSections` on the account document); each chat records its section as `nativeSection`.
public struct ChatSection: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public var name: String
    /// One of `ChatSection.symbols`.
    public var symbol: String
    public let createdAt: Date

    public init(id: String = UUID().uuidString, name: String, symbol: String = ChatSection.symbols[0], createdAt: Date = Date()) {
        self.id = id; self.name = name; self.symbol = symbol; self.createdAt = createdAt
    }

    /// The symbols a section can show, chosen to read clearly at sidebar size.
    public static let symbols = ["folder", "briefcase", "graduationcap", "book.closed", "lightbulb", "heart",
                                 "chevron.left.forwardslash.chevron.right", "paintbrush", "airplane", "house",
                                 "chart.line.uptrend.xyaxis", "sparkles"]
    public static let maximumNameLength = 40

    /// The name as it will be saved, or nil if it is empty or too long.
    public static func cleanName(_ name: String) -> String? {
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty || value.count > maximumNameLength ? nil : value
    }
}

public struct SectionAssignment: Codable, Sendable, Equatable {
    public let sectionID: String?
    public init(sectionID: String?) { self.sectionID = sectionID }
}

public enum SectionCodec {
    public static func sections(from field: Any?) -> [ChatSection]? {
        guard let items = field as? [[String: Any]] else { return nil }
        var seen = Set<String>()
        return items.compactMap { item in
            guard let id = item["id"] as? String, !id.isEmpty, seen.insert(id).inserted,
                  let name = (item["name"] as? String).flatMap(ChatSection.cleanName) else { return nil }
            let symbol = (item["symbol"] as? String).flatMap { ChatSection.symbols.contains($0) ? $0 : nil } ?? ChatSection.symbols[0]
            let created = (item["createdAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) } ?? Date(timeIntervalSince1970: 0)
            return ChatSection(id: id, name: name, symbol: symbol, createdAt: created)
        }
    }

    public static func fields(_ sections: [ChatSection]) -> [[String: Any]] {
        sections.map { ["id": $0.id, "name": $0.name, "symbol": $0.symbol, "createdAt": $0.createdAt.timeIntervalSince1970 * 1000] }
    }

    /// Chats grouped for the sidebar: each section's chats in the given order, and the chats in no section
    /// (or in a section that no longer exists).
    public static func group(_ chats: [Conversation], sections: [ChatSection]) -> (bySection: [String: [Conversation]], loose: [Conversation]) {
        let known = Set(sections.map(\.id))
        var bySection: [String: [Conversation]] = [:], loose: [Conversation] = []
        for chat in chats {
            if let id = chat.sectionId, known.contains(id) { bySection[id, default: []].append(chat) } else { loose.append(chat) }
        }
        return (bySection, loose)
    }
}
