import SwiftUI
import UIKit
import StreamProtocol

// MARK: - Keys

/// The USB HID usages the portrait key row sends, plus the small character table a latched
/// ⌘/⌃/⌥ needs: those combinations never reach the software keyboard as text.
enum HIDKey {
    static let escape: UInt16 = 0x29
    static let tab: UInt16 = 0x2B
    static let deleteBackward: UInt16 = 0x2A
    static let rightArrow: UInt16 = 0x4F
    static let leftArrow: UInt16 = 0x50
    static let downArrow: UInt16 = 0x51
    static let upArrow: UInt16 = 0x52

    /// US-layout character → HID usage. Shortcuts are named by the unshifted key (⌘⇧S is the S
    /// key with two modifiers), so the character is lowercased first. Returns nil for anything
    /// outside the table — accented letters, emoji, IME output — which stays on the text path.
    static func usage(for character: Character) -> UInt16? {
        let lowered = character.lowercased()
        guard lowered.count == 1, let ascii = lowered.first?.asciiValue else { return nil }
        switch ascii {
        case 0x61...0x7A: return 0x04 + UInt16(ascii - 0x61)   // a–z
        case 0x31...0x39: return 0x1E + UInt16(ascii - 0x31)   // 1–9
        case 0x30: return 0x27                                  // 0
        case 0x20: return 0x2C                                  // space
        case 0x0A, 0x0D: return 0x28                            // return
        case 0x09: return tab
        case 0x08: return deleteBackward
        case 0x2D: return 0x2D                                  // -
        case 0x3D: return 0x2E                                  // =
        case 0x5B: return 0x2F                                  // [
        case 0x5D: return 0x30                                  // ]
        case 0x5C: return 0x31                                  // \
        case 0x3B: return 0x33                                  // ;
        case 0x27: return 0x34                                  // '
        case 0x60: return 0x35                                  // `
        case 0x2C: return 0x36                                  // ,
        case 0x2E: return 0x37                                  // .
        case 0x2F: return 0x38                                  // /
        default: return nil
        }
    }
}

// MARK: - DuoDeck control surface

private struct DuoDeckShortcut: Identifiable {
    let title: String
    let symbol: String
    let key: Character
    let modifiers: KeyModifiers
    var id: String { title }
}

private enum DuoDeckShortcutPreset: String, CaseIterable, Identifiable {
    case editing, browser, windows, developer, presenting
    var id: String { rawValue }
    var title: String {
        switch self {
        case .editing: return "Editing"
        case .browser: return "Browsing"
        case .windows: return "Windows"
        case .developer: return "Code"
        case .presenting: return "Presenting"
        }
    }
    var shortcuts: [DuoDeckShortcut] {
        func shortcut(_ title: String, _ symbol: String, _ key: Character,
                      _ modifiers: KeyModifiers = .command) -> DuoDeckShortcut {
            DuoDeckShortcut(title: title, symbol: symbol, key: key, modifiers: modifiers)
        }
        switch self {
        case .editing:
            return [
                shortcut("Copy", "doc.on.doc", "c"),
                shortcut("Paste", "doc.on.clipboard", "v"),
                shortcut("Undo", "arrow.uturn.backward", "z"),
                shortcut("Find", "magnifyingglass", "f"),
                shortcut("Switch", "rectangle.on.rectangle", "\t"),
                shortcut("Search", "sparkle.magnifyingglass", " ")
            ]
        case .browser:
            return [
                shortcut("Address", "link", "l"),
                shortcut("New Tab", "plus.square", "t"),
                shortcut("Reload", "arrow.clockwise", "r"),
                shortcut("Find", "magnifyingglass", "f"),
                shortcut("Back", "chevron.left", "["),
                shortcut("Forward", "chevron.right", "]")
            ]
        case .windows:
            return [
                shortcut("Switch", "rectangle.on.rectangle", "\t"),
                shortcut("Close", "xmark.square", "w"),
                shortcut("Minimize", "minus.square", "m"),
                shortcut("Overview", "square.grid.2x2", "\u{2191}", .control),
                shortcut("Space Left", "chevron.left", "\u{2190}", .control),
                shortcut("Space Right", "chevron.right", "\u{2192}", .control)
            ]
        case .presenting:
            return [
                shortcut("Next slide", "chevron.right", "→", []),
                shortcut("Previous slide", "chevron.left", "←", []),
                shortcut("Start slideshow", "play.rectangle", "p", [.command, .option]),
                shortcut("Black screen", "rectangle.fill", "b", []),
                shortcut("White screen", "rectangle", "w", []),
                shortcut("Exit slideshow", "escape", "\u{1B}", [])
            ]
        case .developer:
            return [
                shortcut("Run", "play.fill", "r"),
                shortcut("Build", "hammer", "b"),
                shortcut("Save", "square.and.arrow.down", "s"),
                shortcut("Find All", "text.magnifyingglass", "f", [.command, .shift]),
                shortcut("Comment", "text.bubble", "/"),
                shortcut("Next Window", "rectangle.on.rectangle", "`")
            ]
        }
    }
}

// MARK: - Screen

/// Everything the portrait layouts size: the halves at the inner display's size (`.regular`) and at
/// the outer display's (`.compact`), which an iPad window narrower than 600 pt keeps, and a phone
/// held upright (`.phone`), whose rects come from `PhonePortraitLayout`.
///
/// The compact halves are the same screen as the inner display's, not a different one: same 50/50
/// split, same three rows in the same order. They are only 500 pt wide, so the numbers shrink — but
/// nothing shrinks below a 44 pt touch target, which is what forces the one real change: twelve caps
/// do not fit across 472 pt at 44 pt each, so the key row folds into two rows of six.
struct PortraitMetrics {
    let padTop: CGFloat
    let padSide: CGFloat
    let padBottom: CGFloat
    let rowGap: CGFloat

    let barHeight: CGFloat
    let buttonWidth: CGFloat
    let buttonHeight: CGFloat
    let buttonRadius: CGFloat
    let buttonIcon: CGFloat
    let buttonSpacing: CGFloat

    let thumbWidth: CGFloat
    let thumbHeight: CGFloat
    let thumbRadius: CGFloat
    let thumbSpacing: CGFloat
    let thumbPad: CGFloat
    let thumbFade: Double
    let badge: CGFloat

    let capHeight: CGFloat
    let keyGap: CGFloat
    let keyRowGap: CGFloat
    /// Whether the key row folds into two.
    let splitKeys: Bool
    /// The phone's arrangement (`PhonePortraitLayout`) rather than the halves.
    let phone: Bool

    var keyBlockHeight: CGFloat { splitKeys ? capHeight * 2 + keyRowGap : capHeight }

    /// The Laptop board at the inner display's 710×1000.
    static let regular = PortraitMetrics(
        padTop: 12, padSide: 16, padBottom: 24, rowGap: 12,
        barHeight: 72, buttonWidth: 64, buttonHeight: 56, buttonRadius: 16,
        buttonIcon: 22, buttonSpacing: 4,
        thumbWidth: 92, thumbHeight: 58, thumbRadius: 8, thumbSpacing: 12, thumbPad: 8,
        thumbFade: 0.88, badge: 24,
        capHeight: 48, keyGap: 8, keyRowGap: 8, splitKeys: false, phone: false)

    /// The same thing on the outer display's 500×710: an iPad window narrower than 600 pt held
    /// upright (Slide Over, a narrow Split View), as before the phone's arrangement.
    static let compact = PortraitMetrics(
        padTop: 12, padSide: 16, padBottom: 16, rowGap: 12,
        barHeight: 64, buttonWidth: 56, buttonHeight: 56, buttonRadius: 16,
        buttonIcon: 20, buttonSpacing: 4,
        thumbWidth: 80, thumbHeight: 50, thumbRadius: 8, thumbSpacing: 12, thumbPad: 8,
        thumbFade: 0.88, badge: 22,
        capHeight: 44, keyGap: 8, keyRowGap: 8, splitKeys: true, phone: false)

    /// A phone held upright, and the Duo's outer display upright (500×710): the compact styles
    /// (radii, symbol and thumbnail sizes, the badge, the fade). The sizes that place things are
    /// `PhonePortraitLayout`'s, and a button's width is its share of the row at the screen's width.
    static let phone = PortraitMetrics(
        padTop: PhonePortraitLayout.underPicture, padSide: PhonePortraitLayout.side,
        padBottom: PhonePortraitLayout.bottom, rowGap: PhonePortraitLayout.rowGap,
        barHeight: PhonePortraitLayout.stripHeight, buttonWidth: 0,
        buttonHeight: PhonePortraitLayout.buttonHeight, buttonRadius: 16,
        buttonIcon: 20, buttonSpacing: 4,
        thumbWidth: 80, thumbHeight: 50, thumbRadius: 8, thumbSpacing: 12,
        thumbPad: (PhonePortraitLayout.stripHeight - 50) / 2,
        thumbFade: 0.88, badge: 22,
        capHeight: PhonePortraitLayout.capHeight, keyGap: PhonePortraitLayout.gap,
        keyRowGap: PhonePortraitLayout.gap, splitKeys: false, phone: true)

    /// Row 1's symbols sit in a box this tall on the phone, so their labels share one line whatever
    /// each symbol's height (the keyboard's is 15 pt, the gear's 21), as a tab bar's do; Aa's text
    /// gets the same box (`TextScaleControl.iconBox`).
    static let phoneIconBox: CGFloat = 24
}

