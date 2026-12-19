import SwiftUI
import LumenCore

/// Lumen's three places, each a page of its own: the chat, your projects, and the files from your chats.
enum LumenTab: String, CaseIterable, Identifiable {
    case chat, projects, library
    var id: Self { self }
    var title: String {
        switch self {
        case .chat: "Chat"
        case .projects: "Projects"
        case .library: "Library"
        }
    }
    var symbol: String {
        switch self {
        case .chat: "bubble.left"
        case .projects: "folder"
        case .library: "books.vertical"
        }
    }
}

/// Something to jump straight to from a tab's touch-and-hold menu.
struct LumenTabShortcut: Identifiable {
    let id: String
    let title: String
    let symbol: String
    let action: () -> Void
}

/// The bar at the foot of every page: one capsule of glass, the open tab's pill carrying its name. Swipe along it
/// to move between tabs; touch and hold a tab for its recent items.
struct LumenTabBar: View {
    @Binding var selection: LumenTab
    var shortcuts: (LumenTab) -> [LumenTabShortcut] = { _ in [] }
    /// The open tab tapped again: back to its first page, as tab bars do.
    var reselect: (LumenTab) -> Void = { _ in }
    @Namespace private var space
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var width: CGFloat = 1

    var body: some View {
        HStack(spacing: 2) {
            ForEach(LumenTab.allCases) { tab in item(tab) }
        }
        .padding(4)
        .glassEffect(.regular, in: .capsule)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = max($0, 1) }
        // Along the bar, the finger picks the tab under it.
        .simultaneousGesture(
            DragGesture(minimumDistance: 14)
                .onChanged { drag in
                    let index = Int((drag.location.x / width) * CGFloat(LumenTab.allCases.count))
                    let tab = LumenTab.allCases[max(0, min(LumenTab.allCases.count - 1, index))]
                    if tab != selection { select(tab) }
                }
        )
        .sensoryFeedback(.selection, trigger: selection)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tabBar")
    }

    private func select(_ tab: LumenTab) {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.3)) { selection = tab }
    }

    private func item(_ tab: LumenTab) -> some View {
        let on = selection == tab
        let shortcuts = self.shortcuts(tab)
        return Button { if on { reselect(tab) } else { select(tab) } } label: {
            HStack(spacing: 7) {
                Image(systemName: on ? tab.symbol + ".fill" : tab.symbol)
                    .font(.body.weight(.semibold))
                    .frame(minWidth: 24)
                    .contentTransition(.symbolEffect(.replace))
                // At the largest text sizes the names would crowd the bar; VoiceOver and Large Content still say them.
                if on && !typeSize.isAccessibilitySize {
                    Text(tab.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .fixedSize()
                        .transition(.opacity.combined(with: .scale(scale: 0.85, anchor: .leading)))
                }
            }
            .foregroundStyle(on ? LumenPalette.ink : LumenPalette.muted)
            .padding(.horizontal, on ? 16 : 14)
            .frame(minHeight: 46)
            .background {
                if on {
                    Capsule()
                        .fill(LumenPalette.ink.opacity(0.1))
                        .matchedGeometryEffect(id: "selected", in: space)
                }
            }
            .contentShape(.capsule)
        }
        .buttonStyle(LumenPressStyle())
        .contextMenu {
            if !shortcuts.isEmpty {
                ForEach(shortcuts) { shortcut in
                    Button(shortcut.title, systemImage: shortcut.symbol, action: shortcut.action)
                }
            }
        }
        .accessibilityShowsLargeContentViewer { Label(tab.title, systemImage: tab.symbol) }
        .accessibilityLabel(tab.title)
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityHint(shortcuts.isEmpty ? "" : "Touch and hold for recent items.")
        .accessibilityIdentifier("tab-" + tab.rawValue)
    }
}
