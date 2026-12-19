import SwiftUI
import LumenCore

/// One project: its instructions, a new chat that starts inside it, and its chats. The same projects as on the web.
struct ProjectView: View {
    let projectID: String
    @Bindable var engine: ChatEngine
    @Bindable var sync: CloudChatSync
    var newChat: (String) -> Void
    var openChat: (Conversation) -> Void
    var edit: (LumenProject) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var confirmingDelete = false
    @State private var deleting = false
    @State private var error: String?
    @State private var renaming: Conversation?
    @State private var pendingDeletion: Conversation?

    private var project: LumenProject? { sync.projects.first { $0.id == projectID } }
    private var chats: [Conversation] {
        engine.historyConversations.filter { $0.projectId == projectID && $0.archived != true }
    }

    var body: some View {
        List {
            if let project {
                Section {
                    Button { newChat(projectID) } label: {
                        Label("New chat in this project", systemImage: "square.and.pencil")
                            .font(LumenType.row)
                            .frame(minHeight: 44, alignment: .leading)
                    }
                    .accessibilityIdentifier("projectNewChat")
                }
                Section {
                    Button { edit(project) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(project.instructions.isEmpty ? "Add instructions" : project.instructions)
                                .foregroundStyle(project.instructions.isEmpty ? LumenPalette.muted : LumenPalette.ink)
                                .lineLimit(4)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(minHeight: 44)
                    }
                    .accessibilityHint("Edits the project's name and instructions")
                    .accessibilityIdentifier("projectInstructions")
                } header: {
                    Text("Instructions")
                } footer: {
                    Text("Sent with every message in this project.")
                }
                ProjectFilesSection(projectID: projectID, accountID: engine.accountID)
                Section("Chats") {
                    if chats.isEmpty {
                        Text("Chats you start in this project appear here.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(chats) { chat in
                        Button { openChat(chat) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(chat.title).font(LumenType.row).foregroundStyle(LumenPalette.ink).lineLimit(1)
                                Text(chat.updatedAt, style: .date).font(.caption).foregroundStyle(.secondary)
                            }
                            .frame(minHeight: 44, alignment: .leading)
                        }
                        .accessibilityIdentifier("history-" + chat.id)
                        .contextMenu {
                            ConversationActions(chat: chat, engine: engine, projects: sync.projects,
                                                rename: { renaming = chat }, delete: { pendingDeletion = chat })
                        }
                    }
                }
                if let error {
                    Section { Text(error).font(.footnote).foregroundStyle(.red) }
                }
            } else {
                ContentUnavailableView("Project removed", systemImage: "folder",
                                       description: Text("This project was deleted, possibly on another device."))
            }
        }
        .scrollContentBackground(.hidden)
        .background(LumenPalette.canvas)
        .navigationTitle(project?.name ?? "Project")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let project {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu("Project options", systemImage: "ellipsis") {
                        Button("Edit project", systemImage: "pencil") { edit(project) }
                        Button("Delete project", systemImage: "trash", role: .destructive) { confirmingDelete = true }
                    }
                    .accessibilityIdentifier("projectOptions")
                }
            }
        }
        .sheet(item: $renaming) { RenameConversationSheet(chat: $0, engine: engine) }
        .alert("Delete chat?", isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } })) {
            Button("Delete", role: .destructive) {
                if let chat = pendingDeletion { _ = engine.deleteConversation(id: chat.id) }
                pendingDeletion = nil
            }
            Button("Cancel", role: .cancel) { pendingDeletion = nil }
        } message: { Text("This removes the conversation and its versions.") }
        .confirmationDialog("Delete \(project?.name ?? "this project")?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete project", role: .destructive) {
                Task {
                    deleting = true; error = nil
                    do { try await sync.saveProject(.delete(id: projectID)); dismiss() }
                    catch { self.error = error.localizedDescription }
                    deleting = false
                }
            }
        } message: {
            Text("Its chats are kept, outside any project. This changes the project on the web too.")
        }
        .disabled(deleting)
    }
}

/// What the project editor is editing: a new project, or an existing one.
struct ProjectEditorTarget: Identifiable {
    let id: String
    let existing: LumenProject?
    static func new() -> ProjectEditorTarget { ProjectEditorTarget(id: UUID().uuidString, existing: nil) }
    static func edit(_ project: LumenProject) -> ProjectEditorTarget { ProjectEditorTarget(id: project.id, existing: project) }
}

