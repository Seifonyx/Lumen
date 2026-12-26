import SwiftUI
import UIKit
import LumenCore

/// A reply as formatted text: paragraphs, headings, lists, quotes, tables and code, each selectable.
/// Inline formatting (bold, italics, `code`, links) comes from Foundation's Markdown support.
struct MessageContent: View {
    let text: String
    /// How many sources the reply has: its [n] marks become small links to them (`lumen-cite:n`).
    var sources = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(MarkdownBlocks.parse(text).enumerated()), id: \.offset) { _, block in
                MarkdownBlockView(block: block, sources: sources)
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Kept per text for the same reason as MarkdownBlocks.parse: every visible message redraws while a reply streams.
@MainActor private var inlineCache: [String: AttributedString] = [:]

@MainActor func inlineText(_ text: String, sources: Int = 0) -> AttributedString {
    let key = sources > 0 ? "\(sources)|" + text : text
    if let hit = inlineCache[key] { return hit }
    var source = text
    if sources > 0 {
        // "[3]" (not a Markdown link or footnote) becomes a link to source 3, when there is one. A run of them
        // ("[1][2]") reads "1, 2", set a little apart from the word before it.
        source = source.replacing(#/(?:\[\d{1,2}\])+(?![(:])/#) { match in
            let numbers = String(match.output).split(whereSeparator: { $0 == "[" || $0 == "]" }).compactMap { Int($0) }
            guard !numbers.isEmpty, numbers.allSatisfy({ $0 >= 1 && $0 <= sources }) else { return String(match.output) }
            return "\u{202F}" + numbers.map { "[\($0)](lumen-cite:\($0))" }.joined(separator: "[,\u{2009}](lumen-cite:\(numbers[0]))")
        }
    }
    var value = (try? AttributedString(markdown: source, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    for range in value.runs.filter({ $0.link != nil }).map(\.range) {
        if value[range].link?.scheme == "lumen-cite" {
            // A cite reads as a small raised number, quiet beside the words, and keeps the lines evenly spaced.
            value[range].font = .system(size: 11, weight: .semibold).monospacedDigit()
            value[range].baselineOffset = 4
            value[range].foregroundColor = LumenPalette.muted
            continue
        }
        // Links stay findable now that controls take the text colour: underlined, in Lumen's colour.
        value[range].underlineStyle = Text.LineStyle.single
        value[range].foregroundColor = LumenPalette.accent
    }
    if inlineCache.count > 2_000 { inlineCache.removeAll() }
    inlineCache[key] = value
    return value
}

private struct MarkdownBlockView: View {
    let block: MarkdownBlock
    var sources = 0
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        switch block {
        case .paragraph(let text):
            RichParagraph(text: text, sources: sources)
        case .heading(let level, let text):
            richText(text, sources: sources, style: level == 1 ? .title3 : level == 2 ? .headline : .subheadline, dark: colorScheme == .dark)
                .font(level == 1 ? .title3.weight(.bold) : level == 2 ? .headline : .subheadline.weight(.semibold))
                .padding(.top, level <= 2 ? 6 : 2)
                .readsFormulas(in: text)
                .accessibilityAddTraits(.isHeader)
        case .list(_, let items):
            // Every number in one column, wide enough for the longest ("10."), so the text beside them lines up
            // and never touches its number.
            let widest = items.map(\.marker.count).max() ?? 1
            VStack(alignment: .leading, spacing: 7) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    let bullet = item.marker == "•"
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(bullet ? (item.depth == 0 ? "•" : "◦") : item.marker)
                            .font(bullet ? .body.weight(.bold) : .body.monospacedDigit())
                            .foregroundStyle(LumenPalette.muted)
                            .frame(width: bullet ? 12 : CGFloat(widest) * 10 + 2, alignment: .trailing)
                            .accessibilityHidden(bullet)
                        RichParagraph(text: item.text, sources: sources)
                    }
                    .padding(.leading, CGFloat(item.depth) * 22)
                }
            }
        case .quote(let text):
            HStack(alignment: .top, spacing: 12) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(LumenPalette.stroke)
                    .frame(width: 3)
                    .accessibilityHidden(true)
                RichParagraph(text: text, sources: sources, muted: true)
            }
        case .code(let language, let code, let closed):
            if language?.lowercased() == "chart", closed, let spec = ChartSpec(json: code) {
                ChartBlockView(spec: spec)
            } else if language?.lowercased() == "chart" && !closed {
                Label("Drawing a chart…", systemImage: "chart.bar").font(.subheadline).foregroundStyle(LumenPalette.muted)
            } else if DiagramSource.isDiagram(language: language, code: code) {
                DiagramBlock(code: code, complete: closed)
            } else if let draft = WebDraft(language: language, code: code, closed: closed) {
                PageCard(draft: draft, complete: closed)
            } else if let file = GeneratedFile(info: language, content: code) {
                FileCard(file: file, complete: closed)
            } else {
                CodeBlock(language: language, code: code)
            }
        case .table(let header, let rows):
            MarkdownTable(header: header, rows: rows)
        case .math(let latex, let closed):
            MathBlock(latex: latex, closed: closed)
        case .rule:
            Divider().padding(.vertical, 4)
        }
    }
}

