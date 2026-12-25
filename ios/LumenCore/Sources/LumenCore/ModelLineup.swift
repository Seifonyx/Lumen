import Foundation

/// Which of a provider's listed models are worth showing. Model lists keep every dated snapshot, moving alias and
/// generation a provider still answers for, so a plain list is long and mostly outdated. This keeps one entry per
/// model and only the current generations:
/// - a dated or preview snapshot goes when its stable name is listed too ("gpt-4o-2024-08-06" beside "gpt-4o");
/// - a model goes when the same line is listed a whole generation newer ("gemini-2.0-flash" beside "gemini-3-flash");
/// - a few long-retired families that some providers still list are dropped outright.
public enum ModelLineup {
    /// Only models that hold a conversation: safety classifiers, embeddings and speech models answer a chat
    /// request with an error (Groq's prompt guard, a 400), so they never reach the list or Auto, even from an
    /// older saved list.
    public static func chats(_ model: AIModel) -> Bool {
        model.id.range(of: #"guard|safeguard|shield|moderation|content-safety|embed|rerank|whisper|tts|transcribe|speech|playai|orpheus|-audio|realtime|classifier|reward"#,
                       options: [.regularExpression, .caseInsensitive]) == nil
    }

    public static func current(_ models: [AIModel]) -> [AIModel] {
        let listed = models.filter { !retired($0) && chats($0) }
        // One entry per model: the shortest ID among a stable name and its snapshots and aliases.
        var best: [String: AIModel] = [:]
        for model in listed {
            let key = model.providerId + "|" + base(model.id)
            if let kept = best[key], !better(model, than: kept) { continue }
            best[key] = model
        }
        let unique = listed.filter { best[$0.providerId + "|" + base($0.id)] == $0 }
        // Whole-generation upgrades of the same line, within a provider.
        var newest: [String: Double] = [:]
        var newestFamily: [String: Double] = [:]
        for model in unique {
            guard let line = line(model.id) else { continue }
            newest[model.providerId + "|" + line.family + "|" + line.rest] = max(newest[model.providerId + "|" + line.family + "|" + line.rest] ?? 0, line.version)
            newestFamily[model.providerId + "|" + line.family] = max(newestFamily[model.providerId + "|" + line.family] ?? 0, line.version)
        }
        return unique.filter { model in
            guard let line = line(model.id) else { return true }
            if let top = newest[model.providerId + "|" + line.family + "|" + line.rest], top >= line.version + 1 { return false }
            // Fast-moving families drop a generation two behind the newest, whatever its size.
            if fastMoving.contains(line.family), let top = newestFamily[model.providerId + "|" + line.family], top >= line.version + 2 { return false }
            return true
        }
    }

    /// Whether a model costs nothing with a free key: the provider's free plan covers it, or the model is one of
    /// its free models. Only these are raced as backups, so a backup started early never costs money.
    public static func isFree(_ model: AIModel) -> Bool {
        let id = model.id.lowercased()
        switch model.provider {
        // Only its free models are listed; one added by ID costs money unless it says otherwise.
        case .openrouter: return model.addedByHand != true || id.hasSuffix(":free")
        case .custom: return true // your own server
        case .groq, .sambanova, .cloudflare: return true
        // Google's free plan covers its everyday models; the largest ones need billing (checked 2026-12-25).
        case .gemini: return id.range(of: "pro|carbon|neon|argon", options: .regularExpression) == nil
        case .zai: return id.contains("flash")
        default: return false
        }
    }

    /// "gpt-4o-2024-08-06", "gemini-2.5-flash-preview-09-2025" and "gemini-flash-latest" → their stable names.
    static func base(_ id: String) -> String {
        var name = id.lowercased().replacingOccurrences(of: ":free", with: "")
        let patterns = [#"[-_@](\d{8}|\d{4}[-_]\d{2}[-_]\d{2})$"#, #"[-_](\d{2}[-_]\d{4}|\d{2}[-_]\d{2})$"#,
                        #"[-_](latest|preview|exp|experimental)$"#, #"[-_]\d{3}$"#,
                        // Mistral's year-month releases: "mistral-small-2506".
                        #"[-_]2[3-9](0[1-9]|1[0-2])$"#]
        for _ in 0..<4 {
            var changed = false
            for pattern in patterns {
                let next = name.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
                if next != name, next.contains(where: \.isLetter) { name = next; changed = true }
            }
            if !changed { break }
        }
        return name
    }

    private static func better(_ model: AIModel, than kept: AIModel) -> Bool {
        let stable = { (m: AIModel) in m.id.lowercased() == base(m.id) }
        if stable(model) != stable(kept) { return stable(model) }
        // A moving alias never retires; a dated snapshot does.
        let alias = { (m: AIModel) in m.id.lowercased().hasSuffix("latest") }
        if alias(model) != alias(kept) { return alias(model) }
        if model.id.count != kept.id.count { return model.id.count < kept.id.count }
        if (model.created ?? 0) != (kept.created ?? 0) { return (model.created ?? 0) > (kept.created ?? 0) }
        return model.id > kept.id // the later date
    }

    private static let fastMoving: Set<String> = ["gemini", "gemma", "llama", "gpt", "qwen", "phi", "claude"]

    /// "gemini-2.5-flash" → family "gemini", version 2.5, rest "flash". Nil when the ID has no version number.
    static func line(_ id: String) -> (family: String, version: Double, rest: String)? {
        let name = base(id.split(separator: "/").last.map(String.init) ?? id)
        let regex = try! NSRegularExpression(pattern: #"^([a-z]+(?:-[a-z]+)*)[-_ ]?(\d+(?:\.\d+)?)(.*)$"#)
        guard let match = regex.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)),
              let family = Range(match.range(at: 1), in: name), let version = Range(match.range(at: 2), in: name),
              let rest = Range(match.range(at: 3), in: name), let value = Double(name[version]) else { return nil }
        // "4o", "3n": a letter glued to the number is part of the line, not the version. "120b" is a size.
        let tail = String(name[rest])
        if tail.range(of: #"^[bmk]([^a-z]|$)"#, options: .regularExpression) != nil { return nil }
        return (String(name[family]), value, tail.trimmingCharacters(in: CharacterSet(charactersIn: "-_ ")))
    }

    /// Families every provider has replaced, still listed by some.
    private static func retired(_ model: AIModel) -> Bool {
        let id = model.id.lowercased()
        let pattern = #"(^|[/@-])(llama-?2|codellama|tinyllama|openchat|zephyr|phi-2|qwen1\.5|gemma-7b|gemma-2b|starling|neural-chat|una-cybertron|deepseek-math|sqlcoder|discolm|openhermes|falcon|hermes-2-pro|llamaguard|llama-guard|mistral-7b-instruct-v0\.[12]|deepseek-coder-6\.7b|learnlm|gemini-1\.|gemini-2\.0|gemma-2-|gemma-1|claude-2|claude-instant|claude-3-(opus|sonnet|haiku)|claude-3-5|gpt-3\.5|gpt-4-|gpt-4$|llama-?3-(8|70)b|llama3-|mixtral-8x7b|gemini-pro$|gemini-pro-vision|text-bison|chat-bison)"#
        return id.range(of: pattern, options: .regularExpression) != nil || id.hasSuffix("-awq") && model.providerId == "cloudflare"
    }
}

public extension AIModel {
    /// Costs nothing with a free key (see `ModelLineup.isFree`).
    var isFree: Bool { ModelLineup.isFree(self) }
}
