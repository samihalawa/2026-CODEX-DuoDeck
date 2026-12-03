import SwiftUI
import UIKit

// DuoDeck's few shared values (tokens.json, FAMILY_RULES.md). Controls are the system's own, with
// their own styles: `.glassProminent` / `.glass` from iOS 26, `.borderedProminent` / `.bordered`
// before; the tint is set once at the app's root. No radii, colours or fonts of DuoDeck's own.

/// The 4 pt rhythm.
enum Space {
    static let s1: CGFloat = 4
    static let s2: CGFloat = 8
    static let s3: CGFloat = 12
    static let s4: CGFloat = 16
    static let s5: CGFloat = 20
    static let s6: CGFloat = 24
}

/// The fold gutter on the open iPhone Duo: 20 pt centred on the fold; nothing of DuoDeck's in it.
let foldGutter: CGFloat = 20

extension View {
    /// Liquid Glass on content that floats over the picture (the zoom factor, the precision
    /// capsule); the material before iOS 26. Never an extra stroke, fill or shadow on top.
    @ViewBuilder
    func floatingGlass<S: Shape>(in shape: S) -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(.regular, in: shape)
        } else {
            self.background(.ultraThinMaterial, in: shape)
        }
    }
}

/// Glass controls in a bar share one sampling region on iOS 26.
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
