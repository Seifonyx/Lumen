import SwiftUI
import LumenCore

struct SidebarView: View {
    @Bindable var engine: ChatEngine
    @Bindable var composer: DraftState
    @Bindable var auth: AuthEngine
    var newChat: () -> Void
    var search: () -> Void
    var openDraft: (String) -> Void
    var selectConversation: (Conversation) -> Void
    var settings: () -> Void
    var close: () -> Void
    /// For Move to project in a chat's menu; projects themselves are a tab of their own.
    var projects: [LumenProject] = []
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
            header
            chatsTab
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                // The list scrolls on under the foot's glass.
                .safeAreaInset(edge: .bottom, spacing: 0) { footer }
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

    /// Chats, with search at the top.
    private var header: some View {
        HStack(spacing: 10) {
            Text("Chats")
                .font(.system(.title, design: .rounded, weight: .bold))
                .foregroundStyle(LumenPalette.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($headingFocused)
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
        .modifier(ChatDrag(id: conv.id, title: conv.title))
        .contextMenu {
            ConversationActions(chat: conv, engine: engine, projects: projects, rename: { renaming = conv },
                                delete: { pendingDeletion = conv }, newSection: { sectionEditor = .new(moving: conv.id) })
        }
    }

    // MARK: Foot

    /// Where the thumb is: you (your photo and name, for Settings) and New chat, the one button in Lumen's colour.
    private var footer: some View {
        HStack(spacing: 10) {
            Button(action: settings) {
                HStack(spacing: 10) {
                    avatar
                    Text(auth.currentUser?.displayName ?? "Settings")
                        .font(LumenType.control)
                        .foregroundStyle(LumenPalette.ink)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.leading, 6)
                .padding(.trailing, 16)
                .frame(maxWidth: .infinity, minHeight: 50)
                .contentShape(.capsule)
            }
            .buttonStyle(LumenPressStyle())
            // Glass on the button, not inside its label: interactive glass in a label took the touch and the
            // button never fired.
            .glassEffect(.regular, in: .capsule)
            .accessibilityLabel((auth.currentUser?.displayName).map { "\($0), Settings" } ?? "Settings")
            .accessibilityIdentifier("openSettings")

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

    /// Your account photo, over your initials while it loads (or if there is none); a gear when signed out.
    private var avatar: some View {
        ZStack {
            Circle().fill(LumenPalette.elevated)
            if auth.currentUser == nil {
                Image(systemName: "gearshape")
                    .font(.body.weight(.medium))
                    .foregroundStyle(LumenPalette.ink)
            } else {
                Text(initial)
                    .font(.system(.footnote, design: .rounded, weight: .bold))
                    .foregroundStyle(LumenPalette.ink)
                if let url = auth.currentUser?.photoURL.flatMap(URL.init(string:)) {
                    AsyncImage(url: url) { phase in
                        if let image = phase.image { image.resizable().scaledToFill() }
                    }
                }
            }
        }
        .frame(width: 38, height: 38)
        .clipShape(.circle)
        .accessibilityHidden(true)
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

/// A chat row can be dragged onto a section. UI tests switch this off (`--lumen-no-drag`): after a touch and hold,
/// the drag lift kept XCTest waiting a minute for the app to go idle, and no test drags rows.
private struct ChatDrag: ViewModifier {
    let id: String
    let title: String
    private static let off = ProcessInfo.processInfo.arguments.contains("--lumen-no-drag")

    func body(content: Content) -> some View {
        if Self.off {
            content
        } else {
            content.draggable(id) {
                Label(title, systemImage: "bubble.left")
                    .font(LumenType.row)
                    .lineLimit(1)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 40)
                    .background(LumenPalette.surface, in: .capsule)
            }
        }
    }
}
