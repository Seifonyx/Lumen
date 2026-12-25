import Foundation

/// What a model is and is good at, from its provider's list where it says, else from what's known about its family.
/// These are hints for Auto, not benchmarks; the web keeps the same table (`src/lib/model-profile.ts`).
public extension AIModel {
    private var lowerName: String { (providerId + ":" + id).lowercased() }

    var supportsImages: Bool { ModelProfileCache.value(self, "supportsImages") { () -> Bool in
        if let vision { return vision }
        let id = id.lowercased()
        switch providerId {
        case "gemini": return id.hasPrefix("gemini-") && !id.contains("embedding") && !id.contains("tts")
            || id.range(of: #"^gemma-?3-(?!1b|270m)"#, options: .regularExpression) != nil
        case "anthropic": return id.hasPrefix("claude-3") || id.range(of: #"^claude-(sonnet|opus|haiku)-[4-9]"#, options: .regularExpression) != nil
        case "openai": return id.hasPrefix("gpt-4o") || id.hasPrefix("gpt-4.1") || id.hasPrefix("gpt-5") || id.range(of: #"^o[3-9]"#, options: .regularExpression) != nil
        case "groq": return id.range(of: #"llama-4|vision|scout|maverick|qwen3\.[68]-27b"#, options: .regularExpression) != nil
        case "cerebras", "aion", "perplexity": return false
        case "xai": return id.contains("vision") || id.range(of: #"grok-[4-9]"#, options: .regularExpression) != nil
        default: return id.range(of: #"vision|pixtral|qwen.*(vl|vision)|llama-(3\.2-(11b|90b)|4)|nemotron.*vl|gemma-?3-(?!1b|270m)"#, options: .regularExpression) != nil
        }
    } }

    /// Shows its reasoning or thinks before answering.
    var thinks: Bool { ModelProfileCache.value(self, "thinks") { () -> Bool in
        if let thinking { return thinking }
        let name = id.lowercased()
        if providerId == "gemini" { return name.range(of: #"^gemini-(?!1\.|2\.0)"#, options: .regularExpression) != nil }
        return name.range(of: #"gpt-oss|qwen-?3|deepseek.*(r1|reasoner)|reason|think|qwq|magistral|(^|[-/])o[1-9]([-/]|$)"#, options: .regularExpression) != nil
    } }

    /// Always reasons at length before the first word of its answer: slow to start, wasteful on small talk.
    var reasonsBeforeAnswering: Bool { ModelProfileCache.value(self, "reasonsBeforeAnswering") { () -> Bool in
        lowerName.range(of: #"\br1\b|-r1|reasoner|thinking|qwq|magistral|(^|[-/:])o[1-9]([-/]|$)"#, options: .regularExpression) != nil
    } }

    /// Parameter count from names like "llama-3.3-70b" or "qwen3-235b-a22b" (the first, total size).
    internal var parameters: Double { ModelProfileCache.value(self, "parameters") { () -> Double in
        guard let range = lowerName.range(of: #"(?:^|[-/:._])(\d{1,4}(?:\.\d)?)b(?=[-/:._]|$)"#, options: .regularExpression) else { return 0 }
        return Double(lowerName[range].filter { $0.isNumber || $0 == "." }) ?? 0
    } }

    /// Overall strength, 0–10, from the family's reputation, else from its size or name.
    var strength: Double { ModelProfileCache.value(self, "strength") { () -> Double in
        let n = lowerName, p = parameters
        let known: [(String, Double)] = [
            (#"gemini[\w.-]*(carbon|neon)"#, 9.6),
            (#"gemini-helium"#, 9.0),
            (#"gemini[\w.-]*hydrogen"#, 8.7),
            (#"claude[\w.-]*(opus|sonnet-[4-9]|[4-9][\w.-]*sonnet)|gpt-5(\.\d+)?($|[^-\w]|-(?!mini|nano))|gemini-([3-9][\d.]*)-pro|grok-[4-9](?!.*(mini|fast))"#, 9.5),
            (#"claude[\w.-]*sonnet|gemini-2\.5-pro|gemini-pro-latest|o[3-9](-pro)?($|[^-\w])"#, 9.2),
            (#"kimi-k2|deepseek[\w.-]*(r1|v3|v4|chat|reasoner)|o[3-9]-mini|o4-mini"#, 8.7),
            (#"qwen-?3[\w.-]*coder|gpt-oss-120b|glm-(4\.[5-9]|[5-9])|qwen-?3[\w.-]*(235b|480b|max)|gpt-4\.1(?!-mini|-nano)|gpt-5[\w.-]*mini|grok-[3-9]"#, 8.4),
            (#"gemini-flash-latest|gemini-[\d.]+-flash(?!-lite)|claude[\w.-]*haiku|gpt-4o(?!-mini)"#, 7.9),
            (#"llama-4-maverick|mistral-large|magistral|command-a|mistral-medium|qwq|sonar-pro|sonar-reasoning"#, 7.3),
            (#"devstral|codestral|qwen-?2\.5[\w.-]*coder|gpt-4\.1-mini|gpt-4o-mini|llama-?3\.[13]-(70b|405b)"#, 7.0),
            (#"gpt-oss-20b|sonar"#, 6.5),
            (#"gemini[\w.-]*flash-lite|llama-4-scout|gpt-[45][\w.-]*nano"#, 6.2),
            (#"gemma"#, 6.0),
            (#"mistral-small|ministral"#, 5.5),
        ]
        if let match = known.first(where: { n.range(of: $0.0, options: .regularExpression) != nil }) {
            // Family reputation must not give a small or distilled variant a flagship score.
            return p > 0 && p < 30 ? min(match.1, p >= 12 ? 5.8 : p >= 7 ? 5 : 3.8) : match.1
        }
        if p >= 200 { return 8 }; if p >= 65 { return 7 }; if p >= 30 { return 6 }; if p >= 12 { return 5 }; if p > 0 { return 3.5 }
        if n.range(of: #"(^|[-/:._])(pro|ultra|large|max|opus|sonnet)([-/:._]|$)"#, options: .regularExpression) != nil { return 7.5 }
        if n.range(of: #"(^|[-/:._])(lite|mini|nano|small|tiny|haiku)([-/:._]|$)"#, options: .regularExpression) != nil { return 4.5 }
        return 5.5
    } }

    internal var isLight: Bool { ModelProfileCache.value(self, "isLight") { () -> Bool in
        let p = parameters
        return lowerName.range(of: #"(^|[-/:._])(lite|mini|nano|small|tiny|instant|haiku)([-/:._]|$)"#, options: .regularExpression) != nil
            || (p > 0 && p <= 12)
    } }
    internal var isLarge: Bool { ModelProfileCache.value(self, "isLarge") { () -> Bool in
        lowerName.range(of: #"(^|[-/:. ])(pro|ultra|large|max|opus|sonnet)([-.: ]|$)|claude[\w.-]*sonnet|gpt-5(?![\w.-]*(mini|nano))|grok-[4-9](?![\w.-]*(mini|fast))"#, options: .regularExpression) != nil || parameters >= 65
    } }
    internal var isGemini: Bool { providerId == "gemini" && !id.lowercased().contains("gemma") }
    internal var isCoder: Bool { ModelProfileCache.value(self, "isCoder") { lowerName.range(of: "coder|codestral|devstral", options: .regularExpression) != nil } }
    /// Good at code without being a code specialist.
    internal var codes: Double { ModelProfileCache.value(self, "codes") { () -> Double in
        if isCoder { return 1 }
        if lowerName.range(of: #"claude[\w.-]*(sonnet|opus)|gpt-5(?![\w.-]*(mini|nano))|gemini-[3-9][\d.]*-pro|kimi-k2|grok-[4-9](?![\w.-]*(mini|fast))"#, options: .regularExpression) != nil { return 1 }
        return lowerName.range(of: #"kimi-k2|glm-(4\.[5-9]|[5-9])|gpt-oss|gpt-(4\.[1-9]|[5-9])|claude[\w.-]*(sonnet|opus)|deepseek[\w.-]*(v3|v4|chat)|gemini-([3-9][\d.]*|2\.5)-pro|gemini[\w.-]*(helium|hydrogen|neon|carbon)|qwen-?3|grok-[4-9]|o[3-9]"#, options: .regularExpression) != nil ? 0.6 : 0.15
    } }
    /// Strong outside English (Arabic especially).
    internal var languages: Double { ModelProfileCache.value(self, "languages") { () -> Double in
        if isGemini || providerId == "anthropic" || providerId == "openai" { return 1 }
        return lowerName.range(of: "qwen|gemma|command|mistral|llama-4|glm|deepseek|kimi|grok", options: .regularExpression) != nil ? 0.65 : 0.35
    } }

    /// Family (name without version or size) and version, so Auto can prefer the newest of a family.
    internal var family: String { ModelProfileCache.value(self, "family") { () -> String in
        var name = id.lowercased().replacingOccurrences(of: ":free", with: "")
        name = name.replacingOccurrences(of: #"[-@](\d{8}|\d{4}-\d{2}-\d{2})$"#, with: "", options: .regularExpression)
        name = name.replacingOccurrences(of: #"(a)?\d+(\.\d+)?b\b"#, with: "", options: .regularExpression)
        name = name.replacingOccurrences(of: #"\d+([.-]\d+)*"#, with: "", options: .regularExpression)
        name = name.replacingOccurrences(of: #"\b(latest|preview|exp|instruct|it|versatile)\b"#, with: "", options: .regularExpression)
        name = name.replacingOccurrences(of: #"[._-]+"#, with: "-", options: .regularExpression)
        return providerId + ":" + name.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    } }
    internal var version: Double { ModelProfileCache.value(self, "version") { () -> Double in
        let name = id.lowercased()
        if name.contains("latest") { return 0 }
        let clean = (name.split(separator: "/").last.map(String.init) ?? name)
            .replacingOccurrences(of: #"(a)?\d+(\.\d+)?b\b"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"[-@](\d{8}|\d{4}-\d{2}-\d{2})$"#, with: "", options: .regularExpression)
        guard let range = clean.range(of: #"\d+([.-]\d{1,3})?([.-]\d{1,3})?"#, options: .regularExpression) else { return 0 }
        let parts = clean[range].split(whereSeparator: { $0 == "." || $0 == "-" }).compactMap { Double($0) }
        let major: Double = parts.first ?? 0
        let minor: Double = parts.count > 1 ? parts[1] : 0
        let patch: Double = parts.count > 2 ? parts[2] : 0
        return major * 1_000_000 + minor * 1_000 + patch
    } }
    internal var isPreview: Bool { preview ?? ModelProfileCache.value(self, "isPreview") { id.lowercased().range(of: #"preview|(^|[-.])exp([-.]|$)"#, options: .regularExpression) != nil } }
}


/// Working out a model's profile runs a few dozen text patterns; Auto asks for it for every model on every message
/// (104 ms for 200 models on an iPhone 13 Pro). Each answer is kept, keyed by everything it depends on.
final class ModelProfileCache: @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var values: [String: Any] = [:]

    static func value<T>(_ model: AIModel, _ name: String, _ compute: () -> T) -> T {
        let key = "\(model.providerId)|\(model.id)|\(model.name)|\(model.vision.map(String.init) ?? "-")|\(model.thinking.map(String.init) ?? "-")#\(name)"
        if let hit = lock.withLock({ values[key] }) as? T { return hit }
        let value = compute()
        lock.withLock {
            if values.count > 50_000 { values.removeAll() }
            values[key] = value
        }
        return value
    }
}