/// Portrait, in two arrangements. The halves (the inner display's, and an iPad window's) are the
/// "Laptop mode, half folded" board: the upper half is the streamed window on its own, touched
/// directly like in landscape; the lower half is the machine you drive it with (window bar, key
/// row, trackpad), the way a folded laptop's bottom half carries them. A phone's (the maintainer, 2026-09-27)
/// puts the picture in a fixed 16:10 pane at the top and gives the rest to the controls: row 1
/// (Apps, Aa, Keyboard, Desktop, Settings), the thumbnails, six keys and a taller trackpad
/// (`PhonePortraitLayout`). With Larger Picture (the Settings panel's This iPhone; issue #58) the
/// phone's thumbnails go and the picture grows down to the software keyboard while a window
/// streams; the Desktop keeps the usual arrangement (`largerKeyboard`; docs/larger-picture-plan.md).
/// The picture pane, the key row, the trackpad, the drawer and the Settings panel are the same views
/// in both; each arrangement places them.
struct PortraitStreamScreen: View {
    @ObservedObject var client: StreamClient
    var metrics: PortraitMetrics = .regular
    /// Shared by the compact phone deck and the half-folded control surface.
    @AppStorage("DuoDeck.shortcutPreset") private var duoDeckShortcutPreset = "editing"
    @AppStorage("DuoDeck.pointerSensitivity") private var duoDeckPointerSensitivity = 1.25
    @AppStorage("DuoDeck.focusMode") private var duoDeckFocusMode = true
    @AppStorage("DuoDeck.shortcutsVisible") private var duoDeckShortcutsVisible = false
    @AppStorage("DuoDeck.haptics") private var duoDeckHaptics = true
    @AppStorage("DuoDeck.screenTrackingMode") private var screenTrackingRaw = ScreenTrackingMode.direct.rawValue
    @AppStorage("DuoDeck.portraitSplitOffset") private var savedSplitOffset: Double = 0
    @AppStorage("DuoDeck.lockViewportSize") private var lockViewportSize = false
    @GestureState private var splitDragDelta: CGFloat = 0
    @Binding var controlsSettingsOpen: Bool
    @Binding var drawerOpen: Bool
    @Binding var keyboardShown: Bool
    var keyboardSelected: Bool? = nil
    @Binding var textScale: Double?
    @Binding var scaleOpen: Bool
    @Binding var windowMenu: UInt32?
    @Binding var latched: KeyModifiers
    let overlay: InputOverlayProxy
    /// The Settings panel, owned by `StreamScreen` (see its `setSettings`).
    let settingsOpen: Bool
    let setSettings: (_ open: Bool, _ restoreKeyboard: Bool) -> Void
    /// The Menus pull-down opened and went (see `StreamScreen.menusOpened`).
    let menusOpened: () -> Void
    let menusClosed: () -> Void
    /// The panel's open and close motion, scaled about the given point (see `StreamScreen`).
    let settingsTransition: (_ anchor: UnitPoint) -> AnyTransition

    private var isKeyboardSelected: Bool { keyboardSelected ?? keyboardShown }
    /// The stream panel's size in points, for the viewport `StreamScreen` sends the host.
    let onPanelSize: (CGSize) -> Void
    /// Pair This iPad… in the panel (see `StreamScreen.openPairingOverlay`).
    var pairThisDevice: () -> Void = {}
    /// The line over the stream while the link cannot carry the quality, as StreamScreen shows it
    /// (docs/remote-bundle-plan.md §6.7); nil for none.
    var linkLine: String? = nil
    /// Take the Tour in the panel (see `StreamScreen.takeTour`).
    var takeTour: () -> Void = {}
    /// The guided tour reveals its existing full-control targets without changing the preference.
    var forceFullControls = false
    /// Larger Picture on a phone: the software keyboard's height its rows are kept above
    /// (`PhonePortraitLayout.keyboard(for:largerPicture:foldable:)`, while a window streams with the
    /// switch on: `PhonePortraitLayout.largerPicture(switchOn:streaming:)`); nil for the phone's usual
    /// arrangement (the switch off, the Desktop or nothing streaming), and in the halves.
    var largerKeyboard: CGFloat? = nil
    /// The picture's pinch zoom (StreamScreen's; StreamZoom): not watched here, only by the picture's
    /// own view, so a pinch redraws nothing else.
    let zoom: StreamZoomModel
    var keyboardFrame: CGRect = .zero
    var keyboardDuration: Double = 0.25
    var keyboardLiftEnabled: Bool = true
    var focusFractionY: CGFloat = 0.72
    var onFocusPoint: (CGPoint) -> Void = { _ in }
    var precisionHoldZoom: Bool = true
    @State private var portraitPaneFrame: CGRect = .zero
    /// The open Duo held sideways (layouts.md, "A session"): the fold's band in this screen's space,
    /// or the crease's stand-in open flat. The stage is then the leading page and the deck the
    /// trailing one. Nil everywhere else.
    var pagesBand: CGRect? = nil
    /// A task (Settings, Apps) that takes the deck's place on the open Duo and in the laptop pose,
    /// where a sheet would span the fold; nil for the deck itself.
    var deckPane: AnyView? = nil

    private var usesSimpleControls: Bool { duoDeckFocusMode && !forceFullControls }

    private var streamShape: RoundedRectangle { RoundedRectangle(cornerRadius: 12, style: .continuous) }
    /// The Duo's fold across this screen (StreamScreen, iOS 27.1): where the halves split.
    @Environment(\.duoFold) private var duoFold

