import SwiftUI
import LumenCore

struct RootView: View {
    @Bindable var composer: DraftState
    @Bindable var engine: ChatEngine
    @Bindable var auth: AuthEngine
    @Bindable var connections: ProviderConnections
    @Bindable var sync: CloudChatSync
    @State private var path: [WorkspaceRoute] = []
    // The sidebar sits under the chat, which slides right to reveal it and follows your finger both ways
    // (as in the AI apps people know). sidebarOpen is the settled state; sidebarProgress (0…1) is where it is.
    @State private var sidebarOpen = false
    @State private var sidebarMounted = false
    @State private var sidebarProgress: CGFloat = 0
    /// The page open at the foot's tab bar: the chat, Projects or Library. Each keeps its own navigation.
    @State private var tab: LumenTab = .chat
    @State private var projectPath: [String] = []
    @State private var dragStart: CGFloat?
    @State private var dragDecided = false
    @GestureState private var dragging = false
    @State private var settingsOpen = false
    @State private var modelsOpen = false
    /// The quick switch under the title; its "All models" opens the full list.
    @State private var switcherOpen = false
    @State private var discardConfirmation = false
    private struct Inventory: Equatable { let account: String; let ids: Set<String> }
    private var inventory: Inventory { Inventory(account: engine.accountID, ids: Set(engine.savedConversations.map(\.id))) }
    private enum Destination { case new, temporary, conversation(Conversation), draft(String), newInProject(String), compose(ComposerRequest) }
    @Environment(LumenRequests.self) private var requests
    @Environment(Dictation.self) private var dictation
    @Environment(ReadAloud.self) private var readAloud
    @Environment(ReplyNotifier.self) private var notifier
    /// Siri, a Shortcut or a link's message, handed to the new chat's composer.
    @State private var handoff: ComposerRequest?
    @State private var projectEditor: ProjectEditorTarget?
    @AppStorage("lumen.autoModel") private var autoModel = false
    @State private var pendingDestination: Destination?
    @FocusState private var composerFocused: Bool
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            let width = min(geometry.size.width * 0.82, 340)
            ZStack(alignment: .leading) {
                if sidebarMounted {
                    SidebarView(
                        engine: engine,
                        composer: composer,
                        auth: auth,
                        newChat: requestNewChat,
                        search: {
                            setSidebar(false)
                            path.append(.search)
                        },
                        openDraft: { request(.draft($0)) },
                        selectConversation: requestOpenConversation,
                        settings: {
                            setSidebar(false)
                            settingsOpen = true
                        },
                        close: { setSidebar(false) },
                        projects: sync.projects
                    )
                    .frame(width: width)
                    .frame(maxHeight: .infinity)
                    .background(LumenPalette.canvas)
                    // A little parallax, so the sidebar seems to sit beneath the chat.
                    .offset(x: -width * 0.22 * max(0, 1 - sidebarProgress))
                    .allowsHitTesting(sidebarOpen)
                    .accessibilityHidden(!sidebarOpen)
                    .accessibilityIdentifier("sidebarPanel")
                }
                ZStack {
                NavigationStack(path: $path) {
                    ChatView(
                        composer: composer,
                        engine: engine,
                        connections: connections,
                        sync: sync,
                        focused: $composerFocused,
                        handoff: $handoff,
                        chooseModel: { modelsOpen = true },
                        selectVersion: requestOpenConversation
                    )
                    .navigationTitle(engine.isTemporary ? "Temporary chat" : engine.currentConversation.messages.isEmpty ? "Lumen" : engine.currentConversation.title)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        // Lumen draws its own glass at the system's 44-point size, so the pair on the right shares one capsule.
                        ToolbarItem(placement: .topBarLeading) { sidebarButton }
                            .sharedBackgroundVisibility(.hidden)
                        ToolbarItem(placement: .topBarTrailing) {
                            // A new, empty chat offers Temporary chat and has nothing to leave; a chat with messages
                            // offers New chat. A temporary chat keeps its lit eye, to show it and to leave it.
                            let fresh = engine.currentConversation.messages.isEmpty
                            let both = engine.isTemporary && !fresh
                            HStack(spacing: 0) {
                                if fresh || engine.isTemporary {
                                    LumenBarButton(title: engine.isTemporary ? "Leave temporary chat" : "Temporary chat",
                                                   symbol: engine.isTemporary ? "eye.slash.fill" : "eye.slash",
                                                   active: engine.isTemporary) {
                                        if engine.isTemporary { requestNewChat() }
                                        else { request(.temporary) }
                                    }
                                    .accessibilityIdentifier("newTemporaryChat")
                                    .accessibilityHint("Temporary chats are not added to your conversation history.")
                                }
                                if !fresh {
                                    LumenBarButton(title: "New chat", symbol: "square.and.pencil", action: requestNewChat)
                                        .accessibilityIdentifier("newChat")
                                        .keyboardShortcut("n", modifiers: .command)
                                }
                            }
                            .padding(.horizontal, both ? 3 : 0)
                            // Glass on the pair itself, sized by it, not a separately sized shape behind it.
                            .glassEffect(.regular, in: .capsule)
                        }
                        .sharedBackgroundVisibility(.hidden)
                        ToolbarItem(placement: .principal) {
                            // The model you're talking to: tap for a quick switch, with the full list one row away.
                            Button { switcherOpen = true } label: {
                                HStack(spacing: 5) {
                                    if autoModel {
                                        Image(systemName: "sparkles")
                                            .font(.footnote.weight(.semibold))
                                            .foregroundStyle(LumenPalette.muted)
                                            .accessibilityHidden(true)
                                    }
                                    Text(modelTitle)
                                        .font(.system(.body, design: .rounded, weight: .semibold))
                                        .foregroundStyle(LumenPalette.ink)
                                        .lineLimit(1)
                                        .accessibilityIdentifier("compactModelLabel")
                                    Image(systemName: "chevron.down")
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(LumenPalette.muted)
                                }
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityShowsLargeContentViewer {
                                Label(modelTitle, systemImage: "cpu")
                            }
                            .accessibilityLabel("Model: " + (autoModel ? "Auto" : engine.selectedModel?.name ?? "Not selected"))
                            .accessibilityHint("Shows Auto, your recent models and the full list.")
                            .accessibilityIdentifier("chooseModel")
                            .popover(isPresented: $switcherOpen, arrowEdge: .top) {
                                ModelSwitcher(engine: engine, connections: connections) {
                                    // After the panel has gone, so the sheet isn't refused mid-dismissal.
                                    Task { @MainActor in
                                        try? await Task.sleep(for: .milliseconds(350))
                                        modelsOpen = true
                                    }
                                }
                            }
                        }
                    }
                    .navigationDestination(for: WorkspaceRoute.self) { route in
                        switch route {
                        case .router: ProvidersView(connections: connections, sync: sync)
                        case .search, .archive: HistorySearchView(engine: engine, initialScope: route == .archive ? .archived : .active, select: requestOpenConversation)
                        case .library:
                            LibraryView(engine: engine) { id in
                                if let chat = engine.savedConversations.first(where: { $0.id == id }) { requestOpenConversation(chat) }
                            }
                        }
                    }
                }
                // The chat stays alive behind the other tabs, so a reply keeps streaming and its place is kept.
                .opacity(tab == .chat ? 1 : 0)
                .allowsHitTesting(tab == .chat)
                .accessibilityHidden(tab != .chat)

                if tab == .projects {
                    NavigationStack(path: $projectPath) {
                        ProjectsPage(engine: engine, projects: sync.projects, signedIn: auth.currentUser != nil,
                                     open: { projectPath.append($0) }, newProject: { projectEditor = .new() })
                            .modifier(TabBarRoom())
                            .toolbar {
                                ToolbarItem(placement: .topBarLeading) { sidebarButton }
                                    .sharedBackgroundVisibility(.hidden)
                            }
                            .navigationDestination(for: String.self) { id in
                                ProjectView(projectID: id, engine: engine, sync: sync,
                                            newChat: { request(.newInProject($0)) },
                                            openChat: requestOpenConversation,
                                            edit: { projectEditor = .edit($0) })
                            }
                    }
                    .transition(.opacity)
                }
                if tab == .library {
                    NavigationStack {
                        LibraryView(engine: engine) { id in
                            if let chat = engine.savedConversations.first(where: { $0.id == id }) { requestOpenConversation(chat) }
                        }
                        .modifier(TabBarRoom())
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) { sidebarButton }
                                .sharedBackgroundVisibility(.hidden)
                        }
                    }
                    .transition(.opacity)
                }
                }
                // The tab bar lies over the foot of the page, and each page leaves room for it (lumenTabBarRoom)
                // under its own bottom: a safe-area inset out here never reached inside the navigation stacks, so
                // the bar covered the composer. It steps aside for the keyboard and for pages opened from a tab.
                .environment(\.lumenTabBarRoom, showsTabBar ? LumenTabBar.room : 0)
                .overlay(alignment: .bottom) {
                    if showsTabBar {
                        LumenTabBar(selection: $tab, shortcuts: shortcuts) { tab in
                            switch tab {
                            case .chat: path.removeAll()
                            case .projects: projectPath.removeAll()
                            case .library: break
                            }
                        }
                            .ignoresSafeArea(.keyboard)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .animation(reduceMotion ? nil : .snappy(duration: 0.28), value: showsTabBar)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: tab)
                .allowsHitTesting(!sidebarOpen)
                .accessibilityHidden(sidebarOpen)
                .background(LumenPalette.canvas)
                .overlay {
                    if sidebarMounted {
                        // The chat dims as it moves aside, and tapping what's left of it closes the sidebar.
                        // Rounded like the screen's corners, with a hairline edge, so the chat reads as a card set
                        // aside. Drawn as an overlay rather than by clipping the chat, which would cost a frame per step.
                        Button { setSidebar(false) } label: {
                            RoundedRectangle(cornerRadius: 44, style: .continuous)
                                .fill(.black.opacity(0.2 * min(1, sidebarProgress)))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 44, style: .continuous)
                                        .strokeBorder(LumenPalette.stroke, lineWidth: 1)
                                        .opacity(min(1, sidebarProgress * 2))
                                }
                                .background {
                                    // Outside the card's corners, the sidebar's own colour (one even-odd shape: cheap).
                                    CardCorners(radius: 44)
                                        .fill(LumenPalette.canvas, style: FillStyle(eoFill: true))
                                        .opacity(min(1, sidebarProgress * 3))
                                }
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .ignoresSafeArea()
                        .allowsHitTesting(sidebarOpen)
                        .accessibilityLabel("Close sidebar")
                        .accessibilityIdentifier("closeSidebar")
                    }
                }
                // A soft shade along the chat's edge while the sidebar is out. (A shadow on the whole chat cost a frame
                // on every step of the slide.)
                .background(alignment: .leading) {
                    if sidebarMounted {
                        LinearGradient(colors: [.black.opacity(0.14 * min(1, sidebarProgress)), .clear], startPoint: .trailing, endPoint: .leading)
                            .frame(width: 22)
                            .offset(x: -22)
                            .ignoresSafeArea()
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .offset(x: width * sidebarProgress)
            }
            .simultaneousGesture(sidebarDrag(width: width, height: geometry.size.height), isEnabled: atTabRoot || sidebarOpen)
            .onChange(of: dragging) { _, active in
                // A drag the system took over (a scroll, a sheet) never ends normally: settle where it is.
                guard !active else { return }
                Task { @MainActor in
                    await Task.yield() // a drag that ended normally has settled in onEnded by now
                    guard dragStart != nil else { return }
                    dragStart = nil; dragDecided = false
                    setSidebar(sidebarProgress > 0.5)
                }
            }
            .sensoryFeedback(.impact(weight: .light), trigger: sidebarOpen)
        }
        .background(LumenPalette.canvas.ignoresSafeArea())
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { AppDiagnostics.phase(true, name: "active") } else if phase == .background { AppDiagnostics.phase(false, name: "background") }
            if phase == .active { sync.retry(); notifier.becameActive() }
            // A reply being written keeps going for a while after you leave, and Lumen tells you when it's done.
            else if phase == .background { dictation.stop(); readAloud.stop(); notifier.enteredBackground(); _ = composer.save(); _ = engine.checkpoint() }
        }
        .onChange(of: engine.isStreaming) { _, streaming in
            AppDiagnostics.streaming(streaming)
            if !streaming, engine.currentConversation.historyLoaded == false { Task { await sync.loadMessages(chatID: engine.currentConversation.id) } }
        }
        .sheet(isPresented: $settingsOpen) {
            SettingsView(composer: composer, engine: engine, auth: auth, connections: connections, sync: sync,
                         openConversation: { chat in
                             settingsOpen = false
                             requestOpenConversation(chat)
                         })
            .diagnosticsScreen("settings")
        }
        .sheet(isPresented: $modelsOpen) { ModelSheet(engine: engine, connections: connections, sync: sync).diagnosticsScreen("models") }
        .sheet(item: $projectEditor) { target in
            ProjectEditorSheet(target: target, sync: sync) { id in
                setSidebar(false)
                tab = .projects
                projectPath = [id]
            }
        }
        .sensoryFeedback(.selection, trigger: engine.selectedModel?.id)
        .onAppear { _ = engine.checkpoint(); restoreComposer(); cleanupAttachments(); takeRequest() }
        .onChange(of: requests.pending) { _, _ in takeRequest() }
        .onChange(of: requests.openChat) { _, _ in openNotifiedChat() }
        .onChange(of: inventory) { _, _ in openNotifiedChat() }
        .onChange(of: auth.hasRestored) { _, _ in takeRequest() }
        .onChange(of: inventory) { old, new in
            guard old.account == new.account, composer.accountID == new.account else { return }
            let removed = old.ids.subtracting(new.ids)
            if !removed.isEmpty, !composer.removeDrafts(conversationIDs: removed) { return }
            cleanupAttachments()
        }
        .onChange(of: composer.attachmentIDs) { _, _ in cleanupAttachments() }
        .onChange(of: engine.currentConversation.id) { _, _ in restoreComposer() }
        .onChange(of: engine.accountID) { _, _ in pendingDestination = nil; discardConfirmation = false; projectPath = []; projectEditor = nil; handoff = nil; restoreComposer(); takeRequest() }
        .onChange(of: engine.currentConversation.id) { _, _ in readAloud.stop() }
        .alert("Leave temporary chat?", isPresented: $discardConfirmation) {
            Button("Leave and clear", role: .destructive) {
                if let destination = pendingDestination { perform(destination) }
                pendingDestination = nil
            }
            Button("Cancel", role: .cancel) { pendingDestination = nil }
        } message: { Text("This temporary conversation and its drafts will be cleared from this iPhone.") }
    }

    /// On a tab's first page (not one opened from it), where the sidebar and the tab bar are offered.
    private var atTabRoot: Bool {
        switch tab {
        case .chat: path.isEmpty
        case .projects: projectPath.isEmpty
        case .library: true
        }
    }

    private var showsTabBar: Bool { atTabRoot && !composerFocused }

    /// The sidebar button at the top left of every tab's first page.
    private var sidebarButton: some View {
        LumenBarButton(title: "Open sidebar", symbol: "text.alignleft") { setSidebar(true) }
            .glassEffect(.regular, in: .circle)
            .accessibilityIdentifier("openSidebar")
    }

    /// What a touch and hold on a tab offers: your latest chats or projects, and a new one.
    private func shortcuts(_ tab: LumenTab) -> [LumenTabShortcut] {
        switch tab {
        case .chat:
            let recent = engine.historyConversations.filter { $0.archived != true }.prefix(3).map { chat in
                LumenTabShortcut(id: chat.id, title: chat.title, symbol: "bubble.left") { requestOpenConversation(chat) }
            }
            return Array(recent) + [LumenTabShortcut(id: "new-chat", title: "New chat", symbol: "square.and.pencil", action: requestNewChat)]
        case .projects:
            guard auth.currentUser != nil else { return [] }
            let recent = sync.projects.sorted { $0.updatedAt > $1.updatedAt }.prefix(3).map { project in
                LumenTabShortcut(id: project.id, title: project.name, symbol: "folder") {
                    self.tab = .projects
                    projectPath = [project.id]
                }
            }
            return Array(recent) + [LumenTabShortcut(id: "new-project", title: "New project", symbol: "plus") { projectEditor = .new() }]
        case .library:
            return []
        }
    }

    /// The provider's familiar name for the chosen model; the full model name is in the list and read by VoiceOver.
    private var modelTitle: String {
        if autoModel { return "Auto" }
        guard let model = engine.selectedModel else { return "Choose model" }
        switch model.providerId.lowercased() {
        case "gemini": return "Gemini"
        case "anthropic": return "Claude"
        case "openai": return "OpenAI"
        case "groq": return "Groq"
        default: return model.name
        }
    }

    /// Opens or closes the sidebar. `velocity` is the finger's speed when it let go (points per second), so a flick
    /// carries straight on into the spring instead of restarting from rest.
    private func setSidebar(_ open: Bool, velocity: CGFloat = 0, width: CGFloat = 340) {
        if open { composerFocused = false; sidebarMounted = true; AppDiagnostics.appeared("sidebar") } else { AppDiagnostics.disappeared("sidebar") }
        let target: CGFloat = open ? 1 : 0
        let remaining = target - sidebarProgress
        // The spring's initial velocity is measured in "whole changes per second".
        let relative = abs(remaining) > 0.02 ? max(-2, min(14, (velocity / max(width, 1)) / remaining)) : 0
        let animation: Animation? = reduceMotion ? .easeOut(duration: 0.18)
            : .interpolatingSpring(duration: open ? 0.38 : 0.32, bounce: 0, initialVelocity: relative)
        withAnimation(animation, completionCriteria: .logicallyComplete) {
            sidebarOpen = open
            sidebarProgress = open ? 1 : 0
        } completion: {
            if !sidebarOpen { sidebarMounted = false }
        }
    }

    /// A horizontal drag anywhere: right opens the sidebar, left closes it, following the finger; vertical
    /// drags are left to the scroll views. Where it lets go (and how fast) decides open or closed.
    private func sidebarDrag(width: CGFloat, height: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 10)
            .updating($dragging) { _, active, _ in active = true }
            .onChanged { gesture in
                let dx = gesture.translation.width, dy = gesture.translation.height
                if !dragDecided {
                    guard max(abs(dx), abs(dy)) >= 10 else { return }
                    dragDecided = true
                    let horizontal = abs(dx) > abs(dy) * 1.4
                    // A swipe along the tab bar moves between tabs; it doesn't open the sidebar.
                    let onTabBar = !sidebarOpen && showsTabBar && gesture.startLocation.y > height - 80
                    guard horizontal, !onTabBar, (sidebarOpen && dx < 0) || (!sidebarOpen && dx > 0 && atTabRoot) else { return }
                    dragStart = sidebarProgress
                    composerFocused = false
                    var instant = Transaction(); instant.disablesAnimations = true
                    withTransaction(instant) { sidebarMounted = true }
                }
                guard let start = dragStart else { return }
                let raw = start + dx / max(width, 1)
                // Past fully open the chat resists, like the end of a scroll, instead of stopping dead.
                let value = raw > 1 ? 1 + (1 - 1 / ((raw - 1) * 3 + 1)) * 0.05 : max(0, raw)
                var instant = Transaction(); instant.disablesAnimations = true
                withTransaction(instant) { sidebarProgress = value }
            }
            .onEnded { gesture in
                defer { dragStart = nil; dragDecided = false }
                guard let start = dragStart else { return }
                let projected = start + gesture.predictedEndTranslation.width / max(width, 1)
                setSidebar(projected > 0.5, velocity: gesture.velocity.width, width: width)
            }
    }

    private func cleanupAttachments() {
        guard composer.accountID == engine.accountID, composer.errorMessage == nil, composer.save() else { return }
        do { try engine.pruneAttachments(keepingDraftIDs: composer.attachmentReferences) }
        catch { engine.errorMessage = "Some unused attachment files could not be removed. Free storage and reopen Lumen to retry." }
    }

    private func restoreComposer() {
        composer.synchronize(accountID: engine.accountID, conversationID: engine.currentConversation.id, temporary: engine.isTemporary)
    }

    private func requestOpenConversation(_ chat: Conversation) {
        if engine.isTemporary, engine.versions(for: engine.currentConversation.id).contains(where: { $0.id == chat.id }) {
            perform(.conversation(chat))
        } else { request(.conversation(chat)) }
    }

    private func requestNewChat() { request(.new) }

    /// Carries out what Siri, a Shortcut or a link asked, once the account is known (so the message goes to
    /// the right account's new chat): close whatever is open and start a new chat with it.
    /// A tapped reply notification opens its chat (in the account it belongs to, once that account's chats are here).
    private func openNotifiedChat() {
        guard let link = requests.openChat, engine.accountID == link.accountID else { return }
        if engine.currentConversation.id == link.chatID { requests.openChat = nil; return }
        guard let chat = engine.savedConversations.first(where: { $0.id == link.chatID }) else { return }
        requests.openChat = nil
        settingsOpen = false; modelsOpen = false; switcherOpen = false; projectEditor = nil
        requestOpenConversation(chat)
    }

    private func takeRequest() {
        guard auth.hasRestored, engine.accountID == (auth.currentUser?.id ?? "device"), let next = requests.pending else { return }
        requests.pending = nil
        settingsOpen = false; modelsOpen = false; switcherOpen = false; projectEditor = nil
        request(.compose(next))
    }

    private func request(_ destination: Destination) {
        if engine.isTemporary && (composer.hasContent || !engine.currentConversation.messages.isEmpty) {
            pendingDestination = destination; discardConfirmation = true
        } else { perform(destination) }
    }

    private func perform(_ destination: Destination) {
        guard composer.save() else { return }
        let changed: Bool
        switch destination {
        case .new: changed = engine.startNewConversation()
        case .temporary: changed = engine.startTemporaryConversation()
        case .draft(let id):
            changed = engine.savedConversations.contains(where: { $0.id == id }) ? engine.selectConversation(id: id) : engine.startNewConversation(id: id)
        case .conversation(let chat): changed = engine.selectConversation(id: chat.id)
        case .newInProject(let id): changed = engine.startNewConversation(projectID: id)
        case .compose(let next):
            changed = engine.startNewConversation()
            if changed { handoff = next }
        }
        restoreComposer()
        // Every chat opens on the Chat tab, wherever it was chosen (a project, the Library, a tab's menu).
        if tab != .chat { tab = .chat }
        guard changed else { return }
        setSidebar(false); path.removeAll()
        let chat = engine.currentConversation
        // A new chat keeps the model you're using, even while the model list is being refreshed.
        if chat.messages.isEmpty, let current = engine.selectedModel, chat.selectedModelId == current.id,
           chat.selectedProviderId == nil || chat.selectedProviderId == current.providerId {
        } else if let model = connections.models.first(where: { $0.id == chat.selectedModelId && (chat.selectedProviderId == nil || $0.providerId == chat.selectedProviderId) }) {
            engine.selectModel(model)
        } else { engine.clearSelectedModel() }
        if !engine.isTemporary { Task { await sync.loadMessages(chatID: chat.id) } }
    }
}

/// The parts of a rectangle outside its rounded corners.
private struct CardCorners: Shape {
    let radius: CGFloat
    func path(in rect: CGRect) -> Path {
        var path = Path(rect)
        path.addRoundedRect(in: rect, cornerSize: CGSize(width: radius, height: radius), style: .continuous)
        return path
    }
}

/// Leaves room at the foot of a tab's first page for the tab bar, under the page's own bottom controls.
private struct TabBarRoom: ViewModifier {
    @Environment(\.lumenTabBarRoom) private var room
    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            Color.clear.frame(height: room).allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}
