import SwiftUI
import LumenCore

enum WorkspaceRoute: String, CaseIterable, Identifiable, Hashable {
    case search, archive, router, library
    var id: Self { self }
    var title: String {
        switch self {
        case .search: "Search"
        case .archive: "Archived chats"
        case .router: "Router"
        case .library: "Library"
        }
    }
}

struct ModelSheet: View {
    @Bindable var engine: ChatEngine
    @Bindable var connections: ProviderConnections
    @Bindable var sync: CloudChatSync
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var query = ""
    /// One filter at a time, chosen from the menu beside the title.
    @State private var filter: ModelFilter?
    @State private var details: ModelDetailsTarget?
    /// Providers opened or closed by hand, against their default (see `isOpen`).
    @State private var toggled: Set<String> = []
    @AppStorage("lumen.autoModel") private var autoModel = false
    /// Favourite models, one "provider:model" per line, shown first.
    @AppStorage("lumen.favouriteModels") private var favouritesText = ""
    /// The models you picked most recently, newest first, one "provider:model" per line.
    @AppStorage("lumen.recentModels") private var recentText = ""
    private var favourites: Set<String> { Set(favouritesText.split(separator: "\n").map(String.init)) }
    private var health: ModelHealthSnapshot { engine.health?.snapshot() ?? .empty }
    private var narrowing: Bool { !query.isEmpty || filter != nil }