    var body: some View {
        GeometryReader { geo in
            if let band = pagesBand {
                pages(geo.size, band: band)
            } else if metrics.phone {
                phone(PhonePortraitLayout(size: geo.size, keyboard: largerKeyboard), origin: geo.frame(in: .global).origin)
            } else {
                halves(geo.size)
            }
        }
        #if DEBUG
        .onAppear {
            if UserDefaults.standard.bool(forKey: "DuoDeckControls") { controlsSettingsOpen = true }
        }
        #endif
        .sheet(isPresented: $controlsSettingsOpen) {
            DuoDeckControlsSettings()
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }

    // MARK: Two pages: the open Duo held sideways

    /// The stage is the leading page: the picture aspect-fit at the top, the Mac's windows wrapped
    /// under it. The deck is the trailing page: the bar, the keys, the optional shortcut row and the
    /// trackpad. Nothing is on the fold, and the picture never spans it.
    private func pages(_ size: CGSize, band: CGRect) -> some View {
        let leading = max(0, band.minX)
        let trailing = max(0, size.width - band.maxX)
        let aspect = client.duoPaneAspect(textScale: textScale)
        let natural = ((leading - 2 * DuoPosture.paneInset) / max(aspect, 0.1)).rounded() + 2 * DuoPosture.paneInset
        let pane = min(max(natural, DuoPosture.minimumPane), max(DuoPosture.minimumPane, size.height - 176))
        return HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                picturePane(measured: true)
                    .padding(DuoPosture.paneInset)
                    .frame(height: pane)
                    .animation(.spring(response: 0.36, dampingFraction: 0.86), value: client.videoSize)
                VStack(alignment: .leading, spacing: 8) {
                    Text("Windows")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color.white.opacity(0.7))
                        .accessibilityAddTraits(.isHeader)
                    WindowWrap(client: client, menuFor: $windowMenu)
                        .tourTarget(.strip)
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 40)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .padding(.trailing, ControlSize.foldClearance)
            .frame(width: leading)
            .background(Color.black)

            Color.black.frame(width: band.width)
                .accessibilityHidden(true)

            Group {
                if let deckPane {
                    deckPane
                } else {
                    controls(width: max(0, trailing - ControlSize.foldClearance), duoDeck: true, page: true)
                }
            }
            .padding(.leading, ControlSize.foldClearance)
            .frame(width: trailing)
            .frame(maxHeight: .infinity)
            .background(Color(.systemGroupedBackground))
        }
    }

    // MARK: Two halves: the inner display, an iPad window

    private func halves(_ size: CGSize) -> some View {
        // At the middle, as before; on the Duo (iOS 27.1) at the fold's real band half-folded, and
        // open flat at the picture's own shape (docs/iphone-duo-plan.md, (b1) and (b2)).
        // Interactive split offset allows fluid sliding during Mac display realignments when unlocked
        // and not physically constrained to a hinge crease.
        let base = DuoPosture.portraitSplit(size, duoFold, aspect: client.duoPaneAspect(textScale: textScale),
                                            controls: metrics.controlsHeight)
        let canSlide = duoFold.band == nil && !lockViewportSize
        let dividerHeight: CGFloat = canSlide ? 20 : max(0, base.controls - base.picture)
        let minPicture: CGFloat = 150
        let maxPicture = max(minPicture, size.height - dividerHeight - metrics.controlsHeight - 72)
        let defaultPicture = canSlide ? min(base.picture, maxPicture) : base.picture
        let rawHalf = defaultPicture + (canSlide ? CGFloat(savedSplitOffset) + splitDragDelta : 0)
        // Open flat and upright on the Duo the divider never rests inside the 40 pt band around the
        // crease (layouts.md): it snaps to the nearer side of it.
        let crease: CGFloat? = canSlide && duoFold == .known(nil) && size.height > size.width ? size.height / 2 : nil
        let half = Self.offCrease(min(max(rawHalf, minPicture), maxPicture).rounded(), divider: dividerHeight,
                                  crease: splitDragDelta == 0 ? crease : nil)
        let controlsHeight = max(metrics.controlsHeight, size.height - half - dividerHeight)
        return ZStack(alignment: .topLeading) {
            Color.black

            let foldClear = duoFold.horizontalBand != nil ? ControlSize.foldClearance : 0
            VStack(spacing: 0) {
                picturePane(measured: true)
                    .padding(8)
                    .padding(.bottom, foldClear)
                    .frame(height: half)
                    .animation(.spring(response: 0.36, dampingFraction: 0.86), value: client.videoSize)
                    .animation(.spring(response: 0.36, dampingFraction: 0.86), value: client.active)
                    .animation(.spring(response: 0.32, dampingFraction: 0.88), value: savedSplitOffset)

                if canSlide {
                    splitDivider(minPicture: minPicture, maxPicture: maxPicture, basePicture: defaultPicture)
                        .frame(height: dividerHeight)
                } else {
                    Spacer().frame(height: dividerHeight)
                }

                // Ordinary iPads and narrow iPad windows use the same configurable deck.
                // The fold still decides the split above; it does not gate control preferences.
                Group {
                    // On the inner display / laptop pose a task (Settings, Apps) takes the lower half; the picture stays live.
                    if let deckPane {
                        deckPane
                    } else {
                        controls(width: size.width, duoDeck: true)
                    }
                }
                    .padding(.top, foldClear)
                    .frame(height: controlsHeight)
                    .background(Color(.systemGroupedBackground))
                    .animation(.spring(response: 0.36, dampingFraction: 0.86), value: client.videoSize)
                    .animation(.spring(response: 0.36, dampingFraction: 0.86), value: client.active)
            }
            .animation(splitDragDelta == 0 ? .spring(response: 0.36, dampingFraction: 0.86) : nil, value: half)

            // Same order as landscape: the dim goes over the stream so a tap with the drawer
            // open closes the drawer instead of clicking the Mac. It covers both halves.


            // The drawer's mirror: from just under the window bar at the trailing edge, lined up
            // with the Settings button, entirely in the lower half, so it never spans the Duo's
            // crease and the stream above stays in view. No dim; the tap catcher covers both
            // halves, as the drawer's dim does, so a tap anywhere outside closes the panel first
            // and never reaches the Mac.

        }
    }

    /// `picture` moved so that the divider under it (from `picture` to `picture + divider`) is clear of
    /// `crease ± 20`; unchanged with no crease.
    static func offCrease(_ picture: CGFloat, divider: CGFloat, crease: CGFloat?) -> CGFloat {
        guard let crease else { return picture }
        let low = crease - 20, high = crease + 20
        guard picture < high, picture + divider > low else { return picture }
        return picture + divider / 2 <= crease ? low - divider : high
    }

    private func splitDivider(minPicture: CGFloat, maxPicture: CGFloat, basePicture: CGFloat) -> some View {
        ZStack {
            UnevenRoundedRectangle(topLeadingRadius: 16, bottomLeadingRadius: 0,
                                   bottomTrailingRadius: 0, topTrailingRadius: 16, style: .continuous)
                .fill(Color(.systemGroupedBackground))
            Capsule(style: .continuous)
                .fill(splitDragDelta != 0 ? Color.primary : Color.secondary)
                .frame(width: splitDragDelta != 0 ? 54 : 40, height: 4)
        }
        .frame(maxWidth: .infinity)
        .background(Color.black)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 2, coordinateSpace: .global)
                .updating($splitDragDelta) { value, state, _ in
                    state = value.translation.height
                }
                .onEnded { value in
                    let target = min(max(basePicture + CGFloat(savedSplitOffset) + value.translation.height, minPicture), maxPicture)
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                        savedSplitOffset = Double(target - basePicture)
                    }
                }
        )
        .onTapGesture(count: 2) {
            withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                savedSplitOffset = 0
            }
        }
        .accessibilityLabel("Resize split")
        .accessibilityHint("Drag up or down to resize the Mac screen and trackpad, or double-tap to reset")
    }

    @ViewBuilder
    private func controls(width: CGFloat, duoDeck: Bool, page: Bool = false) -> some View {
        // The laptop pose (layouts.md): the bar with the window strip, the key row, the optional
        // shortcut row and the trackpad. Open Duo deck page (`page == true`): anchored to the bottom
        // for thumb reach (`D1`), order bottom-up: bar last, keys, [shortcuts], trackpad above.
        let laptop = duoFold.horizontalBand != nil
        if page {
            VStack(spacing: metrics.rowGap) {
                trackpad(verticalSpan: nil, sensitivity: CGFloat(duoDeckPointerSensitivity))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel("Mac trackpad")
                if duoDeckShortcutsVisible && !keyboardShown {
                    shortcutRow
                }
                keyRow(.phone).frame(height: metrics.capHeight)
                duoDeckCompactBar
            }
            .padding(.top, metrics.padTop)
            .padding(.horizontal, metrics.padSide)
            .padding(.bottom, metrics.padBottom)
        } else {
            VStack(spacing: metrics.rowGap) {
                if duoDeck && usesSimpleControls && !laptop {
                    duoDeckCompactBar
                } else {
                    windowBar(width: width - 2 * metrics.padSide)
                }
                if !duoDeck || !usesSimpleControls || laptop {
                    keyRow(.full)
                }
                if duoDeck {
                    duoDeckSurface(width: width - 2 * metrics.padSide, header: !laptop)
                } else {
                    trackpad(verticalSpan: nil)
                }
            }
            .padding(.top, metrics.padTop)
            .padding(.horizontal, metrics.padSide)
            .padding(.bottom, metrics.padBottom)
        }
    }

    /// The common actions stay visible; horizontally scrollable when the keyboard or narrow
    /// widths crowd the bar, with Keyboard keeping its consistent placement next to command actions.
    @ViewBuilder
    private var duoDeckCompactBar: some View {
        let content = HStack(spacing: 8) {
            Button {
                setSettings(false, false)
                drawerOpen.toggle()
            } label: {
                StreamControlLabel(title: "Apps", symbol: "square.grid.2x2", selected: drawerOpen)
            }
            .frame(minWidth: keyboardShown ? 58 : nil)
            .accessibilityLabel("Open apps and windows")
            .tourTarget(.apps)
            Button {
                setSettings(false, false)
                overlay.toggleKeyboard()
            } label: {
                StreamControlLabel(title: "Keyboard",
                                   symbol: isKeyboardSelected ? "keyboard.chevron.compact.down" : "keyboard",
                                   selected: isKeyboardSelected)
            }
            .frame(minWidth: keyboardShown ? 62 : nil)
            .accessibilityLabel(isKeyboardSelected ? "Hide the keyboard" : "Show the keyboard")
            .tourTarget(.keyboard)
            if keyboardShown {
                ForEach(["esc", "tab", "ctrl", "opt", "cmd"], id: \.self) { label in
                    quickCommandChip(label)
                }
            }
            DuoDeckShortcutsMenu(client: client, latched: $latched)
                .frame(minWidth: keyboardShown ? 64 : nil)
            SessionViewMenu(client: client, textScale: $textScale) {
                StreamControlLabel(title: "View", symbol: "eye")
            }
            .frame(minWidth: keyboardShown ? 54 : nil)
            if !metrics.phone {
                // Desktop joins the bar wherever it is wider than a phone's (the fixed order: Apps,
                // Keyboard, Shortcuts, View, Desktop, Settings).
                Button {
                    setSettings(false, false)
                    client.select(.desktop)
                } label: {
                    StreamControlLabel(title: "Desktop", symbol: "desktopcomputer", selected: client.active == .desktop)
                }
                .frame(minWidth: keyboardShown ? 58 : nil)
                .accessibilityLabel("Show the full Mac desktop")
            }
            Button {
                setSettings(!settingsOpen, true)
            } label: {
                StreamControlLabel(title: "Settings", symbol: "gearshape", selected: settingsOpen)
            }
            .frame(minWidth: keyboardShown ? 58 : nil)
            .tourTarget(.settings)
        }
        .buttonStyle(.plain)
        .frame(height: metrics.phone ? PhonePortraitLayout.buttonHeight : metrics.barHeight)

        if keyboardShown {
            ScrollView(.horizontal, showsIndicators: false) {
                content
            }
        } else {
            content
        }
    }

    @ViewBuilder
    private func quickCommandChip(_ label: String) -> some View {
        switch label {
        case "ctrl":
            modifierChip("ctrl", .control)
        case "opt":
            modifierChip("opt", .option)
        case "cmd":
            modifierChip("cmd", .command)
        default:
            Button {
                switch label {
                case "esc":
                    KeyChord.press(HIDKey.escape, with: latched).forEach { client.sendFromKeyRow($0) }
                    latched = []
                case "tab":
                    KeyChord.press(HIDKey.tab, with: latched).forEach { client.sendFromKeyRow($0) }
                    latched = []
                default: break
                }
            } label: {
                Text(label)
                    .font(.system(size: 13, weight: .semibold))
                    .frame(minWidth: 32, minHeight: 30)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.roundedRectangle(radius: Radius.sm))
            .accessibilityLabel(label)
        }
    }

    private func modifierChip(_ label: String, _ flag: KeyModifiers) -> some View {
        let binding = Binding(
            get: { latched.contains(flag) },
            set: { enabled in
                if enabled { latched.insert(flag) } else { latched.remove(flag) }
            }
        )
        return Toggle(isOn: binding) {
            Text(label)
                .font(.system(size: 13, weight: .semibold))
                .frame(minWidth: 32, minHeight: 30)
        }
        .toggleStyle(.button)
        .buttonBorderShape(.roundedRectangle(radius: Radius.sm))
        .tint(Color.accentColor)
        .accessibilityLabel(binding.wrappedValue ? "\(label), held. Tap to release." : label)
    }

    private func duoDeckSurface(width: CGFloat, verticalSpan: CGFloat? = nil, header: Bool = true) -> some View {
        VStack(spacing: 8) {
            if header {
                HStack(spacing: 12) {
                    Text(client.macName.isEmpty ? "Trackpad" : client.macName)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 8)
                }
            }
            if metrics.phone && keyboardShown {
                keyRow(.phone).frame(height: PhonePortraitLayout.capHeight)
            }
            if duoDeckShortcutsVisible && !keyboardShown {
                shortcutRow
            }
            trackpad(verticalSpan: verticalSpan, sensitivity: CGFloat(duoDeckPointerSensitivity))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityLabel("Mac trackpad")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var shortcutRow: some View {
        let group = DuoDeckShortcutPreset(rawValue: duoDeckShortcutPreset) ?? .editing
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(group.shortcuts) { shortcut in
                    Button {
                        DuoDeckShortcutsMenu.send(shortcut, client: client, haptics: duoDeckHaptics)
                        latched = []
                    } label: {
                        Label(shortcut.title, systemImage: shortcut.symbol)
                            .font(.subheadline.weight(.medium))
                            .frame(minHeight: 30)
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: Radius.sm))
                }
            }
        }
        .frame(height: ControlSize.hit)
    }

    /// The same Apps button and thumbnails as landscape, at the board's tighter size, with no
    /// Keyboard button (it is in the key row) but with the Aa control, whose ruler opens centred on
    /// it; the strip's end and the Desktop button fade while it is open. `width`: the bar's row.
    private func windowBar(width: CGFloat) -> some View {
        // Apps, Menus, Aa, View, Desktop, Settings, and the strip: Menus only where the row holds it
        // and still a whole thumbnail (not in a 320 pt Slide Over).
        let menusFit = MacMenuButton.fits(width: width, buttons: 6, buttonWidth: metrics.buttonWidth, gap: 12,
                                          thumbWidth: metrics.thumbWidth)
        return HStack(spacing: 12) {
            appsButton()

            windowStrip
                .opacity(scaleOpen ? 0.2 : 1)      // the slider unfolds over the strip's end
                .allowsHitTesting(!scaleOpen)

            // The Mac's menus, as in the landscape bar: only while the Mac sent some.
            if client.menus.hasMenus, menusFit {
                MacMenuButton(client: client, width: metrics.buttonWidth, height: metrics.buttonHeight,
                              radius: metrics.buttonRadius, iconSize: metrics.buttonIcon, spacing: metrics.buttonSpacing,
                              onOpen: menusOpened, onClose: menusClosed)
                    .opacity(scaleOpen ? 0 : 1)
                    .allowsHitTesting(!scaleOpen)
                    .transition(.opacity)
            }

            TextScaleControl(scale: $textScale, open: $scaleOpen,
                             width: metrics.buttonWidth, height: metrics.buttonHeight,
                             radius: metrics.buttonRadius, pointsPerStep: 36,
                             offered: client.textScaleOffersOff, available: client.textScaleSelectable)
                .tourTarget(.textSize)

            SessionViewMenu(client: client, textScale: $textScale) {
                SessionViewBarLabel(width: metrics.buttonWidth, height: metrics.buttonHeight,
                                    radius: metrics.buttonRadius, iconSize: metrics.buttonIcon,
                                    spacing: metrics.buttonSpacing)
            }
            .opacity(scaleOpen ? 0 : 1)
            .allowsHitTesting(!scaleOpen)

            desktopButton()
                .opacity(scaleOpen ? 0 : 1)
                .allowsHitTesting(!scaleOpen)

            settingsButton()
                .opacity(scaleOpen ? 0 : 1)
                .allowsHitTesting(!scaleOpen)
        }
        .frame(height: metrics.barHeight)
        .animation(.easeOut(duration: 0.16), value: scaleOpen)
        .animation(.easeOut(duration: 0.18), value: client.menus.hasMenus)
    }

    // MARK: A phone held upright

    /// Every rect is `PhonePortraitLayout`'s, from this screen's size alone: the picture's pane is
    /// fixed at 16:10, so a 16:9 window gets black bars above and below and nothing under it moves.
    /// Row 1 holds the Keyboard button, which the software keyboard never covers; the keyboard
    /// covers the trackpad (this screen ignores its safe area, so nothing moves up). The drawer and
    /// the Settings panel hang under row 1, which stays live and undimmed while they are open, as
    /// the landscape bar does; the dim and the tap catcher cover everything else, so a tap outside
    /// closes them and never reaches the Mac.
    ///
    /// With Larger Picture (`layout.largerPicture`: the switch on while a window streams; the
    /// Desktop, which Aa never resizes, and nothing streaming keep the usual arrangement, so
    /// StreamScreen hands this no keyboard then) there is no thumbnails' row: the picture gets every
    /// point that keeps the key row 10 pt above the software keyboard, its pane at the picture's own
    /// shape at the top of that room (`pane(video:)`), the trackpad is the keyboard's footprint, and
    /// the Menus button joins row 1 after Apps. Windows come from Apps (an open app again shows its
    /// next window) and from the Mac's Window menu; the drawer opens above row 1, over the room
    /// (`layout.drawer`), so a keyboard up, the Mac's or its own search field's, covers none of it.
    /// The viewport is the layout's picture in both arrangements (with Larger Picture the whole
    /// room), so the Mac fits a window to all of it; a switch between the Desktop and a window
    /// changes the arrangement and so sends one new viewport, as a rotation does.
    private func phone(_ layout: PhonePortraitLayout, origin: CGPoint) -> some View {
        let span = layout.trackpadSpan(video: client.videoSize)
        return phoneStack(layout, span: span)
            // The viewport: the picture's pane, or with Larger Picture its whole room (never the pane
            // at the picture's shape, which would hold a window at the shape it has).
            .onChange(of: layout.picture.size, initial: true) { _, size in onPanelSize(size) }
            #if DEBUG
            .modifier(PhoneConsole(layout: layout, span: span, video: client.videoSize, origin: origin))
            #endif
    }

    private func phoneStack(_ layout: PhonePortraitLayout, span: CGFloat) -> some View {
        let larger = layout.largerPicture
        let simplified = usesSimpleControls && !larger
        // Keep the picture and keyboard anchor stable. The compact deck uses the old strip,
        // key row and trackpad space, so the viewport and direct-touch geometry stay unchanged.
        let deck = CGRect(x: layout.row1.minX, y: layout.strip.minY,
                          width: layout.row1.width,
                          height: max(0, layout.trackpad.maxY - layout.strip.minY))
        let rects: [CGRect] = simplified ? [layout.picture, layout.row1, deck]
            : larger ? [layout.pane(video: client.videoSize), layout.row1, layout.keys, layout.trackpad]
                     : [layout.picture, layout.row1, layout.strip, layout.keys, layout.trackpad]
        return ZStack(alignment: .topLeading) {
            Color(.systemGroupedBackground)

            // While the drawer is open VoiceOver skips what it dims (a double-tap there would reach
            // the Mac, where a tap only closes the drawer): row 1, then the drawer. The drawer and the
            // Settings panel cover the strip but for its first thumbnail's badge, which sticks out
            // past row 1's leading edge; the strip goes while either is open, so nothing cut shows
            // beside them.
            PhoneRows(size: layout.size, rects: rects) {
                picturePane(measured: false).accessibilityHidden(drawerOpen)
                if simplified {
                    duoDeckCompactBar
                    duoDeckSurface(width: deck.width, verticalSpan: span)
                        .accessibilityHidden(drawerOpen)
                } else {
                    phoneRow1(layout, menus: larger && client.menus.hasMenus)
                    if !larger {
                        phoneRow2(layout)
                                .accessibilityHidden(drawerOpen)
                    }
                    keyRow(.phone).accessibilityHidden(drawerOpen)
                    trackpad(verticalSpan: span).accessibilityHidden(drawerOpen)
                }
            }




        }
    }

    /// Row 1: the landscape bar's five, in its order, widened to share the row with the key row's
    /// whitespace between them (the maintainer). Aa's ruler unfolds over the row; the other four fade and take
    /// no touch until it folds. `menus`: Larger Picture's row 1 while the Mac sent menus, the Menus
    /// button after Apps, six to the row (`buttonsBesideMenus`), where the landscape bar has it.
    private func phoneRow1(_ layout: PhonePortraitLayout, menus: Bool) -> some View {
        let width = (menus ? layout.buttonsBesideMenus : layout.buttons)[PhonePortraitLayout.Button.apps.rawValue].width
        return HStack(spacing: PhonePortraitLayout.gap) {
            appsButton(width: width)
                .opacity(scaleOpen ? 0 : 1)
                .allowsHitTesting(!scaleOpen)
                .tourTarget(.apps)

            if menus {
                MacMenuButton(client: client, width: layout.menus.width, height: layout.menus.height,
                              radius: metrics.buttonRadius, iconSize: metrics.buttonIcon, spacing: metrics.buttonSpacing,
                              iconBox: PortraitMetrics.phoneIconBox, onOpen: menusOpened, onClose: menusClosed)
                    .opacity(scaleOpen ? 0 : 1)
                    .allowsHitTesting(!scaleOpen)
                    .transition(.opacity)
            }

            TextScaleControl(scale: $textScale, open: $scaleOpen,
                             width: width, height: layout.row1.height,
                             radius: metrics.buttonRadius, pointsPerStep: menus ? layout.rulerStepBesideMenus : layout.rulerStep,
                             iconBox: PortraitMetrics.phoneIconBox, iconSpacing: metrics.buttonSpacing,
                             offered: client.textScaleOffersOff, available: client.textScaleSelectable)
                .tourTarget(.textSize)

            barButton(open: keyboardShown, symbol: "keyboard", label: "Keyboard", width: width,
                      accessibilityLabel: keyboardShown ? "Hide the keyboard" : "Show the keyboard",
                      action: {
                          setSettings(false, false)
                          overlay.toggleKeyboard()
                      })
                .opacity(scaleOpen ? 0 : 1)
                .allowsHitTesting(!scaleOpen)
                .tourTarget(.keyboard)

            SessionViewMenu(client: client, textScale: $textScale) {
                SessionViewBarLabel(width: width, height: layout.row1.height,
                                    radius: metrics.buttonRadius, iconSize: metrics.buttonIcon,
                                    iconBox: PortraitMetrics.phoneIconBox, spacing: metrics.buttonSpacing)
            }
            .opacity(scaleOpen ? 0 : 1)
            .allowsHitTesting(!scaleOpen)

            desktopButton(width: width)
                .opacity(scaleOpen ? 0 : 1)
                .allowsHitTesting(!scaleOpen)

            settingsButton(width: width)
                .opacity(scaleOpen ? 0 : 1)
                .allowsHitTesting(!scaleOpen)
        }
        .animation(.easeOut(duration: 0.16), value: scaleOpen)
        .animation(.easeOut(duration: 0.18), value: menus)
    }

    /// Row 2: the thumbnails, and at the row's end, under Settings, the Menus button while the Mac
    /// sent menus (`PhonePortraitLayout.menus`), which it takes from the strip's width: next to the
    /// thumbnails because its menus are the picked window's app's, as in the other bars, and out of
    /// row 1, whose five share the row (the approved mockup's). The strip still shows a whole
    /// thumbnail and more on every phone.
    private func phoneRow2(_ layout: PhonePortraitLayout) -> some View {
        let menus = client.menus.hasMenus
        let strip = menus ? layout.stripBesideMenus : layout.strip
        return ZStack(alignment: .topLeading) {
            windowStrip.frame(width: strip.width, height: strip.height)
            if menus {
                MacMenuButton(client: client, width: layout.menus.width, height: layout.menus.height,
                              radius: metrics.buttonRadius, iconSize: metrics.buttonIcon, spacing: metrics.buttonSpacing,
                              iconBox: PortraitMetrics.phoneIconBox, onOpen: menusOpened, onClose: menusClosed)
                    .offset(x: layout.menus.minX - layout.strip.minX, y: layout.menus.minY - layout.strip.minY)
                    .transition(.opacity)
            }
        }
        .frame(width: layout.strip.width, height: layout.strip.height, alignment: .topLeading)
        .animation(.easeOut(duration: 0.18), value: menus)
    }

    // MARK: Shared by both

    /// Identical to the landscape stream panel, including the direct-touch overlay: in every layout
    /// this is the view that holds first responder, so the software keyboard types here. `measured`:
    /// its size is the panel the video is fitted into, which the viewport sends the Mac (the halves);
    /// a phone sends its layout's picture instead (`phone`), the same rect or, with Larger Picture,
    /// the room this pane sits at the top of.
    private var portraitKeyboardLift: CGFloat {
        guard keyboardShown, keyboardLiftEnabled, keyboardFrame.height >= 80,
              portraitPaneFrame.width > 0, portraitPaneFrame.height > 0 else { return 0 }
        let overlap = max(0, portraitPaneFrame.maxY - keyboardFrame.minY)
        guard overlap > 1 else { return 0 }
        let videoRect = HEVCDisplayView.videoRect(in: CGRect(origin: .zero, size: portraitPaneFrame.size),
                                                  videoSize: client.videoSize)
        let activeY = client.shownPointer?.y ?? client.displayView.lastPointer.y
        let chosenY = (activeY.isFinite && activeY >= 0 && activeY <= 1) ? activeY : focusFractionY
        return KeyboardViewportLift.compute(
            paneSize: portraitPaneFrame.size,
            videoRect: videoRect,
            zoom: zoom.zoom,
            keyboardOverlap: overlap,
            focusFractionY: max(focusFractionY, chosenY),
            topClearance: 10)
    }

    private func picturePane(measured: Bool) -> some View {
        let lift = portraitKeyboardLift
        return ZStack {
            // Scaled and moved by the picture's zoom, inside the clip below.
            ZoomedStreamView(client: client, zoom: zoom, keyboardLift: lift)
                .animation(.easeOut(duration: max(0.18, keyboardDuration)), value: lift)
            InputOverlay(videoSize: client.videoSize,
                         send: { client.sendInput($0) },
                         setOwnPointer: { client.setOwnPointer($0, from: $1) },
                         proxy: overlay,
                         isKeyboardShown: $keyboardShown,
                         latchedModifiers: latched,
                         onModifiersConsumed: { latched = [] },
                         sendGesture: { client.sendGesture($0, fingers: $1) },
                         macRepeatsKeys: { KeyTyping.macRepeats(keyRepeat: client.hostKeyRepeat) },
                         readZoom: { [zoom] in zoom.zoom },
                         writeZoom: { [zoom] in zoom.set($0) },
                         animateZoom: { [zoom] target, dur in zoom.animate(to: target, duration: dur) },
                         onPrecisionZoomChange: { [zoom] active in zoom.precisionZoomActive = active },
                         onFocusPoint: onFocusPoint,
                         keyboardLift: lift,
                         precisionHoldZoomEnabled: precisionHoldZoom,
                         trackingMode: ScreenTrackingMode(rawValue: screenTrackingRaw) ?? .direct,
                         trackpadSensitivity: CGFloat(duoDeckPointerSensitivity),
                         pointerFeed: { let f = client.pointerFeedState; return (f.anchor, f.reseeds) })
        }
        .background(Color.black)
        // Pick window, starting picture, recovery, locked Mac (`E1`, `E2`, `N5`).
        .overlay { SourcePickerOverlay(client: client) }
        .overlay { AwaitingPictureOverlay(client: client) }
        .overlay { VideoRecoveryShade(client: client, openSettings: { setSettings(true, true) }) }
        .overlay { LockedMacShade(client: client) }
        .overlay(alignment: .top) { PrecisionZoomBadge(zoom: zoom) }
        .overlay(alignment: .bottomLeading) { DiagnosticsReadout(client: client) }
        .overlay(alignment: .top) { LinkLineView(text: linkLine) }
        .clipShape(streamShape)
        .overlay(streamShape.strokeBorder(Color.white.opacity(0.09), lineWidth: 1))
        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }, action: { rect in
            portraitPaneFrame = rect
            if measured { onPanelSize(rect.size) }
        })
        .tourTarget(.stream)
    }

    private var windowStrip: some View {
        WindowStrip(client: client, width: metrics.thumbWidth, height: metrics.thumbHeight,
                    radius: metrics.thumbRadius, spacing: metrics.thumbSpacing,
                    pad: metrics.thumbPad, fade: metrics.thumbFade, badge: metrics.badge,
                    menuFor: $windowMenu)
            .tourTarget(.strip, inset: WindowStrip.tourBand(pad: metrics.thumbPad))
    }

    /// A key row key keeps what the sprite shows (StreamClient.sendFromKeyRow).
    private func keyRow(_ keys: KeyRow.Keys) -> some View {
        KeyRow(metrics: metrics, keys: keys, latched: $latched, keyboardShown: keyboardShown,
               keyboardSelected: keyboardSelected,
               send: { client.sendFromKeyRow($0) },
               toggleKeyboard: { overlay.toggleKeyboard() },
               showSpotlight: client.active == .desktop)
            .tourTarget(.keys)
    }

    private func trackpad(verticalSpan: CGFloat?, sensitivity: CGFloat? = nil) -> some View {
        Trackpad(send: { client.sendInput($0) },
                 setPointer: { client.setOwnPointer($0, from: .trackpad) },
                 feed: { let f = client.pointerFeedState; return (f.anchor, f.reseeds) },
                 onFingers: { client.trackpadFingers($0) },
                 latched: latched,
                 onModifiersConsumed: { latched = [] },
                 verticalSpan: verticalSpan,
                 pointerSensitivity: sensitivity ?? CGFloat(duoDeckPointerSensitivity),
                 sendGesture: { client.sendGesture($0, fingers: $1) },
                 precisionHoldZoomEnabled: precisionHoldZoom,
                 videoSize: client.videoSize,
                 readZoom: { [zoom] in zoom.zoom },
                 writeZoom: { [zoom] in zoom.set($0) },
                 animateZoom: { [zoom] target, dur in zoom.animate(to: target, duration: dur) },
                 onPrecisionZoomChange: { [zoom] active in zoom.precisionZoomActive = active },
                 onFocusPoint: onFocusPoint)
            .tourTarget(.trackpad)
    }

    private var drawer: some View { AppDrawer(client: client, drawerOpen: $drawerOpen) }

    /// The drawer's dim: a tap on it closes the drawer instead of clicking the Mac.
    private var dim: some View {
        Color.black.opacity(0.58)
            .contentShape(Rectangle())
            .onTapGesture { withAnimation(.easeOut(duration: 0.18)) { drawerOpen = false } }
            .accessibilityHidden(true)
            .transition(.opacity)
    }

    private func appsButton(width: CGFloat? = nil) -> some View {
        barButton(open: drawerOpen, symbol: "magnifyingglass", label: "Apps", width: width,
                  accessibilityLabel: drawerOpen ? "Close the app list" : "Open the app list",
                  action: {
                      setSettings(false, false)
                      withAnimation(.easeOut(duration: 0.18)) { drawerOpen.toggle() }
                  })
    }

    private func desktopButton(width: CGFloat? = nil) -> some View {
        barButton(open: client.active == .desktop, symbol: "desktopcomputer", label: "Desktop", width: width,
                  accessibilityLabel: "Show the full Mac desktop",
                  action: { client.select(.desktop) })
    }

    /// Leave's old slot: Disconnect is the Settings panel's pinned last row now.
    private func settingsButton(width: CGFloat? = nil) -> some View {
        barButton(open: settingsOpen, symbol: "gearshape", label: "Settings", width: width,
                  accessibilityLabel: settingsOpen ? "Close settings" : "Settings for \(client.macName.isEmpty ? "the Mac" : client.macName)",
                  action: { setSettings(!settingsOpen, true) })
            .tourTarget(.settings)
    }

    /// A bar button at the board's size, or at `width` (the phone's share of its row). On the phone
    /// the symbol sits in a fixed box, so the five labels share one line, and the labels stay on one
    /// line, shrinking a little before they would wrap (Bold Text at 320 pt); the row does not grow
    /// with the text size, so at the accessibility sizes a long press shows the button large.
    @ViewBuilder
    private func barButton(open: Bool, symbol: String, label: String, width: CGFloat? = nil,
                           accessibilityLabel: String, action: @escaping () -> Void) -> some View {
        BarButton(open: open, width: width ?? metrics.buttonWidth, height: metrics.buttonHeight,
                  radius: metrics.buttonRadius, accessibilityLabel: accessibilityLabel, action: action) {
            VStack(spacing: metrics.buttonSpacing) {
                if metrics.phone {
                    Image(systemName: symbol)
                        .font(.system(size: metrics.buttonIcon))
                        .frame(height: PortraitMetrics.phoneIconBox)
                } else {
                    Image(systemName: symbol)
                        .font(.system(size: metrics.buttonIcon))
                }
                Text(label)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
        }
        .accessibilityShowsLargeContentViewer { Label(label, systemImage: symbol) }
    }
}

