import SwiftUI
import LumenCore

/// What answers your messages, chosen from the composer's model chip. The tray opens halfway with everything most
/// messages need: Auto and your layouts as cards, then every model by provider (Favourites in the filter menu).
/// Search at its foot turns the list into one list of matches.
struct ModelTray: View {
    @Bindable var engine: ChatEngine
    @Bindable var connections: ProviderConnections
    @Bindable var sync: CloudChatSync
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) private var cardHeight: CGFloat = 104
    @State private var query = ""
    /// One filter at a time, from the menu at the top left.
    @State private var filter: ModelFilter?
    @State private var details: ModelDetailsTarget?
    /// Providers opened or closed by hand, against their default (see `isOpen`).
    @State private var toggled: Set<String> = []
    @State private var detent: PresentationDetent = .medium
    @State private var connecting = false
    @State private var editing: LayoutEditTarget?
    @State private var pendingDeletion: ModelLayout?
    @AppStorage("lumen.autoModel") private var autoModel = false
    @AppStorage("lumen.activeLayout") private var activeLayout = ""
    @AppStorage("lumen.layoutsJSON") private var layoutsText = ""
    /// Favourite models, one "provider:model" per line.
    @AppStorage("lumen.favouriteModels") private var favouritesText = ""

    private var favourites: Set<String> { Set(favouritesText.split(separator: "\n").map(String.init)) }
    private var layouts: [ModelLayout] { ModelLayouts.decode(layoutsText) }
    private var health: ModelHealthSnapshot { engine.health?.snapshot() ?? .empty }
    private var searching: Bool { !query.isEmpty }
    private var narrowing: Bool { searching || filter != nil }
    /// The layout in use, if it still exists.
    private var currentLayout: ModelLayout? { autoModel ? nil : layouts.first { $0.id == activeLayout } }
    private var modelInUse: AIModel? { autoModel || currentLayout != nil ? nil : engine.selectedModel }

    var body: some View {
        let health = self.health, favourites = self.favourites
        // Models the provider said are gone stay hidden, unless you starred or are using one.
        let all = connections.models.filter {
            !health.unavailable.contains($0.key) || favourites.contains($0.key) || $0 == engine.selectedModel
        }
        let shown = all.filter { matches($0, health, favourites) }
        // Favourites is always offered (it explains itself when empty); the rest only when some model fits.
        let available = ModelFilter.allCases.filter { option in
            option == .favourites || all.contains { option.includes($0, health: health, favourites: favourites) }
        }
        NavigationStack {
            List {
                if sync.isLoadingKeys || !connections.loading.isEmpty {
                    HStack(spacing: 10) { ProgressView(); Text("Loading your models…").foregroundStyle(LumenPalette.muted) }
                }
                if !searching && !all.isEmpty {
                    Section { modes(connected: all) }
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
                if searching {
                    if !shown.isEmpty {
                        Section {
                            ForEach(shown, id: \.key) { model in row(model, showProvider: true, health: health, favourites: favourites) }
                        } header: { header(shown.count == 1 ? "1 model" : "\(shown.count) models") }
                    }
                } else if !shown.isEmpty {
                    providerSections(shown: shown, total: all.count, health: health, favourites: favourites)
                }
                emptyStates(shown: shown, all: all)
            }
            .listSectionSpacing(10)
            .scrollContentBackground(.hidden)
            .background(LumenPalette.canvas)
            .searchable(text: $query, prompt: all.isEmpty ? "Search" : "Search \(all.count) models")
            .navigationTitle("Models")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !all.isEmpty { ToolbarItem(placement: .topBarLeading) { filterMenu(available) } }
                ToolbarItem(placement: .topBarTrailing) {
                    // Opens Providers, where API keys are connected: not a + that could read as "add a model".
                    Button("Providers", systemImage: "server.rack") { connecting = true }
                        .accessibilityIdentifier("modelsConnectProvider")
                }
                // Search at the tray's foot, where the thumb is.
                DefaultToolbarItem(kind: .search, placement: .bottomBar)
            }
            .navigationDestination(isPresented: $connecting) { ProvidersView(connections: connections, sync: sync) }
            .navigationDestination(item: $editing) { target in
                LayoutEditor(target: target, models: all, save: save, delete: { pendingDeletion = $0 })
            }
            .sensoryFeedback(.selection, trigger: filter)
            .sheet(item: $details) { target in
                ModelDetailsSheet(model: target.model, health: health, favourite: favourites.contains(target.model.key),
                                  toggleFavourite: { toggleFavourite(target.model) }, use: {
                    details = nil
                    choose(target.model)
                })
            }
            .alert("Delete layout?", isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } })) {
                Button("Delete", role: .destructive) {
                    if let layout = pendingDeletion { delete(layout) }
                    pendingDeletion = nil
                }
                Button("Cancel", role: .cancel) { pendingDeletion = nil }
            } message: { Text("Its models stay connected; only this order is removed.") }
        }
        // Half height first: Auto, your layouts and your models fit without scrolling. Pull up for every model.
        .presentationDetents([.medium, .large], selection: $detent)
        .presentationDragIndicator(.visible)
        .onChange(of: query) { _, text in
            if !text.isEmpty && detent != .large { withAnimation(reduceMotion ? nil : .snappy) { detent = .large } }
        }
        // A layout needs the room: its list, the wait, and the keyboard for its name.
        .onChange(of: editing) { _, target in
            if target != nil && detent != .large { withAnimation(reduceMotion ? nil : .snappy) { detent = .large } }
        }
    }

    // MARK: Auto and layouts

    /// Ways to answer, as cards in one row: Auto, each layout, then a new one.
    private func modes(connected: [AIModel]) -> some View {
        // Two whole cards across, never a sliver of a third: more layouts scroll in, a card at a time.
        ScrollView(.horizontal) {
            HStack(spacing: 10) {
                autoCard(count: connected.filter(\.allowedInAuto).count)
                ForEach(layouts) { layout in layoutCard(layout, connected: connected) }
                newLayoutCard
            }
            .scrollTargetLayout()
            .padding(.vertical, 4)
        }
        .contentMargins(.horizontal, 16, for: .scrollContent)
        .scrollTargetBehavior(.viewAligned)
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
    }

    private func card<Content: View>(selected: Bool, dashed: Bool = false, @ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: cardHeight, alignment: .topLeading)
            .containerRelativeFrame(.horizontal, count: 2, spacing: 10)
            .background(selected ? LumenPalette.selection : dashed ? Color.clear : LumenPalette.surface,
                        in: .rect(cornerRadius: LumenRadius.card, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: LumenRadius.card, style: .continuous)
                    .strokeBorder(selected ? LumenPalette.ink.opacity(0.35) : LumenPalette.stroke,
                                  style: StrokeStyle(lineWidth: selected ? 1.5 : 1, dash: dashed ? [5, 4] : []))
            }
            .contentShape(.rect(cornerRadius: LumenRadius.card, style: .continuous))
    }

    /// A way to answer reads as a tile, not a list row: its symbol in a disc above its name.
    private func cardTitle(_ title: String, symbol: String, selected: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                Image(systemName: symbol)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(selected ? LumenPalette.canvas : LumenPalette.ink)
                    .frame(width: 34, height: 34)
                    .background(selected ? LumenPalette.ink : LumenPalette.control, in: Circle())
                    .accessibilityHidden(true)
                Spacer(minLength: 2)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(LumenPalette.ink)
                        .accessibilityHidden(true)
                }
            }
            Text(title)
                .font(.system(.headline, design: .rounded))
                .foregroundStyle(LumenPalette.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
    }

    private func autoCard(count: Int) -> some View {
        Button {
            autoModel = true
            activeLayout = ""
            dismiss()
        } label: {
            card(selected: autoModel) {
                VStack(alignment: .leading, spacing: 2) {
                    cardTitle("Auto", symbol: "sparkles", selected: autoModel)
                    Text("Best of \(count)")
                        .font(.footnote)
                        .foregroundStyle(LumenPalette.muted)
                        .lineLimit(1)
                }
            }
        }
        .buttonStyle(LumenPressStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Auto")
        .accessibilityValue("Picks the best of your \(count) models for each message")
        .accessibilityAddTraits(autoModel ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("model-auto")
    }

    private func layoutCard(_ layout: ModelLayout, connected: [AIModel]) -> some View {
        let models = layout.available(in: connected)
        let selected = currentLayout?.id == layout.id
        return Button { choose(layout, models: models) } label: {
            card(selected: selected) {
                VStack(alignment: .leading, spacing: 4) {
                    cardTitle(layout.name, symbol: "square.3.layers.3d", selected: selected)
                    if models.isEmpty {
                        Text("None of its models are connected")
                            .font(.footnote)
                            .foregroundStyle(LumenPalette.muted)
                            .lineLimit(2)
                    } else {
                        // The order it tries them in, as the providers' marks.
                        HStack(spacing: 3) {
                            ForEach(Array(models.prefix(3).enumerated()), id: \.offset) { index, model in
                                if index > 0 {
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 8, weight: .bold))
                                        .foregroundStyle(LumenPalette.muted)
                                }
                                ProviderMark(id: model.providerId, name: model.providerName, size: 20)
                            }
                            Text(models.count == 1 ? "1 model" : "\(models.count) models")
                                .font(.caption)
                                .foregroundStyle(LumenPalette.muted)
                                .padding(.leading, 4)
                                .lineLimit(1)
                        }
                    }
                }
            }
        }
        .buttonStyle(LumenPressStyle())
        .disabled(models.isEmpty)
        .contextMenu {
            Button("Edit layout", systemImage: "pencil") { editing = LayoutEditTarget(layout: layout, isNew: false) }
            Button("Delete layout", systemImage: "trash", role: .destructive) { pendingDeletion = layout }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(layout.name + " layout")
        .accessibilityValue(models.isEmpty ? "None of its models are connected" : models.map(\.name).joined(separator: ", then "))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(named: "Edit layout") { editing = LayoutEditTarget(layout: layout, isNew: false) }
        .accessibilityIdentifier("layout-" + layout.id)
    }

    private var newLayoutCard: some View {
        Button {
            editing = LayoutEditTarget(layout: ModelLayout(name: "", models: modelInUse.map { [$0.key] } ?? []), isNew: true)
        } label: {
            card(selected: false, dashed: true) {
                cardTitle("New layout", symbol: "plus", selected: false)
            }
        }
        .buttonStyle(LumenPressStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("New layout")
        .accessibilityHint("Choose models to try in order, each one a fallback for the one before.")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("newLayout")
    }

    // MARK: Choosing

    private func choose(_ model: AIModel) {
        autoModel = false
        activeLayout = ""
        engine.selectModel(model)
        dismiss()
    }

    private func choose(_ layout: ModelLayout, models: [AIModel]) {
        autoModel = false
        activeLayout = layout.id
        if let first = models.first { engine.selectModel(first) }
        dismiss()
    }

    private func save(_ layout: ModelLayout) {
        var next = layouts
        if let index = next.firstIndex(where: { $0.id == layout.id }) { next[index] = layout } else { next.append(layout) }
        layoutsText = ModelLayouts.encode(next)
        sync.saveLayouts()
    }

    private func delete(_ layout: ModelLayout) {
        layoutsText = ModelLayouts.encode(layouts.filter { $0.id != layout.id })
        sync.saveLayouts()
        if activeLayout == layout.id { activeLayout = "" }
        if editing?.id == layout.id { editing = nil }
    }

    private func toggleFavourite(_ model: AIModel) {
        var next = favourites
        if next.contains(model.key) { next.remove(model.key) } else { next.insert(model.key) }
        favouritesText = next.sorted().joined(separator: "\n")
    }

    // MARK: Lists

    private func matches(_ model: AIModel, _ health: ModelHealthSnapshot, _ favourites: Set<String>) -> Bool {
        let text = query.isEmpty || model.name.localizedCaseInsensitiveContains(query) || model.id.localizedCaseInsensitiveContains(query)
            || model.providerName.localizedCaseInsensitiveContains(query)
        return text && (filter?.includes(model, health: health, favourites: favourites) ?? true)
    }

    /// Open by default while filtering, when the whole list is short, or for the provider in use.
    private func isOpen(_ provider: AIProviderID, total: Int) -> Bool {
        let standard = narrowing || total <= 40
        return standard != toggled.contains(provider.rawValue)
    }

    private func toggle(_ provider: AIProviderID) {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.3)) {
            if toggled.contains(provider.rawValue) { toggled.remove(provider.rawValue) } else { toggled.insert(provider.rawValue) }
        }
    }

    /// Each provider is its own card: its name heads the card, its models follow, so where one provider ends and
    /// the next begins is never in doubt, open or closed. Providers you use come first.
    @ViewBuilder private func providerSections(shown: [AIModel], total: Int, health: ModelHealthSnapshot, favourites: Set<String>) -> some View {
        let groups = Dictionary(grouping: shown, by: \.providerId)
        let inUse = engine.selectedModel?.providerId
        let order = (AIProviderID.allCases + [.custom]).filter { groups[$0.rawValue] != nil }.enumerated().sorted { lhs, rhs in
            let left = lhs.element.rawValue == inUse ? 0 : 1, right = rhs.element.rawValue == inUse ? 0 : 1
            return left == right ? lhs.offset < rhs.offset : left < right
        }.map(\.element)
        ForEach(Array(order.enumerated()), id: \.element) { index, provider in
            let models = groups[provider.rawValue] ?? []
            let open = isOpen(provider, total: total)
            Section {
                providerHeader(provider, models: models, open: open, inUse: inUse == provider.rawValue ? modelInUse : nil)
                    .listRowBackground(LumenPalette.elevated)
                    .listRowSeparator(open ? .visible : .hidden, edges: .bottom)
                    .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                if open {
                    ForEach(models, id: \.key) { model in row(model, showProvider: false, health: health, favourites: favourites) }
                }
            } header: {
                // One label where the ways to answer end and the providers begin.
                if index == 0 { header("Providers").padding(.top, 6) }
            }
        }
    }

    @ViewBuilder private func emptyStates(shown: [AIModel], all: [AIModel]) -> some View {
        if filter == .favourites && shown.isEmpty && !searching && !all.isEmpty {
            ContentUnavailableView {
                Label("No favourites yet", systemImage: "star")
            } description: {
                Text("Swipe left on a model, or touch and hold it, to add it to your favourites.")
            } actions: {
                Button("Show all models") { withAnimation { filter = nil } }
            }
            .listRowBackground(Color.clear)
        } else if narrowing && shown.isEmpty && !all.isEmpty {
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
                Text("Connect a provider in Providers, at the top right, to choose from the models your API key offers.")
                    .foregroundStyle(LumenPalette.muted)
                if let error = sync.keyErrorMessage { Text(error).font(.footnote).foregroundStyle(.red) }
                if connections.accountID != "device" {
                    Button("Load account providers") { Task { await sync.refreshKeys() } }
                }
                ForEach(connections.errors.keys.sorted(), id: \.self) { id in
                    if let error = connections.errors[id] { Text(error).font(.footnote).foregroundStyle(.red) }
                }
            }
        }
    }

    private func header(_ title: String) -> some View {
        Text(title)
            .font(LumenType.section)
            .foregroundStyle(LumenPalette.muted)
            .textCase(nil)
    }

    /// What to show, as one menu at the top left: the list stays a list, with no row of chips above it.
    private func filterMenu(_ available: [ModelFilter]) -> some View {
        Menu {
            Picker("Show", selection: $filter.animation(reduceMotion ? nil : .snappy(duration: 0.25))) {
                Label("All models", systemImage: "square.grid.2x2").tag(ModelFilter?.none)
                ForEach(available) { option in
                    Label(option.title, systemImage: option.symbol).tag(Optional(option))
                }
            }
        } label: {
            Label(filter?.title ?? "Filter", systemImage: filter == nil ? "line.3.horizontal.decrease" : filter!.symbol)
        }
        .accessibilityLabel("Show")
        .accessibilityValue(filter?.title ?? "All models")
        .accessibilityIdentifier("modelFilter")
    }

    private func providerHeader(_ provider: AIProviderID, models: [AIModel], open: Bool, inUse: AIModel?) -> some View {
        let count = models.count
        return Button { toggle(provider) } label: {
            HStack(spacing: 12) {
                ProviderMark(id: provider.rawValue, name: provider.name, size: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(provider.name)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(LumenPalette.ink)
                        .lineLimit(1)
                    // The model in use, said where its provider is, without opening the whole list.
                    if let inUse {
                        Label(ModelNames.short(inUse.name), systemImage: "checkmark")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(LumenPalette.muted)
                            .lineLimit(1)
                    }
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
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(provider.name), \(count) \(count == 1 ? "model" : "models")" + (inUse.map { ", using \($0.name)" } ?? ""))
        .accessibilityValue(open ? "Expanded" : "Collapsed")
        .accessibilityAddTraits([.isHeader, .isButton])
        .accessibilityIdentifier("modelProvider-" + provider.rawValue)
    }

    private func row(_ model: AIModel, showProvider: Bool, health: ModelHealthSnapshot, favourites: Set<String>) -> some View {
        let selected = modelInUse?.id == model.id && modelInUse?.providerId == model.providerId
        let starred = favourites.contains(model.key)
        let measured = health.measured(model)
        let back = health.limitedUntil(model)
        let fast = ModelFilter.fast.includes(model, health: health, favourites: favourites)
        return Button { choose(model) } label: {
            HStack(spacing: 12) {
                if showProvider {
                    ProviderMark(id: model.providerId, name: model.providerName, size: 30)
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
                    ModelTraitsLine(model: model, fast: fast, provider: showProvider || model.providerId == AIProviderID.custom.rawValue ? model.providerName : nil,
                                    free: model.isFree && model.providerId != AIProviderID.custom.rawValue)
                }
                Spacer(minLength: 6)
                if let back {
                    // Its free messages are used up: when they come back.
                    Text("Back " + UsageLimit(until: back, daily: true).when())
                        .font(.caption.weight(.medium))
                        .foregroundStyle(LumenPalette.muted)
                        .accessibilityLabel("Free messages used up, back " + UsageLimit(until: back, daily: true).when())
                } else if let measured {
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
            .padding(.vertical, 4)
            .padding(.leading, showProvider ? 0 : 42)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(selected ? LumenPalette.selection : LumenPalette.surface)
        .accessibilityIdentifier("model-" + model.providerId + "-" + model.id)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityValue(starred ? "Favourite" : "")
        .swipeActions(edge: .leading) {
            Button(starred ? "Unfavourite" : "Favourite", systemImage: starred ? "star.slash" : "star") { toggleFavourite(model) }.tint(.yellow)
        }
        .contextMenu {
            Button("Details", systemImage: "info.circle") { details = ModelDetailsTarget(model: model) }
            Button(starred ? "Remove from favourites" : "Add to favourites", systemImage: starred ? "star.slash" : "star") { toggleFavourite(model) }
            Button(model.isUncensored ? "Not uncensored" : "Mark as uncensored", systemImage: "tag") {
                connections.setUncensored(!model.isUncensored, for: model)
            }
        }
        .accessibilityAction(named: starred ? "Remove from favourites" : "Add to favourites") { toggleFavourite(model) }
    }
}

// MARK: - Layouts

struct LayoutEditTarget: Identifiable, Hashable {
    let layout: ModelLayout
    let isNew: Bool
    var id: String { layout.id }
}

/// A layout: a name, the models to try in order (drag to reorder), and when to move on to the next one.
struct LayoutEditor: View {
    let target: LayoutEditTarget
    let models: [AIModel]
    let save: (ModelLayout) -> Void
    let delete: (ModelLayout) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft: ModelLayout
    /// The list of models to add, open right under the order (no page or sheet over the tray, which could lose taps).
    @State private var adding = false
    @State private var addQuery = ""
    @FocusState private var naming: Bool

    init(target: LayoutEditTarget, models: [AIModel], save: @escaping (ModelLayout) -> Void, delete: @escaping (ModelLayout) -> Void) {
        self.target = target
        self.models = models
        self.save = save
        self.delete = delete
        _draft = State(initialValue: target.layout)
    }

    private var name: String { draft.name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var valid: Bool { !name.isEmpty && !draft.models.isEmpty }
    private func model(_ key: String) -> AIModel? { models.first { $0.key == key } }
    /// Connected models not in the layout yet, narrowed by the search.
    private var addable: [AIModel] {
        let rest = models.filter { !draft.models.contains($0.key) }
        let query = addQuery.trimmingCharacters(in: .whitespaces)
        return query.isEmpty ? rest : rest.filter {
            $0.name.localizedCaseInsensitiveContains(query) || $0.providerName.localizedCaseInsensitiveContains(query)
        }
    }
    private func add(_ model: AIModel) {
        withAnimation(.snappy) {
            draft.models.append(model.key)
            adding = false
            addQuery = ""
        }
    }

    var body: some View {
        List {
            Section {
                TextField("Coding, Quick answers…", text: $draft.name)
                    .font(.system(.headline, design: .rounded))
                    .focused($naming)
                    .submitLabel(.done)
                    .accessibilityLabel("Name")
                    .accessibilityIdentifier("layoutName")
            } header: { Text("Name") }

            Section {
                ForEach(Array(draft.models.enumerated()), id: \.element) { index, key in
                    HStack(spacing: 12) {
                        Text("\(index + 1)")
                            .font(.footnote.weight(.bold).monospacedDigit())
                            .foregroundStyle(LumenPalette.ink)
                            .frame(width: 24, height: 24)
                            .background(LumenPalette.elevated, in: .circle)
                            .accessibilityHidden(true)
                        if let model = model(key) {
                            ProviderMark(id: model.providerId, name: model.providerName)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(model.name).foregroundStyle(LumenPalette.ink).lineLimit(2)
                                Text(model.providerName).font(.footnote).foregroundStyle(LumenPalette.muted)
                            }
                        } else {
                            Text("A model that isn't connected now").foregroundStyle(LumenPalette.muted)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(index + 1). " + (model(key).map { "\($0.name), \($0.providerName)" } ?? "Not connected"))
                    .accessibilityIdentifier("layoutStep-\(index)")
                }
                .onMove { draft.models.move(fromOffsets: $0, toOffset: $1) }
                .onDelete { draft.models.remove(atOffsets: $0) }
                if draft.models.count < ModelLayout.maxModels && !adding {
                    Button {
                        naming = false
                        withAnimation(.snappy) { adding = true }
                    } label: {
                        Label(draft.models.isEmpty ? "Add a model" : "Add a fallback", systemImage: "plus")
                    }
                    .accessibilityIdentifier("layoutAddModel")
                }
            } header: {
                Text("Try in order")
            } footer: {
                Text(draft.models.count > 1 ? "The first answers. Drag to change the order." : "Add a fallback for when the first one is slow or fails.")
            }

            if adding {
                Section {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass").foregroundStyle(LumenPalette.muted).accessibilityHidden(true)
                        TextField("Search models", text: $addQuery)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .submitLabel(.search)
                            .accessibilityIdentifier("layoutSearch")
                    }
                    ForEach(addable, id: \.key) { model in
                        Button { add(model) } label: {
                            HStack(spacing: 12) {
                                ProviderMark(id: model.providerId, name: model.providerName, size: 30)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(model.name).foregroundStyle(LumenPalette.ink).lineLimit(2)
                                    Text(model.providerName).font(.footnote).foregroundStyle(LumenPalette.muted)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "plus.circle").foregroundStyle(LumenPalette.muted).accessibilityHidden(true)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Adds it to the end of the order")
                        .accessibilityIdentifier("layoutPick-" + model.providerId + "-" + model.id)
                    }
                    if addable.isEmpty {
                        Text(addQuery.isEmpty ? "Every connected model is in this layout." : "No models match “\(addQuery)”.")
                            .foregroundStyle(LumenPalette.muted)
                    }
                } header: {
                    HStack {
                        Text(draft.models.isEmpty ? "Add a model" : "Add a fallback")
                        Spacer()
                        Button("Cancel") { withAnimation(.snappy) { adding = false; addQuery = "" } }
                            .font(.footnote.weight(.semibold))
                            .textCase(nil)
                            .accessibilityIdentifier("layoutCancelAdd")
                    }
                }
            }

            Section {
                Picker("It hasn't started after", selection: $draft.moveOnAfter) {
                    ForEach(ModelLayout.waits, id: \.self) { seconds in Text("\(seconds) seconds").tag(seconds) }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("layoutWait")
                Toggle("It fails or hits a limit", isOn: $draft.moveOnFailure)
                    .accessibilityIdentifier("layoutMoveOnFailure")
            } header: {
                Text("Move to the next one when")
            } footer: {
                Text("Each reply says which model answered, and why it moved on.")
            }

            if !target.isNew {
                Section {
                    Button("Delete layout", role: .destructive) { delete(draft) }
                        .accessibilityIdentifier("deleteLayout")
                }
            }
        }
        // Reorder handles on the models, always: the order is the point of a layout.
        .environment(\.editMode, .constant(.active))
        .scrollContentBackground(.hidden)
        .background(LumenPalette.canvas)
        .navigationTitle(target.isNew ? "New layout" : (name.isEmpty ? "Layout" : name))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    var layout = draft
                    layout.name = name
                    save(layout)
                    dismiss()
                }
                .fontWeight(.semibold)
                .disabled(!valid)
                .accessibilityIdentifier("saveLayout")
            }
        }
        .onAppear { if target.isNew && draft.name.isEmpty { naming = true } }
    }
}
