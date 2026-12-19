import SwiftUI
import UniformTypeIdentifiers
import LumenCore

extension EnvironmentValues {
    /// Project files on this iPhone.
    @Entry var knowledge: KnowledgeStore?
}

/// A project's files: replies in the project's chats are given the parts that fit each question.
struct ProjectFilesSection: View {
    let projectID: String
    let accountID: String
    @Environment(\.knowledge) private var store
    @State private var documents: [KnowledgeDocument] = []
    @State private var importing = false
    @State private var adding = false
    @State private var error: String?

    private var key: String { KnowledgeStore.key(account: accountID, project: projectID) }

    var body: some View {
        Section {
            ForEach(documents) { document in
                HStack(spacing: 12) {
                    Image(systemName: document.name.lowercased().hasSuffix(".pdf") ? "doc.richtext" : "doc.text")
                        .foregroundStyle(LumenPalette.muted)
                        .frame(width: 24)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(document.name).font(LumenType.row).foregroundStyle(LumenPalette.ink).lineLimit(1)
                        Text(words(document)).font(.caption).foregroundStyle(LumenPalette.muted)
                    }
                }
                .frame(minHeight: 44)
                .accessibilityElement(children: .combine)
                .swipeActions {
                    Button("Remove", systemImage: "trash", role: .destructive) { remove(document) }
                }
                .contextMenu {
                    Button("Remove", systemImage: "trash", role: .destructive) { remove(document) }
                }
            }
            Button { importing = true } label: {
                HStack {
                    Label("Add files", systemImage: "plus")
                        .font(LumenType.row)
                    Spacer()
                    if adding { ProgressView() }
                }
                .frame(minHeight: 44)
            }
            .disabled(adding || store == nil)
            .accessibilityIdentifier("addProjectFiles")
            if let error {
                Text(error).font(.footnote).foregroundStyle(.red)
            }
        } header: {
            Text("Files")
        } footer: {
            Text("Kept on this iPhone.")
        }
        .task(id: key) { await reload() }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.pdf, .plainText, .text, .commaSeparatedText, .json, .html, .sourceCode, .data],
                      allowsMultipleSelection: true) { result in add(result) }
    }

    private func words(_ document: KnowledgeDocument) -> String {
        let count = document.text.split(whereSeparator: { $0.isWhitespace }).count
        return count.formatted() + (count == 1 ? " word" : " words")
    }

    private func reload() async {
        documents = await store?.documents(project: key) ?? []
    }

    private func add(_ result: Result<[URL], Error>) {
        guard let store, case .success(let urls) = result else { return }
        adding = true
        error = nil
        let key = self.key
        Task {
            var failures: [String] = []
            for url in urls.prefix(KnowledgeStore.maximumFiles) {
                do {
                    let text = try await Task.detached { try AttachmentImporter.text(of: url) }.value
                    try await store.add(name: url.lastPathComponent, text: text, project: key)
                } catch {
                    failures.append(url.lastPathComponent + ": " + error.localizedDescription)
                }
            }
            await reload()
            error = failures.isEmpty ? nil : failures.prefix(3).joined(separator: "\n")
            adding = false
        }
    }

    private func remove(_ document: KnowledgeDocument) {
        guard let store else { return }
        let key = self.key
        Task {
            do { try await store.remove(id: document.id, project: key) } catch { self.error = error.localizedDescription }
            await reload()
        }
    }
}

/// Under a reply that used project files: which ones, tap for the parts.
struct KnowledgePill: View {
    let sources: [KnowledgeSource]
    @State private var showing = false

    private var names: [String] {
        var seen = Set<String>()
        return sources.map(\.title).filter { seen.insert($0).inserted }
    }

    var body: some View {
        Button { showing = true } label: {
            HStack(spacing: 6) {
                Image(systemName: "folder")
                    .font(.caption.weight(.semibold))
                    .accessibilityHidden(true)
                Text(names.count == 1 ? names[0] : "\(names.count) project files")
                    .font(.footnote.weight(.medium))
                    .lineLimit(1)
            }
            .foregroundStyle(LumenPalette.ink)
            .padding(.horizontal, 12)
            .frame(minHeight: 32)
            .background(LumenPalette.control, in: Capsule())
            .overlay(Capsule().strokeBorder(LumenPalette.controlStroke, lineWidth: 0.5))
            .frame(minHeight: 44)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("From " + names.joined(separator: ", "))
        .accessibilityHint("Shows the parts of the project's files this reply used")
        .accessibilityIdentifier("replyKnowledge")
        .sheet(isPresented: $showing) {
            NavigationStack {
                List(Array(sources.enumerated()), id: \.offset) { _, source in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(source.title).font(.subheadline.weight(.semibold)).foregroundStyle(LumenPalette.ink)
                        Text("Part \(source.page)").font(.caption).foregroundStyle(LumenPalette.muted)
                        Text(source.excerpt).font(.footnote).foregroundStyle(LumenPalette.ink).lineLimit(6)
                    }
                    .padding(.vertical, 4)
                }
                .navigationTitle("Project files")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showing = false } } }
            }
            .presentationDetents([.medium, .large])
        }
    }
}
