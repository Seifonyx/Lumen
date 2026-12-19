import Foundation

/// A file added to a project: its text, kept on this iPhone, searched for the parts that fit each question.
public struct KnowledgeDocument: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public var name: String
    public var text: String
    public var addedAt: Date

    public init(id: String = UUID().uuidString, name: String, text: String, addedAt: Date = Date()) {
        self.id = id
        self.name = name
        self.text = text
        self.addedAt = addedAt
    }
}

/// Where a reply's facts came from in the project's files, in the web's `knowledgeSources` shape
/// (`page` is the part of the file, counted from 1).
public struct KnowledgeSource: Codable, Sendable, Equatable, Hashable {
    public let docId: String
    public let page: Int
    public let title: String
    public let excerpt: String

    public init(docId: String, page: Int, title: String, excerpt: String) {
        self.docId = docId
        self.page = page
        self.title = title
        self.excerpt = excerpt
    }

    public var webFields: [String: Any] { ["docId": docId, "page": page, "title": title, "excerpt": excerpt] }

    public static func web(_ raw: Any?) -> [KnowledgeSource]? {
        guard let list = raw as? [[String: Any]] else { return nil }
        let sources = list.prefix(6).compactMap { item -> KnowledgeSource? in
            guard let id = item["docId"] as? String, id.range(of: #"^[\w-]{1,80}$"#, options: .regularExpression) != nil,
                  let page = item["page"] as? Int, (1...3000).contains(page),
                  let title = item["title"] as? String, let excerpt = item["excerpt"] as? String else { return nil }
            return KnowledgeSource(docId: id, page: page, title: String(title.prefix(200)), excerpt: String(excerpt.prefix(400)))
        }
        return sources.isEmpty ? nil : sources
    }
}

/// One part of a file that matched the question.
public struct KnowledgeHit: Sendable, Equatable {
    public let document: String
    public let name: String
    public let part: Int
    public let text: String
    public let score: Double

    public var source: KnowledgeSource {
        let excerpt = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        return KnowledgeSource(docId: document, page: part, title: name, excerpt: String(excerpt.prefix(240)))
    }
}

/// Finds the parts of a project's files that fit a question with BM25 over overlapping passages, entirely on the
/// iPhone. Words are folded (case and accents), so "Résumé" matches "resume", and Arabic matches without diacritics.
public struct KnowledgeIndex: Sendable {
    struct Passage: Sendable {
        let document: String
        let name: String
        let part: Int
        let text: String
        let terms: [String: Int]
        let length: Int
    }
    let passages: [Passage]
    let frequency: [String: Int]
    let averageLength: Double

    public static let passageLength = 1_200

    public init(_ documents: [KnowledgeDocument]) {
        var passages: [Passage] = []
        var frequency: [String: Int] = [:]
        for document in documents {
            for (index, text) in Self.split(document.text).enumerated() {
                let words = Self.words(text + " " + (index == 0 ? document.name : ""))
                guard !words.isEmpty else { continue }
                var terms: [String: Int] = [:]
                for word in words { terms[word, default: 0] += 1 }
                for term in terms.keys { frequency[term, default: 0] += 1 }
                passages.append(Passage(document: document.id, name: document.name, part: index + 1, text: text, terms: terms, length: words.count))
            }
        }
        self.passages = passages
        self.frequency = frequency
        averageLength = passages.isEmpty ? 1 : Double(passages.reduce(0) { $0 + $1.length }) / Double(passages.count)
    }

    public var isEmpty: Bool { passages.isEmpty }

    /// The best parts for the question, at most `limit`, and at most `perFile` from one file.
    public func search(_ query: String, limit: Int = 5, perFile: Int = 3) -> [KnowledgeHit] {
        let terms = Set(Self.words(query)).filter { !Self.stopWords.contains($0) }
        guard !terms.isEmpty, !passages.isEmpty else { return [] }
        let count = Double(passages.count)
        let k1 = 1.4, b = 0.75
        var scored: [(Int, Double)] = []
        for (index, passage) in passages.enumerated() {
            var score = 0.0
            for term in terms {
                guard let tf = passage.terms[term].map(Double.init) else { continue }
                let df = Double(frequency[term] ?? 0)
                let idf = log(1 + (count - df + 0.5) / (df + 0.5))
                score += idf * tf * (k1 + 1) / (tf + k1 * (1 - b + b * Double(passage.length) / averageLength))
            }
            if score > 0 { scored.append((index, score)) }
        }
        scored.sort { $0.1 > $1.1 }
        guard let best = scored.first?.1 else { return [] }
        var perDocument: [String: Int] = [:]
        var hits: [KnowledgeHit] = []
        // Parts far weaker than the best match are left out: they'd only crowd the question.
        for (index, score) in scored where score >= best * 0.35 {
            let passage = passages[index]
            guard perDocument[passage.document, default: 0] < perFile else { continue }
            perDocument[passage.document, default: 0] += 1
            hits.append(KnowledgeHit(document: passage.document, name: passage.name, part: passage.part, text: passage.text, score: score))
            if hits.count == limit { break }
        }
        return hits
    }

