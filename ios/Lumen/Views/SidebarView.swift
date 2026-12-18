import SwiftUI
import LumenCore

struct SidebarView: View {
    @Bindable var engine: ChatEngine
    @Bindable var composer: DraftState
    @Bindable var auth: AuthEngine
    var newChat: () -> Void
    var search: () -> Void
    var openDraft: (String) -> Void
    var open: (WorkspaceRoute) -> Void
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
    /// Sections you folded away, one id per line; kept on this iPhone.
    @AppStorage("lumen.collapsedSections") private var collapsedText = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var collapsed: Set<String> { Set(collapsedText.split(separator: "\n").map(String.init)) }
    private static let looseDropID = "lumen.loose-chats"

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Image("LumenMark")
                    .resizable().scaledToFit().frame(width: 22, height: 30)
                    .accessibilityHidden(true)
                Text("Lumen")
                    .font(LumenType.brand)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($headingFocused)
                Spacer()
            }
            .frame(minHeight: 44)
            .padding(.horizontal, LumenSpacing.screen)
            .padding(.top, 12)
            .padding(.bottom, 8)

            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    row("Library", icon: "books.vertical") { open(.library) }
                        .accessibilityIdentifier("sidebar-library")
                        .padding(.bottom, 14)

                    if signedIn {
                        LumenSectionHeader(title: "Projects")
                            .padding(.bottom, 3)
                        ForEach(projects) { project in
                            row(project.name, icon: "folder") { openProject(project.id) }
                                .accessibilityIdentifier("project-" + project.id)
                        }
                        row("New project", icon: "folder.badge.plus", action: newProject)
                            .foregroundStyle(LumenPalette.muted)
                            .accessibilityIdentifier("sidebarNewProject")
                        Divider().padding(.vertical, 12)
                    }

                    if !composer.savedDrafts.isEmpty {
                        Text("Drafts").font(LumenType.section).foregroundStyle(LumenPalette.muted).accessibilityAddTraits(.isHeader)
                        ForEach(composer.savedDrafts) { draft in
                            row(draft.text.isEmpty ? "Attachment draft" : String(draft.text.prefix(48)), icon: "pencil.line") { openDraft(draft.conversationID) }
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
                        Divider().padding(.vertical, 12)
                    }
                    conversationList
                }
                .padding(20)
            }
            // The list scrolls on under the dock's glass.
            .safeAreaInset(edge: .bottom, spacing: 0) { dock }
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
        } message: { Text("Its chats stay in your list.") }
        .alert("Delete chat?", isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } })) {
            Button("Delete", role: .destructive) {
                if let chat = pendingDeletion { _ = engine.deleteConversation(id: chat.id) }
                pendingDeletion = nil
                close()
            }
            Button("Cancel", role: .cancel) { pendingDeletion = nil }
        } message: { Text("This removes the conversation and its versions. Uploaded file originals stay in your account until you delete the account.") }
    }

    // MARK: Conversations and sections

    @ViewBuilder private var conversationList: some View {
        let conversations = looseConversations
        let groups = SectionCodec.group(conversations, sections: engine.sections)
        HStack(spacing: 8) {
            LumenSectionHeader(title: "Conversations")
            Spacer(minLength: 0)
            Button("New section", systemImage: "folder.badge.plus") { sectionEditor = .new(moving: nil) }
                .labelStyle(.iconOnly)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(LumenPalette.muted)
                .frame(width: 44, height: 32)
                .contentShape(Rectangle())
                .accessibilityIdentifier("sidebarNewSection")
        }

        if conversations.isEmpty && engine.sections.isEmpty {
            Text("Your chats will appear here.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .padding(.top, 8)
        } else {
            // Lazy: only the rows on screen are built (an account can have hundreds of chats).
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(engine.sections) { section in
                    let chats = groups.bySection[section.id] ?? []
                    let open = !collapsed.contains(section.id)
                    sectionHeader(section, count: chats.count, open: open)
                    if open {
                        if chats.isEmpty {
                            Text("Touch and hold a chat to move it here.")
                                .font(.footnote)
                                .foregroundStyle(LumenPalette.muted)
                                .padding(.leading, 44)
                                .padding(.vertical, 6)
                                .transition(.opacity)
                        }
                        ForEach(chats) { conv in
                            chatRow(conv)
                                .padding(.leading, 14)
                                .transition(.opacity.combined(with: .move(edge: .top)))
                        }
                    }
                }
                if !engine.sections.isEmpty && !groups.loose.isEmpty {
                    Text("Chats")
                        .font(LumenType.section)
                        .foregroundStyle(LumenPalette.muted)
                        .accessibilityAddTraits(.isHeader)
                        .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                        .padding(.horizontal, 8)
                        .background(dropHighlight(Self.looseDropID))
                        .padding(.top, 12)
                        .dropDestination(for: String.self) { ids, _ in
                            move(ids, to: nil)
                        } isTargeted: { targeted in
                            setDropTarget(Self.looseDropID, targeted)
                        }
                }
                ForEach(groups.loose) { conv in chatRow(conv) }
            }
            .padding(.top, 6)
        }
    }

    private func sectionHeader(_ section: ChatSection, count: Int, open: Bool) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : .snappy(duration: 0.28)) { toggle(section.id) }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: section.symbol)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(LumenPalette.accent)
                    .frame(width: 26, height: 26)
                    .background(LumenPalette.selection, in: .rect(cornerRadius: 8, style: .continuous))
                    .accessibilityHidden(true)
                Text(section.name)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(LumenPalette.ink)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(count, format: .number)
                    .font(.footnote.weight(.medium).monospacedDigit())
                    .foregroundStyle(LumenPalette.muted)
                    .accessibilityHidden(true)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(LumenPalette.muted)
                    .rotationEffect(.degrees(open ? 90 : 0))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(dropHighlight(section.id))
        }
        .buttonStyle(LumenRowButtonStyle())
        .padding(.top, 4)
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
                    .strokeBorder(LumenPalette.accent.opacity(active ? 0.5 : 0), lineWidth: 1.5)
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
                    .font(selected ? LumenType.row.weight(.semibold) : LumenType.row)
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

    // MARK: Dock

    /// You, search and a new chat, together where your thumb rests: one strip of glass at the foot of the sidebar.
    private var dock: some View {
        let count = engine.historyConversations.count
        // A plain row: in a GlassEffectContainer the avatar's button shrank to its letter and missed taps.
        return HStack(spacing: 10) {
            Button(action: settings) {
                Text(initial)
                    .font(.system(.subheadline, design: .rounded, weight: .bold))
                    .foregroundStyle(LumenPalette.ink)
                    .frame(width: 50, height: 50)
                    .contentShape(.circle)
            }
            .buttonStyle(LumenPressStyle())
            // Glass on the button, not inside its label: interactive glass in a label took the touch and the
            // button never fired (every UI test that opened Settings from here failed).
            .glassEffect(.regular, in: .circle)
            .accessibilityLabel((auth.currentUser?.displayName).map { "\($0), Settings" } ?? "Settings")
            .accessibilityIdentifier("openSettings")

            Button(action: search) {
                HStack(spacing: 9) {
                    Image(systemName: "magnifyingglass")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(LumenPalette.muted)
                        .accessibilityHidden(true)
                    // How much there is to search, as a hint of what the field reaches.
                    Text(count > 1 ? "Search \(count) chats" : "Search")
                        .font(.body)
                        .foregroundStyle(LumenPalette.muted)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, minHeight: 50)
                .contentShape(.capsule)
            }
            .buttonStyle(LumenPressStyle())
            .glassEffect(.regular, in: .capsule)
            .accessibilityLabel("Search chats")
            .accessibilityHint("Finds chats by their names and messages.")
            .accessibilityIdentifier("sidebarSearchButton")

            Button(action: newChat) {
                Image(systemName: "square.and.pencil")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(LumenPalette.accentOnFill)
                    .frame(width: 50, height: 50)
                    .contentShape(.circle)
            }
            .buttonStyle(LumenPressStyle())
            .glassEffect(.regular.tint(LumenPalette.accent), in: .circle)
            .accessibilityLabel("New chat")
            .accessibilityIdentifier("sidebarNewChat")
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 6)
    }

    /// Up to two initials, from the first and last of your names.
    private var initial: String {
        let words = (auth.currentUser?.displayName ?? "").split(whereSeparator: \.isWhitespace)
        let letters = [words.first?.first, words.count > 1 ? words.last?.first : nil].compactMap { $0 }
        return letters.isEmpty ? "L" : String(letters).uppercased()
    }

    private func row(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .frame(width: 24)
                    .accessibilityHidden(true)
                Text(title)
                Spacer(minLength: 0)
            }
            .font(LumenType.row)
        }
        .buttonStyle(LumenRowButtonStyle())
    }
}

