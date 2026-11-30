import SwiftUI
import UIKit

// The DuoDeck design system's scales (tokens.json) and the modifiers every screen shares. Colours
// are `Palette` (StreamScreen.swift).

/// The 4 pt rhythm: no other gap or padding.
enum Space {
    static let s1: CGFloat = 4
    static let s2: CGFloat = 8
    static let s3: CGFloat = 12
    static let s4: CGFloat = 16
    static let s5: CGFloat = 20
    static let s6: CGFloat = 24
    static let s8: CGFloat = 32
    static let s10: CGFloat = 40
    static let s12: CGFloat = 48
}

/// Corner radii. Corners are continuous.
enum Radius {
    /// Floating-keyboard keys, glyph tiles, thumbnails.
    static let xs: CGFloat = 8
    /// Key caps, chips, fields, the picture.
    static let sm: CGFloat = 12
    /// Bar buttons, callouts, the recovery card, deck tiles.
    static let md: CGFloat = 16
    /// The tour card, the floating keyboard, menus.
    static let lg: CGFloat = 20
    /// Sections, cards, the trackpad.
    static let xl: CGFloat = 24
}

enum Opacity {
    static let pressed: Double = 0.55
    /// Every disabled control.
    static let disabled: Double = 0.4
    static let clear: Double = 0.58
}

enum ControlSize {
    static let hit: CGFloat = 44
    static let row: CGFloat = 52
    static let rowTall: CGFloat = 64
    static let key: CGFloat = 44
    /// Bar button height and least width on the deck.
    static let barButton: CGFloat = 56
    static let barButtonMinWidth: CGFloat = 52
    static let iconTile: CGFloat = 32
}

/// The scheme the system asked for, kept for lists and forms presented from a session, which is
/// itself always dark.
private struct AppColorSchemeKey: EnvironmentKey { static let defaultValue: ColorScheme? = nil }
extension EnvironmentValues {
    var appColorScheme: ColorScheme? {
        get { self[AppColorSchemeKey.self] }
        set { self[AppColorSchemeKey.self] = newValue }
    }
}

private struct AppSchemeRestorer: ViewModifier {
    @Environment(\.appColorScheme) private var appScheme
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        content.environment(\.colorScheme, appScheme ?? scheme)
    }
}

extension View {
    /// Liquid Glass on a control that floats over the picture or over content; the material before
    /// iOS 26. Never on rows, keys or the trackpad.
    @ViewBuilder
    func floatingGlass<S: Shape>(in shape: S) -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(.regular, in: shape)
        } else {
            self.background(.ultraThinMaterial, in: shape)
                .overlay(shape.stroke(Palette.glassEdge, lineWidth: 0.75))
        }
    }

    /// The 1 pt outline that makes a key, a bar button, a chip or the trackpad (3:1 on the deck).
    func keyOutline(radius: CGFloat, color: Color = Palette.keyEdge) -> some View {
        overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(color, lineWidth: 1))
    }

    /// A session surface: dark in both appearances.
    func sessionDark() -> some View { modifier(SessionDark()) }

    /// A list or form presented from a session follows the system's appearance again.
    func appAppearance() -> some View { modifier(AppSchemeRestorer()) }

    /// The one prominent action of a region: glass on iOS 26, bordered prominent before.
    @ViewBuilder
    func prominentAction() -> some View {
        if #available(iOS 26.0, *) {
            self.buttonStyle(.glassProminent)
        } else {
            self.buttonStyle(.borderedProminent)
        }
    }
}

private struct SessionDark: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.appColorScheme) private var appScheme
    func body(content: Content) -> some View {
        content
            .environment(\.appColorScheme, appScheme ?? scheme)
            .environment(\.colorScheme, .dark)
    }
}

/// Glass buttons in a bar share one sampling region on iOS 26.
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat = Space.s2
    @ViewBuilder var content: () -> Content
    var body: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content() }
        } else {
            content()
        }
    }
}
