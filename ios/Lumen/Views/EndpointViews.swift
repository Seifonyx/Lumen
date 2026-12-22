import SwiftUI
import LumenCore

/// One of your own servers: its address first, since a notebook's changes every session, then its key and models.
struct EndpointView: View {
    @Bindable var connections: ProviderConnections
    let isNew: Bool
    @State private var draft: CustomEndpoint
    /// Everything the last test found, with the models you had before it.
    @State private var found: [CustomModel]
    @State private var testing: Task<Void, Never>?
    @State private var result: TestResult?
    @State private var newModel = ""
    @State private var problem: String?
    @State private var removing = false
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool

    private enum TestResult: Equatable { case ready(Int), failed(String) }

    init(endpoint: CustomEndpoint?, connections: ProviderConnections) {
        self.connections = connections
        isNew = endpoint == nil
        let endpoint = endpoint ?? CustomEndpoint(name: "", baseURL: "")
        _draft = State(initialValue: endpoint)
        _found = State(initialValue: endpoint.models)
    }

    private var hasAddress: Bool { !draft.baseURL.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        Form {
            Section {
                TextField("Base URL", text: $draft.baseURL, prompt: Text("https://my-tunnel.trycloudflare.com"))
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focused)
                    .accessibilityIdentifier("endpointURL")
                TextField("Name", text: $draft.name, prompt: Text("Name, like Kaggle"))
                    .focused($focused)
                    .accessibilityIdentifier("endpointName")
                SecureField("API key (optional)", text: $draft.key)
                    .textContentType(.password)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focused)
                    .accessibilityIdentifier("endpointKey")
            } header: { Text("Server") } footer: {
                if let problem { Text(problem).foregroundStyle(.red) }
            }

            Section {
                Button { test() } label: {
                    HStack {
                        Text("Test connection")
                        if testing != nil { Spacer(); ProgressView() }
                    }
                }
                .disabled(!hasAddress || testing != nil)
                .accessibilityIdentifier("endpointTest")
                switch result {
                case .ready(let count):
                    Label(count == 1 ? "Connected, 1 model" : "Connected, \(count) models", systemImage: "checkmark.circle.fill")
                        .font(.footnote).foregroundStyle(.green)
                        .accessibilityIdentifier("endpointResult")
                case .failed(let message):
                    Label(message, systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(.red)
                        .accessibilityIdentifier("endpointResult")
                case nil: EmptyView()
                }
            }

            Section {
                ForEach(found) { model in
                    HStack(spacing: 12) {
                        Button { toggle(model) } label: {
                            Image(systemName: isUsed(model) ? "checkmark.circle.fill" : "circle")
                                .font(.title3)
                                .foregroundStyle(isUsed(model) ? LumenPalette.ink : LumenPalette.muted)
                                .frame(width: 32, height: 36)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Use \(model.id)")
                        .accessibilityAddTraits(isUsed(model) ? .isSelected : [])
                        .accessibilityIdentifier("endpointModel-" + model.id)
                        NavigationLink {
                            CustomModelView(model: binding(model.id))
                        } label: {
                            CustomModelLabel(model: model)
                        }
                    }
                }
                HStack {
                    TextField("Add a model ID", text: $newModel)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focused)
                        .onSubmit(addModel)
                        .accessibilityIdentifier("endpointModelID")
                    Button("Add", action: addModel)
                        .disabled(!CustomModel.validID(newModel.trimmingCharacters(in: .whitespaces)))
                }
            } header: { Text("Models") }

            if !isNew {
                Section { Button("Remove endpoint", role: .destructive) { removing = true } }
            }
        }
        .scrollContentBackground(.hidden)
        .background(LumenPalette.canvas)
        .navigationTitle(isNew ? "New endpoint" : draft.name)
        .diagnosticsScreen("endpoint")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save", action: save).disabled(!hasAddress).accessibilityIdentifier("endpointSave")
            }
        }
        .onChange(of: draft.baseURL) { problem = nil; result = nil }
        .onDisappear { testing?.cancel() }
        .confirmationDialog("Remove \(draft.name)?", isPresented: $removing, titleVisibility: .visible) {
            Button("Remove endpoint", role: .destructive) {
                connections.updateCustom { $0.endpoints.removeAll { $0.id == draft.id } }
                dismiss()
            }
        } message: { Text("Its address, key and models are removed on every device. Your chats stay.") }
    }

    private func isUsed(_ model: CustomModel) -> Bool { draft.models.contains { $0.id == model.id } }

    private func toggle(_ model: CustomModel) {
        if isUsed(model) { draft.models.removeAll { $0.id == model.id } } else { draft.models.append(model) }
    }

    private func binding(_ id: String) -> Binding<CustomModel> {
        Binding(get: { found.first { $0.id == id } ?? CustomModel(id: id) }, set: { model in
            if let index = found.firstIndex(where: { $0.id == id }) { found[index] = model }
            if let index = draft.models.firstIndex(where: { $0.id == id }) { draft.models[index] = model }
        })
    }

    private func addModel() {
        let id = newModel.trimmingCharacters(in: .whitespaces)
        guard CustomModel.validID(id) else { return }
        if !found.contains(where: { $0.id == id }) {
            let model = CustomModel(id: id)
            found.append(model)
            draft.models.append(model)
        }
        newModel = ""
    }

    private func test() {
        focused = false
        problem = nil
        result = nil
        let draft = self.draft
        testing = Task {
            defer { testing = nil }
            do {
                let models = try await EndpointTester().models(at: draft.baseURL, key: draft.key, name: draft.name.isEmpty ? "This server" : draft.name)
                guard !Task.isCancelled else { return }
                // What you set by hand stays; only new models take what the test found.
                let first = self.draft.models.isEmpty
                for model in models where !found.contains(where: { $0.id == model.id }) {
                    found.append(model)
                    if first && models.count <= 5 { self.draft.models.append(model) }
                }
                result = .ready(models.count)
            } catch {
                guard !Task.isCancelled else { return }
                result = .failed(error.localizedDescription)
            }
        }
    }

    private func save() {
        do {
            var endpoint = draft
            endpoint.baseURL = try CustomEndpoint.address(draft.baseURL)
            endpoint.key = draft.key.trimmingCharacters(in: .whitespacesAndNewlines)
            endpoint.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if endpoint.name.isEmpty { endpoint.name = URL(string: endpoint.baseURL)?.host ?? "Custom endpoint" }
            connections.updateCustom { custom in
                if let index = custom.endpoints.firstIndex(where: { $0.id == endpoint.id }) { custom.endpoints[index] = endpoint }
                else { custom.endpoints.append(endpoint) }
            }
            dismiss()
        } catch { problem = error.localizedDescription }
    }
}