    /// The parts as a system message for the reply.
    public static func context(_ hits: [KnowledgeHit]) -> String {
        "Excerpts from the files in this project that may help answer the next message. Use them where relevant, " +
        "say which file a fact came from, and don't claim the files say something they don't.\n\n" +
        hits.map { "--- \($0.name), part \($0.part) ---\n\($0.text)" }.joined(separator: "\n\n")
    }

    /// Passages of about `passageLength` characters, broken at paragraph or sentence ends, overlapping a little.
    static func split(_ text: String) -> [String] {
        let clean = text.replacingOccurrences(of: "\r\n", with: "\n")
        var parts: [String] = []
        var start = clean.startIndex
        while start < clean.endIndex, parts.count < 3000 {
            var end = clean.index(start, offsetBy: passageLength, limitedBy: clean.endIndex) ?? clean.endIndex
            if end < clean.endIndex {
                let window = clean[clean.index(start, offsetBy: passageLength / 2)..<end]
                if let cut = window.range(of: "\n\n", options: .backwards) ?? window.range(of: ". ", options: .backwards) ?? window.range(of: "\n", options: .backwards) {
                    end = cut.upperBound
                }
            }
            let part = clean[start..<end].trimmingCharacters(in: .whitespacesAndNewlines)
            if !part.isEmpty { parts.append(part) }
            guard end < clean.endIndex else { break }
            // A little of the end again at the next start, so a fact split across the cut is found whole.
            let back = clean.index(end, offsetBy: -min(150, clean.distance(from: start, to: end) / 4))
            start = clean[back..<end].firstIndex(where: { $0 == " " || $0 == "\n" }).map { clean.index(after: $0) } ?? end
        }
        return parts
    }

    static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 2 || ($0.count == 1 && $0.unicodeScalars.first.map { $0.value > 0x2E80 } == true) }
            .map { word in
                // Plain English plurals: "invoices" finds "invoice".
                word.count > 4 && word.hasSuffix("s") && !word.hasSuffix("ss") ? String(word.dropLast()) : word
            }
    }

    static let stopWords: Set<String> = ["the", "and", "for", "are", "was", "what", "who", "how", "why", "when", "where", "which",
        "this", "that", "these", "those", "with", "from", "about", "into", "does", "did", "can", "could", "would", "should",
        "you", "your", "my", "me", "is", "it", "of", "to", "in", "on", "at", "an", "or", "be", "do", "a", "i", "we", "our",
        "tell", "please", "give", "file", "files", "document", "say", "says"]
}

/// Project files, saved as JSON in a folder on this iPhone (one file per account and project), with the search
/// index kept warm.
public actor KnowledgeStore {
    public enum Failure: Error, LocalizedError, Equatable {
        case tooMany, tooLarge, empty
        public var errorDescription: String? {
            switch self {
            case .tooMany: "A project can hold up to \(KnowledgeStore.maximumFiles) files."
            case .tooLarge: "Project files can hold up to \(KnowledgeStore.maximumCharacters / 1_000_000) million characters of text in all."
            case .empty: "That file has no text Lumen can read."
            }
        }
    }
    public static let maximumFiles = 30
    public static let maximumCharacters = 4_000_000

    private let folder: URL
    private var cache: [String: (documents: [KnowledgeDocument], index: KnowledgeIndex?)] = [:]

    public init(folder: URL) { self.folder = folder }

    /// The key for one account's project.
    public static func key(account: String, project: String) -> String { account + "_" + project }

    public func documents(project: String) -> [KnowledgeDocument] { load(project) }

    @discardableResult
    public func add(name: String, text: String, project: String) throws -> KnowledgeDocument {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw Failure.empty }
        var documents = load(project)
        guard documents.count < Self.maximumFiles else { throw Failure.tooMany }
        guard documents.reduce(clean.count, { $0 + $1.text.count }) <= Self.maximumCharacters else { throw Failure.tooLarge }
        let document = KnowledgeDocument(name: String(name.prefix(160)), text: clean)
        documents.append(document)
        try save(documents, project: project)
        return document
    }

    public func remove(id: String, project: String) throws {
        try save(load(project).filter { $0.id != id }, project: project)
    }

    public func search(_ query: String, project: String, limit: Int = 5) -> [KnowledgeHit] {
        let documents = load(project)
        guard !documents.isEmpty else { return [] }
        let index = cache[project]?.index ?? KnowledgeIndex(documents)
        cache[project] = (documents, index)
        return index.search(query, limit: limit)
    }

    private func file(_ project: String) -> URL {
        let safe = project.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_" ? String($0) : "_" }.joined()
        return folder.appendingPathComponent(String(safe.prefix(100)) + ".json")
    }

    private func load(_ project: String) -> [KnowledgeDocument] {
        if let cached = cache[project] { return cached.documents }
        let documents = (try? Data(contentsOf: file(project))).flatMap { try? JSONDecoder().decode([KnowledgeDocument].self, from: $0) } ?? []
        cache[project] = (documents, nil)
        return documents
    }

    private func save(_ documents: [KnowledgeDocument], project: String) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if documents.isEmpty { try? FileManager.default.removeItem(at: file(project)) }
        else { try JSONEncoder().encode(documents).write(to: file(project), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]) }
        cache[project] = (documents, nil)
    }
}
