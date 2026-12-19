import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A page a reply used, as the web app stores it on the message (`sources: [{title, url}]`).
public struct WebSource: Codable, Sendable, Hashable, Identifiable {
    public var title: String
    public var url: String
    public var id: String { url }
    public init(title: String, url: String) {
        self.title = title
        self.url = url
    }
    /// "nytimes.com" for a source titled by its domain or with no title.
    public var host: String {
        guard let host = URL(string: url)?.host?.lowercased() else { return title }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}

/// A stretch of the answer and the sources (0-based) that back it, from Gemini's grounding.
public struct WebCitation: Sendable, Equatable {
    public var text: String
    public var sources: [Int]
    public init(text: String, sources: [Int]) {
        self.text = text
        self.sources = sources
    }
}

/// What a request may use beyond the conversation itself.
public struct ReplyTools: Sendable, Equatable {
    /// Let Gemini search Google and say which pages it used.
    public var search = false
    /// A public YouTube video Gemini watches as part of the message.
    public var video: URL?
    public init(search: Bool = false, video: URL? = nil) {
        self.search = search
        self.video = video
    }
    public static let none = ReplyTools()
}

/// What a message needs, read from its words: nothing here asks for a button.
public enum WebIntent {
    /// Questions about the present: news, prices, scores, weather, releases, "latest", "today", a recent year, or
    /// asking to look something up. Plain knowledge, writing and code don't search.
    public static func needsSearch(_ text: String, now: Date = Date()) -> Bool {
        let lower = text.lowercased()
        guard lower.count >= 4 else { return false }
        let year = Calendar(identifier: .gregorian).component(.year, from: now)
        let words = #"\b(today|tonight|yesterday|this (week|month|year|morning|weekend)|right now|currently|latest|newest|recent(ly)?|breaking|news|headlines?|update on|price of|prices? (of|for|in)|how much (is|are|does) .{1,30} cost|stock price|share price|exchange rate|weather|forecast|scores?|who won|results? of|standings|release date|announced|upcoming|search (the web|online|for)|look (it )?up|google it|find (me )?(info|articles|sources)|sources? for|according to)\b"#
        if lower.range(of: words, options: .regularExpression) != nil { return true }
        if lower.range(of: "\\b(\(year)|\(year - 1)|\(year + 1))\\b", options: .regularExpression) != nil { return true }
        // Arabic: today, now, latest, news, price, weather, match, search.
        let arabic = #"(اليوم|الآن|حاليا|حالياً|آخر|أحدث|أخبار|خبر|سعر|أسعار|الطقس|مباراة|نتيجة|ابحث|بحث عن|متى)"#
        return text.range(of: arabic, options: .regularExpression) != nil
    }

    /// Public web links in a message, in order, without duplicates.
    public static func links(in text: String) -> [URL] {
        var seen = Set<String>()
        var found: [URL] = []
        var rest = text[...]
        while let match = rest.range(of: #"https?://[^\s<>"'`]+"#, options: [.regularExpression, .caseInsensitive]) {
            rest = rest[match.upperBound...]
            // A link at the end of a sentence or inside brackets keeps its own characters only.
            var link = String(text[match])
            while let last = link.last, ".,;:!?)]}'\"".contains(last) {
                if last == ")" && link.filter({ $0 == "(" }).count >= link.filter({ $0 == ")" }).count { break }
                link.removeLast()
            }
            guard let url = URL(string: link), let page = publicPage(url), seen.insert(page.absoluteString).inserted else { continue }
            found.append(page)
            if found.count == 8 { break }
        }
        return found
    }

    /// The URL without its fragment, or nil for anything not a public website (an IP, a port, a local name, a login).
    public static func publicPage(_ url: URL) -> URL? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = parts.host?.lowercased(), host.contains("."), parts.user == nil, parts.password == nil, parts.port == nil,
              !host.hasSuffix(".local"), !host.hasSuffix(".localhost"), !host.hasSuffix(".internal"), !host.hasPrefix("["),
              host.range(of: #"^\d+(\.\d+){3}$"#, options: .regularExpression) == nil else { return nil }
        parts.fragment = nil
        guard let clean = parts.url, clean.absoluteString.count <= 4096 else { return nil }
        return clean
    }

