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

@MainActor private func inlineText(_ text: String, sources: Int = 0) -> AttributedString {
    let key = sources > 0 ? "\(sources)|" + text : text
    if let hit = inlineCache[key] { return hit }
    var source = text
    if sources > 0 {
        // "[3]" (not a Markdown link or footnote) becomes a link to source 3, when there is one.
        source = source.replacing(#/\[(\d{1,2})\](?![(:\[])/#) { match in
            guard let n = Int(match.output.1), n >= 1, n <= sources else { return String(match.output.0) }
            return "[\u{2009}\(n)\u{2009}](lumen-cite:\(n))"
        }
    }
    var value = (try? AttributedString(markdown: source, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    for range in value.runs.filter({ $0.link != nil }).map(\.range) {
        if value[range].link?.scheme == "lumen-cite" {
            // A cite reads as a small raised number, not as a link in the sentence.
            value[range].font = .caption2.weight(.bold)
            value[range].baselineOffset = 5
            value[range].foregroundColor = LumenPalette.accent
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

    private func inline(_ text: String) -> AttributedString { inlineText(text, sources: sources) }

    var body: some View {
        switch block {
        case .paragraph(let text):
            Text(inline(text))
                .font(.body)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        case .heading(let level, let text):
            Text(inline(text))
                .font(level == 1 ? .title3.weight(.bold) : level == 2 ? .headline : .subheadline.weight(.semibold))
                .padding(.top, level <= 2 ? 6 : 2)
                .accessibilityAddTraits(.isHeader)
        case .list(_, let items):
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(item.marker)
                            .font(.body.monospacedDigit())
                            .foregroundStyle(LumenPalette.muted)
                            .frame(minWidth: 14, alignment: .trailing)
                            .accessibilityHidden(item.marker == "•")
                        Text(inline(item.text))
                            .font(.body)
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.leading, CGFloat(item.depth) * 18)
                }
            }
        case .quote(let text):
            HStack(alignment: .top, spacing: 12) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(LumenPalette.stroke)
                    .frame(width: 3)
                    .accessibilityHidden(true)
                Text(inline(text))
                    .font(.body)
                    .foregroundStyle(LumenPalette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .code(let language, let code, let closed):
            if language?.lowercased() == "chart", closed, let spec = ChartSpec(json: code) {
                ChartBlockView(spec: spec)
            } else if language?.lowercased() == "chart" && !closed {
                Label("Drawing a chart…", systemImage: "chart.bar").font(.subheadline).foregroundStyle(LumenPalette.muted)
            } else if let file = GeneratedFile(info: language, content: code) {
                FileCard(file: file, complete: closed)
            } else {
                CodeBlock(language: language, code: code)
            }
        case .table(let header, let rows):
            MarkdownTable(header: header, rows: rows)
        case .rule:
            Divider().padding(.vertical, 4)
        }
    }
}

private struct CodeBlock: View {
    let language: String?
    let code: String
    @State private var copied = 0
    @State private var showingCopied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language ?? "Code")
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
                Text(code.isEmpty ? " " : code)
                    .font(.system(.footnote, design: .monospaced))
                    .lineSpacing(2)
                    .fixedSize(horizontal: true, vertical: true)
                    .padding(14)
            }
            .scrollIndicators(.hidden)
        }
        .background(LumenPalette.elevated, in: .rect(cornerRadius: LumenRadius.compact, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: LumenRadius.compact, style: .continuous)
                .strokeBorder(LumenPalette.stroke.opacity(0.6), lineWidth: 1)
                .allowsHitTesting(false)
        }
    }
}

private struct MarkdownTable: View {
    let header: [String]
    let rows: [[String]]

    var body: some View {
        ScrollView(.horizontal) {
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 10) {
                GridRow {
                    ForEach(Array(header.enumerated()), id: \.offset) { _, cell in
                        Text(inlineText(cell)).font(.subheadline.weight(.semibold))
                    }
                }
                Divider().gridCellUnsizedAxes(.horizontal)
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                            Text(inlineText(cell)).font(.subheadline)
                        }
                    }
                }
            }
            .padding(14)
        }
        .scrollIndicators(.hidden)
        .background(LumenPalette.elevated.opacity(0.6), in: .rect(cornerRadius: LumenRadius.compact, style: .continuous))
    }
}