/// The phone's parts at their `PhonePortraitLayout` rects, each proposed exactly its rect, in the
/// order they are declared (picture, row 1, strip, key row, trackpad; no strip with Larger Picture),
/// which is the reading order VoiceOver takes.
private struct PhoneRows: Layout {
    let size: CGSize
    let rects: [CGRect]

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, rect) in zip(subviews, rects) {
            subview.place(at: CGPoint(x: bounds.minX + rect.minX, y: bounds.minY + rect.minY), anchor: .topLeading,
                          proposal: ProposedViewSize(rect.size))
        }
    }
}

#if DEBUG
/// The phone's console lines for the gates (ContentView's contract): `trackpad: 412×304 pt, vertical
/// span 410.1 pt (Larger Picture, …)` whenever the pad or its span changes, and `keyboard: up, 320 pt
/// tall, its top at 574 pt in the stream screen; the key row ends 10 pt above it, …` each time the
/// software keyboard has moved (its frame is the screen's; `origin` is the stream screen's in the
/// window). Once it has moved (the did-change notification): on fresh simulators the will-change
/// one went unheard now and then.
private struct PhoneConsole: ViewModifier {
    let layout: PhonePortraitLayout
    let span: CGFloat
    let video: CGSize
    let origin: CGPoint

    func body(content: Content) -> some View {
        content
            .onChange(of: [layout.trackpad.width, layout.trackpad.height, span], initial: true) { _, _ in
                print(trackpadLine)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidChangeFrameNotification)) { note in
                guard let end = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
                print(keyboardLine(end))
            }
    }

    private var trackpadLine: String {
        var line = "trackpad: \(Self.points(layout.trackpad.width))×\(Self.points(layout.trackpad.height)) pt, vertical span "
        line += String(format: "%.1f", span) + " pt"
        if layout.largerPicture {
            let pane = layout.pane(video: video)
            line += " (Larger Picture: the picture \(Self.points(pane.width))×\(Self.points(pane.height))"
            line += " in a room of \(Self.points(layout.picture.width))×\(Self.points(layout.picture.height)))"
        }
        return line
    }

    private func keyboardLine(_ end: CGRect) -> String {
        let top: CGFloat = end.minY - origin.y
        guard end.height > 0, top < layout.size.height else { return "keyboard: down" }
        let clear: CGFloat = top - layout.keys.maxY
        var line = "keyboard: up, \(Self.points(end.height)) pt tall, its top at \(Self.points(top)) pt in the stream screen; "
        line += "the key row ends \(Self.points(abs(clear))) pt " + (clear >= 0 ? "above" : "under") + " it, "
        line += "row 1 \(Self.points(top - layout.row1.maxY)) pt above it"
        if let planned = layout.keyboard { line += " (Larger Picture, planned for a keyboard of \(Self.points(planned)) pt)" }
        return line
    }

    /// Whole points as whole numbers, anything else to a tenth.
    private static func points(_ value: CGFloat) -> String {
        abs(value - value.rounded()) < 0.01 ? "\(Int(value.rounded()))" : String(format: "%.1f", value)
    }
}
#endif

