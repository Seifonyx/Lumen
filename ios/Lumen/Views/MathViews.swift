import SwiftUI
import UIKit
import SwiftMath
import LumenCore

/// Formulas drawn as pictures in the text's own size and colour, kept once drawn: a chat redraws its messages for
/// every word of a reply being written.
@MainActor enum MathDrawing {
    struct Formula {
        let image: UIImage
        /// How far the picture reaches below the line of text it sits on.
        let descent: CGFloat
    }
    private static var cache: [String: Formula?] = [:]
    /// The maths typeface ships in its own bundle. Without it (a repackaged app), formulas show as plain characters.
    private static let hasTypeface = Bundle.main.url(forResource: "SwiftMath_SwiftMath", withExtension: "bundle") != nil

    static func formula(_ latex: String, size: CGFloat, display: Bool, dark: Bool, muted: Bool = false) -> Formula? {
        guard hasTypeface, latex.count <= 4_000 else { return nil }
        let key = "\(size)|\(display)|\(dark)|\(muted)|\(latex)"
        if let hit = cache[key] { return hit }
        let colour = UIColor(muted ? LumenPalette.muted : LumenPalette.ink).resolvedColor(with: UITraitCollection(userInterfaceStyle: dark ? .dark : .light))
        // The maths typeface is drawn smaller than the system's at the same size.
        let points = size * (display ? 1.18 : 1.08)
        var drawing = MathImage(latex: MathSource.clean(latex), fontSize: points, textColor: colour, labelMode: display ? .display : .text, textAlignment: .left)
        drawing.contentInsets = UIEdgeInsets(top: 1, left: 1, bottom: 1, right: 1)
        let (error, image, layout) = drawing.asImage()
        var made: Formula?
        if error == nil, let image, let layout, image.size.width > 2, image.size.width < 6_000 {
            let height = max(layout.ascent + layout.descent, points / 2)
            made = Formula(image: image, descent: (image.size.height - 2 - height) / 2 + layout.descent + 1)
        }
        if cache.count > 600 { cache.removeAll() }
        cache[key] = .some(made)
        return made
    }

    /// The width a cell's formulas and words take on one line.
    static func width(_ text: String, font: UIFont) -> CGFloat {
        let (words, formulas) = InlineMath.extract(text)
        let plain = words.filter { $0 != InlineMath.placeholder }
        return (plain as NSString).size(withAttributes: [.font: font]).width
            + formulas.reduce(0) { $0 + (formula($1.latex, size: font.pointSize, display: false, dark: false)?.image.size.width ?? CGFloat($1.latex.count) * 8) }
    }
}

/// A line of a reply with its formulas set in it.
@MainActor func richText(_ text: String, sources: Int = 0, style: UIFont.TextStyle = .body, dark: Bool, muted: Bool = false) -> Text {
    let (source, formulas) = InlineMath.extract(text)
    let value = inlineText(source, sources: sources)
    guard !formulas.isEmpty else { return Text(value) }
    let size = UIFont.preferredFont(forTextStyle: style).pointSize
    var result = Text(verbatim: ""), start = value.startIndex, index = value.startIndex, next = 0
    while index < value.endIndex {
        let after = value.characters.index(after: index)
        if value.characters[index] == InlineMath.placeholder, next < formulas.count {
            if start < index { result = result + Text(AttributedString(value[start..<index])) }
            let latex = formulas[next].latex
            next += 1
            let words = MathPlain.text(latex)
            if let drawn = MathDrawing.formula(latex, size: size, display: false, dark: dark, muted: muted) {
                result = result + Text(Image(uiImage: drawn.image)).baselineOffset(-drawn.descent)
            } else {
                result = result + Text(words).italic()
            }
            start = after
        }
        index = after
    }
    if start < value.endIndex { result = result + Text(AttributedString(value[start...])) }
    return result
}

extension View {
    /// VoiceOver passes over pictures set in a line of text, so a line with formulas in it is read out as words.
    @ViewBuilder func readsFormulas(in text: String) -> some View {
        let (source, formulas) = InlineMath.extract(text)
        if formulas.isEmpty { self } else { accessibilityLabel(spokenLine(source, formulas: formulas)) }
    }
}

@MainActor private func spokenLine(_ source: String, formulas: [InlineMath.Formula]) -> String {
    var line = "", next = formulas.makeIterator()
    for character in inlineText(source).characters {
        if character == InlineMath.placeholder, let formula = next.next() { line += MathPlain.text(formula.latex) } else { line.append(character) }
    }
    return line
}

/// Words of a reply; a formula on its own line, or too wide for the text, is set apart below them.
struct RichParagraph: View {
    let text: String
    var sources = 0
    var muted = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let dark = colorScheme == .dark
        let size = UIFont.preferredFont(forTextStyle: .body).pointSize
        let pieces = InlineMath.pieces(text) {
            (MathDrawing.formula($0, size: size, display: false, dark: dark, muted: muted)?.image.size.width ?? 0) > 290
        }
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(pieces.enumerated()), id: \.offset) { _, piece in
                switch piece {
                case .text(let words):
                    richText(words, sources: sources, dark: dark, muted: muted)
                        .font(.body)
                        .lineSpacing(4)
                        .fixedSize(horizontal: false, vertical: true)
                        .readsFormulas(in: words)
                case .display(let latex):
                    MathBlock(latex: latex, closed: true, muted: muted)
                }
            }
        }
        .foregroundStyle(muted ? LumenPalette.muted : LumenPalette.ink)
        .id(typeSize)
    }
}

/// A formula on its own: centred, and scrolling sideways when it is wider than the reply.
struct MathBlock: View {
    let latex: String
    let closed: Bool
    var muted = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let size = UIFont.preferredFont(forTextStyle: .body).pointSize
        Group {
            if !closed {
                if !latex.isEmpty {
                    Text(latex)
                        .font(.system(.footnote, design: .monospaced))
                        .foregroundStyle(LumenPalette.muted)
                }
            } else if let drawn = MathDrawing.formula(latex, size: size, display: true, dark: colorScheme == .dark, muted: muted) {
                let picture = Image(uiImage: drawn.image)
                ViewThatFits(in: .horizontal) {
                    picture.frame(maxWidth: .infinity)
                    ScrollView(.horizontal) { picture }
                        .scrollIndicators(.hidden)
                        .keepsSidebarSwipe()
                }
                .padding(.vertical, 4)
                .contentShape(.rect)
                .contextMenu {
                    Button("Copy as LaTeX", systemImage: "doc.on.doc") { UIPasteboard.general.string = latex }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(MathPlain.text(latex))
                .accessibilityAddTraits(.isImage)
                .accessibilityIdentifier("replyMath")
            } else {
                Text(MathPlain.text(latex))
                    .font(.body.italic())
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity)
            }
        }
        .id(typeSize)
    }
}
