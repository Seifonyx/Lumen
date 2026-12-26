import Foundation

/// One block of a reply, as the chat shows it: AI replies are Markdown, and reading them (code, tables, lists) is
/// Lumen's main job. Inline formatting (bold, italics, inline code, links) stays in each block's text and is
/// rendered by the view. The parser is line-based and forgiving, so a reply that is still streaming (an unclosed
/// code fence, half a table) always produces something sensible to show.
public enum MarkdownBlock: Equatable, Sendable {
    case heading(level: Int, text: String)
    case paragraph(String)
    case list(ordered: Bool, items: [MarkdownListItem])
    case quote(String)
    case code(language: String?, code: String, closed: Bool)
    case table(header: [String], rows: [[String]])
    case rule
    /// A formula on its own, as LaTeX. Not closed while it is still being written.
    case math(String, closed: Bool)
}

public struct MarkdownListItem: Equatable, Sendable {
    /// "•" for an unordered item, "3." for an ordered one.
    public let marker: String
    public var text: String
    /// Nesting depth, from the item's indentation (two spaces or a tab per level).
    public let depth: Int

    public init(marker: String, text: String, depth: Int) {
        self.marker = marker
        self.text = text
        self.depth = depth
    }
}

public enum MarkdownBlocks {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var parsed: [String: [MarkdownBlock]] = [:]

    /// Parsed once per text: a chat redraws every message for each word of a reply being written, and parsing
    /// them all again each time made long chats stutter.
    public static func parse(_ source: String) -> [MarkdownBlock] {
        if let hit = lock.withLock({ parsed[source] }) { return hit }
        let blocks = parseUncached(source)
        lock.withLock {
            if parsed.count > 400 { parsed.removeAll() }
            parsed[source] = blocks
        }
        return blocks
    }