private extension View {
    /// This view with its top-leading corner at `origin`, in a view the size of the whole screen, so
    /// a transition's anchor is a point of the screen; the room around it takes no touch.
    func placed(at origin: CGPoint, in size: CGSize) -> some View {
        padding(.leading, origin.x)
            .padding(.top, origin.y)
            .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    /// This view at exactly `rect`, in a view the size of the whole screen.
    func placed(_ rect: CGRect, in size: CGSize) -> some View {
        frame(width: rect.width, height: rect.height).placed(at: rect.origin, in: size)
    }
}

// MARK: - Key row

/// A key row cap that is held (HeldCap): dimmed while a finger is on it, and its press told as it
/// begins and ends (the Button's own pressed state), so its key is down on the Mac from the touch to
/// the release. The Button's action (which also ends a press whose end was not told), the Large Content
/// Viewer and the accessibility activation are the Button's, as for every other cap.
/// System bordered button that reports touch-down/touch-up for HeldCap auto-repeat (`N3`).
private struct HeldCapButton<LabelContent: View>: View {
    let held: ((Bool) -> Void)?
    let action: () -> Void
    @ViewBuilder let label: () -> LabelContent
    @GestureState private var pressed = false

    var body: some View {
        let btn = Button(action: action) {
            label()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: Radius.sm))
        .tint(.primary)
        if let held {
            btn
                .simultaneousGesture(
                    DragGesture(minimumDistance: 0)
                        .updating($pressed) { _, state, _ in state = true }
                )
                .onChange(of: pressed) { _, isDown in held(isDown) }
        } else {
            btn
        }
    }
}