/// Coloured code, kept once made: colouring it again for every word of a reply would make scrolling stutter.
@MainActor private var codeCache: [String: AttributedString] = [:]

@MainActor private func colouredCode(_ code: String, language: String?) -> AttributedString {
    let key = (language ?? "") + "|" + code
    if let hit = codeCache[key] { return hit }
    var value = AttributedString()
    for piece in CodeHighlighter.pieces(code, language: language) {
        var part = AttributedString(piece.text)
        if let token = piece.token { part.foregroundColor = LumenPalette.code(token) }
        value.append(part)
    }
    if codeCache.count > 300 { codeCache.removeAll() }
    codeCache[key] = value
    return value
}

struct CodeBlock: View {
    let language: String?
    let code: String
    @State private var copied = 0
    @State private var showingCopied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(CodeHighlighter.displayName(language))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(LumenPalette.muted)
                Spacer()
                Button {
                    UIPasteboard.general.string = code
                    copied += 1
                    showingCopied = true
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(1.5))
                        showingCopied = false
                    }
                } label: {
                    Label(showingCopied ? "Copied" : "Copy", systemImage: showingCopied ? "checkmark" : "doc.on.doc")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(LumenPalette.muted)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(showingCopied ? "Copied code" : "Copy code")
                .sensoryFeedback(.success, trigger: copied)
            }
            .padding(.leading, 14)
            .padding(.trailing, 10)
            Divider().opacity(0.6)
            ScrollView(.horizontal) {
                Text(code.isEmpty ? " " : colouredCode(code, language: language))
                    .foregroundStyle(LumenPalette.ink)
                    .font(.system(.footnote, design: .monospaced))
                    .lineSpacing(2)
                    .fixedSize(horizontal: true, vertical: true)
                    .padding(14)
            }
            .scrollIndicators(.hidden)
            .keepsSidebarSwipe()
        }
        .background(LumenPalette.elevated, in: .rect(cornerRadius: LumenRadius.compact, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: LumenRadius.compact, style: .continuous)
                .strokeBorder(LumenPalette.stroke.opacity(0.6), lineWidth: 1)
                .allowsHitTesting(false)
        }
    }
}