    static func parseUncached(_ source: String) -> [MarkdownBlock] {
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        var quote: [String] = []
        var listOrdered = false
        var listItems: [MarkdownListItem] = []

        func flushParagraph() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: "\n"))) }
            paragraph = []
        }
        func flushQuote() {
            if !quote.isEmpty { blocks.append(.quote(quote.joined(separator: "\n"))) }
            quote = []
        }
        func flushList() {
            if !listItems.isEmpty {
                // Indents count as levels, however many spaces a model uses per level (two, three or four).
                let levels = Array(Set(listItems.map(\.depth))).sorted()
                let items = listItems.map { MarkdownListItem(marker: $0.marker, text: $0.text, depth: levels.firstIndex(of: $0.depth) ?? 0) }
                blocks.append(.list(ordered: listOrdered, items: items))
            }
            listItems = []
        }
        func flushAll() { flushParagraph(); flushQuote(); flushList() }

        var index = 0
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if let fence = fenceMarker(trimmed) {
                flushAll()
                let language = trimmed.dropFirst(fence.count).trimmingCharacters(in: .whitespaces)
                let isMath = language.lowercased() == "math"
                var code: [String] = []
                var closed = false
                index += 1
                while index < lines.count {
                    // Closed by a line of the same fence (or longer) and nothing else, so a ```` file can hold ``` blocks.
                    let candidate = lines[index].trimmingCharacters(in: .whitespaces)
                    if candidate.hasPrefix(fence), candidate.allSatisfy({ $0 == fence.first }) { closed = true; index += 1; break }
                    code.append(lines[index])
                    index += 1
                }
                blocks.append(isMath ? .math(unwrapped(code.joined(separator: "\n")), closed: closed)
                    : .code(language: language.isEmpty ? nil : language, code: code.joined(separator: "\n"), closed: closed))
                continue
            }
            if let math = mathBlock(lines, at: index, first: trimmed) {
                index = math.next
                if !listItems.isEmpty, paragraph.isEmpty, line.hasPrefix("  ") || line.hasPrefix("\t"), math.closed {
                    // A formula under a list item belongs to it.
                    listItems[listItems.count - 1].text += "\n$$" + math.latex + "$$"
                } else {
                    flushAll()
                    blocks.append(.math(math.latex, closed: math.closed))
                }
                continue
            }
            if trimmed.isEmpty { flushAll(); index += 1; continue }
            if let heading = heading(trimmed) { flushAll(); blocks.append(heading); index += 1; continue }
            if isRule(trimmed) { flushAll(); blocks.append(.rule); index += 1; continue }
            if trimmed.contains("|"), index + 1 < lines.count, isTableSeparator(lines[index + 1]) {
                flushAll()
                let header = cells(trimmed)
                var rows: [[String]] = []
                index += 2
                while index < lines.count {
                    let row = lines[index].trimmingCharacters(in: .whitespaces)
                    guard !row.isEmpty, row.contains("|") else { break }
                    var values = cells(row)
                    if values.count < header.count { values += Array(repeating: "", count: header.count - values.count) }
                    rows.append(Array(values.prefix(max(header.count, 1))))
                    index += 1
                }
                blocks.append(.table(header: header, rows: rows))
                continue
            }
            if trimmed.hasPrefix(">") {
                flushParagraph(); flushList()
                var text = trimmed.dropFirst()
                if text.hasPrefix(" ") { text = text.dropFirst() }
                quote.append(String(text))
                index += 1
                continue
            }
            if let found = listItem(line) {
                let (ordered, item) = found
                flushParagraph(); flushQuote()
                if !listItems.isEmpty && ordered != listOrdered && item.depth == 0 { flushList() }
                if listItems.isEmpty { listOrdered = ordered }
                listItems.append(item)
                index += 1
                continue
            }
            if !listItems.isEmpty && paragraph.isEmpty && (line.hasPrefix("  ") || line.hasPrefix("\t")) {
                // A wrapped continuation of the last list item.
                listItems[listItems.count - 1].text += "\n" + trimmed
                index += 1
                continue
            }
            flushQuote(); flushList()
            paragraph.append(trimmed)
            index += 1
        }
        flushAll()
        return blocks
    }

    private static func fenceMarker(_ line: String) -> String? {
        for mark: Character in ["`", "~"] {
            let run = line.prefix { $0 == mark }
            if run.count >= 3 { return String(run) }
        }
        return nil
    }

    private static func heading(_ line: String) -> MarkdownBlock? {
        let hashes = line.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes) else { return nil }
        let rest = line.dropFirst(hashes)
        guard rest.isEmpty || rest.hasPrefix(" ") else { return nil }
        var text = rest.trimmingCharacters(in: .whitespaces)
        while text.hasSuffix("#") { text.removeLast() }
        return .heading(level: hashes, text: text.trimmingCharacters(in: .whitespaces))
    }

    private static func isRule(_ line: String) -> Bool {
        let compact = line.filter { $0 != " " }
        guard compact.count >= 3, let first = compact.first, "-*_".contains(first) else { return false }
        return compact.allSatisfy { $0 == first }
    }

    private static func cells(_ line: String) -> [String] {
        var row = line.trimmingCharacters(in: .whitespaces)
        if row.hasPrefix("|") { row.removeFirst() }
        if row.hasSuffix("|") && !row.hasSuffix("\\|") { row.removeLast() }
        // A | inside `code` or a formula, or written \|, is part of its cell.
        guard row.contains("\\|") || row.contains("`") || row.contains("$") else {
            return row.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
        }
        let c = Array(row)
        var cells: [String] = [], cell = "", i = 0
        while i < c.count {
            if c[i] == "\\", i + 1 < c.count, c[i + 1] == "|" { cell.append("|"); i += 2; continue }
            if c[i] == "\\", i + 1 < c.count { cell.append(c[i]); cell.append(c[i + 1]); i += 2; continue }
            if c[i] == "|" { cells.append(cell); cell = ""; i += 1; continue }
            if c[i] == "`" || (c[i] == "$" && i + 1 < c.count && !c[i + 1].isWhitespace && c[i + 1] != "|"),
               let end = c[(i + 1)...].firstIndex(of: c[i]), c[i] == "`" || (!c[end - 1].isWhitespace && c[end - 1] != "|" && (end + 1 >= c.count || !c[end + 1].isNumber)) {
                // Only a pair that closes inside this row; for $, one that reads as maths rather than two prices.
                let body = c[(i + 1)..<end]
                if c[i] == "`" || !body.contains("|") || body.contains(where: { "\\^_=(".contains($0) }) {
                    cell += String(c[i...end]).replacingOccurrences(of: "\\|", with: c[i] == "`" ? "|" : "\\|")
                    i = end + 1
                    continue
                }
            }
            cell.append(c[i])
            i += 1
        }
        cells.append(cell)
        return cells.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static let mathEnvironments: Set<String> = ["align", "align*", "aligned", "equation", "equation*", "gather", "gather*", "gathered", "multline",
                                                        "multline*", "cases", "matrix", "pmatrix", "bmatrix", "vmatrix", "alignat", "alignat*", "split"]

    /// A formula that starts this line: $$…$$, \[…\] or a bare \begin{align}…\end{align}, over one line or several.
    /// One that never closes ends at the first empty line, so the rest of the reply stays readable.
    private static func mathBlock(_ lines: [String], at index: Int, first: String) -> (latex: String, next: Int, closed: Bool)? {
        var open = "", close = "", keep = false
        if first.hasPrefix("$$") { open = "$$"; close = "$$" }
        else if first.hasPrefix("\\[") { open = "\\["; close = "\\]" }
        else if first.hasPrefix("\\begin{"), let end = first.firstIndex(of: "}") {
            let name = String(first[first.index(first.startIndex, offsetBy: 7)..<end])
            guard mathEnvironments.contains(name) else { return nil }
            open = "\\begin{\(name)}"; close = "\\end{\(name)}"; keep = true
        } else { return nil }

        func finish(_ body: [String]) -> String {
            let latex = body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            return keep ? open + latex + close : latex
        }
        var body: [String] = [], cursor = index, text = String(first.dropFirst(open.count))
        while true {
            if let end = text.range(of: close) {
                // Words after it on the same line: a sentence with a formula in it, not a formula on its own.
                let rest = text[end.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: " \t.,;:"))
                guard rest.isEmpty else { return nil }
                body.append(String(text[..<end.lowerBound]))
                let latex = finish(body)
                return latex.isEmpty ? nil : (latex, cursor + 1, true)
            }
            body.append(text)
            cursor += 1
            guard cursor < lines.count, cursor - index < 80 else { break }
            text = lines[cursor]
        }
        var kept: [String] = [], next = index
        for (offset, part) in body.enumerated() {
            if offset > 0, part.allSatisfy(\.isWhitespace) { break }
            kept.append(part)
            next = index + offset + 1
        }
        return (finish(kept), next, false)
    }

    /// A ```math block's formula, without the $$ some models also put inside it.
    private static func unwrapped(_ code: String) -> String {
        var text = code.trimmingCharacters(in: .whitespacesAndNewlines)
        for (open, close) in [("$$", "$$"), ("\\[", "\\]")] where text.hasPrefix(open) && text.hasSuffix(close) && text.count > 4 {
            text = String(text.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text
    }

    private static func isTableSeparator(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("-") else { return false }
        let parts = cells(trimmed)
        return !parts.isEmpty && parts.allSatisfy { part in
            var core = Substring(part)
            if core.hasPrefix(":") { core = core.dropFirst() }
            if core.hasSuffix(":") { core = core.dropLast() }
            return !core.isEmpty && core.allSatisfy { $0 == "-" }
        }
    }

    private static func listItem(_ line: String) -> (Bool, MarkdownListItem)? {
        var spaces = 0
        for character in line {
            if character == " " { spaces += 1 } else if character == "\t" { spaces += 2 } else { break }
        }
        let depth = min(spaces / 2, 4)
        let body = line.drop { $0 == " " || $0 == "\t" }
        if let first = body.first, "-*+".contains(first), body.dropFirst().hasPrefix(" ") {
            return (false, MarkdownListItem(marker: "•", text: body.dropFirst(2).trimmingCharacters(in: .whitespaces), depth: depth))
        }
        let digits = body.prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty, digits.count <= 9 else { return nil }
        let after = body.dropFirst(digits.count)
        guard let delimiter = after.first, delimiter == "." || delimiter == ")", after.dropFirst().hasPrefix(" ") else { return nil }
        return (true, MarkdownListItem(marker: String(digits) + ".", text: after.dropFirst(2).trimmingCharacters(in: .whitespaces), depth: depth))
    }
}
