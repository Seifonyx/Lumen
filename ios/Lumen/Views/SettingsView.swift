import SwiftUI
import LumenCore

struct SettingsView: View {
    @Bindable var composer: DraftState
    @Bindable var engine: ChatEngine
    @Bindable var auth: AuthEngine
    @Bindable var connections: ProviderConnections
    @Bindable var sync: CloudChatSync
    @Environment(\.dismiss) private var dismiss
    @AppStorage("lumen.appearance") private var appearance = "system"
    @AppStorage(ReplyNotifier.enabledKey) private var replyNotifications = true
    @Environment(AppUpdater.self) private var updater
    @State private var shownUpdate: AppUpdate?
    var openConversation: (Conversation) -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section("Account") {
                    if let user = auth.currentUser {
                        Label {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(user.displayName).font(.headline)
                                Text(AccountDisplay.email(user.email)).font(.subheadline).foregroundStyle(.secondary)
                            }
                        } icon: { Image(systemName: "person.crop.circle.fill").font(.title) }
                        Text(sync.status).font(.footnote).foregroundStyle(.secondary)
                        Button("Sign out", role: .destructive) { auth.signOut() }.accessibilityIdentifier("signOut")
                    } else {
                        Text("Sign in with the same Google account you use on the web to open your saved chats.")
                            .foregroundStyle(.secondary)
                        Button { Task { await auth.signIn() } } label: {
                            HStack {
                                Label("Sign in with Google", systemImage: "person.crop.circle.badge.checkmark")
                                if auth.isLoading { Spacer(); ProgressView() }
                            }
                        }
                        .disabled(auth.isLoading)
                        .accessibilityIdentifier("googleSignIn")
                    }
                    if let error = auth.errorMessage { Text(error).foregroundStyle(.red).font(.footnote) }
                    if let error = sync.errorMessage {
                        Text(error).foregroundStyle(.red).font(.footnote)
                        Button("Retry cloud sync") { sync.retry() }
                    }
                }
                if auth.currentUser != nil {
                    Section("Personalization") {
                        NavigationLink { PersonalizationView(sync: sync) } label: {
                            Label("Memory and instructions", systemImage: "brain.head.profile")
                        }
                        .accessibilityIdentifier("personalizationSettings")
                    }
                }
                Section("AI services") {
                    NavigationLink { ProvidersView(connections: connections, sync: sync) } label: {
                        Label("Providers", systemImage: "server.rack")
                    }.accessibilityIdentifier("providerSettings")
                }
                Section("Chats & data") {
                    NavigationLink {
                        HistorySearchView(engine: engine, initialScope: .archived) { chat in
                            dismiss()
                            openConversation(chat)
                        }
                    } label: {
                        Label("Archived chats", systemImage: "archivebox")
                    }
                    .accessibilityIdentifier("archivedChatsEntry")
                }
                Section("Appearance") {
                    Picker("Appearance", selection: $appearance) {
                        Text("System").tag("system")
                        Text("Light").tag("light")
                        Text("Dark").tag("dark")
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("appearancePicker")
                }
                Section {
                    Toggle(isOn: $replyNotifications) {
                        Label("When a reply finishes", systemImage: "bell.badge")
                    }
                    .accessibilityIdentifier("replyNotificationsToggle")
                } header: { Text("Notifications") } footer: {
                    Text("If you leave Lumen while it's writing, the reply keeps going for as long as iOS allows (usually under a minute) and you get a notification when it's ready.")
                }
                Section {
                    ShareLink(item: Diagnostics.shared.export() ?? Diagnostics.defaultDirectory) {
                        Label("Share diagnostics", systemImage: "waveform.path.ecg")
                    }
                } header: { Text("Diagnostics") } footer: {
                    Text("A record of speed, failures and freezes, kept on this iPhone for 7 days. It never includes your messages or keys.")
                }
                Section("About") {
                    LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                    LabeledContent("Build", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "")
                    if updater.enabled { UpdateRow { shownUpdate = $0 } }
                    NavigationLink("Acknowledgements") { AcknowledgementsView() }
                }
            }
            .task { await updater.checkIfDue(offering: false) }
            .sheet(item: $shownUpdate) { UpdateSheet(update: $0) }
            .scrollContentBackground(.hidden)
            .background(LumenPalette.canvas)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