/// One cap in the key row, as data, so each layout can pick its own set and fold it.
private enum Key {
    /// A key that types itself: the cap's text, its HID usage, its accessibility label.
    case press(String, UInt16, String)
    /// An arrow: SF Symbol, HID usage, label.
    case arrow(String, UInt16, String)
    /// A latching modifier: cap text, the bit it holds, its name.
    case modifier(String, KeyModifiers, String)
    /// The software keyboard toggle.
    case keyboard
    /// Spotlight on the Mac: always exactly ⌘Space, whatever is latched.
    case spotlight

    #if DEBUG
    /// What the cap says, for `-DuoDeckInputTest` to find it by.
    var title: String? {
        switch self {
        case .press(let title, _, _), .modifier(let title, _, _): return title
        case .arrow, .keyboard, .spotlight: return nil
        }
    }
    #endif
}

/// The keys a Mac needs that a software keyboard does not offer. In the halves (`.full`): escape,
/// tab, the four modifiers, the four arrows, the keyboard itself and Spotlight, twelve equal caps
/// across the screen at 48 pt tall, ≈49 pt wide at 710 pt — or, in the compact halves where twelve
/// 44 pt caps do not fit across 472 pt, six and then six, 72 pt wide at 500 pt. On a phone
/// (`.phone`): escape, tab and the four modifiers, six caps across the row; the Keyboard button is
/// in row 1, and Spotlight is cmd then space on the keyboard (a latched ⌘ turns a typed space into
/// ⌘Space). Arrows there come from a hardware keyboard. Escape, tab and the arrows are down on the
/// Mac while a finger holds them, so the Mac repeats them (HeldCap, #162), but for the phone's at the
/// accessibility text sizes, whose long press shows the cap large (`capsHold`).
private struct KeyRow: View {
    enum Keys { case full, phone }

    let metrics: PortraitMetrics
    let keys: Keys
    @Binding var latched: KeyModifiers
    let keyboardShown: Bool
    var keyboardSelected: Bool? = nil
    let send: (InputEvent) -> Void
    let toggleKeyboard: () -> Void
    /// Spotlight's panel is its own Mac window, so it only shows up in the stream while the whole
    /// desktop is the source. Anywhere else the key would be a cap that does something invisible.
    let showSpotlight: Bool
    /// Escape, tab or an arrow held down (HeldCap): its key is down on the Mac until the finger leaves.
    @State private var heldCap = HeldCap()
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// Whether escape, tab and the arrows are held from the touch to the release: everywhere but where a
    /// long press shows a cap large (the phone's caps at the accessibility text sizes), so that long press
    /// stays a look, a tap at its release as before, and never a key held down and repeating on the Mac.
    private var capsHold: Bool { !(keys == .phone && dynamicTypeSize.isAccessibilitySize) }

    private static let all: [Key] = [
        .press("esc", HIDKey.escape, "Escape"),
        .press("tab", HIDKey.tab, "Tab"),
        .modifier("ctrl", .control, "Control"),
        .modifier("opt", .option, "Option"),
        .modifier("cmd", .command, "Command"),
        .modifier("shift", .shift, "Shift"),
        .arrow("chevron.left", HIDKey.leftArrow, "Left arrow"),
        .arrow("chevron.down", HIDKey.downArrow, "Down arrow"),
        .arrow("chevron.up", HIDKey.upArrow, "Up arrow"),
        .arrow("chevron.right", HIDKey.rightArrow, "Right arrow"),
        .spotlight,
    ]

    /// The six that name a key.
    private static let phone = Array(all.prefix(6))

    private var shown: [Key] {
        switch keys {
        case .phone: return Self.phone
        case .full: return showSpotlight ? Self.all : Self.all.filter { if case .spotlight = $0 { return false } else { return true } }
        }
    }

    /// One row, or the compact halves' split: the six command/modifier caps first, then arrows +
    /// optional Spotlight, with the Keyboard toggle pinned consistently at the trailing boundary of
    /// `.full` (never shifting inward when Spotlight appears/disappears).
    private var rows: [[Key]] {
        guard metrics.splitKeys else { return [shown] }
        return [Array(shown.prefix(6)), Array(shown.dropFirst(6))]
    }

    var body: some View {
        VStack(spacing: metrics.keyRowGap) {
            ForEach(rows.indices, id: \.self) { row in
                HStack(spacing: metrics.keyGap) {
                    ForEach(rows[row].indices, id: \.self) { index in
                        key(rows[row][index])
                    }
                    if keys == .full && row == rows.count - 1 {
                        Rectangle()
                            .fill(Color(.separator))
                            .frame(width: 1, height: max(18, metrics.capHeight - 16))
                            .padding(.horizontal, 2)
                        key(.keyboard)
                            .frame(width: max(46, metrics.capHeight + 6))
                    }
                }
                .frame(height: metrics.capHeight)
            }
        }
        .frame(height: metrics.keyBlockHeight)
        // Gone from the screen (a turn, the stream's end) with a cap held: no release comes, so it
        // comes up here.
        .onDisappear { heldCap.releaseAll().forEach(send) }
        #if DEBUG
        .onAppear(perform: runInputTest)
        #endif
    }

    @ViewBuilder private func key(_ key: Key) -> some View {
        switch key {
        case .press(let title, let usage, let label):
            cap(open: false, label: label, largeContent: title, held: capsHold ? { touch(usage, down: $0) } : nil,
                action: { activate(usage) }) { text(title) }
        case .arrow(let symbol, let usage, let label):
            cap(open: false, label: label, held: capsHold ? { touch(usage, down: $0) } : nil, action: { activate(usage) }) {
                Image(systemName: symbol)
                    .font(.system(size: 17, weight: .semibold))
            }
        case .modifier(let title, let flag, let label):
            latchKey(key, title, flag, label: label)
        case .keyboard:
            let active = keyboardSelected ?? keyboardShown
            cap(open: active,
                label: active ? "Hide the keyboard" : "Show the keyboard",
                action: { tap(key) }) {
                Image(systemName: "keyboard")
                    .font(.system(size: 20))
            }
        case .spotlight:
            cap(open: false, label: "Open Spotlight on the Mac", action: { tap(key) }) {
                Image(systemName: Spotlight.symbol)
                    .font(.system(size: 19))
            }
        }
    }

    /// A finger landed on escape, tab or an arrow, or left it (HeldCap): its key down with what is
    /// latched, which is spent, or its key up.
    private func touch(_ usage: UInt16, down: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        guard down else { heldCap.touchUp(usage, at: now).forEach(send); return }
        let events = heldCap.touchDown(usage, latched: latched, at: now)
        events.forEach(send)
        if HeldCap.spendsLatch(events) { latched = [] }
    }

    /// Escape's, tab's or an arrow's action: nothing after a finger's touch (its key went down and up
    /// with it; or its up, if the press's end was not told yet); from VoiceOver, Switch Control, Voice
    /// Control or a keyboard, or where the caps do not hold (`capsHold`), the whole press, as `tap`.
    private func activate(_ usage: UInt16) {
        let events = heldCap.activated(usage, latched: latched, at: ProcessInfo.processInfo.systemUptime)
        events.forEach(send)
        if HeldCap.spendsLatch(events) { latched = [] }
    }

    /// What a tap on each cap does (escape, tab and the arrows: a whole press at once, as an assistive
    /// technology's activation sends it).
    private func tap(_ key: Key) {
        switch key {
        case .press(_, let usage, _), .arrow(_, let usage, _):
            press(usage)
        case .modifier(_, let flag, _):
            latched.formSymmetricDifference(flag)
        case .keyboard:
            toggleKeyboard()
        case .spotlight:
            // Latched modifiers do not join ⌘Space, but the tap still spends them.
            Spotlight.press(send: send)
            latched = []
        }
    }

    // MARK: Caps

    /// `largeContent`: the cap's text, which the phone's caps (fixed in size, as the row is) show
    /// large on a long press at the accessibility text sizes. `held`: told when a finger's press on the
    /// cap begins and ends (escape, tab and the arrows: HeldCap); the other caps act on their tap alone.
    @ViewBuilder
    private func cap<Content: View>(open: Bool, label: String, largeContent: String? = nil,
                                    held: ((Bool) -> Void)? = nil,
                                    action: @escaping () -> Void,
                                    @ViewBuilder content: @escaping () -> Content) -> some View {
        let base = Group {
            if open {
                Button(action: action) {
                    content().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.roundedRectangle(radius: Radius.sm))
                .tint(Color.accentColor)
            } else {
                HeldCapButton(held: held, action: action, label: content)
            }
        }
        .accessibilityLabel(label)
        if keys == .phone, let largeContent {
            base.accessibilityShowsLargeContentViewer { Text(largeContent) }
        } else {
            base
        }
    }

    private func text(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 13, weight: .medium))
            .lineLimit(1)
            .minimumScaleFactor(0.65)
            .allowsTightening(true)
    }

    /// A latching modifier rendered as `Toggle(.button)` (`R3`).
    @ViewBuilder
    private func latchKey(_ key: Key, _ title: String, _ flag: KeyModifiers, label: String) -> some View {
        let on = latched.contains(flag)
        let toggle = Toggle(isOn: Binding(
            get: { latched.contains(flag) },
            set: { _ in tap(key) }
        )) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(on ? .white : .primary)
                .lineLimit(1)
                .minimumScaleFactor(0.65)
                .allowsTightening(true)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .toggleStyle(.button)
        .buttonBorderShape(.roundedRectangle(radius: Radius.sm))
        .background(on ? Color.clear : Color(.tertiarySystemFill),
                    in: RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
        .tint(Color.accentColor)
        .accessibilityLabel(on ? "\(label), held. Tap to release." : "\(label), hold for the next key")
        if keys == .phone {
            toggle.accessibilityShowsLargeContentViewer { Text(title) }
        } else {
            toggle
        }
    }

    /// escape, tab and the arrows: down and up, carrying whatever is latched, and the latch is
    /// spent — ⌥← is one tap on opt then one on the left arrow.
    private func press(_ usage: UInt16) {
        KeyChord.press(usage, with: latched).forEach(send)
        latched = []
    }

    #if DEBUG
    /// DEBUG `-DuoDeckInputTest 1` (ContentView's contract), the key row's half: once per launch, taps
    /// cmd, esc, shift and ctrl through `tap`, as the caps do, 1.0, 1.4, 1.8 and 2.0 s after the row
    /// shows: ⌘esc goes out and spends the ⌘ latch, and shift and ctrl stay latched for the
    /// trackpad's tap (TrackpadSurface's half).
    private func runInputTest() {
        guard InputTest.claim("key row") else { return }
        for (time, title) in [(1.0, "cmd"), (1.4, "esc"), (1.8, "shift"), (2.0, "ctrl")] {
            DispatchQueue.main.asyncAfter(deadline: .now() + time) {
                guard let key = shown.first(where: { $0.title == title }) else {
                    print("input test: no \(title) cap in this key row"); return
                }
                tap(key)
                print("input test: the key row's \(title) tapped; latched now " + InputTest.describe(latched))
            }
        }
    }
    #endif
}

