import SwiftUI
import LumenCore

/// The quick switch under the chat's title: Auto, the models you used last and the way into the full list,
/// on a small glass panel instead of a sheet over the whole chat.
struct ModelSwitcher: View {
    @Bindable var engine: ChatEngine
    @Bindable var connections: ProviderConnections
    var showAll: () -> Void
    @Environment(\.dismiss) private var dismiss
    @AppStorage("lumen.autoModel") private var autoModel = false
    @AppStorage("lumen.favouriteModels") private var favouritesText = ""
    @AppStorage("lumen.recentModels") private var recentText = ""

    private var recent: [AIModel] {
        recentText.split(separator: "\n").compactMap { key in connections.models.first { $0.key == key } }.prefix(3).map { $0 }
    }
    private var favourites: Set<String> { Set(favouritesText.split(separator: "\n").map(String.init)) }

    var body: some View {
        let health = engine.health?.snapshot() ?? .empty
        VStack(alignment: .leading, spacing: 2) {
            if !connections.models.isEmpty {
                autoRow
            }
            let recent = self.recent
            if !recent.isEmpty {
                Text("Recent")
                    .font(LumenType.section)
                    .foregroundStyle(LumenPalette.muted)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, 12)
                    .padding(.top, 10)
                    .padding(.bottom, 2)
                ForEach(recent, id: \.key) { model in row(model, health: health) }
            }
            Divider().padding(.horizontal, 12).padding(.vertical, 6)
            Button {
                dismiss()
                showAll()
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "square.grid.2x2")
                        .font(.body.weight(.medium))
                        .frame(width: 30)
                        .accessibilityHidden(true)
                    Text(connections.models.isEmpty ? "Choose a model" : "All models")
                        .font(LumenType.row)
                    Spacer(minLength: 6)
                    if !connections.models.isEmpty {
                        Text(connections.models.count, format: .number)
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(LumenPalette.muted)
                    }
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(LumenPalette.muted)
                        .accessibilityHidden(true)
                }
                .foregroundStyle(LumenPalette.ink)
                .padding(.horizontal, 12)
                .frame(minHeight: 48)
                .contentShape(.rect)
            }
            .buttonStyle(LumenRowButtonStyle())
            .accessibilityIdentifier("modelSwitcherAll")
        }
        .padding(8)
        .frame(width: 320)
        .presentationCompactAdaptation(.popover)
    }

    private var autoRow: some View {
        Button {
            autoModel = true
            dismiss()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "sparkles")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(LumenPalette.ink)
                    .frame(width: 30, height: 30)
                    .background(LumenPalette.elevated, in: .rect(cornerRadius: 9, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Auto").font(.body.weight(.semibold))
                    Text("Best model for each message")
                        .font(.footnote)
                        .foregroundStyle(LumenPalette.muted)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                check(autoModel)
            }
            .foregroundStyle(LumenPalette.ink)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(autoModel ? LumenPalette.selection : .clear, in: .rect(cornerRadius: LumenRadius.compact, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(LumenRowButtonStyle())
        .accessibilityAddTraits(autoModel ? .isSelected : [])
        .accessibilityIdentifier("switcher-auto")
    }

    private func row(_ model: AIModel, health: ModelHealthSnapshot) -> some View {
        let selected = !autoModel && engine.selectedModel?.id == model.id && engine.selectedModel?.providerId == model.providerId
        return Button {
            autoModel = false
            engine.selectModel(model)
            recentText = ([model.key] + recentText.split(separator: "\n").map(String.init).filter { $0 != model.key }).prefix(6).joined(separator: "\n")
            dismiss()
        } label: {
            HStack(spacing: 12) {
                ProviderMark(id: model.providerId, name: model.provider?.name ?? model.providerId, size: 30)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text(model.name).font(.body.weight(selected ? .semibold : .regular)).lineLimit(1)
                        if favourites.contains(model.key) {
                            Image(systemName: "star.fill").font(.caption2).foregroundStyle(.yellow).accessibilityLabel("Favourite")
                        }
                    }
                    Text(model.provider?.name ?? model.providerId)
                        .font(.footnote)
                        .foregroundStyle(LumenPalette.muted)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                if let measured = health.measured(model) {
                    Text(String(format: "%.1f s", measured))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(LumenPalette.muted)
                        .accessibilityLabel(String(format: "Starts answering in about %.1f seconds here", measured))
                }
                check(selected)
            }
            .foregroundStyle(LumenPalette.ink)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(selected ? LumenPalette.selection : .clear, in: .rect(cornerRadius: LumenRadius.compact, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(LumenRowButtonStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("switcher-" + model.providerId + "-" + model.id)
    }

    private func check(_ on: Bool) -> some View {
        Image(systemName: "checkmark")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(LumenPalette.ink)
            .opacity(on ? 1 : 0)
            .accessibilityHidden(true)
    }
}
