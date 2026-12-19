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

extension EnvironmentValues {
    /// How much room at the foot of a page the tab bar takes (0 while it's away), so each page keeps its own
    /// bottom (the composer, New project) above it.
    @Entry var lumenTabBarRoom: CGFloat = 0
}

/// The row at the foot of each tab's first page: the three places as icons straight on the page, under its own
/// bottom control. The open one sits on a soft pill. Slide a finger along the row and the pill follows it, with the
/// name of the place under the finger above it; let go to go there. Touch and hold a tab for its recent items.
struct LumenTabBar: View {
    /// The row's height with its spacing: what a page leaves free for it.
    static let room: CGFloat = 60

    @Binding var selection: LumenTab
    var shortcuts: (LumenTab) -> [LumenTabShortcut] = { _ in [] }
    /// Whether the row brings the page's colour under it. The chat draws its own, behind the message box, so the
    /// row's fade never lies over the box's lower edge.
    var backdrop = true
    /// The open tab tapped again: back to its first page, as tab bars do.
    var reselect: (LumenTab) -> Void = { _ in }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var width: CGFloat = 1
    /// Where the finger is while it slides along the row.
    @State private var fingerX: CGFloat?

    private var tabs: [LumenTab] { LumenTab.allCases }
    private var slot: CGFloat { width / CGFloat(tabs.count) }

    private func tab(at x: CGFloat) -> LumenTab {
        tabs[max(0, min(tabs.count - 1, Int(x / slot)))]
    }

    var body: some View {
        let hovered = fingerX.map(tab(at:))
        HStack(spacing: 0) {
            ForEach(tabs) { tab in item(tab, lit: (hovered ?? selection) == tab) }
        }
        .frame(height: 48)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = max($0, 1) }
        .background(alignment: .leading) { pill }
        .overlay(alignment: .topLeading) { nameTag(hovered) }
        .simultaneousGesture(
            DragGesture(minimumDistance: 10)
                .onChanged { drag in
                    withAnimation(reduceMotion ? nil : .interactiveSpring(response: 0.22, dampingFraction: 0.86)) {
                        fingerX = min(max(drag.location.x, 0), width)
                    }
                }
                .onEnded { drag in
                    let target = tab(at: min(max(drag.location.x, 0), width - 1))
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.3)) {
                        fingerX = nil
                        selection = target
                    }
                }
        )
        .sensoryFeedback(.selection, trigger: hovered ?? selection)
        .padding(.horizontal, 28)
        .padding(.top, 6)
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity)
        .background {
            // Frosted glass under the row, down to the screen's edge: a list scrolls on behind the icons, blurred.
            if backdrop {
                LumenGlassBackdrop()
                    .padding(.top, -LumenGlassBackdrop.fade)
                    .ignoresSafeArea(edges: .bottom)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tabBar")
    }

    /// One pill for the row: under the open tab, or under the finger while it slides.
    private var pill: some View {
        let index = CGFloat(tabs.firstIndex(of: selection) ?? 0)
        let pillWidth = max(0, min(slot - 10, 78))
        let center = fingerX.map { min(max($0, slot / 2), width - slot / 2) } ?? slot * (index + 0.5)
        return Capsule()
            .fill(LumenPalette.ink.opacity(0.08))
            .frame(width: pillWidth, height: 44)
            .offset(x: center - pillWidth / 2)
            .allowsHitTesting(false)
    }

    /// While sliding: the name of the place under the finger, just above the pill.
    @ViewBuilder private func nameTag(_ hovered: LumenTab?) -> some View {
        if let hovered, let x = fingerX {
            let center = min(max(x, slot / 2), width - slot / 2)
            Text(hovered.title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(LumenPalette.ink)
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(LumenPalette.elevated, in: .capsule)
                .overlay { Capsule().strokeBorder(LumenPalette.stroke, lineWidth: 0.5) }
                .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
                .fixedSize()
                .frame(width: 140)
                .offset(x: center - 70, y: -40)
                .transition(.opacity.combined(with: .scale(scale: 0.8, anchor: .bottom)))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func item(_ tab: LumenTab, lit: Bool) -> some View {
        let on = selection == tab
        let shortcuts = self.shortcuts(tab)
        return Button {
            if on { reselect(tab) } else { withAnimation(reduceMotion ? nil : .snappy(duration: 0.3)) { selection = tab } }
        } label: {
            // Icons keep one size, as tab bars do; at large text sizes touch and hold shows the name (Large Content).
            Image(systemName: lit ? tab.symbol + ".fill" : tab.symbol)
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(lit ? LumenPalette.ink : LumenPalette.muted)
                .contentTransition(.symbolEffect(.replace))
                .frame(maxWidth: .infinity, minHeight: 48)
                .contentShape(Rectangle())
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

/// Frosted glass that fades in from clear at its top: what the foot of a page scrolls under, the composer and the
/// tabs resting on it. Flexible, so it reaches the screen's edge when it ignores the safe area.
struct LumenGlassBackdrop: View {
    static let fade: CGFloat = 28
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Rectangle()
            .fill(.ultraThinMaterial)
            .overlay(LumenPalette.canvas.opacity(scheme == .dark ? 0.55 : 0.45))
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: Self.fade)
                    Color.black
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
