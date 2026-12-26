import Foundation

/// A web page or drawing a reply wrote, to be shown rather than read: a whole HTML page or an SVG, from a code block or
/// a file. Bits of HTML stay code.
public struct WebDraft: Equatable, Sendable, Identifiable {
    public enum Kind: String, Sendable { case page, drawing }
    public let kind: Kind
    public let title: String
    public let source: String
    public var id: String { title + "|" + source }

    /// `closed` is false while the block is still being written: it counts as soon as it starts like a page.
    public init?(language: String?, code: String, closed: Bool = true) {
        if let file = GeneratedFile(info: language, content: code) { self.init(file: file); return }
        let language = language?.lowercased().split(whereSeparator: \.isWhitespace).first.map(String.init)
        guard language == nil || ["html", "htm", "svg", "xml"].contains(language!) else { return nil }
        self.init(source: code, name: nil, closed: closed)
    }

    init?(file: GeneratedFile) {
        guard ["html", "htm", "svg"].contains(file.ext) else { return nil }
        self.init(source: file.content, name: (file.name as NSString).deletingPathExtension, whole: true)
    }

    private init?(source: String, name: String?, whole: Bool = false, closed: Bool = true) {
        let text = source.trimmingCharacters(in: .whitespacesAndNewlines), lower = text.lowercased()
        guard !text.isEmpty else { return nil }
        if lower.hasPrefix("<svg") || (lower.hasPrefix("<?xml") && lower.contains("<svg")), !closed || lower.hasSuffix("</svg>") { kind = .drawing }
        else if whole || ["<!doctype html", "<html", "<body", "<style", "<script"].contains(where: lower.contains), lower.contains("<") { kind = .page }
        else { return nil }
        self.source = text
        title = name ?? Self.titleTag(text) ?? (kind == .page ? "Web page" : "Drawing")
    }

    private static func titleTag(_ html: String) -> String? {
        guard let match = html.range(of: #"(?is)<title[^>]*>[^<]{1,200}"#, options: .regularExpression) else { return nil }
        let found = html[match]
        guard let open = found.firstIndex(of: ">") else { return nil }
        var title = found[found.index(after: open)...].split(whereSeparator: \.isWhitespace).joined(separator: " ")
        for (code, sign) in [("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'")] { title = title.replacingOccurrences(of: code, with: sign) }
        return title.isEmpty ? nil : String(title.prefix(80))
    }

    public var fileName: String {
        let safe = title.replacingOccurrences(of: #"[/\\:*?"<>|]"#, with: "-", options: .regularExpression)
        return safe + (kind == .page ? ".html" : ".svg")
    }

    /// Needs something from the internet to look right (a style sheet, a script, a picture). Its picture in the chat is
    /// made without any connection, so nothing in a reply can reach a site by being shown; such a page waits for a tap.
    public var needsNetwork: Bool {
        source.range(of: #"(?is)<(?:script|link|img|iframe|video|audio|source|image)\b[^>]*?(?:src|href)\s*=\s*["']?\s*(?:https?:)?//"#, options: .regularExpression) != nil
            || source.range(of: #"(?i)(?:@import\s+(?:url\()?|url\(|from\s+|import\s*\(?)\s*["']?(?:https?:)?//"#, options: .regularExpression) != nil
    }

    /// The whole document to load, fitted to a phone's width.
    public var document: String {
        let viewport = #"<meta name="viewport" content="width=device-width, initial-scale=1">"#
        if kind == .drawing {
            let svg = source.replacingOccurrences(of: #"(?s)^<\?xml.*?\?>\s*"#, with: "", options: .regularExpression)
            return "<!doctype html><html><head><meta charset=\"utf-8\">\(viewport)<style>html,body{margin:0;height:100%;background:#fff}body{display:grid;place-items:center}svg{max-width:100%;max-height:100%}</style></head><body>\(svg)</body></html>"
        }
        if source.range(of: #"(?i)<meta[^>]+name\s*=\s*["']?viewport"#, options: .regularExpression) != nil { return source }
        for tag in [#"(?i)<head[^>]*>"#, #"(?i)<html[^>]*>"#] {
            if let match = source.range(of: tag, options: .regularExpression) { return source.replacingCharacters(in: match, with: source[match] + viewport) }
        }
        return "<!doctype html><html><head><meta charset=\"utf-8\">\(viewport)</head><body>\(source)</body></html>"
    }
}

/// A Mermaid diagram a reply wrote, made ready to draw in Lumen's own colours.
public enum DiagramSource {
    public static func isDiagram(language: String?, code: String) -> Bool {
        if let language = language?.lowercased() { return language == "mermaid" || language == "mmd" }
        return code.range(of: #"^\s*(?:(?:flowchart|graph)[ \t]+(?:TB|TD|BT|LR|RL)\b|(?:sequenceDiagram|classDiagram|stateDiagram(?:-v2)?|erDiagram)[ \t]*\n)"#,
                          options: .regularExpression) != nil
    }

    private static func isFlow(_ text: String) -> Bool { text.range(of: #"(?m)^\s*(?:flowchart|graph)\b"#, options: .regularExpression) != nil }

    /// Without the model's own colours, which would be unreadable in Light or Dark.
    public static func clean(_ code: String) -> String {
        var text = code.replacingOccurrences(of: #"(?s)%%\{.*?\}%%"#, with: "", options: .regularExpression)
        if isFlow(text) {
            text = text.replacingOccurrences(of: #"(?m)^\s*(?:style|classDef|class|linkStyle)\s.*$"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #":::[\w-]+"#, with: "", options: .regularExpression)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The slips models make most: a label holding brackets or punctuation without quotes around it.
    public static func repaired(_ code: String) -> String {
        let text = clean(code)
        guard isFlow(text) else { return text }
        let special = #"[(){}<>:;,&#|'/@]"#
        return text
            .replacingOccurrences(of: #"(\w)\[(?![\[(/\\"])([^\[\]"\n]*"# + special + #"[^\[\]"\n]*)\]"#, with: "$1[\"$2\"]", options: .regularExpression)
            .replacingOccurrences(of: #"(\w)\{(?![{"])([^{}"\n]*"# + special + #"[^{}"\n]*)\}"#, with: "$1{\"$2\"}", options: .regularExpression)
            .replacingOccurrences(of: #"\|(?!")([^|"\n]*[(){}\[\]<>][^|"\n]*)\|"#, with: "|\"$1\"|", options: .regularExpression)
    }

    /// What the diagram says, for VoiceOver.
    public static func words(_ code: String) -> String {
        var labels: [String] = []
        for match in clean(code).matches(of: /[\[({|]"?([^\[\](){}|"\n]{2,80})"?[\])}|]/) {
            let label = String(match.output.1).trimmingCharacters(in: .whitespaces)
            if !label.isEmpty, !labels.contains(label) { labels.append(label) }
        }
        return labels.prefix(20).joined(separator: ", ")
    }
}