/// A model you added, in a list: its ID and what it can do.
struct CustomModelLabel: View {
    let model: CustomModel
    private var traits: String {
        var traits: [String] = []
        if model.uncensored { traits.append("Uncensored") }
        if model.tools { traits.append("Tools") }
        if model.vision { traits.append("Images") }
        if let length = model.contextLength { traits.append("\(length / 1000)K") }
        return traits.joined(separator: " · ")
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(model.name ?? model.id).foregroundStyle(LumenPalette.ink).lineLimit(2)
            if !traits.isEmpty { Text(traits).font(.caption).foregroundStyle(LumenPalette.muted) }
        }
    }
}

/// What one of your models can do.
struct CustomModelView: View {
    @Binding var model: CustomModel
    var body: some View {
        Form {
            Section {
                Toggle("Uncensored", isOn: $model.uncensored).accessibilityIdentifier("modelUncensored")
            } footer: { Text("Auto never picks an uncensored model.") }
            Section {
                Toggle("Tools", isOn: $model.tools)
                Toggle("Images", isOn: $model.vision)
                Toggle("Streaming", isOn: $model.streaming)
                LabeledContent("Context length") {
                    TextField("Unknown", value: $model.contextLength, format: .number.grouping(.never))
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                }
            } header: { Text("What it can do") }
        }
        .scrollContentBackground(.hidden)
        .background(LumenPalette.canvas)
        .navigationTitle(model.name ?? model.id)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// OpenRouter lists only its free models here; any other one is added by its ID.
struct OpenRouterModelsSection: View {
    @Bindable var connections: ProviderConnections
    @State private var newModel = ""

    private var added: [(key: String, model: CustomModel)] {
        connections.models.filter { $0.providerId == "openrouter" && $0.addedByHand == true }
            .compactMap { model in connections.custom.models[model.key].map { (model.key, $0) } }
    }
    private var id: String { newModel.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        Section {
            ForEach(added, id: \.key) { item in
                NavigationLink {
                    CustomModelView(model: Binding(get: { connections.custom.models[item.key] ?? item.model },
                                                   set: { model in connections.updateCustom { $0.models[item.key] = model } }))
                } label: { CustomModelLabel(model: item.model) }
            }
            .onDelete { offsets in
                let keys = offsets.map { added[$0].key }
                connections.updateCustom { custom in for key in keys { custom.models[key] = nil } }
            }
            HStack {
                TextField("Add a model ID", text: $newModel, prompt: Text("author/model"))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit(add)
                    .accessibilityIdentifier("openrouterModelID")
                Button("Add", action: add)
                    .disabled(!CustomModel.validID(id) || !id.contains("/"))
                    .accessibilityIdentifier("openrouterModelAdd")
            }
        } header: { Text("Models by ID") } footer: {
            Text("Unless its ID ends in :free, a model added here uses your OpenRouter credit.")
        }
    }

    private func add() {
        guard CustomModel.validID(id), id.contains("/") else { return }
        let model = CustomModel(id: id, uncensored: AIModel(id: id, name: id, providerId: "openrouter").isUncensored)
        connections.updateCustom { custom in
            let key = "openrouter:" + model.id
            if custom.models[key]?.markOnly ?? true { custom.models[key] = model }
        }
        newModel = ""
    }
}
