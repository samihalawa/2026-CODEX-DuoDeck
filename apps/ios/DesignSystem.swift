import SwiftUI
import UIKit

// DuoDeck Native Glass design scales and shared native-control wrappers (tokens.json, FAMILY_RULES.md).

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

/// System corner radii (tokens.json radius scale). Corners are continuous.
enum Radius {
    /// Floating-keyboard keys, glyph tiles (29 pt), app icon badges.
    static let xs: CGFloat = 7
    /// Key caps, the picture's corners, window thumbnails.
    static let sm: CGFloat = 10
    /// Wells and media inside a container, callouts, bar buttons.
    static let md: CGFloat = 16
    /// Content containers, cards, the trackpad, floating panels.
    static let lg: CGFloat = 26
}

enum Opacity {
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
    /// System list glyph tile size.
    static let iconTile: CGFloat = 29
    /// Fold hinge clearance applied per half toward the band.
    static let foldClearance: CGFloat = 20
}

extension View {
    /// Liquid Glass on a control that floats over the picture or over content; the material before
    /// iOS 26. Never paint an extra stroke, fill, or shadow on top.
    @ViewBuilder
    func floatingGlass<S: Shape>(in shape: S) -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(.regular, in: shape)
        } else {
            self.background(.ultraThinMaterial, in: shape)
        }
    }

    /// Applies the system glass button style (`.glassProminent` / `.glass` on iOS 26+, bordered before).
    /// Tints only the button itself so outer containers keep `Toggle` switches system green.
    @ViewBuilder
    func glassButton(prominent: Bool = false) -> some View {
        if #available(iOS 26.0, *) {
            if prominent {
                self.buttonStyle(.glassProminent).tint(Color.accentColor)
            } else {
                self.buttonStyle(.glass).tint(Color.accentColor)
            }
        } else {
            if prominent {
                self.buttonStyle(.borderedProminent).tint(Color.accentColor)
            } else {
                self.buttonStyle(.bordered).tint(Color.accentColor)
            }
        }
    }
}

/// Primary or secondary system glass action button (`GlassButton`).
struct GlassButton: View {
    let title: String
    var systemImage: String? = nil
    var prominent: Bool = false
    var fullWidth: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                if let systemImage {
                    Label(title, systemImage: systemImage)
                } else {
                    Text(title)
                }
            }
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .frame(minHeight: ControlSize.hit)
        }
        .glassButton(prominent: prominent)
    }
}

/// Circular 44x44 system glass icon button (`GlassIconButton`).
struct GlassIconButton: View {
    let systemImage: String
    let label: String
    var prominent: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .frame(width: 28, height: 28)
        }
        .accessibilityLabel(label)
        .buttonBorderShape(.circle)
        .glassButton(prominent: prominent)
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