    /// The canonical watch link for one YouTube video, or nil.
    public static func youtube(_ url: URL) -> URL? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false), let host = parts.host?.lowercased() else { return nil }
        var id = ""
        if host == "youtu.be" { id = String(parts.path.dropFirst()) }
        else if ["youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com"].contains(host) {
            if parts.path == "/watch" { id = parts.queryItems?.first { $0.name == "v" }?.value ?? "" }
            else if let match = parts.path.range(of: #"^/(shorts|live|embed)/[\w-]{11}/?$"#, options: .regularExpression) {
                id = String(parts.path[match].split(separator: "/")[1])
            }
        }
        guard id.range(of: #"^[\w-]{11}$"#, options: .regularExpression) != nil else { return nil }
        return URL(string: "https://www.youtube.com/watch?v=" + id)
    }
}

/// Reads a public page as plain text through the reader the web app uses (r.jina.ai). Only the link is sent.
public struct LinkReader: @unchecked Sendable {
    public static let limit = 95_000
    private let session: URLSession
    public init(session: URLSession? = nil) {
        if let session { self.session = session; return }
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 20
        self.session = URLSession(configuration: config)
    }

    public enum Failure: Error, LocalizedError, Equatable {
        case unreadable(Int), empty, tooLarge
        public var errorDescription: String? {
            switch self {
            case .unreadable(429): "The page reader is busy. Try again in a minute."
            case .unreadable: "This page couldn't be opened."
            case .empty: "This page had no text to read."
            case .tooLarge: "This page is too long to read whole."
            }
        }
    }

    public func read(_ url: URL) async throws -> String {
        guard let page = WebIntent.publicPage(url), let reader = URL(string: "https://r.jina.ai/" + page.absoluteString) else { throw Failure.unreadable(0) }
        var request = URLRequest(url: reader)
        request.setValue("text/plain", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(code) else { throw Failure.unreadable(code) }
        guard data.count <= Self.limit * 4 else { throw Failure.tooLarge }
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw Failure.empty }
        return String(text.prefix(Self.limit))
    }
}

public enum Citations {
    /// Puts "[n]" after each stretch of the answer a source backs, numbering sources from 1 in `sources` order.
    /// Stretches are found by their text, so a reply that changed slightly in streaming is still marked where it
    /// can be, and never anywhere wrong.
    public static func mark(_ content: String, with citations: [WebCitation], sourceCount: Int) -> String {
        var text = content
        var cursor = text.startIndex
        for citation in citations {
            let snippet = citation.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let numbers = Array(Set(citation.sources.filter { $0 >= 0 && $0 < sourceCount })).sorted().prefix(3)
            guard snippet.count >= 8, !numbers.isEmpty else { continue }
            guard let found = text.range(of: snippet, range: cursor..<text.endIndex) ?? text.range(of: snippet) else { continue }
            var end = found.upperBound
            // After the sentence's closing mark, not inside a word.
            while end < text.endIndex, text[end] == "*" || text[end] == "_" { end = text.index(after: end) }
            let marks = numbers.map { "[\($0 + 1)]" }.joined()
            if text[end...].hasPrefix(marks) || text[..<end].hasSuffix(marks) { continue }
            text.insert(contentsOf: marks, at: end)
            cursor = text.index(end, offsetBy: marks.count, limitedBy: text.endIndex) ?? text.endIndex
        }
        return text
    }

    /// Context for a model that can't search itself: what was found, as numbered sources to cite.
    public static func brief(notes: String, sources: [WebSource]) -> String {
        let list = sources.enumerated().map { "[\($0.offset + 1)] \($0.element.title) — \($0.element.url)" }.joined(separator: "\n")
        return """
        # Web search results
        A web search was run for the user's latest message. Use these findings for anything current, and cite them \
        inline as [n] right after the claim they support, using the numbers below. Don't list the sources at the end; \
        the app shows them.

        \(notes.trimmingCharacters(in: .whitespacesAndNewlines))

        Sources:
        \(list)
        """
    }

    /// Context for pages the user linked.
    public static func page(_ url: URL, text: String) -> String {
        "# Linked page\nThe user linked \(url.absoluteString). Its text, read just now:\n\n\(text)\n\nEnd of linked page."
    }
}