// MARK: - Native control preferences

/// Local preferences stay on this device; nothing here changes the streaming protocol.
struct DuoDeckControlsSettings: View {
    var standalone = true
    @Environment(\.dismiss) private var dismiss
    @AppStorage("DuoDeck.shortcutPreset") private var preset = "editing"
    @AppStorage("DuoDeck.pointerSensitivity") private var speed = 1.25
    @AppStorage("DuoDeck.focusMode") private var focusMode = true
    @AppStorage("DuoDeck.shortcutsVisible") private var shortcutsVisible = false
    @AppStorage("DuoDeck.haptics") private var haptics = true
    @AppStorage("DuoDeck.screenTrackingMode") private var trackingRaw = ScreenTrackingMode.direct.rawValue
    @AppStorage("DuoDeck.precisionHoldZoom") private var precisionHoldZoom = true
    @AppStorage("DuoDeck.keyboardLift") private var keyboardLift = true
    @AppStorage("DuoDeck.portraitFullScreen") private var portraitFullScreen = false
    @AppStorage("DuoDeck.lockViewportSize") private var lockViewportSize = false
    @AppStorage("DuoDeck.topBarAutoHide") private var topBarAutoHide = false
    @AppStorage("DuoDeck.transparentTopBar") private var transparentTopBar = true
    @AppStorage(BackScreenMode.key) private var backScreen = BackScreenMode.off.rawValue
    @AppStorage(PointerSize.key) private var pointerSize = PointerSize.fallback.rawValue
    @Environment(\.duoEnvironment) private var duo
    @State private var resetConfirmation = false

    var body: some View {
        Group {
            if standalone {
                NavigationStack {
                    preferences
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Done") { dismiss() }
                            }
                        }
                }
            } else {
                preferences
            }
        }
    }

    private var preferences: some View {
        Form {
            Section {
                Picker("Tracking mode", selection: $trackingRaw) {
                    ForEach(ScreenTrackingMode.allCases) { Text($0.title).tag($0.rawValue) }
                }
                Toggle("Hold to zoom & click", isOn: $precisionHoldZoom)
                Toggle("Shift screen above keyboard", isOn: $keyboardLift)
                Picker("Portrait layout", selection: $portraitFullScreen) {
                    Text("Split with controls").tag(false)
                    Text("Full screen").tag(true)
                }
                Toggle("Lock display & window size", isOn: $lockViewportSize)
                Toggle("Transparent top bar", isOn: $transparentTopBar)
                Toggle("Auto-hide top bar", isOn: $topBarAutoHide)
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("Pointer speed")
                        Spacer()
                        Text(String(format: "%.2f×", speed))
                            .monospacedDigit().foregroundStyle(.secondary)
                    }
                    Slider(value: $speed, in: 0.65...2.3, step: 0.05)
                        .accessibilityLabel("Pointer speed")
                        .accessibilityValue(String(format: "%.2f times", speed))
                }
                Toggle("Haptic feedback", isOn: $haptics)
            } footer: {
                Text("Trackpad size applies when held upright. Pointer speed applies to every on-screen trackpad.")
            }
            if duo.hinge != .unknown {
                Section {
                    ShiftLeftEdgeControls()
                } header: {
                    Text("Outer display")
                } footer: {
                    Text("Moves content when you are using a case that partially covers the left edge of the outer display of your iPhone.")
                }
            }
            Section {
                NavigationLink {
                    Form {
                        Section {
                            Picker("Shortcut group", selection: $preset) {
                                ForEach(DuoDeckShortcutPreset.allCases) { Text($0.title).tag($0.rawValue) }
                            }
                            Toggle("Show shortcut row", isOn: $shortcutsVisible)
                        } footer: {
                            Text("Shortcuts are always available from the Shortcuts button. The optional row keeps them beside the trackpad.")
                        }
                    }
                    .navigationTitle("Shortcuts")
                    .navigationBarTitleDisplayMode(.inline)
                } label: {
                    Label("Shortcuts", systemImage: "command")
                }
                NavigationLink {
                    DuoDeckGestureGuide()
                } label: {
                    Label("Gesture guide", systemImage: "hand.draw")
                }
            }
            Section {
                NavigationLink("More controls") {
                    Form {
                        Section {
                            Toggle("Show all Mac controls", isOn: Binding(
                                get: { !focusMode }, set: { focusMode = !$0 }))
                        } footer: {
                            Text("Adds window thumbnails, text size, Mac menus and modifier keys to the main controls.")
                        }
                        Section {
                            Button("Reset control preferences", role: .destructive) {
                                resetConfirmation = true
                            }
                        }
                    }
                    .navigationTitle("More controls")
                    .navigationBarTitleDisplayMode(.inline)
                }
            }
        }
        .navigationTitle("Trackpad")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Reset control preferences?", isPresented: $resetConfirmation, titleVisibility: .visible) {
            Button("Reset Controls", role: .destructive) {
                UserDefaults.standard.removeObject(forKey: "DuoDeck.portraitSplitOffset")
                preset = "editing"
                speed = 1.25
                focusMode = true
                shortcutsVisible = false
                haptics = true
                trackingRaw = ScreenTrackingMode.direct.rawValue
                precisionHoldZoom = true
                keyboardLift = true
                portraitFullScreen = false
                lockViewportSize = false
                topBarAutoHide = false
                transparentTopBar = true
                backScreen = BackScreenMode.off.rawValue
                pointerSize = PointerSize.fallback.rawValue
                UserDefaults.standard.removeObject(forKey: ShiftLeftEdge.key)
                UserDefaults.standard.removeObject(forKey: ShiftLeftEdge.widthKey)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your paired Macs and connection settings will stay as they are.")
        }
    }
}

/// Shared controls use system labels and touch targets, without a branded tile around every action.
private struct BarOnGlassKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var barOnGlass: Bool {
        get { self[BarOnGlassKey.self] }
        set { self[BarOnGlassKey.self] = newValue }
    }
}

struct StreamControlLabel: View {
    let title: String
    let symbol: String
    var selected = false
    /// On the bar that floats over the picture as glass, a button has no key of its own.
    @Environment(\.barOnGlass) private var onGlass

    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 19))
            Text(title).font(.system(size: 11, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
        }
        .foregroundStyle(selected ? .white : .primary)
        .frame(maxWidth: .infinity, minHeight: onGlass ? 44 : 56)
        .frame(minWidth: onGlass ? 44 : 52)
        .background {
            if selected {
                RoundedRectangle(cornerRadius: Radius.md, style: .continuous).fill(Color.accentColor)
            } else if !onGlass {
                RoundedRectangle(cornerRadius: Radius.md, style: .continuous).fill(Color(.secondarySystemGroupedBackground))
            }
        }
        .contentShape(Rectangle())
        .accessibilityShowsLargeContentViewer { Label(title, systemImage: symbol) }
    }
}

struct DuoDeckShortcutsMenu: View {
    @ObservedObject var client: StreamClient
    @Binding var latched: KeyModifiers
    @AppStorage("DuoDeck.shortcutPreset") private var preset = "editing"
    @AppStorage("DuoDeck.haptics") private var haptics = true
    /// The shortcut row above the trackpad: switched here, in the one Shortcuts control of the bar
    /// (it was a second "Shortcuts" button beside the Mac's name, and missing in the laptop pose).
    @AppStorage("DuoDeck.shortcutsVisible") private var rowVisible = false
    @State private var controlDecksOpen = false

