import SwiftUI
import LumenCore

enum WorkspaceRoute: String, CaseIterable, Identifiable, Hashable {
    case search, archive, router, library
    var id: Self { self }
    var title: String {
        switch self {
        case .search: "Search"
        case .archive: "Archived chats"
        case .router: "Providers"
        case .library: "Library"
        }
    }
}

/// Ways to narrow the model list down to what a message needs.
enum ModelFilter: String, CaseIterable, Identifiable, Hashable {
    case favourites, fast, thinks, images, long, web, free
    var id: Self { self }
    var title: String {
        switch self {
        case .favourites: "Favourites"
        case .fast: "Fast"
        case .thinks: "Thinks"
        case .images: "Reads images"
        case .long: "Long chats"
        case .web: "Web"
        case .free: "Free"
        }
    }
    var symbol: String {
        switch self {
        case .favourites: "star"
        case .fast: "bolt"
        case .thinks: "lightbulb"
        case .images: "photo"
        case .long: "text.alignleft"
        case .web: "globe"
        case .free: "gift"
        }
    }
    var hint: String {
        switch self {
        case .favourites: "you starred"
        case .fast: "start answering quickly"
        case .thinks: "think before answering"
        case .images: "can read images"
        case .long: "remember very long chats"
        case .web: "can search the web"
        case .free: "come with a free allowance"
        }
    }
    func includes(_ model: AIModel, health: ModelHealthSnapshot, favourites: Set<String>) -> Bool {
        switch self {
        case .favourites: favourites.contains(model.key)
        case .fast: (health.measured(model) ?? model.provider?.typicalFirstToken ?? 9) < 0.9
        case .thinks: model.thinks
        case .images: model.supportsImages
        case .long: (model.contextWindow ?? 0) >= 500_000
        case .web: model.search == true
        case .free: model.isFree
        }
    }
}

/// What a model can do, in a few words: reads images, thinks first, fast here, long memory.
struct ModelTraitsLine: View {
    let model: AIModel
    let fast: Bool
    let provider: String?
    var free = false
    private struct Part: Identifiable { let id: String; let symbol: String? }
    private var parts: [Part] {
        var parts: [Part] = []
        if let provider { parts.append(Part(id: provider, symbol: nil)) }
        if model.isUncensored { parts.append(Part(id: "Uncensored", symbol: nil)) }
        if free { parts.append(Part(id: "Free", symbol: nil)) }
        if model.supportsImages { parts.append(Part(id: "Images", symbol: "photo")) }
        if model.thinks { parts.append(Part(id: "Thinks", symbol: "lightbulb")) }
        if fast { parts.append(Part(id: "Fast", symbol: "bolt")) }
        if (model.contextWindow ?? 0) >= 500_000 { parts.append(Part(id: "Long chats", symbol: "text.alignleft")) }
        if model.search == true { parts.append(Part(id: "Web", symbol: "globe")) }
        return parts
    }
    var body: some View {
        if !parts.isEmpty {
            // Every word when they fit; otherwise the traits as their symbols alone, never words cut to "Ir…".
            ViewThatFits(in: .horizontal) {
                line(words: true)
                line(words: false)
            }
            .font(.caption)
            .foregroundStyle(LumenPalette.muted)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(parts.map(\.id).joined(separator: ", "))
        }
    }

    private func line(words: Bool) -> some View {
        HStack(spacing: words ? 8 : 10) {
            ForEach(parts) { part in
                if let symbol = part.symbol {
                    if words { Label(part.id, systemImage: symbol).labelStyle(.titleAndIcon) } else { Image(systemName: symbol) }
                } else {
                    Text(part.id)
                }
            }
        }
        .lineLimit(1)
        .fixedSize()
    }
}

struct ModelDetailsTarget: Identifiable {
    let model: AIModel
    var id: String { model.key }
}

/// One model up close, from a touch and hold in the list: how fast it starts here, how much it remembers,
/// what it reads and whether it thinks first, with the button to use it.
struct ModelDetailsSheet: View {
    let model: AIModel
    let health: ModelHealthSnapshot
    let favourite: Bool
    let toggleFavourite: () -> Void
    let use: () -> Void
    @State private var starred: Bool?

    private var isStarred: Bool { starred ?? favourite }

    private var speed: (value: String, note: String) {
        if let measured = health.measured(model) { return (String(format: "%.1f s", measured), "Measured on this iPhone") }
        if let typical = model.provider?.typicalFirstToken { return (String(format: "About %.1f s", typical), "Typical for \(model.providerName)") }
        return ("Not measured", "Measured once you use it")
    }

    private var memory: String {
        guard let window = model.contextWindow, window > 0 else { return "Not listed" }
        if window >= 1_000_000 { return String(format: window % 1_000_000 == 0 ? "%.0fM tokens" : "%.1fM tokens", Double(window) / 1_000_000) }
        return "\(window / 1000)K tokens"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                ProviderMark(id: model.providerId, name: model.providerName, size: 52)
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.name)
                        .font(.system(.title3, design: .rounded, weight: .semibold))
                        .foregroundStyle(LumenPalette.ink)
                        .lineLimit(2)
                    Text(model.providerName + (model.isUncensored ? " · uncensored" : "") + (model.isFree && model.providerId != AIProviderID.custom.rawValue ? " · free" : ""))
                        .font(.subheadline)
                        .foregroundStyle(LumenPalette.muted)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                Button {
                    starred = !isStarred
                    toggleFavourite()
                } label: {
                    Image(systemName: isStarred ? "star.fill" : "star")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(isStarred ? Color.yellow : LumenPalette.muted)
                        .frame(width: 44, height: 44)
                        .background(LumenPalette.elevated, in: .circle)
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(LumenPressStyle())
                .accessibilityLabel(isStarred ? "Remove from favourites" : "Add to favourites")
                .accessibilityIdentifier("modelDetailsFavourite")
            }

            Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow {
                    stat("Starts answering", speed.value, note: speed.note)
                    stat("Remembers", memory)
                }
                GridRow {
                    stat("Reads", model.supportsImages ? "Text and images" : "Text")
                    stat("Thinks first", model.thinks ? "Yes" : "No", note: model.search == true ? "Searches the web" : nil)
                }
            }

            Button(action: use) {
                Text("Use " + model.name)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(LumenPrimaryButtonStyle())
            .accessibilityIdentifier("modelDetailsUse")
        }
        .padding(.horizontal, LumenSpacing.screen)
        .padding(.top, 28)
        .padding(.bottom, 12)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(LumenPalette.canvas)
        .presentationDetents([.height(420), .large])
        .presentationDragIndicator(.visible)
        .sensoryFeedback(.selection, trigger: isStarred)
    }

    private func stat(_ title: String, _ value: String, note: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.footnote)
                .foregroundStyle(LumenPalette.muted)
            Text(value)
                .font(.system(.headline, design: .rounded))
                .foregroundStyle(LumenPalette.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            if let note {
                Text(note)
                    .font(.caption2)
                    .foregroundStyle(LumenPalette.muted)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 64, alignment: .topLeading)
        .padding(14)
        .lumenSurface(radius: 16)
        .accessibilityElement(children: .combine)
    }
}
