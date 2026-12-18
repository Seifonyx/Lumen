import SwiftUI
import LumenCore

/// A section being made (optionally with a chat to move into it once it exists) or edited.
struct SectionEditorTarget: Identifiable {
    let id: String
    let existing: ChatSection?
    let moving: String?
    static func new(moving chatID: String?) -> SectionEditorTarget { SectionEditorTarget(id: UUID().uuidString, existing: nil, moving: chatID) }
    static func edit(_ section: ChatSection) -> SectionEditorTarget { SectionEditorTarget(id: section.id, existing: section, moving: nil) }
}

/// Name a section and pick its symbol. The preview at the top shows the row as it will appear in the sidebar.
struct SectionEditorSheet: View {
    let target: SectionEditorTarget
    let engine: ChatEngine
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var name: String
    @State private var symbol: String
    @State private var error: String?
    @State private var account: String
    @FocusState private var nameFocused: Bool
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 6)

    init(target: SectionEditorTarget, engine: ChatEngine) {
        self.target = target; self.engine = engine
        _name = State(initialValue: target.existing?.name ?? "")
        _symbol = State(initialValue: target.existing?.symbol ?? ChatSection.symbols[0])
        _account = State(initialValue: engine.accountID)
    }

    private var cleanName: String? { ChatSection.cleanName(name) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    HStack(spacing: 14) {
                        Image(systemName: symbol)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(LumenPalette.accent)
                            .frame(width: 48, height: 48)
                            .background(LumenPalette.selection, in: .rect(cornerRadius: 14, style: .continuous))
                            .contentTransition(.symbolEffect(.replace))
                            .accessibilityHidden(true)
                        TextField("Section name", text: $name)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(LumenPalette.ink)
                            .focused($nameFocused)
                            .submitLabel(.done)
                            .onSubmit(save)
                            .accessibilityIdentifier("sectionName")
                    }
                    .padding(14)
                    .lumenSurface()

                    VStack(alignment: .leading, spacing: 10) {
                        LumenSectionHeader(title: "Symbol")
                        LazyVGrid(columns: columns, spacing: 10) {
                            ForEach(ChatSection.symbols, id: \.self) { option in
                                let chosen = option == symbol
                                Button {
                                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { symbol = option }
                                } label: {
                                    Image(systemName: option)
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(chosen ? LumenPalette.accentOnFill : LumenPalette.ink)
                                        .frame(maxWidth: .infinity, minHeight: 46)
                                        .background(chosen ? LumenPalette.accent : LumenPalette.surface,
                                                    in: .rect(cornerRadius: 12, style: .continuous))
                                        .overlay {
                                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                .strokeBorder(LumenPalette.stroke.opacity(chosen ? 0 : 0.75), lineWidth: 1)
                                        }
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(symbolName(option))
                                .accessibilityAddTraits(chosen ? .isSelected : [])
                            }
                        }
                    }

                    if let error {
                        Text(error).font(.footnote).foregroundStyle(.red)
                    }
                }
                .padding(LumenSpacing.screen)
            }
            .scrollContentBackground(.hidden)
            .background(LumenPalette.canvas)
            .navigationTitle(target.existing == nil ? "New section" : "Edit section")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(target.existing == nil ? "Create" : "Save", action: save)
                        .disabled(cleanName == nil)
                        .accessibilityIdentifier("saveSection")
                }
            }
            .sensoryFeedback(.selection, trigger: symbol)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .onAppear { if target.existing == nil { nameFocused = true } }
        .onChange(of: engine.accountID) { _, _ in dismiss() }
    }

    private func save() {
        guard engine.accountID == account else { dismiss(); return }
        guard cleanName != nil else { return }
        if let existing = target.existing {
            if engine.updateSection(id: existing.id, name: name, symbol: symbol) { dismiss() }
            else { error = engine.errorMessage ?? "This section could not be saved." }
        } else if let section = engine.addSection(name: name, symbol: symbol) {
            if let chat = target.moving { _ = engine.moveConversation(id: chat, toSection: section.id) }
            dismiss()
        } else { error = engine.errorMessage ?? "This section could not be made." }
    }

    private func symbolName(_ symbol: String) -> String {
        switch symbol {
        case "folder": "Folder"
        case "briefcase": "Briefcase"
        case "graduationcap": "Graduation cap"
        case "book.closed": "Book"
        case "lightbulb": "Light bulb"
        case "heart": "Heart"
        case "chevron.left.forwardslash.chevron.right": "Code"
        case "paintbrush": "Paintbrush"
        case "airplane": "Airplane"
        case "house": "House"
        case "chart.line.uptrend.xyaxis": "Chart"
        default: "Sparkles"
        }
    }
}