struct ProjectEditorSheet: View {
    let target: ProjectEditorTarget
    @Bindable var sync: CloudChatSync
    var created: (String) -> Void = { _ in }
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var instructions: String
    @State private var saving = false
    @State private var error: String?
    @State private var saves = 0
    @FocusState private var nameFocused: Bool

    init(target: ProjectEditorTarget, sync: CloudChatSync, created: @escaping (String) -> Void = { _ in }) {
        self.target = target
        self.sync = sync
        self.created = created
        _name = State(initialValue: target.existing?.name ?? "")
        _instructions = State(initialValue: target.existing?.instructions ?? "")
    }

    private var canSave: Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed.count <= ProjectSettings.maximumNameLength && !saving
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Name") {
                    TextField("Project name", text: $name)
                        .focused($nameFocused)
                        .submitLabel(.done)
                        .accessibilityIdentifier("projectName")
                }
                Section {
                    TextEditor(text: $instructions)
                        .frame(minHeight: 160)
                        .accessibilityLabel("Instructions")
                        .accessibilityIdentifier("projectInstructionsField")
                } header: {
                    Text("Instructions")
                } footer: {
                    Text("Sent with every message in this project, on the web and on this iPhone.")
                }
                if let error {
                    Section { Text(error).foregroundStyle(.red).font(.footnote) }
                }
            }
            .scrollContentBackground(.hidden)
            .background(LumenPalette.canvas)
            .navigationTitle(target.existing == nil ? "New project" : "Edit project")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if saving { ProgressView() }
                    else {
                        Button("Save", action: save)
                            .disabled(!canSave)
                            .accessibilityIdentifier("saveProject")
                    }
                }
            }
            .onAppear { if target.existing == nil { nameFocused = true } }
            .sensoryFeedback(.success, trigger: saves)
        }
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled(saving)
    }

    private func save() {
        let edit: ProjectEdit = target.existing == nil
            ? .create(id: target.id, name: name, instructions: instructions)
            : .update(id: target.id, name: name, instructions: instructions)
        saving = true; error = nil
        Task {
            do {
                try await sync.saveProject(edit)
                saves += 1
                if target.existing == nil { created(target.id) }
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
            saving = false
        }
    }
}

/// The Projects tab: every project, newest first, each with how many chats it holds, and New project at the foot.
struct ProjectsPage: View {
    @Bindable var engine: ChatEngine
    let projects: [LumenProject]
    let signedIn: Bool
    var open: (String) -> Void
    var newProject: () -> Void

    var body: some View {
        let sorted = projects.sorted { $0.updatedAt > $1.updatedAt }
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                if !signedIn {
                    note("Sign in to keep chats and instructions together in projects, on every device.")
                } else if sorted.isEmpty {
                    note("A project keeps related chats together, with instructions sent in each of them.")
                } else {
                    Text("All")
                        .font(LumenType.section)
                        .foregroundStyle(LumenPalette.muted)
                        .accessibilityAddTraits(.isHeader)
                        .padding(.horizontal, 10)
                        .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                    ForEach(sorted) { project in row(project) }
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 16)
        }
        .background(LumenPalette.canvas)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if signedIn {
                // The page's one main action, so the one button here in Lumen's colour.
                Button(action: newProject) {
                    Label("New project", systemImage: "plus")
                        .font(LumenType.control)
                        .foregroundStyle(LumenPalette.accentOnFill)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .contentShape(.capsule)
                }
                .buttonStyle(LumenPressStyle())
                .glassEffect(.regular.tint(LumenPalette.accent), in: .capsule)
                .padding(.horizontal, LumenSpacing.screen)
                .padding(.bottom, 10)
                .accessibilityIdentifier("projectsNewProject")
            }
        }
        .navigationTitle("Projects")
        .navigationBarTitleDisplayMode(.large)
    }

    private func row(_ project: LumenProject) -> some View {
        let chats = engine.historyConversations.filter { $0.projectId == project.id && $0.archived != true }.count
        let seconds = project.updatedAt > 100_000_000_000 ? project.updatedAt / 1000 : project.updatedAt
        return Button { open(project.id) } label: {
            HStack(spacing: 12) {
                Image(systemName: "folder")
                    .font(.body.weight(.medium))
                    .foregroundStyle(LumenPalette.ink)
                    .frame(width: 36, height: 36)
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

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(LumenPalette.muted)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10)
            .padding(.top, 8)
    }
}
