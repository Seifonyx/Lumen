import SwiftUI
import LumenCore

/// The versions of a chat, as the switcher shows them: which message they part ways at and which one is open.
struct VersionChoice {
    let messageID: String
    let index: Int
    let names: [String]
    let disabled: Bool
    let select: (Int) -> Void
}

/// A small pill that sits in a message's action row where its chat has more than one version: arrows step
/// between versions, and the dots (or "3/7" past five) open a list of them all. It takes no room of its own.
struct VersionSwitcher: View {
    let choice: VersionChoice
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var count: Int { choice.names.count }

    var body: some View {
        HStack(spacing: 0) {
            arrow("Previous version", symbol: "chevron.left", id: "versionPrevious", to: choice.index - 1)
            Menu {
                Section("Versions of this chat") {
                    ForEach(choice.names.indices, id: \.self) { index in
                        Button { choice.select(index) } label: {
                            if index == choice.index { Label(choice.names[index], systemImage: "checkmark") } else { Text(choice.names[index]) }
                        }
                        .disabled(index == choice.index)
                    }
                }
            } label: {
                indicator
                    .frame(minWidth: 34, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .accessibilityLabel("Version \(choice.index + 1) of \(count)")
            .accessibilityHint("Lists every version of this chat.")
            .accessibilityIdentifier("conversationVersions")
            arrow("Next version", symbol: "chevron.right", id: "versionNext", to: choice.index + 1)
        }
        .background {
            Capsule()
                .fill(LumenPalette.elevated)
                .frame(height: 30)
        }
        .disabled(choice.disabled)
        .opacity(choice.disabled ? 0.5 : 1)
        .sensoryFeedback(.selection, trigger: choice.index)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var indicator: some View {
        if count <= 5 {
            // The open version is the long dot; it slides along as you step.
            HStack(spacing: 4) {
                ForEach(0..<count, id: \.self) { index in
                    Capsule()
                        .fill(index == choice.index ? LumenPalette.accent : LumenPalette.muted.opacity(0.45))
                        .frame(width: index == choice.index ? 14 : 5, height: 5)
                }
            }
            .animation(reduceMotion ? nil : .snappy(duration: 0.3), value: choice.index)
            .padding(.horizontal, 2)
        } else {
            Text("\(choice.index + 1)/\(count)")
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(LumenPalette.ink)
                .contentTransition(.numericText(value: Double(choice.index)))
                .animation(reduceMotion ? nil : .snappy, value: choice.index)
        }
    }

    private func arrow(_ title: String, symbol: String, id: String, to target: Int) -> some View {
        let available = choice.names.indices.contains(target)
        return Button { choice.select(target) } label: {
            Image(systemName: symbol)
                .font(.caption.weight(.bold))
                .foregroundStyle(available ? LumenPalette.ink : LumenPalette.muted.opacity(0.35))
                .frame(width: 32, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(LumenPressStyle())
        .disabled(!available)
        .accessibilityLabel(title)
        .accessibilityIdentifier(id)
    }
}
