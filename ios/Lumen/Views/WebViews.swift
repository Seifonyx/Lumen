import SwiftUI
import LumenCore

/// What a reply is doing before its first word, in place of the writing dot.
struct ReplyActivityRow: View {
    let activity: ReplyActivity
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var label: (String, String) {
        switch activity {
        case .searching: ("Searching the web", "globe")
        case .reading: ("Reading the page", "doc.text")
        case .watching: ("Watching the video", "play.rectangle")
        }
    }

    var body: some View {
        Label(label.0, systemImage: label.1)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(LumenPalette.muted)
            .symbolEffect(.pulse, options: .repeating, isActive: !reduceMotion)
            .frame(minHeight: 28)
            .accessibilityIdentifier("replyActivity")
    }
}

/// The pages a reply used, as one quiet pill under it: the first few sites' marks and how many there are.
struct SourcesPill: View {
    let sources: [WebSource]
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 8) {
                HStack(spacing: -6) {
                    ForEach(Array(sources.prefix(3).enumerated()), id: \.offset) { _, source in
                        SiteMark(source: source, size: 20)
                    }
                }
                Text(sources.count == 1 ? "1 source" : "\(sources.count) sources")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(LumenPalette.ink)
            }
            .padding(.leading, 6)
            .padding(.trailing, 12)
            .frame(minHeight: 36)
            .background(LumenPalette.elevated, in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(LumenPressStyle())
        .accessibilityLabel(sources.count == 1 ? "1 source" : "\(sources.count) sources")
        .accessibilityHint("Shows the pages this reply used.")
        .accessibilityIdentifier("replySources")
    }
}

/// A site's first letter on a small round tile, standing in for its icon (fetching icons would tell every site
/// that you read about it).
struct SiteMark: View {
    let source: WebSource
    var size: CGFloat = 28

    var body: some View {
        Text(source.host.first.map { String($0).uppercased() } ?? "•")
            .font(.system(size: size * 0.46, weight: .bold, design: .rounded))
            .foregroundStyle(LumenPalette.ink)
            .frame(width: size, height: size)
            .background(LumenPalette.surface, in: .circle)
            .overlay { Circle().strokeBorder(LumenPalette.stroke, lineWidth: 1) }
            .accessibilityHidden(true)
    }
}

struct SourcesTarget: Identifiable {
    let sources: [WebSource]
    var highlight: Int?
    var id: String { (sources.first?.url ?? "") + "\(highlight ?? -1)" }
}

/// Every page a reply used, numbered as its marks in the text. Tapping one opens it.
struct SourcesSheet: View {
    let target: SourcesTarget
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List {
                    ForEach(Array(target.sources.enumerated()), id: \.offset) { index, source in
                        Button {
                            if let url = URL(string: source.url) { openURL(url) }
                        } label: {
                            HStack(spacing: 12) {
                                Text("\(index + 1)")
                                    .font(.footnote.weight(.bold).monospacedDigit())
                                    .foregroundStyle(LumenPalette.muted)
                                    .frame(width: 22)
                                SiteMark(source: source, size: 30)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(source.title == source.url ? source.host : source.title)
                                        .font(.body)
                                        .foregroundStyle(LumenPalette.ink)
                                        .lineLimit(2)
                                    Text(source.host)
                                        .font(.footnote)
                                        .foregroundStyle(LumenPalette.muted)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 4)
                                Image(systemName: "arrow.up.right")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(LumenPalette.muted)
                                    .accessibilityHidden(true)
                            }
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(index == target.highlight ? LumenPalette.selection : LumenPalette.surface)
                        .accessibilityLabel("\(index + 1). \(source.title), \(source.host)")
                        .id(index)
                    }
                }
                .scrollContentBackground(.hidden)
                .background(LumenPalette.canvas)
                .onAppear { if let highlight = target.highlight { proxy.scrollTo(highlight, anchor: .center) } }
            }
            .navigationTitle(target.sources.count == 1 ? "1 source" : "\(target.sources.count) sources")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
