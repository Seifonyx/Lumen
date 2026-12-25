import Foundation

/// What a message asks for, read from its text and attachments (a Swift port of the web's `analyze`).
public struct RouteTask: Equatable, Sendable {
    public var image = false
    public var code = false
    public var reasoning = false
    public var writing = false
    public var arabic = false
    public var long = false
    public var quick = false
    /// "quickly", "briefly": the person asked for speed.
    public var speed = false
    /// "in depth", "carefully", "best": the person asked for the strongest answer.
    public var quality = false
    /// Needs the present: news, prices, scores, anything "latest". Gemini searches Google for it.
    public var search = false
}

/// How long a reply may take to start, by the kind of message: a greeting should start at once, a proof may think.
public enum ReplyPace: Sendable, Equatable { case quick, normal, heavy }

/// Auto's choice for one message: the model, the next ones to try if it fails or is slow, and why it was picked.
public struct RoutePlan: Equatable, Sendable {
    public let model: AIModel
    public let fallbacks: [AIModel]
    public let reason: String
    public let pace: ReplyPace
}

/// "Auto" picks the best of the user's connected models for each message, as on the web, and adds what this iPhone
/// has measured: how quickly each model starts answering and how reliably it answers. It reads the task, scores
/// every model that can handle it, keeps the scarce large models for heavy work, puts models that just failed at the
/// back, and alternates providers among the backups so one outage or limit can't take out the next attempts too.
/// Deterministic: the same message, models and health give the same plan.
public enum AutoRouter {
    public static func analyze(text: String, hasImage: Bool, conversationCharacters: Int) -> RouteTask {
        let lower = text.lowercased()
        // Words match from the start of a word ("api" must not match "capital"), so stems such as "summar"
        // still cover "summary" and "summarise". Each list is one pattern, built once: building one per word
        // for every message showed up as a stutter while the keyboard opened.
        func has(_ words: [String]) -> Bool {
            let pattern = WordPatterns.pattern(for: words)
            return pattern.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)) != nil
        }
        var task = RouteTask()
        task.image = hasImage
        task.code = text.contains("```") || has(["code", "function", "bug", "error", "stack trace", "compile", "swift", "python",
                                                  "javascript", "typescript", "sql", "regex", "api", "refactor", "class ", "html", "css",
                                                  "kotlin", "rust", "golang", "java ", "c++", "script", "debug", "algorithm", "كود", "برمج"])
        task.reasoning = has(["step by step", "prove", "proof", "solve", "calculate", "math", "equation", "derive", "logic",
                              "plan ", "strategy", "analy", "compare", "why does", "why is", "puzzle", "riddle", "probability",
                              "اشرح لماذا", "حل ", "احسب", "قارن"])
        task.writing = has(["write", "rewrite", "essay", "email", "letter", "story", "poem", "translate", "summar", "edit my",
                            "proofread", "paraphrase", "اكتب", "ترجم", "لخص"]) || (!task.code && text.count > 600)
        task.arabic = text.unicodeScalars.contains { (0x0600...0x06FF).contains($0.value) || (0x0750...0x077F).contains($0.value) }
        task.long = conversationCharacters > 120_000
        task.speed = has(["quick", "quickly", "briefly", "short answer", "one word", "tl;dr", "fast", "بسرعة", "باختصار"])
        task.quality = has(["in depth", "in-depth", "carefully", "thorough", "detailed", "best possible", "really think", "بالتفصيل"])
        task.search = WebIntent.needsSearch(text)
        task.quick = !task.search && !task.image && !task.code && !task.reasoning && !task.writing && !task.long && !task.quality && text.count < 280
        return task
    }

    private final class WordPatterns: @unchecked Sendable {
        private static let lock = NSLock()
        nonisolated(unsafe) private static var built: [[String]: NSRegularExpression] = [:]
        static func pattern(for words: [String]) -> NSRegularExpression {
            if let hit = lock.withLock({ built[words] }) { return hit }
            let alternatives = words.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
            let regex = try! NSRegularExpression(pattern: #"(^|[^\p{L}\p{N}])(?:"# + alternatives + ")")
            lock.withLock { built[words] = regex }
            return regex
        }
    }

    /// Scores and the reasons behind them use these, worked out once per model.
    struct Traits {
        let strength: Double, light: Bool, large: Bool, gemini: Bool, gemma: Bool, coder: Bool, codes: Double
        let thinks: Bool, slowStart: Bool, languages: Double, vision: Bool, context: Int?, preview: Bool
        init(_ model: AIModel) {
            strength = model.strength
            light = model.isLight
            large = model.isLarge
            gemini = model.isGemini
            gemma = model.id.lowercased().contains("gemma")
            coder = model.isCoder
            codes = model.codes
            thinks = model.thinks
            slowStart = model.reasonsBeforeAnswering
            languages = model.languages
            vision = model.supportsImages
            context = model.contextWindow
            preview = model.isPreview
        }
        var power: Int { large ? 3 : light ? 1 : 2 }
    }

    static func score(_ model: AIModel, _ t: Traits, task: RouteTask, index: Int, total: Int, previous: Bool, newest: Bool,
                      health: ModelHealthSnapshot) -> Double {
        var s = total > 0 ? Double(total - index) / Double(total) * 0.3 : 0 // a bounded, stable tie-breaker
        let heavy = task.code || task.reasoning || task.long
        s += t.power == 1 ? 1 : 2
        // Big models have the smallest free limits, so they only get an edge on heavy work.
        if t.power == 3 { s += heavy || task.quality ? 1.5 : -1 }
        if heavy || task.writing || task.quality { s += (t.strength / 10 - 0.6) * (heavy ? 10 : 5) }
        if t.preview { s -= 0.5 }
        if task.image { s += t.vision ? 4 : -50 }
        if task.code { s += (t.coder ? 0.8 : 0) + t.codes * 1.5 + (t.gemini ? 0.5 : 0) }
        if task.reasoning { s += t.thinks ? 3 : 0 }
        if task.search { s += t.gemini ? 4 : 0 }
        if task.arabic { s += t.languages * 2 }
        if task.long { s += (t.context ?? 0) >= 500_000 ? 3 : (t.context ?? 0) >= 200_000 ? 1 : 0 }
        if task.writing { s += (t.power >= 2 ? 1 : 0) + t.languages * (task.arabic ? 1.5 : 0.5) }
        if task.writing && !task.code && t.coder { s -= 2 }
        if task.quick {
            // Save the scarce large models for when they matter; a generalist suits everyday questions.
            s += t.power == 1 ? 2 : t.power == 2 ? 1.5 : -1
            if t.coder { s -= 2 }
            // Google's stronger free models allow few messages a day: small talk goes to the ones with many.
            if t.gemini && !t.light { s -= 1.5 }
            if t.slowStart && !t.gemini { s -= 3 }
        }
        if task.quality { s += t.strength / 10 * 6 - (t.light ? 2 : 0) }
        // Speed: how soon this model starts answering here, measured on this iPhone when it can be, else what's
        // typical for its provider. It matters most for small talk and least for heavy work.
        var wait = health.expectedFirstToken(model)
        if t.slowStart && !task.reasoning { wait += 4 }
        if task.quick || task.speed { s += min(2, max(-3, (2 - wait) * 1.2)) }
        else if heavy { s += min(0.3, max(-0.75, (5 - wait) / 4)) }
        else { s += min(0.75, max(-1.5, (3 - wait) / 2)) }
        // A proven track record here: models that keep failing sink, reliable ones rise.
        if let rel = health.reliability[model.key] { s += min(2, max(-5, (rel - 0.75) * 8)) }
        if newest { s += 1 }
        // Continuity among close matches; every request still carries the whole conversation.
        if previous && (health.reliability[model.key] ?? 1) >= 0.5 { s += 1 }
        return s
    }

    /// The plan for one message, or nil when no connected model can handle it (for example a photo and no model
    /// that reads images). `recentText` is the previous question, so "do it" or "and in Python?" keep its task.
    public static func plan(text: String, hasImage: Bool, conversationCharacters: Int, models: [AIModel],
                            previousModelID: String? = nil, recentText: String? = nil,
                            health: ModelHealthSnapshot = .empty, webSearch: Bool = false, now: Date = Date()) -> RoutePlan? {
        var task = analyze(text: text, hasImage: hasImage, conversationCharacters: conversationCharacters)
        if text.count < 60, let recentText, !task.code, !task.reasoning, !task.writing {
            let earlier = analyze(text: recentText, hasImage: false, conversationCharacters: 0)
            if earlier.code || earlier.reasoning || earlier.writing {
                task.code = earlier.code; task.reasoning = earlier.reasoning; task.writing = earlier.writing; task.quick = false
            }
        }
        // With web search for every model, a question about the present is an ordinary question.
        if webSearch { task.search = false }
        // Rough tokens in the conversation: a model whose window it would overflow can't take it.
        let tokens = conversationCharacters / 3 + text.count / 3 + 1_500
        var seen = Set<String>()
        let unique = models.filter { $0.allowedInAuto && seen.insert($0.key).inserted }
        let candidates = unique.map { ($0, Traits($0)) }.filter { model, traits in
            (!task.image || traits.vision) && (traits.context.map { tokens <= Int(Double($0) * 0.85) } ?? true) && (conversationCharacters < 20_000 || model.contextWindow == nil && model.providerId != "groq" || conversationCharacters <= model.textBudget)
        }
        guard !candidates.isEmpty else { return nil }
        var newest: [String: Double] = [:], versions: [String: Int] = [:]
        for (model, _) in candidates where model.version > 0 {
            newest[model.family] = max(newest[model.family] ?? 0, model.version)
            versions[model.family, default: 0] += 1
        }
        var scored = candidates.enumerated().map { offset, item in
            let (model, traits) = item
            let isNewest = model.version > 0 && model.version == newest[model.family] && (versions[model.family] ?? 0) > 1
            return (model: model, traits: traits, score: score(model, traits, task: task, index: offset, total: candidates.count,
                                                               previous: model.id == previousModelID, newest: isNewest, health: health))
        }
        scored.sort { $0.score != $1.score ? $0.score > $1.score : $0.model.key < $1.model.key }
        // Backups alternate providers when close in score, so one provider's outage or limit doesn't take out the
        // next attempts too.
        var ranked: [(model: AIModel, traits: Traits, score: Double)] = []
        var rest = scored
        while !rest.isEmpty {
            var pick = 0
            if let last = ranked.last?.model.source, rest[0].model.source == last {
                for at in rest.indices.dropFirst() where rest[at].score >= rest[0].score - 2.5 {
                    if rest[at].model.source != last { pick = at; break }
                }
            }
            ranked.append(rest.remove(at: pick))
        }
        // Models that just failed, and providers that refused a key or hit a limit, go last: a final resort.
        let ready = ranked.filter { !health.isCooling($0.model, at: now) }
        let cooling = ranked.filter { health.isCooling($0.model, at: now) }
        let ordered = ready + cooling
        let chosen = ordered[0]
        let t = chosen.traits
        let reason: String
        if task.image { reason = "reads images" }
        else if task.search && t.gemini { reason = "needs fresh facts" }
        else if task.long && (t.context ?? 0) >= 200_000 { reason = "handles long conversations" }
        else if task.code && (t.codes >= 0.6 || t.gemini) { reason = "good at code" }
        else if task.reasoning && t.thinks { reason = "thinks step by step" }
        else if task.arabic && t.languages >= 0.65 { reason = "strong in Arabic" }
        else if task.quality && t.strength >= 8 { reason = "one of your strongest models" }
        else if task.writing && t.power >= 2 { reason = "strong writer" }
        else if task.quick || task.speed {
            let wait = health.measured(chosen.model)
            reason = wait.map { $0 < 1.5 ? "starts answering in about \(String(format: "%.1f", $0)) s" : "fast for quick replies" } ?? "fast for quick replies"
        }
        else { reason = "best match among your models" }
        let pace: ReplyPace = task.quick || task.speed ? .quick : (task.code || task.reasoning || task.long || task.quality) ? .heavy : .normal
        return RoutePlan(model: chosen.model, fallbacks: ordered.dropFirst().prefix(7).map(\.model),
                         reason: cooling.contains(where: { $0.model == chosen.model }) && ready.isEmpty ? "the only choice available right now" : reason,
                         pace: pace)
    }
}
