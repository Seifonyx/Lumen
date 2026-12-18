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
    @State private var query = ""
    @AppStorage("lumen.autoModel") private var autoModel = false
    /// Favourite models, one "provider:model" per line, shown first.
    @AppStorage("lumen.favouriteModels") private var favouritesText = ""
    private var favourites: Set<String> { Set(favouritesText.split(separator: "\n").map(String.init)) }
    private var health: ModelHealthSnapshot { engine.health?.snapshot() ?? .empty }

    private func matches(_ model: AIModel) -> Bool {
        query.isEmpty || model.name.localizedCaseInsensitiveContains(query) || model.id.localizedCaseInsensitiveContains(query)
            || (model.provider?.name.localizedCaseInsensitiveContains(query) ?? false)
    }
    private func toggleFavourite(_ model: AIModel) {
        var next = favourites
        if next.contains(model.key) { next.remove(model.key) } else { next.insert(model.key) }
        favouritesText = next.sorted().joined(separator: "\n")
    }
    private func choose(_ model: AIModel) {
        autoModel = false
        engine.selectModel(model)
        dismiss()
    }

    var body: some View {
        NavigationStack {
            List {
                if query.isEmpty && !connections.models.isEmpty {
                    Section {
                        Button {
                            autoModel = true
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "sparkles").foregroundStyle(LumenPalette.accent).accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Auto").foregroundStyle(.primary)
                                    Text("The best and fastest of your models for each message. If one is slow or fails, another takes over.")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if autoModel { Image(systemName: "checkmark").bold().accessibilityLabel("Selected") }
                            }
                            .padding(.vertical, 5)
                        }
                        .accessibilityIdentifier("model-auto")
                    }
                }
                if sync.isLoadingKeys || !connections.loading.isEmpty {
                    HStack { ProgressView(); Text("Loading your models…").foregroundStyle(.secondary) }
                }
                let starred = connections.models.filter { favourites.contains($0.key) && matches($0) }
                if !starred.isEmpty {
                    Section("Favourites") {
                        ForEach(starred, id: \.key) { model in row(model, showProvider: true) }
                    }
                }
                ForEach(AIProviderID.allCases) { provider in
                    let models = connections.models.filter { $0.providerId == provider.rawValue && matches($0) }
                    if !models.isEmpty {
                        Section {
                            ForEach(models, id: \.key) { model in row(model, showProvider: false) }
                        } header: {
                            HStack {
                                Text(provider.name)
                                if provider.freeTier { Text("Free").font(.caption2.weight(.semibold)).foregroundStyle(LumenPalette.muted) }
                            }
                        }
                    }
                }
                if connections.models.isEmpty && connections.loading.isEmpty && !sync.isLoadingKeys {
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
            .searchable(text: $query, prompt: "Find a model or provider")
            .scrollContentBackground(.hidden)
            .background(LumenPalette.canvas)
            .navigationTitle("Models")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        // Full height: on a small iPhone half a sheet showed only Auto and one model, under the search field.
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private func row(_ model: AIModel, showProvider: Bool) -> some View {
        let selected = !autoModel && engine.selectedModel?.id == model.id && engine.selectedModel?.providerId == model.providerId
        let starred = favourites.contains(model.key)
        let fast = (health.measured(model) ?? model.provider?.typicalFirstToken ?? 9) < 0.9
        return Button { choose(model) } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(model.name).foregroundStyle(.primary)
                        if starred { Image(systemName: "star.fill").font(.caption2).foregroundStyle(.yellow).accessibilityHidden(true) }
                    }
                    ModelTraitsLine(model: model, fast: fast, provider: showProvider ? model.provider?.name : nil)
                }
                Spacer()
                if selected { Image(systemName: "checkmark").bold().accessibilityHidden(true) }
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("model-" + model.providerId + "-" + model.id)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .swipeActions(edge: .leading) {
            Button(starred ? "Unfavourite" : "Favourite", systemImage: starred ? "star.slash" : "star") { toggleFavourite(model) }.tint(.yellow)
        }
        .contextMenu {
            Button(starred ? "Remove from favourites" : "Add to favourites", systemImage: starred ? "star.slash" : "star") { toggleFavourite(model) }
        }
        .accessibilityAction(named: starred ? "Remove from favourites" : "Add to favourites") { toggleFavourite(model) }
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
