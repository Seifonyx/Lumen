import SwiftUI
import UIKit
import LumenCore

// Shared native design tokens. These resolve from the current appearance,
// including the System / Light / Dark setting inside Lumen.
enum LumenPalette {
    private static func adaptive(_ light: UIColor, _ dark: UIColor) -> Color {
        Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? dark : light
        })
    }

    static let canvas = adaptive(
        UIColor(red: 0.972, green: 0.976, blue: 0.982, alpha: 1),
        UIColor(red: 0.043, green: 0.047, blue: 0.059, alpha: 1))
    static let surface = adaptive(
        UIColor(red: 1, green: 1, blue: 1, alpha: 1),
        UIColor(red: 0.091, green: 0.098, blue: 0.114, alpha: 1))
    static let elevated = adaptive(
        UIColor(red: 0.932, green: 0.941, blue: 0.954, alpha: 1),
        UIColor(red: 0.144, green: 0.157, blue: 0.179, alpha: 1))
    static let stroke = adaptive(
        UIColor(red: 0.865, green: 0.883, blue: 0.904, alpha: 1),
        UIColor(red: 0.208, green: 0.223, blue: 0.249, alpha: 1))
    static let accent = adaptive(
        UIColor(red: 0.228, green: 0.317, blue: 0.441, alpha: 1),
        UIColor(red: 0.792, green: 0.859, blue: 0.955, alpha: 1))
    static let accentOnFill = adaptive(
        UIColor.white,
        UIColor(red: 0.082, green: 0.102, blue: 0.133, alpha: 1))
    static let ink = adaptive(
        UIColor(red: 0.105, green: 0.125, blue: 0.164, alpha: 1),
        UIColor(red: 0.962, green: 0.974, blue: 0.991, alpha: 1))
    static let muted = adaptive(
        UIColor(red: 0.413, green: 0.459, blue: 0.514, alpha: 1),
        UIColor(red: 0.666, green: 0.705, blue: 0.761, alpha: 1))
    // Neutral grey, so a chosen row reads as chosen without taking on Lumen's colour.
    static let selection = adaptive(
        UIColor(red: 0.895, green: 0.902, blue: 0.914, alpha: 1),
        UIColor(red: 0.180, green: 0.192, blue: 0.212, alpha: 1))
    // The composer: a solid surface, lit a little from above, rather than glass over the conversation.
    static let composerTop = adaptive(
        UIColor.white,
        UIColor(red: 0.102, green: 0.114, blue: 0.133, alpha: 1))
    static let composerBottom = adaptive(
        UIColor(red: 0.975, green: 0.979, blue: 0.985, alpha: 1),
        UIColor(red: 0.086, green: 0.094, blue: 0.110, alpha: 1))
    static let composerStroke = adaptive(
        UIColor(red: 0.851, green: 0.871, blue: 0.898, alpha: 1),
        UIColor(red: 0.165, green: 0.180, blue: 0.208, alpha: 1))
    static let composerHighlight = adaptive(
        UIColor(white: 1, alpha: 0.9),
        UIColor(white: 1, alpha: 0.07))
    /// The round buttons inside the composer.
    static let control = adaptive(
        UIColor(red: 0.937, green: 0.945, blue: 0.957, alpha: 1),
        UIColor(red: 0.137, green: 0.153, blue: 0.176, alpha: 1))
    static let controlStroke = adaptive(
        UIColor(red: 0.875, green: 0.890, blue: 0.910, alpha: 1),
        UIColor(red: 0.192, green: 0.212, blue: 0.243, alpha: 1))
}

