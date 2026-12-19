import Foundation

/// Names short enough for the message box's model chip: the model's own name without the parts that only tell
/// versions apart in a catalogue (an owner prefix, "Instruct", "IT", "Preview", a release date, notes in brackets).
/// The full name stays everywhere else, and is what VoiceOver reads.
public enum ModelNames {
    private static let dropped: Set<String> = [
        "instruct", "it", "chat", "preview", "latest", "exp", "experimental", "versatile", "hf", "fp8", "fp16", "bf16", "gguf",
    ]

    public static func short(_ name: String) -> String {
        var text = name
        // "meta-llama/Llama 4 Scout" → "Llama 4 Scout".
        if let slash = text.lastIndex(of: "/") { text = String(text[text.index(after: slash)...]) }
        // Notes in brackets: "Claude Sonnet (latest)".
        text = text.replacingOccurrences(of: #"\s*[\(\[][^\)\]]*[\)\]]"#, with: "", options: .regularExpression)
        text = text.trimmingCharacters(in: .whitespaces)
        while let cut = trailingCut(text) { text = String(text[..<cut]).trimmingCharacters(in: CharacterSet(charactersIn: " -_:")) }
        return text.isEmpty ? name : text
    }

    /// Where the last word starts, when that word (or a trailing date) is one to drop.
    private static func trailingCut(_ text: String) -> String.Index? {
        // A release date at the end: -2024-08-06, -05-20.
        for pattern in [#"[-_ ]\d{4}[-_]\d{2}[-_]\d{2}$"#, #"[-_ ]\d{2}[-_]\d{2}$"#] {
            if let range = text.range(of: pattern, options: .regularExpression), text[..<range.lowerBound].contains(where: \.isLetter) {
                return range.lowerBound
            }
        }
        let separators = CharacterSet(charactersIn: " -_:")
        guard let range = text.rangeOfCharacter(from: separators, options: .backwards) else { return nil }
        let last = text[range.upperBound...].lowercased()
        if dropped.contains(last) { return range.lowerBound }
        // 20250514, 0414: a date, unless the number is all the name has.
        if last.range(of: #"^\d{4}(\d{2}(\d{2})?)?$"#, options: .regularExpression) != nil,
           text[..<range.lowerBound].contains(where: \.isLetter) {
            return range.lowerBound
        }
        return nil
    }
}
