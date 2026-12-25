import SwiftUI
import LumenCore

/// What a reply is doing before its first word, in place of the writing dot.
struct ReplyActivityRow: View {
    let activity: ReplyActivity
    var queue: QueuePlace?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var label: (String, String) {
        switch activity {
        case .searching: ("Searching the web", "globe")
        case .reading: ("Reading the page", "doc.text")
        case .watching: ("Watching the video", "play.rectangle")
        case .drawing: ("Making the picture", "paintbrush")
        case .recapping: ("Catching up on this chat", "text.line.first.and.arrowtriangle.forward")
        case .queued: ((queue ?? QueuePlace()).label, "hourglass")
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

/// Deep research behind a reply: while it runs, the searches and how far along they are; afterwards, one line
/// that opens to the searches it ran.
struct ResearchCard: View {
    let progress: ResearchProgress
    let active: Bool
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var running: Bool { active && [.planning, .searching, .writing].contains(progress.phase) }
    private var title: String {
        switch progress.phase {
        case .planning: "Planning the research"
        case .searching: "Researching · \(progress.finishedSearches) of \(progress.steps.count)"
        case .writing: "Writing the report"
        case .done: progress.steps.count == 1 ? "Researched 1 search" : "Researched \(progress.steps.count) searches"
        case .stopped: "Research stopped"
        case .failed: "Research didn't finish"
        }
    }

    var body: some View {
        if running {
            VStack(alignment: .leading, spacing: 12) {
                Label(title, systemImage: "binoculars")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(LumenPalette.ink)
                    .symbolEffect(.pulse, options: .repeating, isActive: !reduceMotion)
                ProgressView(value: fraction)
                    .tint(LumenPalette.ink)
                    .accessibilityHidden(true)
                if !progress.steps.isEmpty { steps }
                if progress.sourceCount > 0 {
                    Text(progress.sourceCount == 1 ? "1 source so far" : "\(progress.sourceCount) sources so far")
                        .font(.footnote)
                        .foregroundStyle(LumenPalette.muted)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .lumenSurface(radius: LumenRadius.card)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("researchProgress")
        } else if !progress.steps.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Button {
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) { expanded.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Label(title, systemImage: "binoculars")
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.bold))
                            .rotationEffect(.degrees(expanded ? 90 : 0))
                            .accessibilityHidden(true)
                    }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(LumenPalette.muted)
                    .frame(minHeight: 32)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                .accessibilityIdentifier("researchSummary")
                if expanded { steps.padding(.leading, 2) }
            }
        }
    }

    private var fraction: Double {
        switch progress.phase {
        case .planning: 0.05
        case .searching: 0.1 + 0.75 * Double(progress.finishedSearches) / Double(max(progress.steps.count, 1))
        default: 0.9
        }
    }

    private var steps: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(progress.steps.enumerated()), id: \.offset) { _, step in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Group {
                        switch step.status {
                        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(LumenPalette.ink)
                        case .searching: ProgressView().controlSize(.mini)
                        case .waiting: Image(systemName: "circle.dashed").foregroundStyle(LumenPalette.muted)
                        case .failed: Image(systemName: "exclamationmark.circle").foregroundStyle(LumenPalette.muted)
                        }
                    }
                    .font(.footnote)
                    .frame(width: 16)
                    .accessibilityHidden(true)
                    Text(step.query)
                        .font(.footnote)
                        .foregroundStyle(step.status == .waiting ? LumenPalette.muted : LumenPalette.ink)
                        .lineLimit(2)
                }
                .accessibilityElement(children: .combine)
                .accessibilityValue(step.status.rawValue)
            }
        }
    }
}