extension LumenPalette {
    /// Code colours: quiet, and at least 4.5:1 on a code block in Light and Dark.
    static func code(_ token: CodeHighlighter.Token) -> Color {
        switch token {
        case .keyword: keywordCode
        case .string: stringCode
        case .number: numberCode
        case .type: typeCode
        case .function: functionCode
        case .comment: commentCode
        }
    }
    private static func hex(_ light: UInt32, _ dark: UInt32) -> Color {
        func colour(_ v: UInt32) -> UIColor {
            UIColor(red: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
        }
        return adaptive(colour(light), colour(dark))
    }
    private static let keywordCode = hex(0x8A3A86, 0xE39BE0)
    private static let stringCode = hex(0x2C6E49, 0x8FD0A5)
    private static let numberCode = hex(0x9A5200, 0xEFB36B)
    private static let typeCode = hex(0x1F5FA8, 0x8BBCF5)
    private static let functionCode = hex(0x4A55B5, 0xB1B8FF)
    private static let commentCode = hex(0x5D6875, 0x98A3B1)
}

enum LumenRadius {
    static let compact: CGFloat = 12
    static let card: CGFloat = 18
    static let message: CGFloat = 20
    static let composer: CGFloat = 26
}

enum LumenSpacing {
    static let screen: CGFloat = 20
    static let control: CGFloat = 12
    static let section: CGFloat = 22
}

enum LumenType {
    static let brand = Font.system(.title2, design: .rounded, weight: .semibold)
    static let section = Font.system(.subheadline, design: .rounded, weight: .semibold)
    static let row = Font.system(.body, design: .default, weight: .medium)
    static let control = Font.system(.subheadline, design: .default, weight: .semibold)
    static let detail = Font.system(.caption, design: .default)
}

struct LumenSurfaceModifier: ViewModifier {
    var radius: CGFloat = LumenRadius.card

    func body(content: Content) -> some View {
        content
            .background(LumenPalette.surface, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(LumenPalette.stroke.opacity(0.75), lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }
}

extension View {
    func lumenSurface(radius: CGFloat = LumenRadius.card) -> some View {
        modifier(LumenSurfaceModifier(radius: radius))
    }
}

struct LumenPrimaryButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(LumenType.control)
            .foregroundStyle(LumenPalette.accentOnFill)
            .padding(.horizontal, 16)
            .frame(minHeight: 44)
            .background(LumenPalette.accent, in: Capsule())
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: configuration.isPressed)
    }
}

/// Switches in the system's own green: an on/off state, not one of Lumen's actions, so it stays out of Lumen's colour.
struct LumenSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Toggle(configuration).toggleStyle(.switch).tint(.green)
    }
}

struct LumenRowButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(
                configuration.isPressed ? LumenPalette.selection : .clear,
                in: RoundedRectangle(cornerRadius: LumenRadius.compact, style: .continuous)
            )
            .contentShape(Rectangle())
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

struct LumenSectionHeader: View {
    var title: String

    var body: some View {
        Text(title)
            .font(LumenType.section)
            .foregroundStyle(LumenPalette.muted)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A compact bar control: a small symbol with a full 44-point touch area. The glass behind it is drawn by the
/// group it sits in, so a pair of controls shares one capsule. `active` fills it, for a mode that is on.
struct LumenBarButton: View {
    let title: String
    let symbol: String
    var active = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                // The size of the system's own bar buttons: 17-point glyphs on 44-point glass.
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(active ? LumenPalette.canvas : LumenPalette.ink)
                .frame(width: 34, height: 34)
                .background {
                    Circle().fill(LumenPalette.ink).opacity(active ? 1 : 0)
                }
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(LumenPressStyle())
        .accessibilityLabel(title)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

/// Shrinks a little under the finger, then springs back.
struct LumenPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.88 : 1)
            .opacity(configuration.isPressed ? 0.7 : 1)
            .animation(.spring(duration: 0.22, bounce: 0.25), value: configuration.isPressed)
    }
}

/// A provider's own mark, drawn in one ink on a quiet tile so a long model list stays calm and reads by shape.
/// The marks come from the web app's vendored set (ios/scripts/provider_icons.py); a provider without one shows
/// its initials instead.
struct ProviderMark: View {
    let id: String
    let name: String
    var size: CGFloat = 28

    private var initials: String {
        let words = name.split { !$0.isLetter && !$0.isNumber }
        let letters = words.count > 1 ? words.prefix(2).compactMap(\.first) : Array(name.prefix(2))
        return String(letters).uppercased()
    }

    var body: some View {
        Group {
            if UIImage(named: "provider-" + id) != nil {
                Image("provider-" + id)
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(width: size * 0.58, height: size * 0.58)
            } else {
                Text(initials)
                    .font(.system(size: size * 0.38, weight: .bold, design: .rounded))
            }
        }
        .foregroundStyle(LumenPalette.ink)
        .frame(width: size, height: size)
        .background(LumenPalette.elevated, in: .rect(cornerRadius: size * 0.3, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
                .strokeBorder(LumenPalette.stroke.opacity(0.6), lineWidth: 0.5)
        }
        .accessibilityHidden(true)
    }
}
