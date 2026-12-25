import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A page a web search found, with the parts of it that answer the question.
public struct WebResult: Sendable, Equatable {
    public var source: WebSource
    public var text: String
    public init(source: WebSource, text: String) { self.source = source; self.text = text }
}

/// Searches the web with the owner's own Tavily key (a free plan, without a card), for every model: Google's free
/// plan doesn't include web search with its current ones. Only the search words are sent, never the conversation.
public struct WebSearcher: @unchecked Sendable {
    /// Where the key is kept, beside the providers' keys.
    public static let slot = "tavily"
    public static let keyPage = URL(string: "https://app.tavily.com")!
    private let key: String
    private let session: URLSession

    public init(key: String, session: URLSession? = nil) {
        self.key = key
        if let session { self.session = session; return }
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 25
        self.session = URLSession(configuration: config)
    }

    public enum Failure: Error, LocalizedError, Equatable {
        case keyRefused, usedUp, unavailable(Int), nothingFound
        public var errorDescription: String? {
            switch self {
            case .keyRefused: "Tavily didn't accept this key. Check that it's complete."
            case .usedUp: "This month's free Tavily searches are used up. They come back on the 1st."
            case .unavailable: "Tavily couldn't be reached. Try again in a moment."
            case .nothingFound: "The search found nothing."
            }
        }
    }

    /// `thorough` reads more of each page, for research, and counts as two searches.
    public func search(_ query: String, thorough: Bool = false) async throws -> [WebResult] {
        var request = URLRequest(url: URL(string: "https://api.tavily.com/search")!)
        request.httpMethod = "POST"
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "query": String(query.prefix(380)), "search_depth": thorough ? "advanced" : "basic", "max_results": thorough ? 5 : 6,
            "chunks_per_source": 3, "include_answer": false, "include_images": false, "include_raw_content": false,
        ])
        let (data, response) = try await session.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch code {
        case 200...299: break
        case 401, 403: throw Failure.keyRefused
        case 432, 433: throw Failure.usedUp
        default: throw Failure.unavailable(code)
        }
        guard data.count < 4_000_000, let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw Failure.unavailable(code) }
        let results = (json["results"] as? [[String: Any]] ?? []).compactMap { item -> WebResult? in
            guard let url = item["url"] as? String, url.hasPrefix("https://") || url.hasPrefix("http://"), url.count <= 2048,
                  let text = (item["content"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            let title = (item["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return WebResult(source: WebSource(title: title.isEmpty ? url : String(title.prefix(200)), url: url), text: String(text.prefix(4_000)))
        }
        guard !results.isEmpty else { throw Failure.nothingFound }
        return results
    }

    /// What to search for: the message itself, with the question before it when it only makes sense after that one
    /// ("and tomorrow?").
    public static func query(_ text: String, previous: String?) -> String {
        func tidy(_ value: String) -> String { value.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        let text = tidy(text)
        guard text.count < 40, let previous = previous.map(tidy), !previous.isEmpty else { return String(text.prefix(380)) }
        return String((String(previous.prefix(200)) + " " + text).prefix(380))
    }

    /// The findings as notes: numbered in the order of the sources, or named by their address when several searches'
    /// sources are numbered together later.
    public static func notes(_ results: [WebResult], numbered: Bool = true) -> String {
        results.enumerated().map { index, result in
            (numbered ? "[\(index + 1)] \(result.source.title)" : "From \(result.source.url)") + "\n" + result.text
        }.joined(separator: "\n\n")
    }
}