    private func matches(_ model: AIModel, _ health: ModelHealthSnapshot, _ favourites: Set<String>) -> Bool {
        let text = query.isEmpty || model.name.localizedCaseInsensitiveContains(query) || model.id.localizedCaseInsensitiveContains(query)
            || (model.provider?.name.localizedCaseInsensitiveContains(query) ?? false)
        return text && (filter?.includes(model, health: health, favourites: favourites) ?? true)
    }
    private func toggleFavourite(_ model: AIModel) {
        var next = favourites
        if next.contains(model.key) { next.remove(model.key) } else { next.insert(model.key) }
        favouritesText = next.sorted().joined(separator: "\n")
    }
    private func choose(_ model: AIModel) {
        autoModel = false
        engine.selectModel(model)
        let recent = [model.key] + recentText.split(separator: "\n").map(String.init).filter { $0 != model.key }
        recentText = recent.prefix(6).joined(separator: "\n")
        dismiss()
    }
    /// Open by default while searching or filtering, when the whole list is short, or for the provider in use.
    private func isOpen(_ provider: AIProviderID, total: Int) -> Bool {
        let standard = narrowing || total <= 40 || engine.selectedModel?.providerId == provider.rawValue
        return standard != toggled.contains(provider.rawValue)
    }
    private func toggle(_ provider: AIProviderID) {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.3)) {
            if toggled.contains(provider.rawValue) { toggled.remove(provider.rawValue) } else { toggled.insert(provider.rawValue) }
        }
    }

    var body: some View {
        let health = self.health, favourites = self.favourites
        let all = connections.models
        let shown = all.filter { matches($0, health, favourites) }
        let available = ModelFilter.allCases.filter { filter in all.contains { filter.includes($0, health: health, favourites: favourites) } }
        let recent: [AIModel] = narrowing ? [] : recentText.split(separator: "\n").compactMap { key in
            all.first { $0.key == key }
        }.prefix(3).map { $0 }
        NavigationStack {
            List {
                if !narrowing && !all.isEmpty {
                    Section { autoRow(count: all.count) }
                }
                if sync.isLoadingKeys || !connections.loading.isEmpty {
                    HStack(spacing: 10) { ProgressView(); Text("Loading your models…").foregroundStyle(.secondary) }
                }
                if !recent.isEmpty {
                    Section {
                        ForEach(recent, id: \.key) { model in row(model, showProvider: true, health: health, favourites: favourites, place: "recent") }
                    } header: { header("Recent") }
                }
                let starred = shown.filter { favourites.contains($0.key) }
                if !starred.isEmpty && filter != .favourites {
                    Section {
                        ForEach(starred, id: \.key) { model in row(model, showProvider: true, health: health, favourites: favourites, place: "favourite") }
                    } header: { header("Favourites") }
                }
                providerSections(shown: shown, total: all.count, health: health, favourites: favourites)
                emptyStates(shown: shown, all: all)
            }
            .listSectionSpacing(14)
            .searchable(text: $query, prompt: "Find a model or provider")
            .scrollContentBackground(.hidden)
            .background(LumenPalette.canvas)
            .navigationTitle("Models")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if available.count > 1 { ToolbarItem(placement: .topBarLeading) { filterMenu(available) } }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .sensoryFeedback(.selection, trigger: filter)
            .sheet(item: $details) { target in
                ModelDetailsSheet(model: target.model, health: health, favourite: favourites.contains(target.model.key),
                                  toggleFavourite: { toggleFavourite(target.model) }, use: {
                    details = nil
                    choose(target.model)
                })
            }
        }
        // Full height: on a small iPhone half a sheet showed only Auto and one model, under the search field.
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    @ViewBuilder private func providerSections(shown: [AIModel], total: Int, health: ModelHealthSnapshot, favourites: Set<String>) -> some View {
        ForEach(AIProviderID.allCases) { provider in
            let models = shown.filter { $0.providerId == provider.rawValue }
            if !models.isEmpty {
                let open = isOpen(provider, total: total)
                Section {
                    if open {
                        ForEach(models, id: \.key) { model in row(model, showProvider: false, health: health, favourites: favourites) }
                    }
                } header: {
                    providerHeader(provider, count: models.count, open: open)
                }
            }
        }
    }

    @ViewBuilder private func emptyStates(shown: [AIModel], all: [AIModel]) -> some View {
                if narrowing && shown.isEmpty && !all.isEmpty {
                    ContentUnavailableView {
                        Label("No models match", systemImage: "line.3.horizontal.decrease")
                    } description: {
                        Text(filter == nil ? "Try another name." : "Show all models or try another name.")
                    } actions: {
                        if filter != nil { Button("Show all models") { withAnimation { filter = nil } } }
                    }
                    .listRowBackground(Color.clear)
                }
                if all.isEmpty && connections.loading.isEmpty && !sync.isLoadingKeys {
                    Section {
                        Text("Connect a provider to choose from the models available with your API key.")
                            .foregroundStyle(.secondary)
                        if let error = sync.keyErrorMessage { Text(error).font(.footnote).foregroundStyle(.red) }
                        if connections.accountID != "device" {
                            Button("Load account providers") { Task { await sync.refreshKeys() } }
                        }
                        ForEach(connections.errors.keys.sorted(), id: \.self) { id in
                            if let error = connections.errors[id] { Text(error).font(.footnote).foregroundStyle(.red) }
                        }
                    }
                }
                Section {
                    NavigationLink { ProvidersView(connections: connections, sync: sync) } label: {
                        Label("Connect a provider", systemImage: "plus.circle")
                    }
                }
    }

    private func header(_ title: String) -> some View {
        Text(title)
            .font(LumenType.section)
            .foregroundStyle(LumenPalette.muted)
            .textCase(nil)
    }

    /// Lumen's own choice, set apart from the list: what it does, and how many models it has to choose from.
    private func autoRow(count: Int) -> some View {
        Button {
            autoModel = true
            dismiss()
        } label: {
            HStack(spacing: 14) {
                Image(systemName: "sparkles")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(LumenPalette.ink)
                    .frame(width: 44, height: 44)
                    .background(LumenPalette.elevated, in: .rect(cornerRadius: 13, style: .continuous))
                    .symbolEffect(.bounce, value: autoModel)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Auto")
                        .font(.system(.headline, design: .rounded))
                        .foregroundStyle(LumenPalette.ink)
                    Text("Picks the best of your \(count) models for each message, and switches at once if one is slow or fails.")
                        .font(.footnote)
                        .foregroundStyle(LumenPalette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                Image(systemName: "checkmark")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(LumenPalette.ink)
                    .opacity(autoModel ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(autoModel ? LumenPalette.selection : LumenPalette.surface)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(autoModel ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("model-auto")
    }

    /// What to show, as one menu: the list stays a list, with no row of chips above it.
    private func filterMenu(_ available: [ModelFilter]) -> some View {
        Menu {
            Picker("Show", selection: $filter.animation(reduceMotion ? nil : .snappy(duration: 0.25))) {
                Label("All models", systemImage: "square.grid.2x2").tag(ModelFilter?.none)
                ForEach(available) { option in
                    Label(option.title, systemImage: option.symbol).tag(Optional(option))
                }
            }
        } label: {
            if let filter {
                Label(filter.title, systemImage: filter.symbol)
                    .labelStyle(.titleAndIcon)
                    .font(.subheadline.weight(.semibold))
            } else {
                Label("Filter", systemImage: "line.3.horizontal.decrease")
            }
        }
        .accessibilityLabel("Show")
        .accessibilityValue(filter?.title ?? "All models")
        .accessibilityIdentifier("modelFilter")
    }

    private func providerHeader(_ provider: AIProviderID, count: Int, open: Bool) -> some View {
        Button { toggle(provider) } label: {
            HStack(spacing: 10) {
                ProviderMark(id: provider.rawValue, name: provider.name)
                Text(provider.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(LumenPalette.ink)
                if provider.freeTier {
                    Text("Free")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(LumenPalette.muted)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(LumenPalette.elevated, in: .capsule)
                }
                Spacer(minLength: 4)
                Text(count, format: .number)
                    .font(.footnote.weight(.medium).monospacedDigit())
                    .foregroundStyle(LumenPalette.muted)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(LumenPalette.muted)
                    .rotationEffect(.degrees(open ? 90 : 0))
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .textCase(nil)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(provider.name)\(provider.freeTier ? ", free" : ""), \(count) \(count == 1 ? "model" : "models")")
        .accessibilityValue(open ? "Expanded" : "Collapsed")
        .accessibilityAddTraits([.isHeader, .isButton])
        .accessibilityIdentifier("modelProvider-" + provider.rawValue)
    }

    /// `place` names a shortcut list (Recent, Favourites) a model also appears in, so each row keeps its own identifier.
    private func row(_ model: AIModel, showProvider: Bool, health: ModelHealthSnapshot, favourites: Set<String>, place: String? = nil) -> some View {
        let selected = !autoModel && engine.selectedModel?.id == model.id && engine.selectedModel?.providerId == model.providerId
        let starred = favourites.contains(model.key)
        let measured = health.measured(model)
        let fast = ModelFilter.fast.includes(model, health: health, favourites: favourites)
        return Button { choose(model) } label: {
            HStack(spacing: 12) {
                if showProvider, let provider = model.provider {
                    ProviderMark(id: provider.rawValue, name: provider.name, size: 26)
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(model.name)
                            .font(selected ? .body.weight(.semibold) : .body)
                            .foregroundStyle(LumenPalette.ink)
                            .lineLimit(2)
                        if starred {
                            Image(systemName: "star.fill").font(.caption2).foregroundStyle(.yellow).accessibilityHidden(true)
                        }
                    }
                    ModelTraitsLine(model: model, fast: fast, provider: showProvider ? model.provider?.name : nil)
                }
                Spacer(minLength: 6)
                if let measured {
                    // How quickly it started answering on this iPhone, measured, not advertised.
                    Text(measured < 10 ? String(format: "%.1f s", measured) : String(format: "%.0f s", measured))
                        .font(.caption.weight(.medium).monospacedDigit())
                        .foregroundStyle(LumenPalette.muted)
                        .accessibilityLabel(String(format: "Starts answering in about %.1f seconds here", measured))
                }
                if selected {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(LumenPalette.ink)
                        .accessibilityHidden(true)
                }
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(selected ? LumenPalette.selection : LumenPalette.surface)
        .accessibilityIdentifier("model-" + (place.map { $0 + "-" } ?? "") + model.providerId + "-" + model.id)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .swipeActions(edge: .leading) {
            Button(starred ? "Unfavourite" : "Favourite", systemImage: starred ? "star.slash" : "star") { toggleFavourite(model) }.tint(.yellow)
        }
        .contextMenu {
            Button("Details", systemImage: "info.circle") { details = ModelDetailsTarget(model: model) }
            Button(starred ? "Remove from favourites" : "Add to favourites", systemImage: starred ? "star.slash" : "star") { toggleFavourite(model) }
        }
        .accessibilityAction(named: starred ? "Remove from favourites" : "Add to favourites") { toggleFavourite(model) }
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
        case .free: model.provider?.freeTier == true
        }
    }
}

/// What a model can do, in a few words: reads images, thinks first, fast here, long memory.
private struct ModelTraitsLine: View {
    let model: AIModel
    let fast: Bool
    let provider: String?
    private struct Part: Identifiable { let id: String; let symbol: String? }
    private var parts: [Part] {
        var parts: [Part] = []
        if let provider { parts.append(Part(id: provider, symbol: nil)) }
        if model.supportsImages { parts.append(Part(id: "Images", symbol: "photo")) }
        if model.thinks { parts.append(Part(id: "Thinks", symbol: "lightbulb")) }
        if fast { parts.append(Part(id: "Fast", symbol: "bolt")) }
        if (model.contextWindow ?? 0) >= 500_000 { parts.append(Part(id: "Long chats", symbol: "text.alignleft")) }
        if model.search == true { parts.append(Part(id: "Web", symbol: "globe")) }
        return parts
    }
    var body: some View {
        if !parts.isEmpty {
            HStack(spacing: 8) {
                ForEach(parts) { part in
                    if let symbol = part.symbol { Label(part.id, systemImage: symbol).labelStyle(.titleAndIcon) } else { Text(part.id) }
                }
            }
            .font(.caption)
            .foregroundStyle(LumenPalette.muted)
            .lineLimit(1)
            .accessibilityElement(children: .combine)
        }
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
        if let typical = model.provider?.typicalFirstToken { return (String(format: "About %.1f s", typical), "Typical for \(model.provider?.name ?? "this provider")") }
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
                ProviderMark(id: model.providerId, name: model.provider?.name ?? model.providerId, size: 52)
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.name)
                        .font(.system(.title3, design: .rounded, weight: .semibold))
                        .foregroundStyle(LumenPalette.ink)
                        .lineLimit(2)
                    Text((model.provider?.name ?? model.providerId) + (model.provider?.freeTier == true ? " · free with your key" : ""))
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