    var body: some View {
        let group = DuoDeckShortcutPreset(rawValue: preset) ?? .editing
        Menu {
            Toggle(isOn: $rowVisible.animation(.spring(response: 0.28, dampingFraction: 0.85))) {
                Label("Show Shortcut Row", systemImage: "command.square")
            }
            Picker("Shortcut group", selection: $preset) {
                ForEach(DuoDeckShortcutPreset.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.menu)
            Divider()
            ForEach(group.shortcuts) { shortcut in
                Button {
                    Self.send(shortcut, client: client, haptics: haptics)
                    latched = []
                } label: {
                    Label(shortcut.title, systemImage: shortcut.symbol)
                }
            }
            Divider()
            Button {
                latched = []
                // Once the menu has gone: a sheet asked for while it is still closing never shows.
                DispatchQueue.main.async { controlDecksOpen = true }
            } label: {
                Label("My control decks", systemImage: "square.grid.2x2")
            }
            Button { client.select(.desktop) } label: {
                Label("Show Desktop", systemImage: "desktopcomputer")
            }
        } label: {
            StreamControlLabel(title: "Shortcuts", symbol: "command")
        }
        .accessibilityLabel("Mac shortcuts")
        // The sheet hangs on a view of its own behind the button, never on the Menu: presented from
        // the Menu itself, "My control decks" did nothing (the menu's closing dropped it).
        .background {
            Color.clear
                .sheet(isPresented: $controlDecksOpen) {
                    DuoDeckControlDecksView(client: client)
                }
        }
    }

    fileprivate static func send(_ shortcut: DuoDeckShortcut, client: StreamClient, haptics: Bool) {
        let hid: UInt16?
        switch shortcut.key {
        case "\u{1B}": hid = HIDKey.escape
        case "↓": hid = HIDKey.downArrow
        case "↑": hid = HIDKey.upArrow
        case "←": hid = HIDKey.leftArrow
        case "→": hid = HIDKey.rightArrow
        default: hid = HIDKey.usage(for: shortcut.key)
        }
        guard let hid else { return }
        if haptics { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
        KeyChord.press(hid, with: shortcut.modifiers).forEach { client.sendFromKeyRow($0) }
    }
}

struct DuoDeckGestureGuide: View {
    var body: some View {
        List {
            Section("Trackpad") {
                gesture("Move the pointer", detail: "Slide one finger.", symbol: "cursorarrow")
                gesture("Click", detail: "Tap with one finger.", symbol: "hand.tap")
                gesture("Right-click", detail: "Tap with two fingers.", symbol: "cursorarrow.click.2")
                gesture("Scroll", detail: "Slide two fingers.", symbol: "hand.draw")
                gesture("Drag", detail: "Touch and hold, then move without lifting.", symbol: "hand.point.up.left")
            }
            Section("Your Mac") {
                gesture("Switch apps", detail: "Choose Apps, then select an app or window.", symbol: "square.grid.2x2")
                gesture("Type", detail: "Open Keyboard or use a connected keyboard.", symbol: "keyboard")
                gesture("Zoom the picture", detail: "Pinch the live picture. Move it with two fingers while zoomed.", symbol: "arrow.up.left.and.arrow.down.right")
                gesture("Invisible screen trackpad", detail: "Switch View → Tracking mode to Trackpad to steer the cursor directly on the full-screen canvas while pinching still zooms.", symbol: "rectangle.and.hand.point.up.left")
                gesture("Portrait full screen & Mac display", detail: "Switch View → Portrait layout to Full screen and choose Mac display resolutions or Vertical desktop to fill tall screens.", symbol: "rectangle.portrait.on.rectangle.portrait")
            }
            Section("Three-finger gestures") {
                gesture("Mission Control", detail: "Swipe up.", symbol: "rectangle.3.group")
                gesture("App windows", detail: "Swipe down.", symbol: "rectangle.on.rectangle")
                gesture("Change spaces", detail: "Swipe left or right.", symbol: "arrow.left.arrow.right")
                Text("These follow your Mac’s keyboard shortcuts. Turn them off in Settings → Advanced → Keyboard & gestures.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Gestures & Controls")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func gesture(_ title: String, detail: String, symbol: String) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        } icon: {
            Image(systemName: symbol).foregroundStyle(Color.accentColor)
        }
    }
}

// MARK: - Personal control decks

/// A deck contains ordinary Mac key chords. It reuses the same paired input path as the keyboard,
/// with each modifier released after a command. Decks live on this device between connections.
private struct DuoDeckPersonalControl: Codable, Identifiable, Equatable {
    var id = UUID()
    var title = "New command"
    var key = "a"
    var modifierBits = KeyModifiers.command.rawValue

    static let keys = Array("abcdefghijklmnopqrstuvwxyz0123456789-=[]\\;'`,./").map(String.init)
        + ["Space", "Return", "Tab", "Escape", "↑", "↓", "←", "→"]

    var character: Character? {
        switch key {
        case "Space": return " "
        case "Return": return "\n"
        case "Tab": return "\t"
        case "Escape": return "\u{1B}"
        default: return key.count == 1 ? key.first : nil
        }
    }

    var shortcut: DuoDeckShortcut? {
        guard Self.keys.contains(key), let character else { return nil }
        return DuoDeckShortcut(title: title, symbol: "command", key: character,
                               modifiers: KeyModifiers(rawValue: modifierBits & Self.allowedModifiers))
    }

    static var allowedModifiers: UInt64 {
        let flags: KeyModifiers = [.command, .option, .control, .shift]
        return flags.rawValue
    }

    var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? chordLabel : trimmed
    }

    var chordLabel: String {
        let modifiers = KeyModifiers(rawValue: modifierBits)
        return (modifiers.contains(.control) ? "⌃" : "")
            + (modifiers.contains(.option) ? "⌥" : "")
            + (modifiers.contains(.shift) ? "⇧" : "")
            + (modifiers.contains(.command) ? "⌘" : "") + key.uppercased()
    }
}

private struct DuoDeckPersonalDeck: Codable, Identifiable, Equatable {
    var id = UUID()
    var name = "My controls"
    var controls: [DuoDeckPersonalControl] = []

    var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "My controls" : trimmed
    }

    static let initial = [DuoDeckPersonalDeck(
        id: UUID(uuidString: "E39270D0-4DE2-450F-9A20-73C499C30A80")!,
        name: "Everyday Mac", controls: [
            DuoDeckPersonalControl(title: "Copy", key: "c"),
            DuoDeckPersonalControl(title: "Paste", key: "v"),
            DuoDeckPersonalControl(title: "Undo", key: "z"),
            DuoDeckPersonalControl(title: "Save", key: "s"),
            DuoDeckPersonalControl(title: "Find", key: "f"),
            DuoDeckPersonalControl(title: "Switch apps", key: "Tab")
        ])]
}

struct DuoDeckControlDecksView: View {
    @ObservedObject var client: StreamClient
    var standalone = true
    @Environment(\.dismiss) private var dismiss
    @AppStorage("DuoDeck.personalControlDecks.v1") private var savedDecks = ""
    @AppStorage("DuoDeck.haptics") private var haptics = true
    @AppStorage("DuoDeck.selectedControlDeck.v1") private var selectedID = ""
    @State private var editingID: UUID?

    private var decks: [DuoDeckPersonalDeck] {
        guard let data = savedDecks.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([DuoDeckPersonalDeck].self, from: data),
              !decoded.isEmpty else { return DuoDeckPersonalDeck.initial }
        return decoded
    }

    private var selected: DuoDeckPersonalDeck {
        decks.first(where: { $0.id.uuidString == selectedID }) ?? decks[0]
    }

    var body: some View {
        Group {
            if standalone {
                NavigationStack { board }
            } else {
                board
            }
        }
        .sheet(isPresented: Binding(get: { editingID != nil }, set: { if !$0 { editingID = nil } })) {
            if let id = editingID {
                DuoDeckControlDeckEditor(deck: Binding(
                    get: { decks.first(where: { $0.id == id }) ?? selected },
                    set: { changed in save(decks.map { $0.id == id ? changed : $0 }) }))
            }
        }
    }

    private var board: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Picker("Control deck", selection: Binding(
                    get: { selected.id.uuidString }, set: { selectedID = $0 })) {
                    ForEach(decks) { Text($0.displayName).tag($0.id.uuidString) }
                }
                .pickerStyle(.menu)
                .frame(maxWidth: .infinity, alignment: .leading)
                Label(client.macName.isEmpty ? "Your connected Mac" : client.macName, systemImage: "desktopcomputer")
                    .foregroundStyle(.secondary)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 135), spacing: 12)], spacing: 12) {
                    ForEach(selected.controls) { control in
                        Button {
                            guard let shortcut = control.shortcut else { return }
                            DuoDeckShortcutsMenu.send(shortcut, client: client, haptics: haptics)
                        } label: {
                            VStack(spacing: 12) {
                                Text(control.displayTitle).font(.headline).multilineTextAlignment(.center)
                                Text(control.chordLabel).font(.body.monospaced()).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, minHeight: 92)
                            .padding(8)
                            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: Radius.md))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(control.shortcut == nil || !canSend)
                        .accessibilityLabel("\(control.displayTitle), \(control.chordLabel)")
                    }
                }
                if selected.controls.isEmpty {
                    ContentUnavailableView {
                        Label("No commands yet", systemImage: "square.grid.2x2")
                    } description: {
                        Text("Choose Edit to add the commands you use in your Mac apps.")
                    } actions: {
                        Button("Edit") { editingID = selected.id }
                            .glassButton(prominent: true)
                    }
                }
                if !canSend {
                    Label("Reconnect to your Mac to send commands.", systemImage: "network.slash")
                        .foregroundStyle(.secondary)
                }
                Text("Keep the target Mac app in front. Commands use that app’s keyboard shortcuts. Your decks are saved on this device and work with every paired Mac.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .padding()
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("My control decks")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("Edit this deck", systemImage: "pencil") { editingID = selected.id }
                    Button("Add deck", systemImage: "plus") {
                        let deck = DuoDeckPersonalDeck(name: "My controls \(decks.count + 1)")
                        save(decks + [deck])
                        selectedID = deck.id.uuidString
                        editingID = deck.id
                    }
                    .disabled(decks.count >= 8)
                    if decks.count > 1 {
                        Button("Delete this deck", systemImage: "trash", role: .destructive) { confirmingDelete = true }
                    }
                } label: { Label("Edit", systemImage: "pencil") }
            }
            if standalone {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .confirmationDialog("Delete \(selected.displayName)?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete Deck", role: .destructive) {
                save(decks.filter { $0.id != selected.id })
                selectedID = ""
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Its commands are removed from this \(StreamClient.deviceWord).")
        }
    }

    private var canSend: Bool { client.lockWhy == nil && client.connected }

    @State private var confirmingDelete = false

    private func save(_ decks: [DuoDeckPersonalDeck]) {
        guard let data = try? JSONEncoder().encode(decks), let value = String(data: data, encoding: .utf8) else { return }
        savedDecks = value
    }
}

private struct DuoDeckControlDeckEditor: View {
    @Binding var deck: DuoDeckPersonalDeck
    @Environment(\.dismiss) private var dismiss
    @State private var openNewCommand = false

    var body: some View {
        NavigationStack {
            List {
                Section("Deck name") {
                    TextField("Name", text: $deck.name)
                        .onChange(of: deck.name) { _, name in
                            if name.count > 48 { deck.name = String(name.prefix(48)) }
                        }
                }
                Section {
                    ForEach($deck.controls) { $control in
                        NavigationLink {
                            controlEditor($control)
                        } label: {
                            LabeledContent(control.displayTitle, value: control.chordLabel)
                        }
                    }
                    .onDelete { deck.controls.remove(atOffsets: $0) }
                    .onMove { deck.controls.move(fromOffsets: $0, toOffset: $1) }
                    // A new command opens at once, to be named and given its key.
                    Button("Add command", systemImage: "plus") {
                        deck.controls.append(DuoDeckPersonalControl())
                        openNewCommand = true
                    }
                        .disabled(deck.controls.count >= 24)
                } header: {
                    Text("Commands")
                } footer: {
                    Text("Add up to 24 commands. Use Edit to move or remove them. Changes save immediately.")
                }
            }
            .navigationDestination(isPresented: $openNewCommand) {
                if let newest = $deck.controls.last { controlEditor(newest) }
            }
            .navigationTitle("Edit control deck")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .primaryAction) { EditButton() }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private func controlEditor(_ control: Binding<DuoDeckPersonalControl>) -> some View {
        Form {
            Section("Command name") {
                TextField("Name", text: control.title)
                    .onChange(of: control.wrappedValue.title) { _, title in
                        if title.count > 40 { control.wrappedValue.title = String(title.prefix(40)) }
                    }
            }
            Section("Mac key") {
                Picker("Key", selection: control.key) {
                    ForEach(DuoDeckPersonalControl.keys, id: \.self) { Text($0.uppercased()).tag($0) }
                }
            }
            Section("Modifiers") {
                modifier("Command ⌘", .command, control)
                modifier("Option ⌥", .option, control)
                modifier("Control ⌃", .control, control)
                modifier("Shift ⇧", .shift, control)
            }
            Section {
                Text("Choose the unshifted key and modifiers shown in your Mac app’s menu. The shortcut is sent to the Mac app currently in front.")
            }
        }
        .navigationTitle("Edit command")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func modifier(_ title: String, _ flag: KeyModifiers,
                          _ control: Binding<DuoDeckPersonalControl>) -> some View {
        Toggle(title, isOn: Binding(
            get: { control.wrappedValue.modifierBits & flag.rawValue != 0 },
            set: { enabled in
                if enabled { control.wrappedValue.modifierBits |= flag.rawValue }
                else { control.wrappedValue.modifierBits &= ~flag.rawValue }
            }))
    }
}
