import SwiftUI
import LumenCore

/// What the sidebar shows: your chats, your projects, or the files and photos from your chats.
enum SidebarTab: String, CaseIterable, Identifiable {
    case chats, projects, library
    var id: Self { self }
    var title: String {
        switch self {
        case .chats: "Chats"
        case .projects: "Projects"
        case .library: "Library"
        }
    }
    var symbol: String {
        switch self {
        case .chats: "bubble.left.and.bubble.right"
        case .projects: "folder"
        case .library: "books.vertical"
        }
    }
    var selectedSymbol: String { symbol + ".fill" }
}

struct SidebarView: View {
    @Bindable var engine: ChatEngine
    @Bindable var composer: DraftState
    @Bindable var auth: AuthEngine
    @Binding var tab: SidebarTab
    var newChat: () -> Void
    var search: () -> Void
    var openDraft: (String) -> Void
    var selectConversation: (Conversation) -> Void
    var settings: () -> Void
    var close: () -> Void
    var projects: [LumenProject] = []
    var signedIn = false
    var openProject: (String) -> Void = { _ in }
    var newProject: () -> Void = {}
    private var projectIDs: Set<String> { Set(projects.map(\.id)) }
    /// Chats in a project are listed inside it, as on the web; a chat whose project is gone shows here.
    private var looseConversations: [Conversation] {
        engine.historyConversations.filter { $0.archived != true && ($0.projectId == nil || !projectIDs.contains($0.projectId!)) }
    }
    @AccessibilityFocusState private var headingFocused: Bool
    @State private var pendingDeletion: Conversation?
    @State private var renaming: Conversation?
    @State private var sectionEditor: SectionEditorTarget?
    @State private var pendingSectionDeletion: ChatSection?
    @State private var dropTarget: String?
    @Namespace private var tabSpace
    /// Sections you folded away, one id per line; kept on this iPhone.
    @AppStorage("lumen.collapsedSections") private var collapsedText = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var collapsed: Set<String> { Set(collapsedText.split(separator: "\n").map(String.init)) }
    private static let looseDropID = "lumen.loose-chats"

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Group {
                switch tab {
                case .chats: chatsTab
                case .projects: projectsTab
                case .library:
                    LibraryPanel(engine: engine) { id in
                        if let chat = engine.savedConversations.first(where: { $0.id == id }) { selectConversation(chat) }
                    }
                }
            }
            .id(tab)
            .transition(.opacity)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            // Each list scrolls on under the bar's glass.
            .safeAreaInset(edge: .bottom, spacing: 0) { bottomBar }
        }
        .background(LumenPalette.canvas)
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape, close)
        .onAppear { headingFocused = true }
        .sheet(item: $renaming) { RenameConversationSheet(chat: $0, engine: engine) }
        .sheet(item: $sectionEditor) { SectionEditorSheet(target: $0, engine: engine) }
        .onChange(of: engine.accountID) { _, _ in renaming = nil; pendingDeletion = nil; sectionEditor = nil; pendingSectionDeletion = nil }
        .alert("Delete section?", isPresented: Binding(get: { pendingSectionDeletion != nil }, set: { if !$0 { pendingSectionDeletion = nil } })) {
            Button("Delete section", role: .destructive) {
                if let section = pendingSectionDeletion { withAnimation(.snappy) { _ = engine.deleteSection(id: section.id) } }
                pendingSectionDeletion = nil
            }
            Button("Cancel", role: .cancel) { pendingSectionDeletion = nil }
        } message: { Text("Its chats move back to Recents.") }
        .alert("Delete chat?", isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } })) {
            Button("Delete", role: .destructive) {
                if let chat = pendingDeletion { _ = engine.deleteConversation(id: chat.id) }
                pendingDeletion = nil
                close()
            }
            Button("Cancel", role: .cancel) { pendingDeletion = nil }
        } message: { Text("This removes the conversation and its versions. Uploaded file originals stay in your account until you delete the account.") }
    }

    // MARK: Header

    /// The tab's name, with search and you (Settings) at the top, in reach of the eye rather than the thumb.
    private var header: some View {
        HStack(spacing: 10) {
            Text(tab.title)
                .font(.system(.title, design: .rounded, weight: .bold))
                .foregroundStyle(LumenPalette.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($headingFocused)
                .contentTransition(.opacity)
            Spacer(minLength: 8)
            Button(action: search) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(LumenPalette.ink)
                    .frame(width: 44, height: 44)
                    .contentShape(.circle)
            }
            .buttonStyle(LumenPressStyle())
            .glassEffect(.regular, in: .circle)
            .accessibilityLabel("Search chats")
            .accessibilityHint("Finds chats by their names and messages.")
            .accessibilityIdentifier("sidebarSearchButton")

            Button(action: settings) {
                Text(initial)
                    .font(.system(.subheadline, design: .rounded, weight: .bold))
                    .foregroundStyle(LumenPalette.ink)
                    .frame(width: 44, height: 44)
                    .contentShape(.circle)
            }
            .buttonStyle(LumenPressStyle())
            // Glass on the button, not inside its label: interactive glass in a label took the touch and the
            // button never fired.
            .glassEffect(.regular, in: .circle)
            .accessibilityLabel((auth.currentUser?.displayName).map { "\($0), Settings" } ?? "Settings")
            .accessibilityIdentifier("openSettings")
        }
        .padding(.leading, LumenSpacing.screen)
        .padding(.trailing, 16)
        .padding(.top, 10)
        .padding(.bottom, 10)
    }

    // MARK: Chats

    private var chatsTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                if !composer.savedDrafts.isEmpty {
                    groupTitle("Drafts")
                    ForEach(composer.savedDrafts) { draft in
                        plainRow(draft.text.isEmpty ? "Attachment draft" : String(draft.text.prefix(48)), icon: "pencil.line") { openDraft(draft.conversationID) }
                            .accessibilityIdentifier("draft-" + draft.conversationID)
                            .contextMenu {
                                Button("Delete draft", role: .destructive) {
                                    if composer.removeDrafts(conversationIDs: [draft.conversationID]) {
                                        do { try engine.pruneAttachments(keepingDraftIDs: composer.attachmentReferences) }
                                        catch { engine.errorMessage = "Unused attachment files could not be removed. Reopen Lumen to retry." }
                                    }
                                }
                            }
                    }
                    Spacer().frame(height: 14)
                }
                conversationList
            }
            .padding(.horizontal, 12)
            .padding(.top, 2)
            .padding(.bottom, 20)
        }
    }

    /// Your sections, each a group like Recents with the chats you moved there, then everything else.
    @ViewBuilder private var conversationList: some View {
        let conversations = looseConversations
        let groups = SectionCodec.group(conversations, sections: engine.sections)
        // Lazy: only the rows on screen are built (an account can have hundreds of chats).
        LazyVStack(alignment: .leading, spacing: 2) {
            ForEach(engine.sections) { section in
                let chats = groups.bySection[section.id] ?? []
                let open = !collapsed.contains(section.id)
                sectionHeader(section, count: chats.count, open: open)
                if open {
                    if chats.isEmpty {
                        Text("Touch and hold a chat, then Move to section.")
                            .font(.footnote)
                            .foregroundStyle(LumenPalette.muted)
                            .padding(.horizontal, 10)
                            .padding(.bottom, 8)
                            .transition(.opacity)
                    }
                    ForEach(chats) { conv in
                        chatRow(conv)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                }
                Spacer().frame(height: 10)
            }
            recentsHeader
            if conversations.isEmpty {
                Text("Your chats will appear here.")
                    .font(.subheadline)
                    .foregroundStyle(LumenPalette.muted)
                    .padding(.horizontal, 10)
                    .padding(.top, 4)
            }
            ForEach(groups.loose) { conv in chatRow(conv) }
        }
    }

    /// Recents, like a section you can't fold: dropping a chat here takes it out of its section.
    private var recentsHeader: some View {
        HStack(spacing: 6) {
            Text("Recents")
                .font(LumenType.section)
                .foregroundStyle(LumenPalette.muted)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            Button("New section", systemImage: "plus") { sectionEditor = .new(moving: nil) }
                .labelStyle(.iconOnly)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(LumenPalette.muted)
                .frame(width: 44, height: 36)
                .contentShape(Rectangle())
                .accessibilityHint("Groups chats you move into it, like Recents.")
                .accessibilityIdentifier("sidebarNewSection")
        }
        .padding(.leading, 10)
        .frame(minHeight: 36)
        .background(dropHighlight(Self.looseDropID))
        .dropDestination(for: String.self) { ids, _ in
            move(ids, to: nil)
        } isTargeted: { targeted in
            setDropTarget(Self.looseDropID, targeted)
        }
    }

    private func groupTitle(_ title: String) -> some View {
        Text(title)
            .font(LumenType.section)
            .foregroundStyle(LumenPalette.muted)
            .accessibilityAddTraits(.isHeader)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
    }

    private func sectionHeader(_ section: ChatSection, count: Int, open: Bool) -> some View {
        // A heading like Recents: the name, and a chevron that folds the group away.
        Button {
            withAnimation(reduceMotion ? nil : .snappy(duration: 0.28)) { toggle(section.id) }
        } label: {
            HStack(spacing: 5) {
                Text(section.name)
                    .font(LumenType.section)
                    .foregroundStyle(LumenPalette.muted)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(LumenPalette.muted.opacity(0.8))
                    .rotationEffect(.degrees(open ? 0 : -90))
                    .accessibilityHidden(true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 36)
            .background(dropHighlight(section.id))
        }
        .buttonStyle(LumenRowButtonStyle())
        .accessibilityLabel("\(section.name), \(count) \(count == 1 ? "chat" : "chats")")
        .accessibilityValue(open ? "Expanded" : "Collapsed")
        .accessibilityHint(open ? "Hides this section's chats." : "Shows this section's chats.")
        .accessibilityIdentifier("section-" + section.id)
        .dropDestination(for: String.self) { ids, _ in
            move(ids, to: section.id)
        } isTargeted: { targeted in
            setDropTarget(section.id, targeted)
        }
        .contextMenu {
            Button("Edit section", systemImage: "pencil") { sectionEditor = .edit(section) }
            if engine.sections.first?.id != section.id {
                Button("Move up", systemImage: "arrow.up") { withAnimation(.snappy) { _ = engine.moveSection(id: section.id, by: -1) } }
            }
            if engine.sections.last?.id != section.id {
                Button("Move down", systemImage: "arrow.down") { withAnimation(.snappy) { _ = engine.moveSection(id: section.id, by: 1) } }
            }
            Button("Delete section", systemImage: "trash", role: .destructive) { pendingSectionDeletion = section }
        }
    }

    private func dropHighlight(_ id: String) -> some View {
        let active = dropTarget == id
        return RoundedRectangle(cornerRadius: LumenRadius.compact, style: .continuous)
            .fill(LumenPalette.selection.opacity(active ? 1 : 0))
            .overlay {
                RoundedRectangle(cornerRadius: LumenRadius.compact, style: .continuous)
                    .strokeBorder(LumenPalette.ink.opacity(active ? 0.35 : 0), lineWidth: 1.5)
            }
            .animation(.easeOut(duration: 0.15), value: active)
    }

    private func setDropTarget(_ id: String, _ targeted: Bool) {
        if targeted { dropTarget = id } else if dropTarget == id { dropTarget = nil }
    }

    private func toggle(_ id: String) {
        var next = collapsed
        if next.contains(id) { next.remove(id) } else { next.insert(id) }
        collapsedText = next.sorted().joined(separator: "\n")
    }

    private func move(_ ids: [String], to sectionID: String?) -> Bool {
        dropTarget = nil
        var moved = false
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.3)) {
            for id in ids where engine.savedConversations.contains(where: { $0.id == id }) {
                if engine.moveConversation(id: id, toSection: sectionID) { moved = true }
            }
            if let sectionID, moved, collapsed.contains(sectionID) { toggle(sectionID) }
        }
        return moved
    }

    private func chatRow(_ conv: Conversation) -> some View {
        let selected = engine.currentConversation.id == conv.id
        return Button {
            selectConversation(conv)
        } label: {
            HStack(spacing: 10) {
                if conv.pinned == true {
                    Image(systemName: "pin.fill")
                        .font(.caption2)
                        .foregroundStyle(LumenPalette.muted)
                        .accessibilityLabel("Pinned")
                }
                Text(conv.title)
                    .lineLimit(1)
                    .font(selected ? LumenType.row.weight(.semibold) : .body)
                    .foregroundStyle(LumenPalette.ink)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 9)
            .padding(.horizontal, 10)
            .background(selected ? LumenPalette.selection : .clear, in: .rect(cornerRadius: LumenRadius.compact, style: .continuous))
        }
        .buttonStyle(LumenRowButtonStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint("Opens this chat. Touch and hold for more options.")
        .accessibilityIdentifier("history-" + conv.id)
        .draggable(conv.id) {
            Label(conv.title, systemImage: "bubble.left")
                .font(LumenType.row)
                .lineLimit(1)
                .padding(.horizontal, 14)
                .frame(minHeight: 40)
                .background(LumenPalette.surface, in: .capsule)
        }
        .contextMenu {
            ConversationActions(chat: conv, engine: engine, projects: projects, rename: { renaming = conv },
                                delete: { pendingDeletion = conv }, newSection: { sectionEditor = .new(moving: conv.id) })
        }
    }

    // MARK: Projects

    private var projectsTab: some View {
        let sorted = projects.sorted { $0.updatedAt > $1.updatedAt }
        return ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                if !signedIn {
                    emptyNote("Sign in to keep chats and instructions together in projects, on every device.")
                } else if sorted.isEmpty {
                    emptyNote("A project keeps related chats together, with instructions sent in each of them.")
                } else {
                    groupTitle("All")
                    ForEach(sorted) { project in projectRow(project) }
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 2)
            .padding(.bottom, 20)
        }
    }

    private func projectRow(_ project: LumenProject) -> some View {
        let chats = engine.historyConversations.filter { $0.projectId == project.id && $0.archived != true }.count
        let seconds = project.updatedAt > 100_000_000_000 ? project.updatedAt / 1000 : project.updatedAt
        return Button { openProject(project.id) } label: {
            HStack(spacing: 12) {
                Image(systemName: "folder")
                    .font(.body.weight(.medium))
                    .foregroundStyle(LumenPalette.ink)
                    .frame(width: 34, height: 34)
                    .background(LumenPalette.elevated, in: .rect(cornerRadius: 10, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(project.name)
                        .font(LumenType.row)
                        .foregroundStyle(LumenPalette.ink)
                        .lineLimit(1)
                    Text(chats == 0 ? "No chats yet" : chats == 1 ? "1 chat" : "\(chats) chats")
                        .font(.footnote)
                        .foregroundStyle(LumenPalette.muted)
                }
                Spacer(minLength: 6)
                if seconds > 0 {
                    Text(Date(timeIntervalSince1970: seconds), format: .dateTime.day().month(.abbreviated))
                        .font(.footnote)
                        .foregroundStyle(LumenPalette.muted)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
        .buttonStyle(LumenRowButtonStyle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("project-" + project.id)
    }

    private func emptyNote(_ text: String) -> some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(LumenPalette.muted)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10)
            .padding(.top, 6)
    }

    // MARK: Bottom bar

    /// The three places as one strip of glass, the open one named, and beside it the thing you'd do there:
    /// a new chat, or a new project. The only button in the sidebar in Lumen's colour.
    private var bottomBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 0) {
                ForEach(SidebarTab.allCases) { item in tabButton(item) }
            }
            .padding(4)
            .glassEffect(.regular, in: .capsule)
            .accessibilityElement(children: .contain)
            Spacer(minLength: 0)
            switch tab {
            case .chats:
                actionButton("New chat", symbol: "square.and.pencil", action: newChat)
                    .accessibilityIdentifier("sidebarNewChat")
            case .projects:
                if signedIn {
                    actionButton("New project", symbol: "plus", action: newProject)
                        .accessibilityIdentifier("sidebarNewProject")
                }
            case .library:
                EmptyView()
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 6)
        .animation(reduceMotion ? nil : .snappy(duration: 0.3), value: tab)
        .sensoryFeedback(.selection, trigger: tab)
    }

    private func tabButton(_ item: SidebarTab) -> some View {
        let on = tab == item
        return Button {
            guard tab != item else { return }
            withAnimation(reduceMotion ? nil : .snappy(duration: 0.3)) { tab = item }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: on ? item.selectedSymbol : item.symbol)
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 22)
                    .contentTransition(.symbolEffect(.replace))
                if on {
                    Text(item.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .fixedSize()
                        .transition(.opacity.combined(with: .scale(scale: 0.85, anchor: .leading)))
                }
            }
            .foregroundStyle(on ? LumenPalette.ink : LumenPalette.muted)
            .padding(.horizontal, on ? 14 : 11)
            .frame(minHeight: 44)
            .background {
                if on {
                    Capsule()
                        .fill(LumenPalette.ink.opacity(0.1))
                        .matchedGeometryEffect(id: "selectedTab", in: tabSpace)
                }
            }
            .contentShape(.capsule)
        }
        .buttonStyle(LumenPressStyle())
        .accessibilityLabel(item.title)
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier("sidebarTab-" + item.rawValue)
    }

    private func actionButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(LumenPalette.accentOnFill)
                .frame(width: 52, height: 52)
                .contentShape(.circle)
        }
        .buttonStyle(LumenPressStyle())
        .glassEffect(.regular.tint(LumenPalette.accent), in: .circle)
        .accessibilityLabel(title)
        .transition(.scale(scale: 0.6).combined(with: .opacity))
    }

    /// Up to two initials, from the first and last of your names.
    private var initial: String {
        let words = (auth.currentUser?.displayName ?? "").split(whereSeparator: \.isWhitespace)
        let letters = [words.first?.first, words.count > 1 ? words.last?.first : nil].compactMap { $0 }
        return letters.isEmpty ? "L" : String(letters).uppercased()
    }

    private func plainRow(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.subheadline)
                    .foregroundStyle(LumenPalette.muted)
                    .frame(width: 20)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.body)
                    .foregroundStyle(LumenPalette.ink)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
        }
        .buttonStyle(LumenRowButtonStyle())
    }
}