struct ProvidersView: View {
    @Bindable var connections: ProviderConnections
    @Bindable var sync: CloudChatSync
    var body: some View {
        List {
            let connectedProviders = AIProviderID.allCases.filter { connections.connected.contains($0.rawValue) }
            if !connectedProviders.isEmpty {
                Section("Connected") { ForEach(connectedProviders) { providerRow($0) } }
            }
            Section {
                NavigationLink { SearchKeyView(connections: connections) } label: {
                    HStack {
                        Text("Tavily")
                        Spacer()
                        if connections.searchKey.isEmpty { Text("Not connected").font(.caption).foregroundStyle(LumenPalette.muted) }
                        else { Label("On", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.green) }
                    }
                }.accessibilityIdentifier("searchProvider")
            } header: { Text("Web search") } footer: { Text("Lets every model search the web. 1,000 free searches a month, no card.") }
            Section {
                ForEach(connections.custom.endpoints) { endpoint in
                    NavigationLink { EndpointView(endpoint: endpoint, connections: connections) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(endpoint.name)
                            Text(URL(string: endpoint.baseURL)?.host ?? endpoint.baseURL)
                                .font(.caption).foregroundStyle(LumenPalette.muted).lineLimit(1).truncationMode(.middle)
                        }
                    }
                    .accessibilityIdentifier("endpoint-" + endpoint.id)
                }
                NavigationLink { EndpointView(endpoint: nil, connections: connections) } label: { Label("Add an endpoint", systemImage: "plus") }
                    .accessibilityIdentifier("addEndpoint")
            } header: { Text("Custom endpoints") } footer: { Text("Ollama, LM Studio, vLLM or any server that speaks the OpenAI format.") }
            Section {
                ForEach(AIProviderID.allCases.filter { $0.freeTier && !connections.connected.contains($0.rawValue) }) { providerRow($0) }
            } header: { Text("Free to start") } footer: { Text("Each has a free plan or free models.") }
            Section {
                ForEach(AIProviderID.allCases.filter { !$0.freeTier && !connections.connected.contains($0.rawValue) }) { providerRow($0) }
            } header: { Text("Paid per use") } footer: {
                Text("Keys are saved in this iPhone's Keychain. Messages go directly to the provider that answers. Auto only ever starts a backup early on a free provider.")
            }
            if connections.accountID != "device" {
                Section {
                    Button("Load keys from my Lumen account") { Task { await sync.refreshKeys() } }
                    if let error = sync.keyErrorMessage { Text(error).font(.footnote).foregroundStyle(.red) }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(LumenPalette.canvas)
        .navigationTitle("Providers")
        .diagnosticsScreen("providers")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func providerRow(_ provider: AIProviderID) -> some View {
        NavigationLink { ProviderConnectionView(provider: provider, connections: connections) } label: {
            HStack {
                Text(provider.name)
                Spacer()
                if connections.loading.contains(provider.rawValue) { ProgressView() }
                else if connections.connected.contains(provider.rawValue) {
                    let count = connections.models.filter { $0.providerId == provider.rawValue }.count
                    Label(count == 1 ? "1 model" : "\(count) models", systemImage: "checkmark.circle.fill")
                        .font(.caption).foregroundStyle(.green)
                } else if connections.errors[provider.rawValue] != nil {
                    Label("Needs attention", systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.orange)
                } else {
                    Text("Not connected").font(.caption).foregroundStyle(LumenPalette.muted)
                }
            }
        }.accessibilityIdentifier("provider-" + provider.rawValue)
    }
}

/// The web search key, tried with one search when it's saved.
private struct SearchKeyView: View {
    @Bindable var connections: ProviderConnections
    @State private var key = ""
    @State private var checking = false
    @State private var problem: String?
    @FocusState private var focused: Bool

    var body: some View {
        Form {
            Section {
                SecureField("Tavily API key", text: $key)
                    .textContentType(.password)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focused)
                    .accessibilityIdentifier("searchKeyField")
                Button { connect() } label: {
                    HStack {
                        Text("Connect")
                        if checking { Spacer(); ProgressView() }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || checking)
                .accessibilityIdentifier("connectSearch")
                if let problem { Text(problem).font(.footnote).foregroundStyle(.red) }
                else if !connections.searchKey.isEmpty {
                    Label("Web search is on", systemImage: "checkmark.circle.fill").font(.footnote).foregroundStyle(.green).accessibilityIdentifier("searchConnected")
                }
            } header: { Text("API key") } footer: {
                Link(destination: WebSearcher.keyPage) { Label("Get a free Tavily key", systemImage: "arrow.up.right.square") }.font(.footnote)
            }
            if !connections.searchKey.isEmpty {
                Section {
                    Button("Remove saved key", role: .destructive) { connections.setSearchKey(""); key = "" }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(LumenPalette.canvas)
        .navigationTitle("Web search")
        .diagnosticsScreen("search-key")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { key = connections.searchKey }
    }

    private func connect() {
        focused = false
        problem = nil
        checking = true
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            defer { checking = false }
            do { _ = try await WebSearcher(key: key).search("Tavily") } catch WebSearcher.Failure.nothingFound, WebSearcher.Failure.usedUp {
                // The key itself is fine.
            } catch {
                problem = ((error as? WebSearcher.Failure) ?? .unavailable(0)).localizedDescription
                return
            }
            if !connections.setSearchKey(key) { problem = "This key could not be saved in Keychain. Unlock your iPhone and try again." }
        }
    }
}

private struct ProviderConnectionView: View {
    let provider: AIProviderID
    @Bindable var connections: ProviderConnections
    @State private var key = ""
    @State private var account = ""
    @State private var endpoint = ""
    @State private var removeConfirmation = false
    @FocusState private var keyFocused: Bool
    var body: some View {
        Form {
            Section {
                SecureField(provider.name + " API key", text: $key)
                    .textContentType(.password)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($keyFocused)
                    .accessibilityIdentifier("apiKeyField")
                if provider == .cloudflare {
                    TextField("Account ID", text: $account)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("providerAccountField")
                }
                if provider == .alibaba {
                    TextField("Endpoint (optional)", text: $endpoint, prompt: Text(AIProviderID.alibaba.base))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                }
                Button {
                    keyFocused = false
                    Task { await connections.connect(provider: provider, key: key, accountID: account, endpoint: endpoint) }
                } label: {
                    HStack {
                        Text("Connect and refresh models")
                        if connections.loading.contains(provider.rawValue) { Spacer(); ProgressView() }
                    }
                }
                .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || connections.loading.contains(provider.rawValue))
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("connectProvider")
                if let error = connections.errors[provider.rawValue] { Text(error).font(.footnote).foregroundStyle(.red) }
            } header: { Text("API key") } footer: {
                Link(destination: provider.keyPage) { Label("Get a \(provider.name) key", systemImage: "arrow.up.right.square") }
                    .font(.footnote)
            }
            if connections.connected.contains(provider.rawValue) {
                if provider == .openrouter { OpenRouterModelsSection(connections: connections) }
                Section {
                    LabeledContent("Available models", value: String(connections.models.filter { $0.providerId == provider.rawValue }.count))
                    Button("Remove saved key", role: .destructive) { removeConfirmation = true }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(LumenPalette.canvas)
        .navigationTitle(provider.name)
        .diagnosticsScreen("provider")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            key = connections.savedKey(provider: provider)
            account = connections.savedAccountID(provider: provider)
            endpoint = connections.savedEndpoint(provider: provider)
        }
        .confirmationDialog("Remove the \(provider.name) key from this iPhone?", isPresented: $removeConfirmation, titleVisibility: .visible) {
            Button("Remove key", role: .destructive) { connections.disconnect(provider: provider); key = "" }
        }
    }
}

/// How an account's email address is shown. The simulator QA account has to use an address on the Firestore
/// invite list (the rules are not changed for tests), so QA runs show a placeholder instead: the release
/// screenshots are published, and must never carry a real person's address.
@MainActor enum AccountDisplay {
    static func email(_ email: String) -> String {
        #if DEBUG && targetEnvironment(simulator)
        if DebugIntegration.enabled { return "native-qa@example.test" }
        #endif
        return email
    }
}