/// A table as a table: a shaded header, a hairline under each row, numbers right-aligned in even figures. Each
/// column is as wide as its text needs, up to a limit past which cells wrap; a row is as tall as its tallest cell.
/// Columns are sized here from the text itself, so a wrapped cell always has the room it's drawn in. Narrow
/// tables stretch to the reply's width; wide ones scroll sideways on their own.
private struct MarkdownTable: View {
    let header: [String]
    let rows: [[String]]
    @State private var available: CGFloat = 0
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorScheme) private var colorScheme

    private static let padding: CGFloat = 12
    private var columns: Int { max(header.count, rows.map(\.count).max() ?? 0) }
    private func text(_ row: [String], _ c: Int) -> String { c < row.count ? row[c] : "" }

    /// A column whose cells are all figures ("248", "46.5 g", "~650 kcal", "$12", "85%", "20–25 g").
    private func numeric(_ column: Int) -> Bool {
        let cells = rows.map { plain(text($0, column)) }.filter { !$0.isEmpty && $0 != "-" && $0 != "—" }
        return !cells.isEmpty && cells.allSatisfy {
            $0.range(of: #"^[~≈<>+\-−]?[$€£]?\s?\d[\d,.\s]*(%|[a-zA-Z]{1,5})?(\s?[–-]\s?\d[\d,.]*\s?(%|[a-zA-Z]{1,5})?)?$"#, options: .regularExpression) != nil
        }
    }

    private func plain(_ cell: String) -> String {
        // A formula keeps its own marks: they are measured as drawn.
        cell.contains("$") || cell.contains("\\(") ? cell : cell.replacingOccurrences(of: #"\*\*|__|`|\*|_"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    /// The width each column's text needs on one line, capped so long cells wrap instead.
    private var widths: [CGFloat] {
        let body = UIFont.preferredFont(forTextStyle: .subheadline)
        let bold = UIFont.systemFont(ofSize: body.pointSize, weight: .semibold)
        let cap = min(max(available * 0.62, 150), 260)
        return (0..<columns).map { c in
            let head = MathDrawing.width(plain(text(header, c)), font: bold)
            // A header wraps onto two lines before it widens its column past the cells under it.
            let cells = rows.map { MathDrawing.width(plain(text($0, c)), font: body) }.max() ?? 0
            let need = max(cells, min(head, max(cells, head / 2 + 8)))
            return min(max(ceil(need) + 2, 44), cap) + Self.padding * 2
        }
    }

    private func cell(_ text: String, width: CGFloat, numeric trailing: Bool, header isHeader: Bool) -> some View {
        richText(text, style: .subheadline, dark: colorScheme == .dark)
            .font(isHeader ? .subheadline.weight(.semibold) : trailing ? .subheadline.monospacedDigit() : .subheadline)
            .foregroundStyle(LumenPalette.ink)
            .multilineTextAlignment(trailing ? .trailing : .leading)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
            .readsFormulas(in: text)
            .padding(.horizontal, Self.padding)
            .padding(.vertical, 9)
            .frame(width: width, alignment: trailing ? .topTrailing : .topLeading)
            .frame(maxHeight: .infinity, alignment: .top)
    }

    private func row(_ cells: [String], widths: [CGFloat], figures: [Bool], header: Bool) -> some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(0..<widths.count, id: \.self) { c in
                cell(text(cells, c), width: widths[c], numeric: figures[c], header: header)
            }
        }
        // Every cell of the row as tall as the tallest one.
        .fixedSize(horizontal: false, vertical: true)
    }

    var body: some View {
        let figures = (0..<columns).map(numeric)
        var widths = self.widths
        // Narrower than the reply: the spare room goes to the text columns, so the table spans the reply.
        let total = widths.reduce(0, +)
        if available > 0, total < available, !widths.isEmpty {
            let wordy = (0..<widths.count).filter { !figures[$0] }
            let share = (available - total) / CGFloat(max(wordy.count, 1))
            for c in wordy.isEmpty ? Array(0..<widths.count) : wordy { widths[c] += wordy.isEmpty ? (available - total) / CGFloat(widths.count) : share }
        }
        return ScrollView(.horizontal) {
            VStack(alignment: .leading, spacing: 0) {
                row(header, widths: widths, figures: figures, header: true)
                    .background(LumenPalette.elevated)
                ForEach(Array(rows.enumerated()), id: \.offset) { _, cells in
                    Rectangle().fill(LumenPalette.stroke).frame(height: 0.5)
                    row(cells, widths: widths, figures: figures, header: false)
                }
            }
            .frame(width: widths.reduce(0, +), alignment: .leading)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { available = $0 }
        .clipShape(.rect(cornerRadius: LumenRadius.compact, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: LumenRadius.compact, style: .continuous)
                .strokeBorder(LumenPalette.stroke, lineWidth: 1)
                .allowsHitTesting(false)
        }
        .keepsSidebarSwipe()
        .id(typeSize)
    }
}

/// Where a sideways swipe belongs to the content (a table or code scrolling sideways), not to the sidebar.
@MainActor enum SidebarSwipeExclusions {
    static let space = "lumenRoot"
    static var frames: [UUID: CGRect] = [:]
    static func contains(_ point: CGPoint) -> Bool { frames.values.contains { $0.contains(point) } }
}

private struct KeepsSidebarSwipe: ViewModifier {
    @State private var id = UUID()
    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(SidebarSwipeExclusions.space)) } action: { SidebarSwipeExclusions.frames[id] = $0 }
            .onDisappear { SidebarSwipeExclusions.frames[id] = nil }
    }
}

extension View {
    /// A sideways scroller inside a chat: swiping it scrolls it instead of opening the sidebar.
    func keepsSidebarSwipe() -> some View { modifier(KeepsSidebarSwipe()) }
}
