import Foundation

/// A limit a provider reported, and when it lifts. Free plans allow a set number of messages a day, so a model that
/// has used them up is skipped until then instead of being asked again on every message.
public struct UsageLimit: Sendable, Equatable {
    public var until: Date
    public var daily: Bool
    /// The allowance is shared by every free model of the provider (OpenRouter), not just this one.
    public var wholeProvider: Bool

    public init(until: Date, daily: Bool, wholeProvider: Bool = false) {
        self.until = until; self.daily = daily; self.wholeProvider = wholeProvider
    }

    /// Reads a 429's body and headers. Nil when it doesn't say how long, and the short default pause applies.
    static func read(_ provider: AIProviderID, body: Any?, header: (String) -> String? = { _ in nil }, now: Date = Date()) -> UsageLimit? {
        let root = (body as? [Any])?.first ?? body
        let error = ((root as? [String: Any])?["error"] as? [String: Any]) ?? (root as? [String: Any]) ?? [:]
        let details = error["details"] as? [[String: Any]] ?? []
        let quotas = details.flatMap { $0["violations"] as? [[String: Any]] ?? [] }.compactMap { $0["quotaId"] as? String }
        let message = ([error["message"] as? String ?? ""] + quotas).joined(separator: " ")
        func says(_ pattern: String) -> Bool { message.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
        let daily = says(#"per.?day|daily|\bRPD\b|\bTPD\b"#)
        let shared = provider == .openrouter && says(#"free.?models?"#)

        // OpenRouter gives the moment itself, in its error's metadata.
        let echoed = (error["metadata"] as? [String: Any])?["headers"] as? [String: Any] ?? [:]
        if let value = echoed["X-RateLimit-Reset"] ?? echoed["x-ratelimit-reset"], let reset = Double("\(value)"), reset > 0 {
            let at = Date(timeIntervalSince1970: reset > 1e12 ? reset / 1000 : reset)
            if at > now, at < now.addingTimeInterval(48 * 3600) { return UsageLimit(until: at, daily: daily, wholeProvider: shared) }
        }
        // Google's retry delay says nothing about a daily limit, which lifts at midnight Pacific time.
        if daily && provider == .gemini { return UsageLimit(until: nextMidnight("America/Los_Angeles", after: now), daily: true) }
        let delay = details.compactMap { $0["retryDelay"] as? String }.compactMap(seconds).first
            ?? header("retry-after").flatMap(Double.init) ?? wait(in: message)
        if let delay, delay > 0 {
            return UsageLimit(until: now.addingTimeInterval(min(delay, 24 * 3600)), daily: daily, wholeProvider: shared)
        }
        return daily ? UsageLimit(until: nextMidnight("UTC", after: now), daily: true, wholeProvider: shared) : nil
    }

    static func nextMidnight(_ zone: String, after now: Date) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone) ?? TimeZone(secondsFromGMT: 0)!
        return calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now.addingTimeInterval(24 * 3600)
    }

    /// "try again in 1h2m3.5s", "7m12s" or "850ms", as Groq writes it.
    private static func wait(in message: String) -> Double? {
        guard let found = message.range(of: #"in ((\d+(\.\d+)?)(h|ms|m|s))+"#, options: .regularExpression) else { return nil }
        return seconds(String(message[found].dropFirst(3)))
    }

    private static func seconds(_ text: String) -> Double? {
        let units = ["h": 3600.0, "m": 60, "s": 1, "ms": 0.001]
        var total = 0.0, number = "", unit = "", any = false
        func add() { if let value = Double(number), let scale = units[unit] { total += value * scale; any = true } }
        for character in text {
            if character.isNumber || character == "." {
                if !unit.isEmpty { add(); number = ""; unit = "" }
                number.append(character)
            } else { unit.append(character) }
        }
        add()
        return any ? total : nil
    }

    /// "10:00" today, or "tomorrow, 10:00".
    public func when(now: Date = Date(), calendar: Calendar = .current) -> String {
        let time = DateFormatter()
        time.calendar = calendar
        time.timeZone = calendar.timeZone
        time.locale = calendar.locale ?? .current
        time.dateStyle = .none
        time.timeStyle = .short
        return (calendar.isDate(until, inSameDayAs: now) ? "" : "tomorrow, ") + time.string(from: until)
    }

    func message(_ provider: String, now: Date = Date()) -> String {
        let left = until.timeIntervalSince(now)
        if left < 120 { return "\(provider) is at its limit for a moment. Try again in \(max(1, Int(left.rounded(.up)))) s." }
        return daily ? "This model's free messages on \(provider) are used up until \(when(now: now)). Choose another model."
            : "\(provider)'s limit for this model was reached. It's back at \(when(now: now))."
    }
}
