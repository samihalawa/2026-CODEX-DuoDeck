import SwiftUI
import UIKit
import Combine
import StreamProtocol

// MARK: - DuoDeck brand system

/// The canonical app identity, shared by connection and connected control surfaces.
struct DuoDeckMark: View {
    var size: CGFloat = 38
    var body: some View {
        Image("DuoDeckMark")
            .resizable()
            .renderingMode(.original)
            .scaledToFit()
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
            .accessibilityHidden(true)
    }
}

// MARK: - Layout selection

/// Which layout a screen gets, decided from its size in points alone: no device check, no idiom,
/// so an iPad at an odd split size and an iPhone each get the layout their dimensions deserve (only
/// the arrangement `.outerPortrait` draws depends on the device; below). The numbers are written
/// for the iPhone Duo (first guessed at 1000×710 and 500×710; the real sizes, from the iOS 27.1
/// simulator, are these, the stream screen's: docs/iphone-duo-plan.md):
///
/// * inner display sideways, open flat or half-folded (the book pose) — 951×669 → `.innerLandscape`
///   (top bar over the stream)
/// * inner display upright, open flat or half-folded (the laptop pose) — 669×951 → `.innerPortrait`
///   (stream over controls)
/// * the cover on its side — 594×466 (678×466 less the camera's strip) → `.outerLandscape`
/// * the cover upright — 382×678 (466×678 less that strip) → `.outerPortrait`
///
/// The outer display is not a different app: it is the same two layouts at compact sizes, because
/// the posture only changed how much room there is, not what the screen is for. The thresholds sit
/// between those sizes with room to spare — 600 separates the cover's 382 pt width from the inner
/// 669, and 560 the cover's 466 pt height from the inner 669. Where the fold runs across the inner
/// display, and whether it is in the way, is the device's word (iOS 27.1, DuoPosture), not the size's.
///
/// The same sizes catch the phones: every iPhone held upright (375–440 pt wide, 320 with Display
/// Zoom) is `.outerPortrait` and on its side `.outerLandscape`, and so is an iPad window narrower
/// than 600 pt held upright (Slide Over, a narrow Split View). On an iPhone `.outerPortrait` draws
/// the phone's arrangement (the maintainer, 2026-09-27: the picture in a fixed 16:10 pane on top, then the
/// Keyboard button's row, the thumbnails, six keys and the trackpad; `PhonePortraitLayout`), the
/// Duo's outer display included: it has a phone's shape and the same keyboard over its key row. An
/// iPad keeps the compact halves in such a window, as before: the approval covered iPhones and left
/// the iPad as it was (`phoneArrangement`, the one place the layout reads the idiom). To give the
/// Duo's outer display back the halves, draw `.compact` from 480 pt wide (phones are at most 440;
/// docs/iphone-portrait-plan.md, Detection).
enum DuoLayout {
    case innerLandscape, innerPortrait, outerPortrait, outerLandscape

    /// Narrower than this and taller than wide: the outer display held upright.
    static let outerMaxWidth: CGFloat = 600
    /// Shorter than this and wider than tall: the outer display on its side.
    static let outerMaxHeight: CGFloat = 560

    static func of(_ size: CGSize) -> DuoLayout {
        if size.height > size.width, size.width < outerMaxWidth { return .outerPortrait }
        if size.width > size.height, size.height < outerMaxHeight { return .outerLandscape }
        return size.width > size.height ? .innerLandscape : .innerPortrait
    }

    /// The laptop layout, inner or outer: stream on top, the key row and the trackpad below. Only
    /// there does the device draw its own pointer, for the trackpad (PointerPresence).
    var isPortrait: Bool { self == .innerPortrait || self == .outerPortrait }

    /// Whether `.outerPortrait` draws the phone's arrangement: on an iPhone, yes; on an iPad (a
    /// window narrower than 600 pt held upright), no: the compact halves, as before. DEBUG:
    /// `-DuoDeckIdiom pad` (or `phone`) draws the other device's, so the harness can photograph an
    /// iPad window's on an iPhone simulator (ContentView's contract).
    static var phoneArrangement: Bool {
        #if DEBUG
        switch UserDefaults.standard.string(forKey: "DuoDeckIdiom") {
        case "pad"?: return false
        case "phone"?: return true
        default: break
        }
        #endif
        return UIDevice.current.userInterfaceIdiom == .phone
    }

    /// Whether a screen of this size draws the phone's arrangement.
    static func drawsPhone(_ size: CGSize) -> Bool { of(size) == .outerPortrait && phoneArrangement }
}

// MARK: - Screen

struct StreamScreen: View {
    @ObservedObject var client: StreamClient
    @State private var drawerOpen = false
    @State private var keyboardShown = false
    /// DuoDeck's own floating keyboard (FloatingKeyboard.swift): the Keyboard button's, when chosen in View.
    @StateObject private var floatingKeyboard = FloatingKeyboardState()
    @AppStorage(FloatingKeyboard.key) private var floatingKeyboardChosen = false
    /// Modifiers held down by the portrait key row until the next key, character or click uses
    /// them. Lives up here so rotating the iPad does not drop a half-typed shortcut.
    @State private var latched: KeyModifiers = []
    /// The bar's Keyboard button drives the overlay's first responder through this.
    @State private var overlay = InputOverlayProxy()
    /// The Aa control's text scale, device points per Mac point; nil means the Mac window has never
    /// been asked to fit (the control shows 1× for it). Up here, like `latched`, so it survives
    /// rotation and both layouts share it.
    @State private var textScale: Double? = nil
    /// The Aa slider is unfolded (finger down): the bars fade their other buttons meanwhile.
    @State private var scaleOpen = false
    /// The thumbnail whose traffic-light submenu is open (held for ThumbnailHold's length, 0.5 s unless
    /// changed in Settings; issue #113). The bars clip their content, so the submenu is drawn by this
    /// root, anchored to the thumbnail's frame.
    @State private var windowMenu: UInt32? = nil
    /// The Settings panel (the Mac's streaming settings) is open. Up here, next to the drawer, so a
    /// rotation keeps it open and it re-anchors in the other layout.
    @State private var settingsOpen = false
    /// Controls preferences sheet state hoisted here so fold/unfold/rotate keeps it open (`D4`).
    @State private var controlsSettingsOpen = false
    /// Where Settings and Apps open (layouts.md, "Everything else"): a sheet on one page; a pane in
    /// the deck's place on the open Duo and in the laptop pose; a card on the trailing side with the
    /// outer display on its side.
    enum PanelPlace: Equatable { case sheet, pane, card }
    @State private var panelPlace = PanelPlace.sheet
    /// The keyboard was up (the overlay first responder or floating keyboard) when the panel opened:
    /// closing the panel puts it back.
    @State private var keyboardBeforeSettings = false
    @State private var floatingBeforeSettings = false
    /// The Menus pull-down closed the Settings panel, which had taken the keyboard down: it comes
    /// back when the pull-down goes (`menusClosed`).
    @State private var keyboardAfterMenus = false
    /// The Menus pull-down is open: it takes the arrows and Return itself, so a hardware keyboard's
    /// hold lets go meanwhile (`keyboardTakers`).
    @State private var menusOpen = false
    /// Pair This iPad… (the panel's Away from home group): the pairing overlay covers the stream.
    /// Up here, like the panel, so a rotation keeps it. An outside duodeck://pair link shows the same
    /// overlay with its confirmation.
    @State private var pairingOverlay = false
    /// The DEBUG harness's stand-in for the camera (the simulator has none); nil on a device.
    private var scannerOverride: CodeScanner.Mode? = nil
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The stream panel's size in points, reported by whichever layout is showing.
    @State private var panelSize: CGSize = .zero
    /// The picture's pinch zoom (StreamZoom, issue #65): one per stream screen, so a turn keeps it and
    /// the next session starts at 1×. Held, not watched (`@State`, as `overlay` is; a `@StateObject`
    /// would redraw this whole screen at every step of a pinch): only the picture's own view watches it
    /// (ZoomedStreamView).
    @State private var zoom = StreamZoomModel()
    /// The viewport send waiting out its debounce, if any.
    @State private var pendingViewport: Task<Void, Never>? = nil
    /// The line over the stream while the link cannot carry the quality (docs/remote-bundle-plan.md
    /// §6.7; AwayCopy's LinkLine), and its next look (the linger's end).
    @State private var linkLine = LinkLine()
    @State private var linkLineCheck: Task<Void, Never>? = nil

    // The first-run tour (TourPolicy, TourOverlay; docs/first-run-walkthrough-plan.md). One stream
    // screen is one session. What the session decided is `client.tourSession`, which outlives the
    // screen: the automatic reconnect's session goes on with it (TourPolicy.nextSession).
    /// The tour on screen, if any. While it shows the layouts take no touch and the keyboard is down.
    @State private var tour: TourRun? = nil
    /// Where the tour's targets are, as the layout on screen reports them.
    @State private var tourTargets: [TourTarget: CGRect] = [:]
    /// This session's first picture (the Mac's name, a frame size, a source), systemUptime.
    @State private var pictureAt: Double? = nil
    /// The layout on screen (nil until the screen has a size), and when it began.
    @State private var tourLayout: TourLayout? = nil
    @State private var layoutAt: Double = ProcessInfo.processInfo.systemUptime
    /// The decision waiting out its beat.
    @State private var tourWait: Task<Void, Never>? = nil
    /// Every touch on the screen, taken by none.
    @State private var touches = TouchWatch()
    @State private var tourStore = TourStore()
    /// The keyboard comes back when the tour ends: it was up when the tour came, or when the
    /// Settings panel that started it opened.
    @State private var tourKeyboardAfter = false
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    /// The Duo's hinge (iOS 27.1, DuoPostureReader): with the fold, the book and laptop poses.
    @Environment(\.duoEnvironment) private var duoEnvironment
    /// Larger Picture switch (the Settings panel's This iPhone; docs/larger-picture-plan.md).
    /// It acts only while a window streams (`largerPictureNow`).
    @AppStorage(StreamClient.largerPictureKey) private var largerPicture = false
    @AppStorage("DuoDeck.screenTrackingMode") private var screenTrackingRaw = ScreenTrackingMode.direct.rawValue
    @AppStorage("DuoDeck.pointerSensitivity") private var pointerSensitivity = 1.25
    @AppStorage("DuoDeck.precisionHoldZoom") private var precisionHoldZoom = true
    @AppStorage("DuoDeck.keyboardLift") private var keyboardLiftEnabled = true
    @AppStorage("DuoDeck.portraitFullScreen") private var portraitFullScreen = false
    @AppStorage("DuoDeck.lockViewportSize") private var lockViewportSize = false
    @AppStorage("DuoDeck.topBarAutoHide") private var topBarAutoHide = false
    @AppStorage("DuoDeck.transparentTopBar") private var transparentTopBar = true
    @AppStorage(TopBarSizeMode.key) private var topBarSizeRaw = TopBarSizeMode.automatic.rawValue
    @StateObject private var keyboardFrame = KeyboardFrameObserver()
    @State private var focusFractionY: CGFloat = 0.72
    @State private var landscapePaneFrame: CGRect = .zero
    @State private var topBarRevealed = true
    @State private var topBarInteractionToken = 0
    @State private var hasSentViewport = false
    /// Larger Picture as it was in effect when the Settings panel opened (`largerPictureNow`), which
    /// the arrangement keeps until the panel closes; nil while it is closed. The panel hangs under row
    /// 1, which the arrangement moves by the picture's growth (157 pt on an 18 Pro Max), so a change
    /// applied at once would move the panel under the finger: the switch flipped there, or what
    /// streams changing meanwhile (a window closed on the Mac, another device's pick). It applies as
    /// the panel goes, in the same motion.
    @State private var largerPictureHeld: Bool? = nil
    #if DEBUG
    /// The console says once when a decision starts to wait.
    @State private var tourWaitLogged: Double? = nil
    /// `-DuoDeckTourPress skip@S` skips once.
    @State private var tourSkipPressed = false
    #endif

    #if DEBUG
    /// DEBUG only, for the layout harness: start on a given state so a posture can be photographed
    /// with the drawer already open. `StreamScreen(client:)` still means exactly what it did.
    init(client: StreamClient, drawerOpen: Bool = false, keyboardShown: Bool = false,
         scaleOpen: Bool = false, textScale: Double? = nil, settingsOpen: Bool = false,
         pairingOverlay: Bool = false, scannerOverride: CodeScanner.Mode? = nil) {
        self.client = client
        _drawerOpen = State(initialValue: drawerOpen)
        _keyboardShown = State(initialValue: keyboardShown)
        _scaleOpen = State(initialValue: scaleOpen)
        _textScale = State(initialValue: textScale)
        _settingsOpen = State(initialValue: settingsOpen)
        // The panel open over the keyboard, as in a session: it took the keyboard down, and closing
        // it puts it back (`-DuoDeckSettings 1 -DuoDeckKeyboard 1`).
        _keyboardBeforeSettings = State(initialValue: settingsOpen && keyboardShown)
        // And it holds the Larger Picture it opened with, as `setSettings` does.
        _largerPictureHeld = State(initialValue: settingsOpen
            ? PhonePortraitLayout.largerPicture(switchOn: UserDefaults.standard.bool(forKey: StreamClient.largerPictureKey),
                                                streaming: .init(client.active))
            : nil)
        _pairingOverlay = State(initialValue: pairingOverlay)
        self.scannerOverride = scannerOverride
    }
    #endif

    var body: some View {
        // Which layout, and at which size — see `DuoLayout` for the thresholds and the Duo posture
        // behind each one.
        GeometryReader { geo in
            let duo = DuoLayout.of(geo.size)
            // The fold across this screen, in its own space (iOS 27.1 on the Duo; else as before).
            let posture = DuoPosture.read(geo, duoEnvironment)
            let foldInfo = posture.info(in: geo.size)
            // The open Duo held sideways, half-folded or flat: two pages around the fold (flat, iOS
            // reports none, so around the crease). The stage is the leading page, the deck the trailing.
            let pagesBand: CGRect? = duo == .innerLandscape
                ? (foldInfo.verticalBand ?? (posture.pose(geo.size) == .flatLandscape ? DuoPosture.standInFold(geo.size) : nil))
                : nil
            let layout: TourLayout = pagesBand != nil ? .portrait
                : duo == .innerLandscape || duo == .outerLandscape ? .landscape
                : (DuoLayout.drawsPhone(geo.size) ? .phone : .portrait)
            let place: PanelPlace = (posture.onInnerDisplay && (pagesBand != nil || (duo == .innerPortrait && !(portraitFullScreen && !tourOnScreen))))
                ? .pane
                : ((duo == .outerLandscape || (posture.onInnerDisplay && duo == .innerLandscape)) ? .card : .sheet)
            // Larger Picture on a phone held upright: the software keyboard its rows are kept above;
            // none with the switch off, while the Desktop or nothing streams (`largerPictureNow`),
            // sideways, on an iPad, on the iPhone Duo (a hinge), and where the picture would be no
            // larger (Display Zoom at 320 pt wide). While the Settings panel is open, Larger Picture
            // as it was in effect when it opened (`largerPictureHeld`). The arrangement, its viewport
            // (PortraitStreamScreen's picture) and the tour's targets and words all follow from this.
            let largerKeyboard = layout == .phone
                ? PhonePortraitLayout.keyboard(for: geo.size, largerPicture: largerPictureHeld ?? largerPictureNow,
                                               foldable: posture.hinge != .unknown) : nil
            // The Settings panel's switch: on an iPhone without a hinge whose picture Larger Picture
            // makes larger, judged on this screen held upright, whichever way it is held now.
            let offersLarger = DuoLayout.phoneArrangement && posture.hinge == .unknown
                && PhonePortraitLayout.offersLargerPicture(screen: geo.size)
            ZStack {
                Group {
                    switch duo {
                    case .innerLandscape:
                        if let band = pagesBand {
                            portrait(metrics: .regular, pagesBand: band, deckPane: deckPane(place, offersLarger: offersLarger))
                        } else {
                            landscape(bar: .regular, width: geo.size.width, fold: posture.info(in: geo.size),
                                      card: place != .sheet ? deckPane(place, offersLarger: offersLarger) : nil)
                        }
                    case .outerLandscape:
                        landscape(bar: .compact, width: geo.size.width, fold: posture.info(in: geo.size),
                                  card: deckPane(place, offersLarger: offersLarger))
                    case .innerPortrait:
                        if portraitFullScreen && !tourOnScreen {
                            landscape(bar: .regular, width: geo.size.width, fold: posture.info(in: geo.size))
                        } else {
                            portrait(metrics: .regular, deckPane: deckPane(place, offersLarger: offersLarger))
                        }
                    case .outerPortrait:
                        if portraitFullScreen && !tourOnScreen {
                            landscape(bar: .compact, width: geo.size.width, fold: posture.info(in: geo.size))
                        } else {
                            portrait(metrics: DuoLayout.phoneArrangement ? .phone : .compact, largerKeyboard: largerKeyboard)
                        }
                    }
                }
                // Under the pairing overlay and the tour nothing takes a touch: not the bar, and
                // not the stream's UIKit input view (nor, so, the Pencil, a hover or a key).
                .allowsHitTesting(!overlayShown && tour == nil)
                // The pointer sprite follows the layout: the trackpad's arrow shows in split portrait
                // or whenever Tracking mode is set to Trackpad on the screen canvas.
                .onChange(of: DuoLayout.of(geo.size).isPortrait && (!portraitFullScreen || tourOnScreen), initial: true) { _, splitPortrait in
                    client.setPointerLayout(portrait: splitPortrait)
                }
                .onChange(of: screenTrackingRaw, initial: true) { _, raw in
                    let mode = ScreenTrackingMode(rawValue: raw) ?? .direct
                    client.setScreenTrackpad(mode == .trackpad)
                }
                // The clipboard's chip on screen or not: its 20 s run only while it is, and VoiceOver
                // is told when it first shows (ClipboardPolicy.chipCounts).
                .onChange(of: clipboardChipOnScreen, initial: true) { _, onScreen in
                    client.clipboardChipShown(onScreen)
                }
                // The clipboard's chip (docs/clipboard-plan.md): a sibling after the layouts, so its
                // Paste button and Dismiss take their touches over the stream's UIKit input view, and
                // nothing else does (the frame around it is empty). Near the bar, off the link's line,
                // inside the stream panel's corner; never while something is open over the stream.
                if clipboardChipAllowed, client.clipboardChip || client.clipboardNote != nil, let panel = tourTargets[.stream] {
                    let corner = ClipboardPolicy.chipCorner(landscape: layout == .landscape, linkLineShown: shownLinkLine != nil)
                    ClipboardChip(client: client)
                        .frame(maxWidth: max(0, panel.width - 16), alignment: .trailing)
                        .padding(8)
                        .frame(width: panel.width, height: panel.height,
                               alignment: corner == .topTrailing ? .topTrailing : .bottomTrailing)
                        .position(x: panel.midX, y: panel.midY)
                        .transition(.opacity)
                }
                // The tour: a sibling above the layouts, as the pairing overlay is, and under it: an
                // outside link puts the tour aside until the overlay has closed.
                if let run = tour, !overlayShown {
                    // With Larger Picture no thumbnails: the bar card is about Apps, and the cards
                    // upright stand in the picture's whole room, the black under a short picture. The
                    // words follow what this Mac and this device have now (TourFeatures).
                    let features = tourFeatures(offersLarger: offersLarger)
                    let copy = tourCopy(run, layout, keysOnItsSide: posture.onInnerDisplay,
                                        thumbnails: largerKeyboard == nil, features: features)
                    TourOverlay(run: run, copy: copy,
                                layout: layout, targets: tourTargets,
                                thumbnails: largerKeyboard == nil,
                                room: largerKeyboard.map { PhonePortraitLayout(size: geo.size, keyboard: $0).picture },
                                screen: geo.size, bottomInset: geo.safeAreaInsets.bottom,
                                next: tourNext, skip: tourSkip)
                        .transition(.opacity)
                        #if DEBUG
                        // The console's line for the photo gates: each card's rows and what they looked at.
                        .onChange(of: Self.tourRowsLine(run, copy, features), initial: true) { _, line in print(line) }
                        #endif
                }
                // A sibling in the same stack, not an `.overlay`: over the stream's UIKit input
                // view, only a sibling drawn after it received the touches (measured on the
                // simulator: an overlay's buttons were drawn but never tapped).
                if overlayShown {
                    PairingOverlay(client: client, scannerMode: scannerOverride ?? CodeScanner.currentMode,
                                   close: { withAnimation(.easeOut(duration: 0.2)) { pairingOverlay = false } })
                }
                if floatingKeyboard.shown && floatingKeyboardChosen && !overlayShown && tour == nil {
                    FloatingKeyboardPanel(
                        client: client,
                        container: geo.size,
                        pages: FloatingKeyboard.pages(in: geo.size, fold: posture.info(in: geo.size),
                                                      pose: posture.pose(geo.size)),
                        topInset: max(geo.safeAreaInsets.top, 8),
                        bottomInset: geo.safeAreaInsets.bottom,
                        switchToSystemKeyboard: {
                            floatingKeyboard.shown = false
                            floatingKeyboardChosen = false
                            overlay.setKeyboard(shown: true)
                        }
                    ) {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { floatingKeyboard.shown = false }
                    }
                }
            }
            .onChange(of: place, initial: true) { _, now in panelPlace = now }
            .sheet(isPresented: Binding(get: { settingsOpen && panelPlace == .sheet }, set: { if panelPlace == .sheet { setSettings($0) } })) {
                HostSettingsPanel(client: client, close: { setSettings(false) },
                                  pairThisDevice: openPairingOverlay, takeTour: takeTour)
                    .environment(\.largerPictureOffered, offersLarger)
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: Binding(get: { drawerOpen && panelPlace == .sheet }, set: { if panelPlace == .sheet { drawerOpen = $0 } })) {
                AppDrawer(client: client, drawerOpen: $drawerOpen)
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
            }
            .coordinateSpace(.named(TourSpace.name))
            .onPreferenceChange(TourTargetsKey.self) { tourTargets = $0 }
            .onChange(of: layout, initial: true) { _, now in layoutChanged(to: now) }
            // A thumbnail's lights hang from the strip, which Larger Picture's arrangement has none
            // of: when the arrangement changes under them (what streams changed, or a turn), they
            // close rather than wait, unseen, to come back with the strip.
            .onChange(of: largerKeyboard != nil) { _, _ in
                #if DEBUG
                if windowMenu != nil { print("lights: closed, the phone's arrangement changed under them") }
                #endif
                closeWindowMenu()
            }
            .background(TouchWatcher(watch: touches))
            // The layouts and the overlays share this screen's space, and so its fold; the inner
            // display gives the picture the status bar's strip in every pose.
            .duoFold(posture, size: geo.size, screen: "stream screen")
            .duoStatusBar(posture, size: geo.size)
            .environment(\.largerPictureOffered, offersLarger)
            #if DEBUG
            // The console's line for the gates: what Larger Picture's rule made of the switch and of
            // what streams, on a phone held upright, each time one of them or the outcome changes.
            .onChange(of: layout == .phone ? largerPictureLine(largerKeyboard) : "", initial: true) { _, line in
                if !line.isEmpty { print(line) }
            }
            #endif
        }
        .background(Color(.systemGroupedBackground))
        .onChange(of: floatingKeyboardChosen) { _, enabled in
            if !enabled {
                if floatingKeyboard.shown {
                    floatingKeyboard.shown = false
                    overlay.setKeyboard(shown: true)
                }
            } else if keyboardShown {
                overlay.setKeyboard(shown: false)
                withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { floatingKeyboard.shown = true }
            }
        }
        .overlayPreferenceValue(WindowMenuAnchorKey.self) { anchor in
            if let anchor, let id = windowMenu, let window = client.windows.first(where: { $0.id == id }) {
                WindowLightsMenu(anchor: anchor, window: window,
                                 command: { action in client.command(action, window: id); closeWindowMenu() },
                                 dismiss: closeWindowMenu,
                                 alwaysBelow: DuoLayout.drawsPhone)
            }
        }
        .animation(.spring(duration: 0.25, bounce: 0.2), value: windowMenu)
        .onChange(of: client.pendingLink) { _, link in
            // An outside link while streaming: the panel and the keyboard go first, as for Pair This iPad….
            if link != nil { openLinkOverlay() }
        }
        .onChange(of: scenePhase) { _, phase in
            // A gesture cut short by a scene change never ends: put the transient UI away.
            if phase != .active { scaleOpen = false; windowMenu = nil }
        }
        // One thing open at a time: the Aa ruler and a thumbnail's traffic lights put the Settings
        // panel away. (Opening the panel closes them, the drawer and the keyboard.)
        .onChange(of: scaleOpen) { _, open in if open { setSettings(false) } }
        .onChange(of: windowMenu) { _, menu in if menu != nil { setSettings(false) } }
        .ignoresSafeArea(edges: .bottom)
        .onAppear {
            // A click, a key, a pick, a menu item or a gesture from anywhere on this screen, before it
            // goes out: the input view sends what is still composed, then forgets what was typed, which
            // dictation and an input method may revise (#138).
            let proxy = overlay
            client.onCaretMayMove = { [weak proxy] in proxy?.caretMayHaveMoved() }
            let floating = floatingKeyboard
            proxy.onFloatingToggle = { [weak floating] in
                withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { floating?.shown.toggle() }
            }
            // A fresh connection starts on the Desktop (the client asks for it as soon as the host
            // reports nothing streaming), so the drawer stays closed until the user opens it.
            sendViewport()
            // A link that came in before this connection did waits here now.
            if client.pendingLink != nil { openLinkOverlay() }
            #if DEBUG
            runLaunchArguments()
            #endif
        }
        .onChange(of: client.active) { _, source in
            // Another source, whoever picked it: the whole picture again (a new frame size of the same
            // source keeps the zoom where it is on the pane).
            zoom.reset()
            if source != .none { withAnimation(.easeOut(duration: 0.18)) { drawerOpen = false } }
            // Another source, whoever picked it: the Mac's caret is in another window (#138). A pick or a
            // launch from this device has let go of what was typed already, before it went out.
            overlay.caretMayHaveMoved()
            // The host sizes a window as it selects it, from the last viewport it has; this repeat
            // is for a host that restarted, or a window that was picked from the Mac's side.
            sendViewport()
        }
        .onChange(of: client.connected) { _, up in
            if up { sendViewport() }
        }
        // A hardware keyboard (docs/hardware-keyboard-plan.md §2): the input view takes the keyboard by
        // itself while one is attached and nothing open takes it, never as the person's own.
        .onReceive(HardwareKeyboardMonitor.shared.$attached) { overlay.update(attached: $0) }
        .onChange(of: keyboardTakers, initial: true) { _, takers in overlay.update(takers: takers) }
        // Rotation animates, and a Mac window resize restarts the stream, so let the size settle.
        .onChange(of: panelSize) { _, _ in sendViewport(after: 0.25) }
        // Same wait for Aa: cycling from Off to 0.8× passes three sizes nobody wants the Mac to try.
        .onChange(of: textScale) { _, _ in sendViewport(after: 0.25) }
        .onAppear { client.pictureZoom = zoom }
        // The stream rate follows the panel (`StreamClient.wantedFPS`): re-send when Low Power Mode
        // toggles or the screen's mode changes. Both notifications can arrive off the main thread.
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange).receive(on: RunLoop.main)) { _ in
            sendViewport(after: 0.25)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIScreen.modeDidChangeNotification).receive(on: RunLoop.main)) { _ in
            sendViewport(after: 0.25)
        }
        // Away from home the stream rate follows the route (60 fps through a VPN or the internet): a
        // session that stops being away (the move home) asks for its full rate whatever path it took
        // (docs/remote-bundle-plan.md §7.3).
        .onChange(of: client.remoteRoute) { _, _ in sendViewport() }
        // The link's line over the stream (§6.7): a report arriving or clearing, or the panel, the
        // drawer or the pairing overlay opening or closing over it.
        .onChange(of: linkReportLine, initial: true) { _, _ in updateLinkLine() }
        .onChange(of: linkLineAllowed) { _, _ in updateLinkLine() }
        // The tour: the first picture starts its beat; an outside link puts it aside and back.
        .onChange(of: pictureReady, initial: true) { _, ready in if ready { pictureCame() } }
        // The bar's own controls used, by a tap or by VoiceOver, Switch Control, Voice Control or
        // Full Keyboard Access (none of which makes a touch): something happening, for its rule.
        .onChange(of: drawerOpen) { _, _ in client.noteAction() }
        .onChange(of: settingsOpen) { _, _ in client.noteAction() }
        .onChange(of: keyboardShown) { _, _ in client.noteAction() }
        .onChange(of: scaleOpen) { _, _ in client.noteAction() }
        .onChange(of: textScale) { _, _ in client.noteAction() }
        .onChange(of: tourCard, initial: true) { _, card in tourCardChanged(card) }
        .onChange(of: tourVoiceOver) { _, _ in carryTour(reason: "VoiceOver") }
        // The session is over: a decision still waiting out its beat must not land in the next
        // session's `client.tourSession`.
        .onDisappear {
            tourWait?.cancel()
            tourWait = nil
        }
    }

    // MARK: The link's line

    /// What the Mac's report says for the line now: nil while the link keeps up.
    private var linkReportLine: String? {
        let host = client.settings.host
        return AwayCopy.streamLine(link: host?.link, away: host?.away, mac: client.macName.isEmpty ? "the Mac" : client.macName)
    }

    /// Nothing open over the stream: the Settings panel (which has the callout), the drawer, the
    /// pairing overlay, the first-run tour (its dim and card; VoiceOver is on its card meanwhile).
    private var linkLineAllowed: Bool { !settingsOpen && !drawerOpen && !overlayShown && !tourOnScreen }

    /// The clipboard's chip shows where the link's line may, and not over a thumbnail's lights or the
    /// Aa ruler either (the Settings panel has its own Paste).
    private var clipboardChipAllowed: Bool { linkLineAllowed && windowMenu == nil && !scaleOpen }

    /// The chip itself on screen, not its note in its place: its time runs only then.
    private var clipboardChipOnScreen: Bool {
        clipboardChipAllowed && client.clipboardChip && client.clipboardNote == nil && tourTargets[.stream] != nil
    }

    /// Runs LinkLine on the report and what is open, says the line once a spell, and looks again at
    /// the linger's end.
    private func updateLinkLine() {
        if let words = linkLine.update(report: linkReportLine, allowed: linkLineAllowed, now: ProcessInfo.processInfo.systemUptime) {
            AccessibilityNotification.Announcement(words).post()
            #if DEBUG
            print("link: the stream's line “\(words)” (announced)")
            #endif
        }
        linkLineCheck?.cancel()
        linkLineCheck = nil
        guard let at = linkLine.recheckAt else { return }
        linkLineCheck = Task { @MainActor in
            try? await Task.sleep(for: .seconds(max(0.01, at - ProcessInfo.processInfo.systemUptime)))
            if !Task.isCancelled { updateLinkLine() }
        }
    }

    /// The line as it shows over the stream now, or nil.
    private var shownLinkLine: String? { linkLine.visible ? linkLine.text : nil }

    // MARK: Viewport

    /// Tells the host the panel size and text scale, now or after `delay` seconds. A newer call
    /// replaces a pending one, so a burst of changes sends only the last. Nothing goes out until the
    /// panel has been measured, or while disconnected. When size locking is enabled after the initial
    /// handshake, automatic resize viewports (from keyboard, split drag, or bar changes) are suppressed.
    private func sendViewport(after delay: Double = 0) {
        if lockViewportSize && hasSentViewport { return }
        pendingViewport?.cancel()
        pendingViewport = Task { @MainActor in
            if delay > 0 {
                try? await Task.sleep(for: .seconds(delay))
                if Task.isCancelled { return }
            }
            if lockViewportSize && hasSentViewport { return }
            guard client.connected, panelSize.width > 0, panelSize.height > 0 else { return }
            let fps = StreamClient.wantedFPS(remote: client.awayCapsFrameRate)
            #if DEBUG
            print("viewport: \(Self.points(panelSize.width))×\(Self.points(panelSize.height)) pt, scale "
                  + (textScale.map { TextScaleControl.label($0) } ?? "off") + ", \(fps) fps")
            #endif
            hasSentViewport = true
            client.sendViewport(Viewport(width: Double(panelSize.width),
                                         height: Double(panelSize.height),
                                         scale: textScale,
                                         fps: fps))
        }
    }

    #if DEBUG
    /// A length for the console: whole points as whole numbers (within a hundredth: a scaled harness
    /// screen measures 693.99…), anything else to a tenth.
    private static func points(_ value: CGFloat) -> String {
        abs(value - value.rounded()) < 0.01 ? "\(Int(value.rounded()))" : String(format: "%.1f", value)
    }

    /// `larger picture: the switch on, the Desktop streams: the standard arrangement`, or `…, a window
    /// streams: Larger Picture above a 301 pt keyboard`, with `(held … while Settings is open)` while
    /// the panel holds it; nothing while the switch is off and nothing is held (the other gates'
    /// consoles stay as they were).
    private func largerPictureLine(_ keyboard: CGFloat?) -> String {
        guard largerPicture || largerPictureHeld != nil || keyboard != nil else { return "" }
        let streaming: String
        switch client.active {
        case .none: streaming = "nothing streams"
        case .desktop: streaming = "the Desktop streams"
        case .window: streaming = "a window streams"
        }
        var line = "larger picture: the switch " + (largerPicture ? "on" : "off") + ", " + streaming + ": "
        line += keyboard.map { "Larger Picture above a \(Self.points($0)) pt keyboard" } ?? "the standard arrangement"
        if let held = largerPictureHeld { line += " (held " + (held ? "on" : "off") + " while Settings is open)" }
        return line
    }

    /// The harness's arguments that act once the stream screen shows (ContentView's contract), once
    /// per launch. `-DuoDeckKeyboard 1` brings the software keyboard up for real in a live session (the
    /// mock only lights the button, from its init); `-DuoDeckKeyboardToggle <s>[,<s>…]` toggles it at
    /// those seconds as the Keyboard button does, a stand-in for a tap. In a live session (the
    /// normal app with `-DuoDeckConnect`, or `-DuoDeckLive 1`) `-DuoDeckDrawer 1`, `-DuoDeckSettings 1` and
    /// `-DuoDeckScaleOpen 1` (with `-DuoDeckScale`) open theirs 1.5 s in, once the Desktop has started
    /// (`-DuoDeckSettingsCloseAt <s>` closes the panel again s seconds in):
    /// its start closes a drawer opened before it, and the normal app has no harness to pass them
    /// in at the start.
    private func runLaunchArguments() {
        guard !Self.launchArgumentsRan else { return }
        Self.launchArgumentsRan = true
        let defaults = UserDefaults.standard
        let live = !client.mockDiscovery
        func after(_ seconds: Double, _ step: @escaping () -> Void) {
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: step)
        }
        if defaults.bool(forKey: "DuoDeckKeyboard"), live {
            after(0.5) {
                print("keyboard: -DuoDeckKeyboard 1, the input view takes first responder")
                overlay.setKeyboard(shown: true)
            }
        }
        let times = (defaults.string(forKey: "DuoDeckKeyboardToggle") ?? "")
            .split(whereSeparator: { $0 == "," || $0 == " " }).compactMap { Double($0) }.filter { $0 >= 0 }
        for time in times {
            after(time) {
                print("keyboard: toggled at \(Self.points(CGFloat(time))) s, as the Keyboard button does (it was "
                      + (keyboardShown ? "up" : "down") + ")")
                setSettings(false, restoreKeyboard: false)
                overlay.toggleKeyboard()
            }
        }
        // `-DuoDeckTurnAt <s>[,<s>…]`: at each second the scene is asked for the other orientation (upright
        // or sideways, from the screen's shape then), a turn mid-session with no hand on the simulator
        // (an iPhone's; iPadOS's windowing refuses it, and says so).
        let turns = (defaults.string(forKey: "DuoDeckTurnAt") ?? "")
            .split(whereSeparator: { $0 == "," || $0 == " " }).compactMap { Double($0) }.filter { $0 >= 0 }
        for time in turns {
            after(time) {
                for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
                    let bounds = scene.keyWindow?.bounds ?? .zero
                    let mask: UIInterfaceOrientationMask = bounds.width > bounds.height ? .portrait : .landscapeRight
                    print("turn: at \(Self.points(CGFloat(time))) s, asking for " + (mask == .portrait ? "portrait" : "landscape"))
                    scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { error in
                        print("turn: refused: \(error.localizedDescription)")
                    }
                }
            }
        }
        // `-DuoDeckAXDump <s>`: s seconds in, the screen's accessibility elements in the order the
        // accessibility tree hands them out (VoiceOver's order, without VoiceOver), labels and frames.
        let dump = defaults.double(forKey: "DuoDeckAXDump")
        if dump > 0 { after(dump) { Self.accessibilityDump() } }
        // `-DuoDeckLargerPictureToggle <s>[,<s>…]`: Larger Picture switched at those seconds, as the
        // Settings panel's switch does (saved; without `-DuoDeck.largerPicture`, which would hold it).
        let toggles = (defaults.string(forKey: "DuoDeckLargerPictureToggle") ?? "")
            .split(whereSeparator: { $0 == "," || $0 == " " }).compactMap { Double($0) }.filter { $0 >= 0 }
        for time in toggles {
            after(time) {
                largerPicture.toggle()
                print("harness: Larger Picture switched " + (largerPicture ? "on" : "off") + " at " + Self.points(CGFloat(time)) + " s"
                      + (largerPictureHeld != nil ? "; the Settings panel is open, so it applies when the panel closes" : ""))
            }
        }
        // `-DuoDeckZoom 'S@X,Y[; T S@X,Y …]'`: the picture's zoom for photos (StreamZoom): at T seconds (1
        // without one), one pinch step of factor S about that fraction of the picture's pane (its middle
        // without one), then the lift's settle, as two fingers would leave it: `2.5@0.3,0.4`, then
        // `3 0.1` for a pinch all the way out. In the mock too.
        for (time, factor, point) in Self.zoomSteps(defaults.string(forKey: "DuoDeckZoom") ?? "") {
            after(time) {
                var z = zoom.zoom
                let size = z.pane
                guard size.width > 0, size.height > 0 else { print("harness: -DuoDeckZoom: no picture pane yet"); return }
                let at = CGPoint(x: point.x * size.width, y: point.y * size.height)
                z.pinch(factor: factor, from: at, to: at, in: size)
                z.settle()
                zoom.set(z)
                print("harness: -DuoDeckZoom \(factor)@\(point.x),\(point.y): " + Self.zoomLine(z))
            }
        }
        // `-DuoDeckHitTest 'S x,y[; x,y …]'`: at S seconds, what UIKit's hit test finds at each point of the
        // window (its points), for the zoom's gate: a zoomed picture never under the bar's or the keys'
        // touches (StreamZoom; HEVCDisplayView takes none).
        let probe = (defaults.string(forKey: "DuoDeckHitTest") ?? "").split(separator: ";").map { $0.split(separator: " ").map(String.init) }
        if let first = probe.first, first.count == 2, let time = Double(first[0]) {
            let points = ([first[1]] + probe.dropFirst().compactMap { $0.first }).compactMap { item -> CGPoint? in
                let xy = item.split(separator: ",").compactMap { Double($0) }
                return xy.count == 2 ? CGPoint(x: xy[0], y: xy[1]) : nil
            }
            after(time) {
                guard let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first else { return }
                for point in points {
                    let hit = window.hitTest(point, with: nil)
                    print("harness: hit test at (\(Self.points(point.x)), \(Self.points(point.y))): "
                          + (hit.map { String(describing: type(of: $0)) } ?? "nothing") + ", the zoom " + Self.zoomLine(zoom.zoom))
                }
            }
        }
        guard live else { return }
        client.runSoundArguments()
        if defaults.bool(forKey: "DuoDeckDrawer") {
            after(1.5) { print("harness: the drawer opened"); withAnimation(.easeOut(duration: 0.18)) { drawerOpen = true } }
        }
        if defaults.bool(forKey: "DuoDeckSettings") {
            after(1.5) { print("harness: the Settings panel opened"); setSettings(true) }
            // `-DuoDeckSettingsCloseAt <s>`: closed again s seconds in, as Done does (the clipboard's chip
            // waiting under it, then showing: docs/clipboard-plan.md).
            let closeAt = defaults.double(forKey: "DuoDeckSettingsCloseAt")
            if closeAt > 1.5 { after(closeAt) { print("harness: the Settings panel closed"); setSettings(false) } }
        }
        if defaults.bool(forKey: "DuoDeckScaleOpen") {
            after(1.5) {
                let scale = defaults.double(forKey: "DuoDeckScale")
                if scale > 0 { textScale = TextScale.scale(at: scale) }     // 0.25 is Off's place: no scale
                // Aa sizes a window: over the Desktop, or nothing, its ruler does not open (TextScale.selectable).
                guard client.textScaleSelectable else {
                    print("harness: the Aa ruler stays closed: Aa is for a window, and none streams")
                    return
                }
                print("harness: the Aa ruler opened")
                scaleOpen = true
            }
        }
        // `-DuoDeckScaleScript '<s> <scale|off>[; …]'`: Aa's value set s seconds in, as the ruler's release
        // sets it, whatever streams (a synthetic host streams only the Desktop, over which Aa is dimmed):
        // the viewport it sends (the console's `viewport: …` line), and the host's `win.fitOff` for a
        // scale then Off (issue #179). A test hook: the bars never send a scale while Aa is dimmed.
        for step in (defaults.string(forKey: "DuoDeckScaleScript") ?? "").split(separator: ";") {
            let parts = step.split(separator: " ")
            let time = parts.count == 2 ? Double(parts[0]) : nil
            let off = parts.count == 2 && parts[1].lowercased() == "off"
            let scale = parts.count == 2 ? Double(parts[1]).map { TextScale.snap($0, offered: false) } : nil
            guard let time, time >= 0, off || scale != nil else {
                print("harness: -DuoDeckScaleScript: “\(step.trimmingCharacters(in: .whitespaces))” is not “<s> <scale|off>”; skipped")
                continue
            }
            after(time) {
                print("harness: Aa set to " + (off ? "Off" : TextScale.title(at: scale!)) + " at " + Self.points(CGFloat(time)) + " s")
                textScale = off ? nil : scale
            }
        }
    }
    private static var launchArgumentsRan = false

    /// `-DuoDeckZoom`'s steps: (seconds, factor, the fraction of the pane); none for what does not read.
    static func zoomSteps(_ text: String) -> [(Double, CGFloat, CGPoint)] {
        text.split(separator: ";").compactMap { item in
            let words = item.split(separator: " ", omittingEmptySubsequences: true)
            guard words.count == 1 || words.count == 2 else { return nil }
            let time = words.count == 2 ? Double(words[0]) : 1
            let parts = words[words.count - 1].split(separator: "@")
            guard let time, time >= 0, let factor = Double(parts[0]), factor > 0, parts.count <= 2 else { return nil }
            let xy = parts.count == 2 ? parts[1].split(separator: ",").compactMap { Double($0) } : [0.5, 0.5]
            guard xy.count == 2 else { return nil }
            return (time, CGFloat(factor), CGPoint(x: xy[0], y: xy[1]))
        }
    }

    /// "2.50×, offset (125.0, 60.0) in a 1000×650 pt pane", for the console.
    static func zoomLine(_ z: StreamZoom) -> String {
        String(format: "%.2f×, offset (%.1f, %.1f) in a %@×%@ pt pane", z.scale, z.offset.width, z.offset.height,
               points(z.pane.width), points(z.pane.height))
    }

    /// `-DuoDeckAXDump`: walks the key window as an assistive technology does (an element, else its
    /// `accessibilityElements`, else its element count, else its subviews) and prints one line per
    /// element: "ax: 1 Apps (14,454 76×50)".
    private static func accessibilityDump() {
        guard let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first else {
            print("ax: no key window"); return
        }
        var lines: [String] = []
        var seen = Set<ObjectIdentifier>()
        func visit(_ object: Any, _ depth: Int) {
            guard depth < 60, seen.count < 5000, let element = object as? NSObject, !element.accessibilityElementsHidden,
                  seen.insert(ObjectIdentifier(element)).inserted else { return }
            if element.isAccessibilityElement {
                let f = element.accessibilityFrame
                let label = element.accessibilityLabel ?? element.accessibilityValue ?? "(no label)"
                // What VoiceOver says after the name: the value, the hint, dimmed and adjustable (Aa's
                // Off and its dimmed state over the Desktop, issue #179).
                var said: [String] = []
                if element.accessibilityLabel != nil, let value = element.accessibilityValue, !value.isEmpty { said.append("value “\(value)”") }
                if let hint = element.accessibilityHint, !hint.isEmpty { said.append("hint “\(hint)”") }
                if element.accessibilityTraits.contains(.notEnabled) { said.append("dimmed") }
                if element.accessibilityTraits.contains(.adjustable) { said.append("adjustable") }
                lines.append("\(label) (\(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))×\(Int(f.height)))"
                             + (said.isEmpty ? "" : ": " + said.joined(separator: ", ")))
                return
            }
            if let children = element.accessibilityElements, !children.isEmpty {
                children.forEach { visit($0, depth + 1) }
                return
            }
            let count = element.accessibilityElementCount()
            if count != NSNotFound, count > 0 {
                (0..<count).forEach { if let child = element.accessibilityElement(at: $0) { visit(child, depth + 1) } }
                return
            }
            if let view = element as? UIView {
                view.subviews.filter { !$0.isHidden && $0.alpha > 0 }.forEach { visit($0, depth + 1) }
            }
        }
        visit(window, 0)
        for (i, line) in lines.enumerated() { print("ax: \(i + 1) \(line)") }
    }
    #endif

    private func closeWindowMenu() { windowMenu = nil }

    /// Pair This iPad…, or an outside link waiting for its confirmation.
    private var overlayShown: Bool { pairingOverlay || client.pendingLink != nil }

    /// What is open over the stream that takes the keyboard for itself or must keep keys from the Mac
    /// (HardwareKeyboardPolicy.Taker): while any is, a hardware keyboard's hold lets go, and it comes
    /// back when the last closes.
    private var keyboardTakers: Set<HardwareKeyboardPolicy.Taker> {
        var takers: Set<HardwareKeyboardPolicy.Taker> = []
        if settingsOpen { takers.insert(.settings) }
        if overlayShown { takers.insert(.pairing) }
        if tour != nil { takers.insert(.tour) }
        if drawerOpen { takers.insert(.drawer) }
        if menusOpen { takers.insert(.menus) }
        return takers
    }

    /// Pair This iPad…: the panel and the keyboard are put away first, so no key reaches the Mac
    /// while the code is typed, then the overlay covers the stream. What an earlier pairing left
    /// (a "Paired with…" whose fade never ran, an error) goes first: the overlay would show it,
    /// and a stale "Paired" closed it after a second.
    private func openPairingOverlay() {
        putAwayForOverlay()
        client.cancelPairing()
        withAnimation(.easeOut(duration: 0.2)) { pairingOverlay = true }
    }

    /// An outside link to confirm over the stream. The overlay is held open, not shown only while
    /// the link waits: Pair clears the link, and the overlay went with it, before "Pairing with…",
    /// any error or "Paired with…" could show. A pairing still running is left alone; one that
    /// ended earlier leaves nothing behind.
    private func openLinkOverlay() {
        putAwayForOverlay()
        if !pairingOverlay {
            switch client.pairing {
            case .working, .idle: break
            case .failed, .paired: client.pairing = .idle
            }
        }
        withAnimation(.easeOut(duration: 0.2)) { pairingOverlay = true }
    }

    private func putAwayForOverlay() {
        setSettings(false, restoreKeyboard: false)
        withAnimation(.easeOut(duration: 0.18)) { drawerOpen = false }
        windowMenu = nil
        scaleOpen = false
        floatingKeyboard.shown = false
        overlay.setKeyboard(shown: false)
    }

    private var anyKeyboardShown: Bool { keyboardShown || (floatingKeyboardChosen && floatingKeyboard.shown) }

    /// Larger Picture in effect now (PhonePortraitLayout's rule): the switch, while a window streams.
    /// The Desktop, which Aa never resizes, and nothing streaming keep the standard arrangement.
    private var largerPictureNow: Bool {
        PhonePortraitLayout.largerPicture(switchOn: largerPicture, streaming: .init(client.active))
    }

    /// Opens or closes the Settings panel. Opening puts the drawer, the traffic lights and the Aa
    /// ruler away and takes the keyboard down: with the overlay not first responder no hardware
    /// key reaches the Mac, and Esc (or ⌘.) reaches the panel's Done instead. Closing (Done, a tap
    /// outside, the Settings button, Esc, the VoiceOver escape gesture) puts the keyboard back if
    /// the panel took it down; the Apps and Keyboard buttons close it with `restoreKeyboard: false`
    /// because they decide about the keyboard themselves. While it is open the arrangement keeps the
    /// Larger Picture it opened with (`largerPictureHeld`); a change of the switch, or of what
    /// streams, applies as it closes.
    private func setSettings(_ open: Bool, restoreKeyboard: Bool = true) {
        guard open != settingsOpen else { return }
        if open {
            withAnimation(.easeOut(duration: 0.18)) { drawerOpen = false }
            windowMenu = nil
            scaleOpen = false
            keyboardBeforeSettings = keyboardShown
            floatingBeforeSettings = floatingKeyboardChosen && floatingKeyboard.shown
            floatingKeyboard.shown = false
            overlay.setKeyboard(shown: false)
        }
        let motion: Animation = open && !reduceMotion ? .spring(duration: 0.25, bounce: 0.15) : .easeOut(duration: 0.18)
        withAnimation(motion) {
            settingsOpen = open
            // Larger Picture keeps the arrangement the panel opened with while it is open, so the
            // panel never moves under the finger: a change of the switch, or of what streams,
            // applies as the panel goes.
            largerPictureHeld = open ? largerPictureNow : nil
        }
        if !open {
            if restoreKeyboard {
                if floatingBeforeSettings && floatingKeyboardChosen {
                    floatingKeyboard.shown = true
                } else if keyboardBeforeSettings {
                    overlay.setKeyboard(shown: true)
                }
            }
            keyboardBeforeSettings = false
            floatingBeforeSettings = false
        }
    }

    /// The Menus pull-down opened: the drawer, a thumbnail's lights and the Settings panel go, one
    /// thing open at a time; the keyboard stays as it is (the plan's §7.5). The panel had taken it
    /// down, so it comes back, but only when the pull-down goes: raised now, the software keyboard
    /// would come up, and key focus move, under the open menu.
    private func menusOpened() {
        keyboardAfterMenus = settingsOpen && keyboardBeforeSettings
        #if DEBUG
        if settingsOpen { print("menus: the pull-down opened over the Settings panel, which closes; the keyboard " + (keyboardAfterMenus ? "comes back when the pull-down goes" : "was down before it")) }
        #endif
        setSettings(false, restoreKeyboard: false)
        windowMenu = nil
        withAnimation(.easeOut(duration: 0.18)) { drawerOpen = false }
        menusOpen = true
    }

    private func menusClosed() {
        #if DEBUG
        if keyboardAfterMenus { print("menus: the pull-down went; the keyboard back up, as before the Settings panel") }
        #endif
        if keyboardAfterMenus { overlay.setKeyboard(shown: true) }
        keyboardAfterMenus = false
        menusOpen = false
    }

    // MARK: The tour

    /// The picture, as the tour counts it: the Mac's first window list, a frame size, a source
    /// that streams, and at least one decoded frame (`E9`).
    private var pictureReady: Bool {
        !client.macName.isEmpty && client.videoSize != .zero && client.active != .none && client.hasVideoPicture
    }

    /// The tour is on screen (not put aside under the pairing overlay).
    private var tourOnScreen: Bool { tour != nil && !overlayShown }

    /// Whether the session a piece of the tour's delayed work began in (`client.connectedAt` then) is
    /// still the one on screen. A stream screen that has gone keeps its last state, and work it left
    /// waiting would act on it (a DEBUG stand-in pressed a card's Next after its session ended), and
    /// now write the next session's `client.tourSession`.
    private func sameSession(_ mark: Date?) -> Bool { client.connected && client.connectedAt == mark }
    /// The card on screen, if any.
    private var tourCard: TourTopic? { tourOnScreen ? tour?.at : nil }

    private var tourVoiceOver: Bool {
        #if DEBUG
        if TourDebug.current.voiceOver { return true }
        #endif
        return voiceOverEnabled
    }

    /// What is open at the decision, if anything (the rule's `busy`), in the console's words.
    private var tourBusy: String? {
        if drawerOpen { return "the Apps list was open" }
        if settingsOpen { return "Settings was open" }
        if windowMenu != nil { return "a window's lights were open" }
        if scaleOpen { return "the Aa ruler was open" }
        // The person's own keyboard: a hardware keyboard's hold is not theirs, so a person with a
        // keyboard attached still gets the tour (HardwareKeyboardPolicy).
        if keyboardShown { return "the keyboard was up" }
        if overlayShown { return "the pairing overlay was open" }
        // UIKit's word, not the scene phase: in a headless simulator the environment's scenePhase
        // stays inactive for an app that is active and on screen.
        if UIApplication.shared.applicationState != .active { return "the app was not active" }
        return nil
    }

    /// `keysOnItsSide`: the iPhone Duo open, whose keys and trackpad come with the device on its side.
    /// `thumbnails`: false for a phone with Larger Picture. `features`: `tourFeatures`.
    private func tourCopy(_ run: TourRun, _ layout: TourLayout, keysOnItsSide: Bool = false, thumbnails: Bool = true,
                          features: TourFeatures) -> TourCopy {
        TourPolicy.copy(run.at, layout, mac: client.macName, device: StreamClient.deviceWord,
                        voiceOver: tourVoiceOver, firstOfRun: run.firstOfRun, keysOnItsSide: keysOnItsSide,
                        thumbnails: thumbnails, features: features)
    }

    /// What the tour's words depend on now (TourFeatures): the Menus button on screen (its target
    /// reported), this device's Three-Finger Gestures with a Mac that takes them, the Mac's Virtual
    /// Display setting as the Settings panel shows it, the clipboard the Mac's window list shares, this
    /// device's Paste on ‹Mac› Right Away, a Mac with sound (Send Audio, on or off), and
    /// `offersLarger`, the Settings panel's Larger Picture switch offered here (`body`). The window
    /// list comes before the picture and kind 16 right after it, so a card sees them; a late change
    /// redraws its rows.
    private func tourFeatures(offersLarger: Bool) -> TourFeatures {
        TourFeatures(menus: tourTargets[.menus] != nil,
                     gestures: StreamClient.gesturesOn && (client.hostGestures ?? 0) >= TrackpadGesture.generation,
                     virtualDisplay: client.settings.displayed?.virtualDisplay == true,
                     clipboard: ClipboardPolicy.hostTakes(client.hostClipboard),
                     pasteRightAway: StreamClient.pasteRightAwayOn,
                     sound: client.macHasSound,
                     largerPicture: offersLarger)
    }

    #if DEBUG
    /// "tour: card bar (Windows and Menus): 5 rows, 2 New; Menus button, gestures, no Virtual Display,
    /// clipboard, paste right away, sound, no Larger Picture".
    static func tourRowsLine(_ run: TourRun, _ copy: TourCopy, _ f: TourFeatures) -> String {
        func has(_ on: Bool, _ name: String) -> String { on ? name : "no " + name }
        let what = [has(f.menus, "Menus button"), has(f.gestures, "gestures"), has(f.virtualDisplay, "Virtual Display"),
                    has(f.clipboard, "clipboard"), has(f.pasteRightAway, "paste right away"), has(f.sound, "sound"),
                    has(f.largerPicture, "Larger Picture")]
        return "tour: card \(run.at.rawValue) (\(copy.title)): \(copy.rows.count) rows, \(copy.rows.filter(\.isNew).count) New; "
            + what.joined(separator: ", ")
    }
    #endif

    private func tourLog(_ line: @autoclosure () -> String) {
        #if DEBUG
        print("tour: " + line())
        #endif
    }

    /// The first picture: once per session. Its decision comes a beat later.
    private func pictureCame() {
        guard pictureAt == nil else { return }
        pictureAt = ProcessInfo.processInfo.systemUptime
        #if DEBUG
        let debug = TourDebug.current
        let mark = client.connectedAt
        if let step = debug.start {
            // A turn later, once the screen has said which layout it is.
            Task { @MainActor in
                guard sameSession(mark) else { return }
                startTour(TourPolicy.replay(tourLayout ?? .landscape, voiceOver: tourVoiceOver, from: step))
            }
        }
        if let s = debug.activityAt, !TourDebug.touchedOnce {
            TourDebug.touchedOnce = true
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(s))
                guard sameSession(mark) else { return }
                touches.lastTouchAt = ProcessInfo.processInfo.systemUptime
                tourLog("a stand-in touch \(s) s after the picture")
                considerTour()
            }
        }
        if let s = debug.takeTourAt {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(s))
                guard sameSession(mark) else { return }
                tourLog("a stand-in for Settings, then Take the Tour")
                setSettings(true)
                try? await Task.sleep(for: .seconds(1))
                guard sameSession(mark) else { return }
                takeTour()
            }
        }
        #endif
        considerTour()
    }

    /// Portrait or landscape changed (a rotation, a resize, the Duo folding), or the screen came.
    /// A turn after the picture's decision gets one of its own; a run on screen follows the layout.
    private func layoutChanged(to layout: TourLayout) {
        let changed = tourLayout != nil && layout != tourLayout
        tourLayout = layout
        if changed {
            layoutAt = ProcessInfo.processInfo.systemUptime
            carryTour(reason: "a turn")
        }
        considerTour()
    }

    /// The run on screen as the layout (or VoiceOver) now has it; it ends, nothing more saved,
    /// when nothing of it is left here.
    private func carryTour(reason: String) {
        guard let run = tour, let layout = tourLayout else { return }
        guard let carried = TourPolicy.carry(run, to: layout, voiceOver: tourVoiceOver, memory: tourStore.memory) else {
            tourLog("ended by \(reason): nothing of it here (\(layout.rawValue))")
            endTour()
            return
        }
        // Shown in this layout now: a later turn back into it offers nothing again this session.
        client.tourSession.offered.insert(layout)
        guard carried != run else { return }
        tourLog("carried to \(carried.at.rawValue) (\(carried.index + 1) of \(carried.count), \(layout.rawValue))")
        tour = carried
    }

    /// The automatic tour's rule (TourPolicy.automatic), asked at the picture, at a layout change
    /// and when a wait runs out. One decision per session and layout.
    private func considerTour() {
        tourWait?.cancel()
        tourWait = nil
        guard tour == nil, let layout = tourLayout else { return }
        let now = ProcessInfo.processInfo.systemUptime
        // A touch anywhere, input sent to the Mac, or a control used by any means. VoiceOver's
        // swipes that only move its focus are reading, as a look around the screen is, and are not
        // counted; VoiceOver also moves its focus by itself as a screen or a layout comes.
        let activity = [touches.lastTouchAt, client.lastInputAt, client.lastActionAt].compactMap { $0 }.max()
        let session = client.tourSession
        let moment = TourMoment(now: now, pictureAt: pictureAt, layoutAt: layoutAt, decided: session.decided,
                                lastActivityAt: activity, touchesDown: touches.down, busy: tourBusy != nil,
                                offered: session.offered.contains(layout), voiceOver: tourVoiceOver,
                                enabled: tourStore.automatic)
        switch TourPolicy.automatic(moment, layout, tourStore.memory) {
        case .wait(let until):
            guard let until else { return }
            #if DEBUG
            if tourWaitLogged != until {
                tourWaitLogged = until
                let owed = TourPolicy.owed(layout, voiceOver: tourVoiceOver, tourStore.memory)
                tourLog("owed here: \(Self.names(owed.map(\.rawValue))) (\(layout.rawValue); seen: \(Self.names(tourStore.memory.names)))")
                tourLog("waiting until 1.0 s after the \(session.decided && layoutAt > (pictureAt ?? 0) ? "turn" : "picture")")
            }
            #endif
            let mark = client.connectedAt
            tourWait = Task { @MainActor in
                try? await Task.sleep(for: .seconds(max(0.01, until - ProcessInfo.processInfo.systemUptime)))
                if !Task.isCancelled, sameSession(mark) { considerTour() }
            }
        case .pass(let reason):
            // A pass before the picture (the tour off) or once decided changes nothing.
            guard pictureAt != nil, moment.enabled, !moment.offered else { return }
            let since = session.decided && layoutAt > (pictureAt ?? 0) ? "the turn" : "the picture"
            client.tourSession.offered.insert(layout)
            client.tourSession.decided = true
            switch reason {
            case .nothingOwed:
                tourLog("nothing owed here (\(layout.rawValue); seen: \(Self.names(tourStore.memory.names))\(tourStore.memory.skipped ? "; skipped" : ""))")
            case .used:
                tourLog("not this session: used within a second of \(since)")
            case .busy:
                tourLog("not this session: \(touches.down > 0 ? "a touch was down" : tourBusy ?? "something was open")")
            }
        case .show(let steps):
            startTour(TourPolicy.run(owed: steps))
        }
    }

    private static func names(_ list: [String]) -> String {
        list.isEmpty ? "none" : list.joined(separator: ", ")
    }

    /// Starts a run: what could be open goes away (as for the pairing overlay), the keyboard goes
    /// down, and so hardware keys stop reaching the Mac. `keyboardAfter` is whether it comes back at
    /// the end (Take the Tour: whether it was up before Settings opened).
    private func startTour(_ run: TourRun?, keyboardAfter: Bool? = nil) {
        guard let run else { return }
        tourWait?.cancel()
        tourWait = nil
        if let layout = tourLayout { client.tourSession.offered.insert(layout) }
        client.tourSession.decided = true
        client.tourSession.running = true
        let keyboard = keyboardAfter ?? keyboardShown
        putAwayForOverlay()
        tourKeyboardAfter = keyboard
        withAnimation(.easeOut(duration: 0.25)) { tour = run }
    }

    /// Next, or Done on the last card: the step is saved as passed.
    private func tourNext() {
        guard let run = tour else { return }
        tourStore.save(TourPolicy.passed(run.at, tourStore.memory))
        tourLog("passed \(run.at.rawValue)")
        if let next = TourPolicy.next(run) {
            let motion: Animation = reduceMotion ? .easeOut(duration: 0.2) : .spring(duration: 0.35, bounce: 0.1)
            withAnimation(motion) { tour = next }
        } else {
            tourLog("done (saved: \(Self.names(tourStore.memory.names))\(tourStore.writes ? "" : "; this run only"))")
            endTour()
        }
    }

    /// Skip (Esc, VoiceOver's escape gesture): the automatic tour is off for good on this device;
    /// in Take the Tour it only closes the run (TourPolicy.skip).
    private func tourSkip() {
        guard let run = tour else { return }
        let memory = TourPolicy.skip(run, tourStore.memory)
        if memory != tourStore.memory { tourStore.save(memory) }
        tourLog(run.replay ? "closed (Take the Tour; nothing more saved)" : "skipped (saved\(tourStore.writes ? "" : "; this run only"))")
        endTour()
    }

    /// The run ends: Done, Skip, or a turn with nothing of it left. Put aside under the pairing
    /// overlay (an outside link), it ends there too, and the keyboard stays down under that
    /// overlay, as the overlay leaves it at its own close.
    private func endTour() {
        let onScreen = tourOnScreen
        withAnimation(.easeOut(duration: 0.2)) { tour = nil }
        client.tourSession.running = false
        if tourKeyboardAfter && !overlayShown { overlay.setKeyboard(shown: true) }
        tourKeyboardAfter = false
        // VoiceOver reads the stream screen afresh (not from under the pairing overlay).
        if onScreen { AccessibilityNotification.ScreenChanged().post() }
    }

    /// Settings › Take the Tour: the panel closes without putting the keyboard back (the tour does,
    /// at its end, if it was up before the panel opened), then every step of the layout on screen.
    private func takeTour() {
        let keyboard = keyboardBeforeSettings
        setSettings(false, restoreKeyboard: false)
        tourLog("Take the Tour")
        let mark = client.connectedAt
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(0.18))      // the panel's close
            guard sameSession(mark) else { return }         // the session ended meanwhile
            startTour(TourPolicy.replay(tourLayout ?? .landscape, voiceOver: tourVoiceOver), keyboardAfter: keyboard)
        }
    }

    /// A card came on screen (the tour's first, the next, or the same one back from under the
    /// pairing overlay), or the tour went or was put aside under that overlay.
    private func tourCardChanged(_ card: TourTopic?) {
        // Nothing reaches the Mac as input while a card shows (StreamClient.inputPaused).
        client.inputPaused = card != nil
        guard let run = tour else { return }
        if card != nil {
            let since = pictureAt.map { String(format: ", %.2f s after the picture", ProcessInfo.processInfo.systemUptime - $0) } ?? ""
            tourLog("showing \(run.at.rawValue) (\(run.index + 1) of \(run.count))\(since)")
            tourPressLater(run)
        } else {
            tourLog("put aside for the pairing overlay, at \(run.at.rawValue)")
        }
    }

    /// DEBUG `-DuoDeckTourPress`: presses a card's Next (or Skip, once) a while after it appears.
    private func tourPressLater(_ run: TourRun) {
        #if DEBUG
        guard let press = TourDebug.current.press else { return }
        let seconds: Double
        let skip: Bool
        switch press {
        case .next(let s): seconds = s; skip = false
        case .skip(let s): seconds = s; skip = !tourSkipPressed
        }
        if skip { tourSkipPressed = true }
        let mark = client.connectedAt
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            guard sameSession(mark), tour?.at == run.at, tourOnScreen else { return }
            tourLog("a stand-in presses \(skip ? "Skip" : run.isLast ? "Done" : "Next")")
            if skip { tourSkip() } else { tourNext() }
        }
        #endif
    }

    /// Grows from the Settings button's corner, the way a popover would; a plain fade under Reduce
    /// Motion. `anchor` is the panel's top-trailing corner as a point of the view the transition is
    /// attached to. In landscape that view is the content area, whose corner is within a few
    /// points of the panel's; in portrait it is the whole screen, where `.topTrailing` would make
    /// the panel slide down over the window bar (PortraitStreamScreen passes its own).
    private func settingsTransition(anchor: UnitPoint = .topTrailing) -> AnyTransition {
        reduceMotion ? .opacity : .scale(scale: 0.94, anchor: anchor).combined(with: .opacity)
    }

    /// Settings or Apps as a pane in the layout (the open Duo, the laptop pose) or a card (the outer
    /// display on its side), where a sheet would cover the picture or span the fold; nil where they
    /// are sheets, and while neither is open. A list: it follows the system's appearance.
    private func deckPane(_ place: PanelPlace, offersLarger: Bool) -> AnyView? {
        guard place != .sheet else { return nil }
        if settingsOpen {
            return AnyView(HostSettingsPanel(client: client, close: { setSettings(false) },
                                             pairThisDevice: openPairingOverlay, takeTour: takeTour)
                .environment(\.largerPictureOffered, offersLarger))
        }
        if drawerOpen {
            return AnyView(AppDrawer(client: client, drawerOpen: $drawerOpen))
        }
        return nil
    }

    private func landscape(bar plain: BarMetrics, width: CGFloat, fold: FoldInfo, card: AnyView? = nil) -> some View {
        // The book pose (docs/iphone-duo-plan.md, (a)): nothing on the fold's band; elsewhere as before.
        let sizeMode = TopBarSizeMode(rawValue: topBarSizeRaw) ?? .automatic
        let adaptiveBar = plain.adapted(mode: sizeMode, keyboardShown: keyboardShown, narrowWidth: width < 640)
        let (bar, stripWidth) = adaptiveBar.clearing(fold, width: width)
        let keepBarOpen = drawerOpen || settingsOpen || scaleOpen || anyKeyboardShown || windowMenu != nil || tourOnScreen
        let barVisible = !topBarAutoHide || topBarRevealed || keepBarOpen
        let autoHideKey = "\(topBarAutoHide)-\(topBarRevealed)-\(topBarInteractionToken)-\(keepBarOpen)"

        return ZStack(alignment: .top) {
            if transparentTopBar {
                // Atmospheric layout: the stream fills full-screen behind the frosted top bar so
                // live desktop colors glow subtly through it while keeping the visual footprint minimal.
                contentArea(bar: bar)
                    .padding(.top, 0)
            } else {
                VStack(spacing: 0) {
                    if barVisible { Spacer().frame(height: bar.height) }
                    contentArea(bar: bar)
                }
            }

            if barVisible {
                TopBar(client: client, metrics: bar, stripWidth: stripWidth, drawerOpen: $drawerOpen,
                       keyboardShown: $keyboardShown,
                       keyboardActive: anyKeyboardShown,
                       fold: fold,
                       totalWidth: width,
                       textScale: $textScale, scaleOpen: $scaleOpen, windowMenu: $windowMenu, latched: $latched,
                       lockViewportSize: $lockViewportSize,
                       settingsOpen: settingsOpen,
                       // Apps, Menus, Aa, Keyboard, View, Desktop, Settings, and the strip.
                       menusFit: MacMenuButton.fits(width: width - 2 * bar.padding, buttons: 7, buttonWidth: bar.buttonWidth,
                                                    gap: bar.gap, thumbWidth: bar.thumbWidth),
                       narrowWidth: width < 560,
                       transparentTopBar: transparentTopBar,
                       toggleKeyboard: {
                           topBarInteractionToken += 1
                           overlay.toggleKeyboard()
                       },
                       setSettings: {
                           topBarInteractionToken += 1
                           setSettings($0, restoreKeyboard: $1)
                       },
                       menusOpened: {
                           topBarInteractionToken += 1
                           menusOpened()
                       },
                       menusClosed: menusClosed,
                       onInteract: { topBarInteractionToken += 1 },
                       forceFullControls: tourOnScreen)
                    .transition(.move(edge: .top).combined(with: .opacity))
            } else {
                topBarRevealPill(width: width, fold: fold)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }

            // The outer display on its side: Settings (340) and Apps (320) as a card on the trailing
            // side, under the bar; the picture stays in view beside it. A sibling drawn after the
            // picture, so it takes its own touches.
            if let card {
                card
                    .frame(width: min(settingsOpen ? 340 : 320, max(0, width - 2 * Space.s2)))
                    .clipShape(RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
                    .padding(.top, bar.height + Space.s2)
                    .padding([.trailing, .bottom], Space.s2)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .transition(settingsTransition())
            }
        }
        .animation(.spring(duration: 0.25, bounce: 0.2), value: card != nil)
        .animation(.spring(response: 0.34, dampingFraction: 0.88), value: barVisible)
        .animation(.spring(response: 0.32, dampingFraction: 0.86), value: bar.height)
        .onChange(of: lockViewportSize) { _, locked in
            if !locked { sendViewport() }
        }
        .onChange(of: topBarAutoHide) { _, enabled in
            topBarRevealed = true
            if enabled { topBarInteractionToken += 1 }
        }
        .task(id: autoHideKey) {
            guard topBarAutoHide, topBarRevealed, !keepBarOpen else { return }
            try? await Task.sleep(for: .seconds(3.5))
            guard !Task.isCancelled else { return }
            withAnimation(.spring(response: 0.34, dampingFraction: 0.88)) {
                topBarRevealed = false
            }
        }
    }

    private func topBarRevealPill(width: CGFloat, fold: FoldInfo) -> some View {
        let leading = DuoPosture.leadingPage(fold)
        return HStack {
            Button {
                topBarInteractionToken += 1
                withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                    topBarRevealed = true
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .bold))
                    Text(client.macName.isEmpty ? "Controls" : client.macName)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    if lockViewportSize {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, Space.s3)
                .padding(.vertical, Space.s2)
                .floatingGlass(in: Capsule(style: .continuous))
                .frame(minHeight: ControlSize.hit)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Show top controls bar")
        }
        .frame(width: leading ?? width)
        .frame(maxWidth: .infinity, alignment: leading != nil ? .topLeading : .top)
        .padding(.top, Space.s1)
    }

    /// `largerKeyboard`: Larger Picture's keyboard on a phone (see `body`), nil otherwise.
    private func portrait(metrics: PortraitMetrics, largerKeyboard: CGFloat? = nil,
                          pagesBand: CGRect? = nil, deckPane: AnyView? = nil) -> some View {
        PortraitStreamScreen(client: client, metrics: metrics, controlsSettingsOpen: $controlsSettingsOpen, drawerOpen: $drawerOpen,
                             keyboardShown: $keyboardShown,
                             keyboardSelected: anyKeyboardShown,
                             textScale: $textScale, scaleOpen: $scaleOpen, windowMenu: $windowMenu,
                             latched: $latched, overlay: overlay,
                             settingsOpen: settingsOpen,
                             setSettings: { setSettings($0, restoreKeyboard: $1) },
                             menusOpened: menusOpened, menusClosed: menusClosed,
                             settingsTransition: { settingsTransition(anchor: $0) },
                             onPanelSize: { panelSize = $0 },
                             pairThisDevice: openPairingOverlay,
                             linkLine: shownLinkLine,
                             takeTour: takeTour,
                             forceFullControls: tourOnScreen,
                             largerKeyboard: largerKeyboard,
                             zoom: zoom,
                             keyboardFrame: keyboardFrame.frameInScreen,
                             keyboardDuration: keyboardFrame.duration,
                             keyboardLiftEnabled: keyboardLiftEnabled && !floatingKeyboardChosen,
                             focusFractionY: focusFractionY,
                             onFocusPoint: { focusFractionY = $0.y },
                             precisionHoldZoom: precisionHoldZoom,
                             pagesBand: pagesBand,
                             deckPane: deckPane)
    }

    private var streamShape: RoundedRectangle { RoundedRectangle(cornerRadius: 12, style: .continuous) }

    private func computeKeyboardLift(paneFrame: CGRect, topClearance: CGFloat) -> CGFloat {
        guard keyboardShown, keyboardLiftEnabled, !floatingKeyboardChosen else { return 0 }
        let kb = keyboardFrame.frameInScreen
        guard kb.height >= 80, paneFrame.width > 0, paneFrame.height > 0 else { return 0 }
        let overlap = max(0, paneFrame.maxY - kb.minY)
        guard overlap > 1 else { return 0 }
        let videoRect = HEVCDisplayView.videoRect(in: CGRect(origin: .zero, size: paneFrame.size),
                                                  videoSize: client.videoSize)
        let activeY = client.shownPointer?.y ?? client.displayView.lastPointer.y
        let chosenY = (activeY.isFinite && activeY >= 0 && activeY <= 1) ? activeY : focusFractionY
        // Prefer the most recent explicit tap/click Y if it's lower or near the active pointer.
        let effectiveY = max(focusFractionY, chosenY)
        return KeyboardViewportLift.compute(
            paneSize: paneFrame.size,
            videoRect: videoRect,
            zoom: zoom.zoom,
            keyboardOverlap: overlap,
            focusFractionY: effectiveY,
            topClearance: topClearance)
    }

    private func contentArea(bar: BarMetrics) -> some View {
        let topClearance: CGFloat = transparentTopBar ? (bar.height + 8) : 12
        let activeLift = computeKeyboardLift(paneFrame: landscapePaneFrame, topClearance: topClearance)
        return ZStack(alignment: .topLeading) {
            Color.black

            ZStack {
                // Scaled and moved by the picture's zoom, inside the clip below, and lifted cleanly
                // above the standard iOS keyboard when an input field would otherwise be covered.
                ZoomedStreamView(client: client, zoom: zoom, keyboardLift: activeLift)
                    .animation(.easeOut(duration: max(0.18, keyboardFrame.duration)), value: activeLift)
                // Same frame as the video, so a touch maps straight onto the streamed frame (through the
                // zoom and keyboard lift).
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
                             onFocusPoint: { focusFractionY = $0.y },
                             keyboardLift: activeLift,
                             precisionHoldZoomEnabled: precisionHoldZoom,
                             trackingMode: ScreenTrackingMode(rawValue: screenTrackingRaw) ?? .direct,
                             trackpadSensitivity: CGFloat(pointerSensitivity),
                             pointerFeed: { let f = client.pointerFeedState; return (f.anchor, f.reseeds) })
            }
            .background(Color.black)
            // Pick window, starting picture, recovery, locked Mac (`E1`, `E2`, `N5`).
            .overlay { SourcePickerOverlay(client: client) }
            .overlay { AwaitingPictureOverlay(client: client) }
            .overlay { VideoRecoveryShade(client: client, openSettings: { setSettings(true) }) }
            .overlay { LockedMacShade(client: client) }
            .overlay(alignment: .top) { PrecisionZoomBadge(zoom: zoom) }
            .overlay(alignment: .bottomLeading) { DiagnosticsReadout(client: client) }
            .overlay(alignment: .top) { LinkLineView(text: shownLinkLine) }
            .clipShape(streamShape)
            .overlay(streamShape.strokeBorder(Color.white.opacity(0.09), lineWidth: 1))
            // The panel itself, inside the padding: the size the host fits the Mac window to.
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }, action: { rect in
                landscapePaneFrame = rect
                panelSize = rect.size
            })
            .tourTarget(.stream)
            .padding(8)

            // The dim comes after the overlay on purpose: with the drawer open a tap on the dim
            // closes the drawer instead of clicking the Mac.


            // The drawer's mirror on the trailing edge, its right side lined up with the Settings
            // button's. No dim: the stream stays as it is, so a change can be watched taking effect.
            // A tap on it closes the panel and never clicks the Mac; the bar above stays live.

        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - The link's line

/// The line over the stream while the link cannot carry the quality (docs/remote-bundle-plan.md §6.7):
/// a capsule at the top centre of the stream panel, 8 pt inside its top edge and at most the panel's
/// width less 32 pt, footnote text on the bar's colour; two lines at most, the text no larger than
/// xxLarge. It never takes a touch meant for the Mac, and comes and goes with a fade (with Reduce
/// Motion too). VoiceOver hears it once a spell (StreamScreen.updateLinkLine) and can read it here.
/// In the iPhone Duo's book pose it is centred on the leading page instead, off the fold
/// (docs/iphone-duo-plan.md).
struct LinkLineView: View {
    let text: String?
    /// The Duo's hinge (iOS 27.1): with the fold, where the line goes.
    @Environment(\.duoEnvironment) private var duoEnvironment
    var body: some View {
        GeometryReader { geo in
            let page = DuoPosture.leadingPage(DuoPosture.read(geo, duoEnvironment).info(in: geo.size))
            line
                .frame(width: page ?? geo.size.width)
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .allowsHitTesting(false)
    }

    private var line: some View {
        ZStack {
            if let text {
                Text(text)
                    .font(.footnote)
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Space.s4)
                    .padding(.vertical, Space.s2)
                    .floatingGlass(in: Capsule(style: .continuous))
                    .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                    .transition(.opacity)
                    .accessibilityAddTraits(.isStaticText)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .frame(maxWidth: .infinity, alignment: .top)
        .allowsHitTesting(false)
        .animation(.easeOut(duration: 0.2), value: text)
    }
}

// MARK: - Keyboard frame observer & Precision zoom badge

/// Publishes the system software keyboard's end frame in screen coordinates and animation duration
/// so the stream pane can lift cleanly above it whenever an input field would be covered.
final class KeyboardFrameObserver: ObservableObject {
    @Published private(set) var frameInScreen: CGRect = .zero
    @Published private(set) var duration: Double = 0.25
    private var tokens: [NSObjectProtocol] = []

    init() {
        let center = NotificationCenter.default
        let handler: (Notification) -> Void = { [weak self] note in
            guard let self else { return }
            let end = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect) ?? .zero
            let dur = (note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0.25
            let isHide = note.name == UIResponder.keyboardWillHideNotification
            let nextFrame = isHide ? .zero : end
            DispatchQueue.main.async {
                self.duration = dur
                if self.frameInScreen != nextFrame { self.frameInScreen = nextFrame }
            }
        }
        for name in [UIResponder.keyboardWillChangeFrameNotification,
                     UIResponder.keyboardDidChangeFrameNotification,
                     UIResponder.keyboardWillHideNotification] {
            tokens.append(center.addObserver(forName: name, object: nil, queue: nil, using: handler))
        }
    }

    deinit {
        tokens.forEach(NotificationCenter.default.removeObserver)
    }
}

/// Subtle non-interactive pill shown only while hold-to-precision-zoom is active.
struct PrecisionZoomBadge: View {
    @ObservedObject var zoom: StreamZoomModel

    var body: some View {
        if zoom.precisionZoomActive {
            HStack(spacing: 8) {
                Image(systemName: "plus.magnifyingglass")
                    .font(.caption2.weight(.bold))
                Text("Precision · release to click")
                    .font(.caption2.weight(.semibold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, Space.s3)
            .padding(.vertical, Space.s2)
            .background(Color.accentColor, in: Capsule(style: .continuous))
            .padding(.top, Space.s2)
            .allowsHitTesting(false)
            .transition(.opacity.combined(with: .scale(scale: 0.92)))
            .animation(.easeOut(duration: 0.16), value: zoom.precisionZoomActive)
        }
    }
}

// MARK: - Picture startup and recovery

/// Non-disruptive recovery indicator: never shows a full-screen "Starting screen sharing…" or reload
/// curtain during normal connects, reloads, reconnects, or source switches (the last rendered frame
/// stays cleanly visible until new frames arrive). Only surfaces a compact floating banner if a
/// genuine, actionable capture error persists (e.g. macOS Screen Recording permission denied or
/// retries completely exhausted).
struct VideoRecoveryShade: View {
    @ObservedObject var client: StreamClient
    let openSettings: () -> Void

    private var actionableIssue: CaptureIssue? {
        guard client.connected, client.lockWhy == nil else { return nil }
        guard let issue = client.captureIssue, issue != .decoding else { return nil }
        return issue
    }

    private func recoveryText(_ issue: CaptureIssue) -> some View {
        HStack(spacing: Space.s3) {
            Image(systemName: "display.trianglebadge.exclamationmark")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(issue.title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Text(issue.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var recoveryButtons: some View {
        HStack(spacing: Space.s2) {
            Button {
                client.retryPicture()
            } label: {
                HStack(spacing: Space.s1) {
                    if client.retryingPicture { ProgressView().controlSize(.small) }
                    Text("Retry")
                }
            }
            .glassButton(prominent: true)
            .disabled(client.retryingPicture)
            .accessibilityIdentifier("retryPicture")
            Button("Settings", action: openSettings)
                .glassButton(prominent: false)
                .accessibilityIdentifier("pictureRecoverySettings")
        }
        .controlSize(.regular)
    }

    var body: some View {
        if let issue = actionableIssue {
            VStack {
                Spacer(minLength: 0)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Space.s3) {
                        recoveryText(issue)
                        Spacer(minLength: Space.s1)
                        recoveryButtons
                    }
                    VStack(alignment: .leading, spacing: Space.s3) {
                        recoveryText(issue)
                        recoveryButtons
                    }
                }
                .padding(.horizontal, Space.s4)
                .padding(.vertical, Space.s3)
                .floatingGlass(in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
                .frame(maxWidth: 520)
                .padding(Space.s4)
            }
            .transition(.opacity)
        }
    }
}

// MARK: - A locked Mac's cover

/// What covers the stream while the Mac shows nothing of itself (`StreamClient.lockShade`, LockedMac,
/// docs/locked-mac-plan.md): an opaque panel with why, then after the unlock "Unlocking…" until its
/// picture's first keyframe. The picture under it was removed at the lock (HEVCDisplayView.blank), and the
/// Mac streams a black placeholder meanwhile. It takes no touch: a paired device's keys and taps still
/// reach a locked screen, where the Mac takes them; off console the Mac drops them. VoiceOver reads it as
/// one element.
struct LockedMacShade: View {
    @ObservedObject var client: StreamClient

    var body: some View {
        ZStack {
            if let shade = client.lockShade {
                Color(.systemGroupedBackground)
                ContentUnavailableView {
                    if shade == .unlocking {
                        Label {
                            Text(LockedMac.title(mac: client.macName, shade: shade))
                        } icon: {
                            ProgressView()
                        }
                    } else {
                        Label(
                            LockedMac.title(mac: client.macName, shade: shade),
                            systemImage: shade == .locked(.otherUser) ? "person.2.fill" : "lock.fill"
                        )
                    }
                } description: {
                    if let detail = LockedMac.detail(shade: shade, paired: client.settings.host?.sessionPaired) {
                        Text(detail)
                    }
                }
                .transition(.opacity)
            }
        }
        .allowsHitTesting(false)
        .animation(.easeOut(duration: 0.2), value: client.lockShade)
    }
}

/// Stage picker shown when connected with nothing streaming (`components/SourcePicker`, `E1`).
struct SourcePickerOverlay: View {
    @ObservedObject var client: StreamClient

    private var macTitle: String { client.macName.isEmpty ? "Your Mac" : client.macName }

    private var openApps: [(bundleID: String, name: String, windows: [WindowInfo])] {
        var order: [String] = []
        var names: [String: String] = [:]
        var grouped: [String: [WindowInfo]] = [:]
        for window in client.windows {
            if grouped[window.bundleID] == nil {
                order.append(window.bundleID)
                names[window.bundleID] = window.appName
            }
            grouped[window.bundleID, default: []].append(window)
        }
        return order.map { ($0, names[$0] ?? $0, grouped[$0] ?? []) }
    }

    var body: some View {
        if client.connected, client.active == .none, client.captureIssue == nil, client.lockWhy == nil {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    VStack(alignment: .leading, spacing: Space.s1) {
                        Text("Pick a window")
                            .font(.title2.weight(.semibold))
                        Text("\(macTitle) is connected. Choose what to show here.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }

                    GlassButton(title: "Desktop", systemImage: "desktopcomputer", prominent: true, fullWidth: true) {
                        client.select(.desktop)
                    }

                    if !openApps.isEmpty {
                        VStack(alignment: .leading, spacing: Space.s2) {
                            Text("Open apps")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.secondary)
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: Space.s2)], spacing: Space.s2) {
                                ForEach(openApps, id: \.bundleID) { app in
                                    Button {
                                        if let first = app.windows.first {
                                            client.select(.window(first.id))
                                        }
                                    } label: {
                                        HStack(spacing: Space.s2) {
                                            AppIcon(image: client.icons[app.bundleID], name: app.name, size: 28, radius: Radius.xs, fontSize: 11)
                                            VStack(alignment: .leading, spacing: 1) {
                                                Text(app.name)
                                                    .font(.subheadline.weight(.medium))
                                                    .foregroundStyle(.primary)
                                                    .lineLimit(1)
                                                if let title = app.windows.first?.title, !title.isEmpty {
                                                    Text(title)
                                                        .font(.caption)
                                                        .foregroundStyle(.secondary)
                                                        .lineLimit(1)
                                                }
                                            }
                                            Spacer(minLength: 0)
                                        }
                                        .padding(Space.s2)
                                        .frame(maxWidth: .infinity, minHeight: ControlSize.hit, alignment: .leading)
                                        .background(Color(.secondarySystemGroupedBackground),
                                                    in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }

                    if !client.apps.isEmpty {
                        let running = Set(client.windows.map(\.bundleID))
                        let closed = client.apps.filter { !running.contains($0.bundleID) }.prefix(8)
                        if !closed.isEmpty {
                            VStack(alignment: .leading, spacing: Space.s2) {
                                Text("Applications")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: Space.s2)], spacing: Space.s2) {
                                    ForEach(Array(closed), id: \.bundleID) { app in
                                        Button {
                                            client.launch(bundleID: app.bundleID)
                                        } label: {
                                            HStack(spacing: Space.s2) {
                                                AppIcon(image: client.icons[app.bundleID], name: app.name, size: 28, radius: Radius.xs, fontSize: 11)
                                                Text(app.name)
                                                    .font(.subheadline)
                                                    .foregroundStyle(.primary)
                                                    .lineLimit(1)
                                                Spacer(minLength: 0)
                                            }
                                            .padding(Space.s2)
                                            .frame(maxWidth: .infinity, minHeight: ControlSize.hit, alignment: .leading)
                                            .background(Color(.secondarySystemGroupedBackground),
                                                        in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(Space.s5)
                .frame(maxWidth: 540, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            .background(Color(.systemGroupedBackground))
            .transition(.opacity)
        }
    }
}

/// Progress indicator shown on the black stage after picking a source until the first frame arrives (`E2`).
struct AwaitingPictureOverlay: View {
    @ObservedObject var client: StreamClient

    var body: some View {
        if client.connected, client.awaitingPicture, client.active != .none,
           client.captureIssue == nil, client.lockWhy == nil {
            VStack(spacing: Space.s3) {
                ProgressView()
                    .tint(.white)
                Text("Starting the picture…")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.8))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }
}

// MARK: - Top bar

/// The landscape top bar's numbers. The inner display gets the Main board's roomy bar; the outer
/// display gets the Laptop board's compact one, which is 8 pt shorter and tighter all round — on a
/// 500 pt tall screen the bar is a sixth of everything there is, so every point it gives back is a
/// point of Mac. Every bar carries the Aa control (the maintainer, 2026-09-22: both orientations); it takes
/// one button's width and unfolds over its neighbours only while touched.
struct BarMetrics {
    let height: CGFloat
    let padding: CGFloat
    let gap: CGFloat
    let buttonWidth: CGFloat
    let buttonHeight: CGFloat
    let buttonSpacing: CGFloat      // between a button's icon and its label
    let thumbWidth: CGFloat
    let thumbHeight: CGFloat
    let thumbRadius: CGFloat
    let thumbSpacing: CGFloat
    let thumbPad: CGFloat
    let thumbFade: Double
    let showsTextSize: Bool
    /// The Settings panel hanging under this bar.
    let settingsWidth: CGFloat

    static let regular = BarMetrics(height: 80, padding: 24, gap: 12,
                                    buttonWidth: 64, buttonHeight: ControlSize.barButton, buttonSpacing: 4,
                                    thumbWidth: 92, thumbHeight: 58, thumbRadius: Radius.xs,
                                    thumbSpacing: 16, thumbPad: 8, thumbFade: 0.86,
                                    showsTextSize: true, settingsWidth: 340)

    static let compact = BarMetrics(height: 72, padding: 16, gap: 12,
                                    buttonWidth: 56, buttonHeight: ControlSize.barButton, buttonSpacing: 4,
                                    thumbWidth: 92, thumbHeight: 58, thumbRadius: Radius.xs,
                                    thumbSpacing: 12, thumbPad: 8, thumbFade: 0.88,
                                    showsTextSize: true, settingsWidth: 340)

    /// Condensed bar metrics used dynamically during software keyboard activation, narrow widths,
    /// or when the user chooses Compact bar sizing in View -> Top bar.
    var condensed: BarMetrics {
        BarMetrics(height: 56, padding: 12, gap: 8,
                   buttonWidth: 52, buttonHeight: 44, buttonSpacing: 2,
                   thumbWidth: 74, thumbHeight: 42, thumbRadius: Radius.xs,
                   thumbSpacing: 12, thumbPad: 8, thumbFade: 0.88,
                   showsTextSize: showsTextSize, settingsWidth: settingsWidth)
    }

    func adapted(mode: TopBarSizeMode, keyboardShown: Bool, narrowWidth: Bool) -> BarMetrics {
        switch mode {
        case .compact: return condensed
        case .regular: return self
        case .automatic: return (keyboardShown || narrowWidth) ? condensed : self
        }
    }
}

/// Atmospheric translucent backdrop for top bars, keeping icons and labels crisp in both light and dark modes.
private struct TopBarBackdrop: View {
    let transparent: Bool

    var body: some View {
        Group {
            if transparent {
                Color.clear.floatingGlass(in: Rectangle())
            } else {
                Color(.systemGroupedBackground)
            }
        }
        .ignoresSafeArea(edges: .top)
    }
}

private struct TopBar: View {
    @ObservedObject var client: StreamClient
    let metrics: BarMetrics
    /// The book pose: the strip's width, so that it ends short of the fold (BarMetrics.clearing);
    /// nil: it takes the room there is, as before.
    var stripWidth: CGFloat? = nil
    @Binding var drawerOpen: Bool
    @Binding var keyboardShown: Bool
    var keyboardActive: Bool? = nil
    var fold: FoldInfo = .known(nil)
    var totalWidth: CGFloat = 0
    @Binding var textScale: Double?
    @Binding var scaleOpen: Bool
    @Binding var windowMenu: UInt32?
    @Binding var latched: KeyModifiers
    @Binding var lockViewportSize: Bool
    let settingsOpen: Bool
    /// Whether the bar holds the Menus button and still a whole thumbnail (`MacMenuButton.fits`).
    let menusFit: Bool
    var narrowWidth = false
    var transparentTopBar = true
    let toggleKeyboard: () -> Void
    /// Opens or closes the Settings panel; the second argument says whether closing puts the
    /// keyboard back (see `StreamScreen.setSettings`).
    let setSettings: (_ open: Bool, _ restoreKeyboard: Bool) -> Void
    /// The Menus pull-down opened and went (see `StreamScreen.menusOpened`).
    let menusOpened: () -> Void
    let menusClosed: () -> Void
    var onInteract: () -> Void = {}

    var forceFullControls = false
    @AppStorage("DuoDeck.focusMode") private var focusMode = true
    private var isKeyboardSelected: Bool { keyboardActive ?? keyboardShown }

    var body: some View {
        Group {
            if focusMode && !forceFullControls {
                if narrowWidth || keyboardShown {
                    scrollableFocusBar
                } else {
                    HStack(spacing: 12) {
                        macTitleBadge
                        if lockViewportSize { lockChip }
                        Spacer(minLength: 8)
                        appsActionButton
                            .frame(width: 68)
                        keyboardActionButton
                            .frame(width: 76)
                        DuoDeckShortcutsMenu(client: client, latched: $latched)
                            .frame(width: 76)
                        viewMenuButton
                            .frame(width: 60)
                        desktopActionButton
                            .frame(width: 68)
                        settingsActionButton
                            .frame(width: 68)
                    }
                    .buttonStyle(.plain)
                    .frame(height: metrics.height)
                    .padding(.horizontal, metrics.padding)
                    .background(TopBarBackdrop(transparent: transparentTopBar))
                }
            } else {
                fullBar
            }
        }
        .environment(\.barOnGlass, transparentTopBar)
    }

    /// Horizontally scrollable controls + standardized Keyboard & command keys strip when the
    /// keyboard is active or width is constrained.
    private var scrollableFocusBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if !narrowWidth && stripWidth == nil {
                    macTitleBadge
                        .padding(.trailing, 4)
                }
                if lockViewportSize { lockChip }
                appsActionButton
                    .frame(minWidth: 54)
                keyboardActionButton
                    .frame(minWidth: 62)
                if keyboardShown {
                    quickCommandStrip
                        .padding(.horizontal, 4)
                }
                DuoDeckShortcutsMenu(client: client, latched: $latched)
                    .frame(minWidth: 64)
                viewMenuButton
                    .frame(minWidth: 52)
                desktopActionButton
                    .frame(minWidth: 58)
                settingsActionButton
                    .frame(minWidth: 58)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 12)
            .frame(minHeight: metrics.height)
        }
        .frame(height: metrics.height)
        .background(TopBarBackdrop(transparent: transparentTopBar))
    }

    private var macTitleBadge: some View {
        Text(client.macName.isEmpty ? "Mac" : client.macName)
            .font(.headline)
            .foregroundStyle(.primary)
            .lineLimit(1)
            .truncationMode(.middle)
    }

    private var lockChip: some View {
        Button {
            onInteract()
            lockViewportSize.toggle()
        } label: {
            Label("Locked", systemImage: "lock.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, Space.s2)
                .padding(.vertical, Space.s1)
                .background(Capsule(style: .continuous).fill(Color.accentColor))
                .frame(minHeight: ControlSize.hit)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Window size locked. Tap to unlock")
    }

    private var appsActionButton: some View {
        Button {
            onInteract()
            setSettings(false, false)
            drawerOpen.toggle()
        } label: {
            StreamControlLabel(title: "Apps", symbol: "square.grid.2x2", selected: drawerOpen)
        }
        .tourTarget(.apps)
    }

    private var desktopActionButton: some View {
        Button {
            onInteract()
            setSettings(false, false)
            client.select(.desktop)
        } label: {
            StreamControlLabel(title: "Desktop", symbol: "desktopcomputer", selected: client.active == .desktop)
        }
    }

    private var quickCommandStrip: some View {
        HStack(spacing: Space.s2) {
            quickCommandCap("esc")
            quickCommandCap("tab")
            quickCommandCap("ctrl")
            quickCommandCap("opt")
            quickCommandCap("cmd")
            quickCommandCap("shift")
        }
    }

    private var keyboardActionButton: some View {
        Button {
            onInteract()
            setSettings(false, false)
            toggleKeyboard()
        } label: {
            StreamControlLabel(title: "Keyboard",
                               symbol: isKeyboardSelected ? "keyboard.chevron.compact.down" : "keyboard",
                               selected: isKeyboardSelected)
        }
        .accessibilityLabel(isKeyboardSelected ? "Hide the keyboard" : "Show the keyboard")
        .tourTarget(.keyboard)
    }

    private var viewMenuButton: some View {
        SessionViewMenu(client: client, textScale: $textScale) {
            StreamControlLabel(title: "View", symbol: "eye")
        }
    }

    private var settingsActionButton: some View {
        Button {
            onInteract()
            setSettings(!settingsOpen, true)
        } label: {
            StreamControlLabel(title: "Settings", symbol: "gearshape", selected: settingsOpen)
        }
        .tourTarget(.settings)
    }

    @ViewBuilder
    private func quickCommandCap(_ label: String) -> some View {
        let modifier: KeyModifiers? = {
            switch label {
            case "ctrl": return .control
            case "opt": return .option
            case "cmd": return .command
            case "shift": return .shift
            default: return nil
            }
        }()
        if let modifier {
            let isOn = Binding(
                get: { latched.contains(modifier) },
                set: { _ in
                    onInteract()
                    latched.formSymmetricDifference(modifier)
                }
            )
            Toggle(isOn: isOn) {
                Text(label)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(isOn.wrappedValue ? .white : .primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .allowsTightening(true)
                    .frame(minWidth: 30, minHeight: 30)
            }
            .toggleStyle(.button)
            .buttonBorderShape(.roundedRectangle(radius: Radius.sm))
            .background(isOn.wrappedValue ? Color.clear : Color(.tertiarySystemFill),
                        in: RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
            .tint(Color.accentColor)
            .accessibilityLabel(isOn.wrappedValue ? "\(label), held. Tap to release." : label)
        } else {
            Button {
                onInteract()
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
                    .frame(minWidth: 30, minHeight: 30)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.roundedRectangle(radius: Radius.sm))
            .tint(.primary)
            .accessibilityLabel(label)
        }
    }

    private var fullBar: some View {
        let btnW: CGFloat = narrowWidth ? 44 : metrics.buttonWidth
        let barGap: CGFloat = narrowWidth ? 4 : metrics.gap
        let barPad: CGFloat = narrowWidth ? 8 : metrics.padding
        let row = HStack(spacing: barGap) {
            button(open: drawerOpen, symbol: "magnifyingglass", label: "Apps",
                   width: btnW,
                   accessibilityLabel: drawerOpen ? "Close the app list" : "Open the app list",
                   action: {
                       onInteract()
                       setSettings(false, false)
                       withAnimation(.easeOut(duration: 0.18)) { drawerOpen.toggle() }
                   })

            WindowStrip(client: client, width: metrics.thumbWidth, height: metrics.thumbHeight,
                        radius: metrics.thumbRadius, spacing: metrics.thumbSpacing,
                        pad: metrics.thumbPad, fade: metrics.thumbFade, menuFor: $windowMenu)
                .opacity(scaleOpen ? 0.2 : 1)      // the ruler is centred on Aa and reaches over the strip's end
                .allowsHitTesting(!scaleOpen)
                .frame(width: stripWidth ?? (keyboardShown ? 220 : nil))
                .tourTarget(.strip, inset: WindowStrip.tourBand(pad: metrics.thumbPad))
            // The book pose: the fold's band, and nothing on it, between the strip and the buttons.
            if stripWidth != nil { Spacer(minLength: 0) }

            // The Mac's menus of the streamed app, next to the thumbnails because they are the picked
            // window's app's. Only while the Mac sent some, and where the bar holds it: with none the
            // strip takes its room back.
            if client.menus.hasMenus, menusFit {
                MacMenuButton(client: client, width: btnW, height: metrics.buttonHeight,
                              spacing: metrics.buttonSpacing, onOpen: menusOpened, onClose: menusClosed)
                    .opacity(scaleOpen ? 0 : 1)    // under the Aa ruler, as the buttons after Aa
                    .allowsHitTesting(!scaleOpen)
                    .transition(.opacity)
            }

            // Text size: the host sizes the Mac window to the panel divided by this scale, so a
            // bigger number means a smaller Mac window and bigger text here. The slider unfolds to
            // the right, over the two buttons after it, which fade while it is open.
            TextScaleControl(scale: $textScale, open: $scaleOpen,
                             width: btnW, height: metrics.buttonHeight,
                             pointsPerStep: metrics.buttonHeight >= 60 ? 44 : 40,
                             offered: client.textScaleOffersOff, available: client.textScaleSelectable)
                .tourTarget(.textSize)

            button(open: isKeyboardSelected, symbol: "keyboard", label: "Keyboard",
                   width: btnW,
                   accessibilityLabel: isKeyboardSelected ? "Hide the keyboard" : "Show the keyboard",
                   action: { onInteract(); setSettings(false, false); toggleKeyboard() })
                .opacity(scaleOpen ? 0 : 1)
                .allowsHitTesting(!scaleOpen)
                .tourTarget(.keyboard)

            if keyboardShown {
                HStack(spacing: Space.s2) {
                    quickCommandCap("esc")
                    quickCommandCap("tab")
                    quickCommandCap("ctrl")
                    quickCommandCap("opt")
                    quickCommandCap("cmd")
                    quickCommandCap("shift")
                }
                .opacity(scaleOpen ? 0 : 1)
                .allowsHitTesting(!scaleOpen)
            }

            SessionViewMenu(client: client, textScale: $textScale) {
                SessionViewBarLabel(width: btnW, height: metrics.buttonHeight,
                                    spacing: metrics.buttonSpacing)
            }
            .opacity(scaleOpen ? 0 : 1)
            .allowsHitTesting(!scaleOpen)

            button(open: client.active == .desktop, symbol: "desktopcomputer", label: "Desktop",
                   width: btnW,
                   accessibilityLabel: "Show the full Mac desktop",
                   action: { onInteract(); client.select(.desktop) })
                .opacity(scaleOpen ? 0 : 1)
                .allowsHitTesting(!scaleOpen)

            // Leave's old slot: Disconnect is the Settings panel's pinned last row now.
            button(open: settingsOpen, symbol: "gearshape", label: "Settings",
                   width: btnW,
                   accessibilityLabel: settingsOpen ? "Close settings" : "Settings for \(client.macName.isEmpty ? "the Mac" : client.macName)",
                   action: { onInteract(); setSettings(!settingsOpen, true) })
                .opacity(scaleOpen ? 0 : 1)
                .allowsHitTesting(!scaleOpen)
                .tourTarget(.settings)
        }
        return GlassGroup(spacing: barGap) {
            if keyboardShown {
                ScrollView(.horizontal, showsIndicators: false) {
                    row
                        .padding(.horizontal, barPad)
                }
            } else {
                row
                    .padding(.horizontal, barPad)
            }
        }
        .animation(.easeOut(duration: 0.16), value: scaleOpen)
        .animation(.easeOut(duration: 0.18), value: client.menus.hasMenus)
        .frame(height: metrics.height)
        // Atmospheric translucent or opaque bar surface extends under the top safe area.
        .background(TopBarBackdrop(transparent: transparentTopBar))
    }

    private func button(open: Bool, symbol: String, label: String, width: CGFloat? = nil, accessibilityLabel: String,
                        action: @escaping () -> Void) -> some View {
        BarButton(open: open, width: width ?? metrics.buttonWidth, height: metrics.buttonHeight,
                  accessibilityLabel: accessibilityLabel, action: action) {
            VStack(spacing: metrics.buttonSpacing) {
                Image(systemName: symbol)
                    .font(.system(size: 22))
                Text(label)
                    .font(.system(size: 11, weight: .medium))
            }
        }
    }
}

// MARK: - Spotlight

/// Spotlight on the Mac: exactly ⌘Space, down then up. Whatever modifiers are latched never join
/// it — the button means Spotlight, not "space with whatever happens to be held".
enum Spotlight {
    /// The sparkle magnifier where the system has it. The Apps button already uses the plain
    /// magnifier, so the fallback must still look different from it.
    static let symbol: String = UIImage(systemName: "sparkle.magnifyingglass") != nil
        ? "sparkle.magnifyingglass" : "magnifyingglass.circle"

    static func press(send: (InputEvent) -> Void) {
        KeyChord.spotlight.forEach(send)
    }
}

/// A bar button: 66×66 in the roomy top bar, 64×58 in the compact one and the portrait window bar,
/// 56×50 with a 14 pt radius in the outer display's portrait bar, and 50 pt tall with its share of
/// the row's width in a phone's row 1.
/// Unified bar button (`N2`): native `.bordered` / `.borderedProminent` (or `.glass` / `.glassProminent`
/// inside `GlassGroup` when floating over the picture), vertical icon + caption.
struct BarButton<Content: View>: View {
    let open: Bool
    let width: CGFloat
    let height: CGFloat
    let radius: CGFloat
    let accessibilityLabel: String
    let action: () -> Void
    let content: () -> Content
    @Environment(\.barOnGlass) private var onGlass

    init(open: Bool, width: CGFloat = 64, height: CGFloat = ControlSize.barButton, radius: CGFloat = Radius.md,
         accessibilityLabel: String,
         action: @escaping () -> Void, @ViewBuilder content: @escaping () -> Content) {
        self.open = open
        self.width = width
        self.height = height
        self.radius = radius
        self.accessibilityLabel = accessibilityLabel
        self.action = action
        self.content = content
    }

    var body: some View {
        Group {
            if onGlass {
                Button(action: action) {
                    content().frame(width: max(0, width - 12), height: max(0, height - 10))
                }
                .glassButton(prominent: open)
                .buttonBorderShape(.roundedRectangle(radius: radius))
            } else if open {
                Button(action: action) {
                    content().frame(width: max(0, width - 12), height: max(0, height - 10))
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.roundedRectangle(radius: radius))
                .tint(Color.accentColor)
            } else {
                Button(action: action) {
                    content().frame(width: max(0, width - 12), height: max(0, height - 10))
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.roundedRectangle(radius: radius))
            }
        }
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(open ? .isSelected : [])
    }
}

// MARK: - Text size control

/// The Aa control: a bar button that opens into a ruler while the finger is down, the way the
/// camera's zoom button opens into its dial and the Dynamic Island timer scrubs. The thumb stays
/// put at the button's centre and the ruler slides under it: six detents, Off and then 0.5× to 1.5×
/// in 0.25 steps, a tick of haptic at each. The bar fades the buttons next to it while `open` and
/// brings them back on release, when the chosen value is applied once (every change restarts the
/// stream, so nothing is sent mid-drag). A nil scale means the Mac window is not fitted: the leftmost
/// detent, Off, one step below 0.5× (`TextScale`; issue #179). Off is not offered while the virtual
/// display is on, where a nil scale is 1× (`offered`). Only a window is sized by it: while anything
/// else streams it is dimmed, its ruler never opens and VoiceOver hears why (`available`,
/// `TextScale.selectable`; the maintainer, 2026-10-29).
struct TextScaleControl: View {
    @Binding var scale: Double?
    @Binding var open: Bool
    var width: CGFloat = 66
    var height: CGFloat = 66
    var radius: CGFloat = 16
    /// Finger travel (and ruler spacing) per detent; smaller in the tighter bars so the ruler,
    /// centred on the button, stays inside the screen.
    var pointsPerStep: CGFloat = 44
    /// A fixed height for "Aa", and the space under it, so its value lines up with the labels of
    /// bar buttons whose symbols sit in a box of that height (a phone's row 1); nil: as tall as the
    /// text, 2 pt over the value (every bar that has always had it).
    var iconBox: CGFloat? = nil
    var iconSpacing: CGFloat = 2
    /// Whether the ruler has an Off detent (`TextScale.detents`, `TextScale.offersOff`).
    var offered = true
    /// Whether Aa can be used now (`TextScale.selectable`: only while a window streams). Otherwise
    /// dimmed, no ruler, a VoiceOver swipe changes nothing, and VoiceOver hears
    /// `TextScale.unavailableHint`; its value stays, for the next window.
    var available = true

    var steps: [Double] { TextScale.detents(offered: offered) }
    /// Padding either side of the visible ruler; two detents show each side of the thumb.
    static let sliderInset: CGFloat = 30
    /// The ruler's frame shows two detents either side of the thumb, whatever the detents: Off's
    /// sixth slides in as the finger nears it. So every bar's ruler keeps the width it had with five,
    /// and a phone's row 1 the room it was laid out for (PhonePortraitLayout's `rulerSpans`).
    static let detentsEachSide = 2
    var sliderWidth: CGFloat { pointsPerStep * CGFloat(2 * Self.detentsEachSide) + Self.sliderInset * 2 }

    @State private var live: Double = 1.0
    @State private var startValue: Double = 1.0
    /// Where the ruler has the scale now.
    private var position: Double { TextScale.position(of: scale, offered: offered) }
    @State private var startX: CGFloat = 0

    var body: some View {
        VStack(spacing: iconBox == nil ? 2 : iconSpacing) {
            if let iconBox {
                Text("Aa")
                    .font(.system(size: height >= 60 ? 19 : 17, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(height: iconBox)
            } else {
                Text("Aa")
                    .font(.system(size: height >= 60 ? 19 : 17, weight: .semibold))
                    .foregroundStyle(.primary)
            }
            Text(TextScale.title(at: position))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .frame(width: width, height: height)
        .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
        .opacity(open ? 0 : 1)
        .overlay {
            // Centred on the button: the thumb is where the finger came down.
            slider
                .opacity(open ? 1 : 0)
                .scaleEffect(open ? 1 : 0.6)
                .allowsHitTesting(false)
        }
        .zIndex(open ? 1 : 0)
        // A ruler asked open while Aa cannot be used (the harness's `-DuoDeckScaleOpen` over the Desktop)
        // folds at once; one open when the window stops streaming (closed on the Mac, the Desktop
        // picked from another device) folds without applying (`onChange(of: available)`, and `onEnded`
        // applies nothing while Aa cannot be used).
        .onChange(of: open, initial: true) { _, isOpen in
            guard isOpen else { return }
            if available { live = position } else { open = false }
        }
        .onChange(of: available) { _, now in if !now, open { withAnimation(.easeOut(duration: 0.2)) { open = false } } }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged { g in
                    if !open {
                        startValue = position
                        live = startValue
                        startX = g.location.x
                        withAnimation(.spring(duration: 0.22, bounce: 0.15)) { open = true }
                    }
                    // The ruler follows the finger: dragging right raises the value, and the ticks
                    // slide left under the fixed thumb.
                    let dx = g.location.x - startX
                    let snapped = TextScale.snap(startValue + Double(dx / pointsPerStep) * 0.25, offered: offered)
                    if snapped != live {
                        UISelectionFeedbackGenerator().selectionChanged()
                        withAnimation(.easeOut(duration: 0.1)) { live = snapped }
                    }
                }
                .onEnded { _ in
                    // A plain tap on an untouched control changes nothing, and nor does a drag the
                    // stream left a window during.
                    if available, position != live { scale = TextScale.scale(at: live) }
                    withAnimation(.easeOut(duration: 0.2)) { open = false }
                },
            including: available ? .all : .none      // dimmed: a touch opens nothing
        )
        .onDisappear { open = false }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Text size")
        .accessibilityValue(TextScale.spoken(at: position))
        .accessibilityHint(available ? "" : TextScale.unavailableHint)
        // Always adjustable, so Aa stays one view and one accessibility element when a window starts or
        // stops streaming: VoiceOver keeps its place on it, and the ruler's fold above runs. Dimmed, it
        // is what a disabled slider is ("dimmed, adjustable"): a swipe changes nothing. (Adding the
        // action only while Aa can be used made a new view and element at every change: the review of
        // #181.)
        .accessibilityAdjustableAction { direction in
            guard available else { return }
            switch direction {
            case .increment: scale = TextScale.scale(at: TextScale.step(from: position, up: true, offered: offered))
            case .decrement: scale = TextScale.scale(at: TextScale.step(from: position, up: false, offered: offered))
            @unknown default: break
            }
        }
        .disabled(!available)     // VoiceOver: "dimmed"
    }

    /// The ruler: a track with a tick and a label at each detent that slides so the live value sits
    /// under the fixed thumb; the ends fade out where they run past the frame (two detents each side).
    private var slider: some View {
        let w = sliderWidth
        let step = pointsPerStep
        let midX = w / 2
        let midY = height / 2 + 4
        func x(_ value: Double) -> CGFloat { midX + CGFloat((value - live) / 0.25) * step }
        let steps = self.steps
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Color(.secondarySystemGroupedBackground))
            ZStack(alignment: .topLeading) {
                Capsule().fill(Color.secondary.opacity(0.3))
                    .frame(width: step * CGFloat(steps.count - 1), height: 4)
                    .offset(x: x(steps[0]), y: midY - 2)
                Capsule().fill(Color.accentColor)
                    .frame(width: max(0, midX - x(steps[0])), height: 4)
                    .offset(x: x(steps[0]), y: midY - 2)
                ForEach(steps, id: \.self) { value in
                    Rectangle().fill(Color.secondary.opacity(0.55))
                        .frame(width: 2, height: 9)
                        .offset(x: x(value) - 1, y: midY - 4.5)
                    Text(value == TextScale.off ? "Off" : TextScale.number(value))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(value == live ? .primary : .secondary)
                        .frame(width: step, alignment: .center)
                        .offset(x: x(value) - step / 2, y: midY + 9)
                }
            }
            .frame(width: w, height: height, alignment: .topLeading)   // the mask below is sized to this
            .mask(
                LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.12),
                                       .init(color: .black, location: 0.88), .init(color: .clear, location: 1)],
                               startPoint: .leading, endPoint: .trailing)
            )
            Circle().fill(Color.white)
                .frame(width: 22, height: 22)
                .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                .offset(x: midX - 11, y: midY - 11)
            Text(TextScale.title(at: live))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 60, alignment: .center)
                .offset(x: midX - 30, y: max(midY - 34, -1))
        }
        .frame(width: w, height: height, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }

    /// 0.5, 0.75, 1, 1.25, 1.5: trailing zeros dropped, and "1" rather than "1.0".
    static func label(_ scale: Double) -> String { TextScale.number(scale) }
}

// MARK: - Window thumbnails

/// The live window thumbnails. Defaults are the roomy top bar's numbers; the compact bars are
/// tighter (92×58 gap 14 fade 88%, and 80×50 radius 8 gap 12 with a 22 pt badge on the outer
/// display), so every size travels as a parameter and the thumbnail, its badge and its active halo
/// stay one view in every posture.
struct WindowStrip: View {
    @ObservedObject var client: StreamClient
    var width: CGFloat = 104
    var height: CGFloat = 66
    var radius: CGFloat = 10
    var spacing: CGFloat = 16
    /// Room above and below for the badge (6 pt out) and the active halo (5 pt out), which the
    /// ScrollView would otherwise clip. It is also what makes the strip as tall as its bar.
    var pad: CGFloat = 10
    var fade: Double = 0.86
    var badge: CGFloat = 24
    /// Which thumbnail has its traffic-light submenu open. Owned by the screen root, which draws
    /// the submenu outside this clipped strip.
    @Binding var menuFor: UInt32?

    /// Press and hold a thumbnail for the hold (ThumbnailHold: 0.5 s unless changed in Settings ›
    /// This iPad or iPhone, 0.2 to 3 s; issue #113, it was a fixed 1.5 s): it starts to wiggle and its traffic
    /// lights (close, minimize, full screen) appear in a submenu beside it, the way a held Home Screen
    /// icon offers its menu. Keep holding and move: the submenu goes, the thumbnail lifts and drags
    /// into a new slot. The arrangement is the device's own, persisted per Mac. A tap selects.
    ///
    /// `DuoDeck.thumbnailHold`, read for its changes (the panel's stepper writes it, and this redraws the
    /// strip, whose thumbnails take the new length at once); the length itself through
    /// `ThumbnailHold.seconds(stored:)`, since `-DuoDeck.thumbnailHold 0.3` is a string in UserDefaults.
    @AppStorage(ThumbnailHold.key) private var storedHold = ThumbnailHold.standard
    private var hold: TimeInterval {
        _ = storedHold
        return ThumbnailHold.seconds(stored: UserDefaults.standard.object(forKey: ThumbnailHold.key))
    }
    #if DEBUG
    /// The last length the console was told ("thumbnails: hold 0.5 s"), so a strip that comes and goes
    /// (a rotation, another bar) says it only when it changes.
    @MainActor private static var loggedHold: TimeInterval?
    @MainActor private static func logHold(_ hold: TimeInterval) {
        guard loggedHold != hold else { return }
        loggedHold = hold
        print(ThumbnailHold.consoleLine(hold))
    }
    #endif
    /// What the tour lights of the strip: its thumbnails' band (the strip is as tall as its bar),
    /// with the active halo's 5 pt above and the app badge's 6 pt below.
    static func tourBand(pad: CGFloat) -> EdgeInsets {
        EdgeInsets(top: max(0, pad - 5), leading: 0, bottom: max(0, pad - 6), trailing: 0)
    }
    @State private var lifted: UInt32? = nil
    @State private var liftOffset: CGFloat = 0
    @State private var liftStartIndex = 0

    var body: some View {
        let windows = client.orderedWindows
        let slot = width + spacing
        let hold = self.hold    // read here, in the body, so a change of the setting redraws the strip
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: spacing) {
                ForEach(Array(windows.enumerated()), id: \.element.id) { index, window in
                    WindowThumbnail(window: window,
                                    image: client.thumbnails[window.id],
                                    icon: client.icons[window.bundleID],
                                    isActive: client.active == .window(window.id),
                                    width: width, height: height, radius: radius, badge: badge,
                                    menuOpen: menuFor == window.id,
                                    lifted: lifted == window.id,
                                    onSelect: { client.select(.window(window.id)) },
                                    onCommand: { client.command($0, window: window.id) },
                                    onMove: { step in
                                        client.moveWindow(window.id, to: index + step)
                                        client.persistWindowOrder()
                                    })
                        .overlay {
                            HoldDragOverlay(minimumHold: hold,
                                            onTap: { if menuFor != nil { closeMenu() } else { client.select(.window(window.id)) } },
                                            onHold: { openMenu(for: window.id) },
                                            onMove: { t in holdMoved(window: window, index: index, count: windows.count, slot: slot, translation: t) },
                                            onEnd: { holdEnded(window: window) })
                        }
                        .offset(x: lifted == window.id ? liftOffset : 0)
                        .zIndex(lifted == window.id ? 1 : 0)
                        // The lifted thumbnail follows the finger: its slot change must not animate,
                        // or the layout springs one way while the compensating offset jumps the other.
                        .transaction { if lifted == window.id { $0.animation = nil } }
                }
            }
            .padding(.vertical, pad)
            .padding(.horizontal, 8)
        }
        .coordinateSpace(name: "strip")
        .scrollDisabled(lifted != nil)
        .frame(maxWidth: .infinity)
        .mask(LinearGradient(stops: [.init(color: .black, location: 0),
                                     .init(color: .black, location: fade),
                                     .init(color: .clear, location: 1)],
                             startPoint: .leading, endPoint: .trailing))
        .onChange(of: client.windows) { _, now in
            // A window that closed or minimized takes its menu, and any drag, with it.
            if let id = menuFor, !now.contains(where: { $0.id == id }) { closeMenu() }
            if let id = lifted, !now.contains(where: { $0.id == id }) {
                lifted = nil; liftOffset = 0
                client.persistWindowOrder()
            }
        }
        .onDisappear { lifted = nil; liftOffset = 0 }
        #if DEBUG
        // Harness: `-DuoDeckWindowMenu 1` opens the first window's submenu at launch.
        .onAppear {
            Self.logHold(hold)
            if UserDefaults.standard.bool(forKey: "DuoDeckWindowMenu"), let first = client.orderedWindows.first { menuFor = first.id }
        }
        .onChange(of: hold) { _, now in Self.logHold(now) }
        #endif
    }

    /// The finger moved while the hold is still down. More than 8 pt lifts the thumbnail and
    /// drags it; the drag reorders live: crossing the middle of a neighbour swaps slots, and the
    /// lifted thumbnail's offset is corrected by the slots it has moved so it stays under the finger.
    private func holdMoved(window: WindowInfo, index: Int, count: Int, slot: CGFloat, translation t: CGSize) {
        if lifted == nil {
            guard abs(t.width) > 8 || abs(t.height) > 8 else { return }
            closeMenu()
            lifted = window.id
            liftStartIndex = index
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        }
        guard lifted == window.id else { return }
        let shift = Int((t.width / slot).rounded())
        let target = max(0, min(count - 1, liftStartIndex + shift))
        if let current = client.orderedWindows.firstIndex(where: { $0.id == window.id }), current != target {
            UISelectionFeedbackGenerator().selectionChanged()
            withAnimation(.spring(duration: 0.3, bounce: 0.15)) { client.moveWindow(window.id, to: target) }
        }
        liftOffset = t.width - CGFloat(target - liftStartIndex) * slot
    }

    /// The finger lifted after a hold: drop the thumbnail (the submenu, if open, stays).
    private func holdEnded(window: WindowInfo) {
        guard lifted == window.id else { return }
        withAnimation(.spring(duration: 0.3, bounce: 0.2)) { lifted = nil; liftOffset = 0 }
        client.persistWindowOrder()
    }

    private func openMenu(for id: UInt32) {
        guard menuFor != id else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        menuFor = id
    }

    private func closeMenu() { menuFor = nil }
}

/// A thumbnail's touch handling, in UIKit: a tap selects; a hold of `minimumHold` opens the
/// submenu and keeps tracking the finger, so moving it afterwards drags. UIKit rather than SwiftUI
/// gestures because a SwiftUI long press sequenced with a drag swallowed plain taps inside the
/// ScrollView (2026-09-23), and UIKit's long press is exactly the Home Screen mechanic: by the time
/// it recognizes, the scroll view's pan has already given up, so the drag is ours.
struct HoldDragOverlay: UIViewRepresentable {
    /// The hold's length (ThumbnailHold): a change reaches the long press already made, so the
    /// thumbnails on screen wait the new length from their next press.
    var minimumHold: TimeInterval
    var onTap: () -> Void
    var onHold: () -> Void
    /// Translation since the hold began, in window coordinates (stable while the view moves).
    var onMove: (CGSize) -> Void
    var onEnd: () -> Void

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped))
        let hold = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.held(_:)))
        hold.minimumPressDuration = minimumHold
        hold.allowableMovement = 12        // more than this before the hold fires is a scroll, not a hold
        view.addGestureRecognizer(tap)
        view.addGestureRecognizer(hold)
        context.coordinator.hold = hold
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        context.coordinator.parent = self
        // Settings › This iPad (or iPhone) changed the hold: this thumbnail's next press waits the new length.
        if let hold = context.coordinator.hold, hold.minimumPressDuration != minimumHold { hold.minimumPressDuration = minimumHold }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject {
        var parent: HoldDragOverlay
        /// The thumbnail's long press, for `updateUIView` to give it a new length.
        weak var hold: UILongPressGestureRecognizer?
        private var start = CGPoint.zero
        init(_ parent: HoldDragOverlay) { self.parent = parent }

        @objc func tapped() { parent.onTap() }

        @objc func held(_ g: UILongPressGestureRecognizer) {
            let p = g.location(in: g.view?.window)
            switch g.state {
            case .began: start = p; parent.onHold()
            case .changed: parent.onMove(CGSize(width: p.x - start.x, height: p.y - start.y))
            case .ended, .cancelled, .failed: parent.onEnd()
            default: break
            }
        }
    }
}

/// The frame of the thumbnail whose submenu is open, reported up to the screen root.
/// The Mac's windows wrapped in rows, for the open Duo's stage page, where the strip sits under the
/// picture instead of in the bar (components/WindowStrip). Tap streams a window; touch and hold opens
/// its lights; VoiceOver's actions are the strip's. Reordering by drag stays the strip's.
struct WindowWrap: View {
    @ObservedObject var client: StreamClient
    @Binding var menuFor: UInt32?
    var width: CGFloat = 92
    var height: CGFloat = 58

    @AppStorage(ThumbnailHold.key) private var storedHold = ThumbnailHold.standard

    var body: some View {
        _ = storedHold
        let hold = ThumbnailHold.seconds(stored: UserDefaults.standard.object(forKey: ThumbnailHold.key))
        let windows = client.orderedWindows
        return ScrollView(.vertical, showsIndicators: false) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: width, maximum: width), spacing: Space.s4, alignment: .leading)],
                      alignment: .leading, spacing: Space.s4) {
                ForEach(Array(windows.enumerated()), id: \.element.id) { index, window in
                    WindowThumbnail(window: window,
                                    image: client.thumbnails[window.id],
                                    icon: client.icons[window.bundleID],
                                    isActive: client.active == .window(window.id),
                                    width: width, height: height, radius: Radius.xs, badge: 24,
                                    menuOpen: menuFor == window.id,
                                    lifted: false,
                                    onSelect: { client.select(.window(window.id)) },
                                    onCommand: { client.command($0, window: window.id) },
                                    onMove: { step in
                                        client.moveWindow(window.id, to: index + step)
                                        client.persistWindowOrder()
                                    })
                        .overlay {
                            HoldDragOverlay(minimumHold: hold,
                                            onTap: { if menuFor != nil { menuFor = nil } else { client.select(.window(window.id)) } },
                                            onHold: {
                                                guard menuFor != window.id else { return }
                                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                                menuFor = window.id
                                            },
                                            onMove: { _ in },
                                            onEnd: {})
                        }
                }
            }
            .padding(Space.s2)
        }
        .onChange(of: client.windows) { _, now in
            if let id = menuFor, !now.contains(where: { $0.id == id }) { menuFor = nil }
        }
    }
}

struct WindowMenuAnchorKey: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        if let next = nextValue() { value = next }
    }
}

/// macOS's three lights in a floating submenu beside the held thumbnail: below it when the bar
/// is at the top of the screen, above it when the bar is at the bottom (portrait's halves), and
/// always below it on a phone upright, where the strip sits under row 1 and the key row below has
/// room on every phone (above, it would cover row 1 on the shortest). A tap anywhere else
/// dismisses it. Drawn by the screen root, over everything.
struct WindowLightsMenu: View {
    let anchor: Anchor<CGRect>
    let window: WindowInfo
    let command: (WindowCommand.Action) -> Void
    let dismiss: () -> Void
    /// Whether a screen of this size always puts the lights below the thumbnail (the phone's
    /// arrangement); otherwise they go on the side of the screen's middle away from it.
    var alwaysBelow: (CGSize) -> Bool = { _ in false }

    private static let size = CGSize(width: 214, height: 62)
    /// The Duo's hinge (iOS 27.1): the lights keep off its fold.
    @Environment(\.duoEnvironment) private var duoEnvironment

    var body: some View {
        GeometryReader { proxy in
            let frame = proxy[anchor]
            let w = Self.size.width, h = Self.size.height
            // Off the Duo's fold (iOS 27.1): onto a page beside it, below the thumbnail when above it
            // would sit on it; elsewhere as before.
            let at = DuoPosture.lightsMenu(x: min(max(frame.midX, w / 2 + 8), proxy.size.width - w / 2 - 8),
                                           below: alwaysBelow(proxy.size) || frame.midY < proxy.size.height / 2,
                                           thumbnail: frame, size: Self.size, gap: 8, screenWidth: proxy.size.width,
                                           fold: DuoPosture.read(proxy, duoEnvironment).info(in: proxy.size))
            let below = at.below, x = at.x, y = at.y
            ZStack {
                Color.clear.contentShape(Rectangle()).onTapGesture(perform: dismiss)
                HStack(spacing: Space.s2) {
                    light(.close, Color(red: 1.0, green: 0.373, blue: 0.341), "xmark", "Close")
                    light(.minimize, Color(red: 0.996, green: 0.737, blue: 0.18), "minus", "Minimize")
                    light(.fullScreen, Color(red: 0.157, green: 0.784, blue: 0.251), "arrow.up.left.and.arrow.down.right", "Full Screen")
                }
                .padding(.horizontal, Space.s2)
                .frame(width: w, height: h)
                .floatingGlass(in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
                .position(x: x, y: y)
                .transition(.scale(scale: 0.8, anchor: below ? .top : .bottom).combined(with: .opacity))
            }
            .accessibilityLabel("\(window.appName) window actions")
        }
    }

    private func light(_ action: WindowCommand.Action, _ color: Color, _ symbol: String, _ label: String) -> some View {
        Button { command(action) } label: {
            VStack(spacing: Space.s1) {
                ZStack {
                    Circle().fill(color).frame(width: 24, height: 24)
                    Image(systemName: symbol)
                        .font(.system(size: 10, weight: .heavy))
                        .foregroundStyle(.black.opacity(0.65))
                }
                Text(label)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .frame(width: 60)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(label) window")
    }
}

private struct WindowThumbnail: View {
    let window: WindowInfo
    let image: UIImage?
    let icon: UIImage?
    let isActive: Bool
    let width: CGFloat
    let height: CGFloat
    let radius: CGFloat
    let badge: CGFloat
    let menuOpen: Bool
    let lifted: Bool
    /// VoiceOver's routes to what the finger does with a tap, the hold submenu and the drag.
    let onSelect: () -> Void
    let onCommand: (WindowCommand.Action) -> Void
    let onMove: (Int) -> Void

    var body: some View {
        // Two stages: one long chain of modifiers here is more than the type checker will take.
        card
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(window.appName) window: \(window.title)" + (isActive ? ", showing now" : ""))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default) { onSelect() }
            .accessibilityAction(named: "Close window") { onCommand(.close) }
            .accessibilityAction(named: "Minimize window") { onCommand(.minimize) }
            .accessibilityAction(named: "Full screen") { onCommand(.fullScreen) }
            .accessibilityAction(named: "Move left") { onMove(-1) }
            .accessibilityAction(named: "Move right") { onMove(1) }
    }

    /// The thumbnail with its badge, halo, wiggle and lift.
    private var card: some View {
        // A 2 pt halo with a 2 pt gap around the thumbnail.
        let halo = RoundedRectangle(cornerRadius: radius + 4, style: .continuous)
            .strokeBorder(Color.accentColor, lineWidth: 2)
            .padding(-4)
        return preview
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(lifted ? Color.accentColor : Color(.separator), lineWidth: lifted ? 2 : 1))
            // The active halo sits under the app badge: the badge's bar-coloured ring then reads as
            // cutting through the halo, instead of the halo slicing across the icon. It follows the
            // thumbnail's own radius so both sizes keep the same 3 pt gap.
            .overlay { if isActive { halo } }
            // The badge barely scales with the thumbnail; it is the app's identity, not chrome,
            // so it only shrinks once, to 22 pt, on the outer display's smallest bar.
            .overlay(alignment: .bottomLeading) { appBadge.offset(x: -6, y: 6) }
            // Held: the Home Screen wiggle, until the submenu is dismissed. Lifted: bigger, with a shadow.
            .rotationEffect(.degrees(menuOpen ? 1.8 : 0))
            .offset(y: menuOpen ? -1 : 0)
            .animation(menuOpen ? .easeInOut(duration: 0.13).repeatForever(autoreverses: true) : .easeOut(duration: 0.15),
                       value: menuOpen)
            .scaleEffect(lifted ? 1.08 : (menuOpen ? 1.04 : 1))
            .shadow(color: .black.opacity(lifted ? 0.45 : 0), radius: 10, y: 4)
            .anchorPreference(key: WindowMenuAnchorKey.self, value: .bounds) { menuOpen ? $0 : nil }
    }

    @ViewBuilder private var preview: some View {
        if let image {
            Image(uiImage: image)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: width, height: height)
                .clipped()
        } else {
            ZStack {
                Color(.secondarySystemGroupedBackground)
                VStack(spacing: 0) {
                    Color(.tertiarySystemFill).frame(height: 9)
                    Spacer(minLength: 0)
                    AppIcon(image: icon, name: window.appName, size: max(18, height * 0.34),
                            radius: 5, fontSize: 10)
                        .opacity(0.45)
                    Spacer(minLength: 0)
                }
            }
            .frame(width: width, height: height)
        }
    }

    /// The app icon with a translucent frosted cutout border so it blends naturally on both
    /// atmospheric transparent bars and standard bars without opaque rectangular artifacts.
    private var appBadge: some View {
        let corner = (badge * 0.29).rounded()      // 7 at 24 pt, 6 at 22
        return AppIcon(image: icon, name: window.appName, size: badge, radius: corner,
                       fontSize: (badge * 0.42).rounded())
            .padding(2)
            .background(Color(.systemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: corner + 2, style: .continuous))
    }
}

/// An app icon, or its first two letters while the host has not sent one.
struct AppIcon: View {
    let image: UIImage?
    let name: String
    let size: CGFloat
    let radius: CGFloat
    let fontSize: CGFloat

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                Color(.systemGray).overlay(
                    Text(String(name.prefix(2)))
                        .font(.system(size: fontSize, weight: .semibold))
                        .foregroundStyle(.white))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

// MARK: - App drawer

private struct OpenApp: Identifiable {
    let bundleID: String
    let name: String
    let windows: [WindowInfo]
    var id: String { bundleID }
}

struct AppDrawer: View {
    @ObservedObject var client: StreamClient
    @Binding var drawerOpen: Bool
    @State private var search = ""
    @State private var searchFocused = false

    var body: some View {
        NavigationStack {
            List {
                if let why = client.lockWhy {
                    Section {
                        Label(LockedMac.line(mac: client.macName, why: why),
                              systemImage: why == .otherUser ? "person.2" : "lock")
                            .font(.body)
                    }
                } else {
                    Section {
                        Button {
                            client.select(.desktop)
                            drawerOpen = false
                        } label: {
                            Label("Desktop", systemImage: "desktopcomputer")
                                .frame(minHeight: 44)
                        }
                    }
                    if !openApps.isEmpty {
                        Section("Open apps") {
                            ForEach(openApps) { app in
                                if app.windows.count > 1 {
                                    NavigationLink {
                                        windowList(app)
                                    } label: {
                                        appLabel(name: app.name, bundleID: app.bundleID,
                                                 detail: "\(app.windows.count) windows")
                                    }
                                } else {
                                    Button { show(app) } label: {
                                        appLabel(name: app.name, bundleID: app.bundleID,
                                                 detail: app.bundleID == activeBundleID ? "Showing now" : nil)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    if !closedApps.isEmpty {
                        Section("All apps") {
                            ForEach(closedApps) { app in
                                Button { client.launch(bundleID: app.bundleID) } label: {
                                    appLabel(name: app.name, bundleID: app.bundleID, detail: nil)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    if openApps.isEmpty && closedApps.isEmpty {
                        ContentUnavailableView {
                            Label(search.isEmpty ? "No apps available" : "No matching apps",
                                  systemImage: "magnifyingglass")
                        } description: {
                            Text(search.isEmpty ? "Apps will appear here when your Mac sends its app list." : "Try another app name.")
                        }
                        .listRowBackground(Color.clear)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .searchable(text: $search, isPresented: $searchFocused,
                        placement: .navigationBarDrawer(displayMode: .always), prompt: "Search apps")
            .navigationTitle("Apps")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { drawerOpen = false }
                }
            }
            #if DEBUG
            .onAppear(perform: searchFromLaunchArguments)
            #endif
        }
    }

    private func appLabel(name: String, bundleID: String, detail: String?) -> some View {
        HStack(spacing: 12) {
            AppIcon(image: client.icons[bundleID], name: name, size: 32, radius: 7, fontSize: 12)
            VStack(alignment: .leading, spacing: 4) {
                Text(name).font(.body).foregroundStyle(.primary)
                if let detail {
                    Text(detail).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private func windowList(_ app: OpenApp) -> some View {
        List {
            ForEach(app.windows, id: \.id) { window in
                Button {
                    client.select(.window(window.id))
                    drawerOpen = false
                } label: {
                    HStack(spacing: 12) {
                        Text(window.title.isEmpty ? app.name : window.title)
                            .foregroundStyle(.primary)
                        Spacer(minLength: 8)
                        if client.active == .window(window.id) {
                            Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                        }
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .navigationTitle(app.name)
        .navigationBarTitleDisplayMode(.inline)
    }

    #if DEBUG
    /// `-DuoDeckDrawerSearch <text>` (ContentView's contract): the drawer, once open, searches for that
    /// text with the keyboard up for its field, as a tap and typing would, so a photo shows what the
    /// keyboard leaves in view of the results.
    private func searchFromLaunchArguments() {
        guard let query = UserDefaults.standard.string(forKey: "DuoDeckDrawerSearch") else { return }
        search = query
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            searchFocused = true
            print("harness: the drawer's search field has the keyboard, searching for \"\(query)\"")
        }
    }
    #endif

    private func header(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 12)
            .padding(.horizontal, 12)
            .padding(.bottom, 2)
    }

    // MARK: Contents

    /// Running apps, grouped from the window list and kept in its front-to-back order.
    private var openApps: [OpenApp] {
        var order: [String] = []
        var names: [String: String] = [:]
        var grouped: [String: [WindowInfo]] = [:]
        for window in client.windows {
            if grouped[window.bundleID] == nil {
                order.append(window.bundleID)
                names[window.bundleID] = window.appName
            }
            grouped[window.bundleID, default: []].append(window)
        }
        return order.map { OpenApp(bundleID: $0, name: names[$0] ?? $0, windows: grouped[$0] ?? []) }
            .filter { matches($0.name) }
    }

    private var closedApps: [AppInfo] {
        let running = Set(client.windows.map(\.bundleID))
        return client.apps
            .filter { !running.contains($0.bundleID) && matches($0.name) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private var activeBundleID: String? {
        guard case .window(let id) = client.active else { return nil }
        return client.windows.first { $0.id == id }?.bundleID
    }

    private func matches(_ name: String) -> Bool {
        let query = search.trimmingCharacters(in: .whitespaces)
        return query.isEmpty || name.range(of: query, options: .caseInsensitive) != nil
    }

    /// First window of the app, or the next one if this app is already showing.
    private func show(_ app: OpenApp) {
        guard !app.windows.isEmpty else { return }
        var target = app.windows[0]
        if case .window(let id) = client.active,
           let index = app.windows.firstIndex(where: { $0.id == id }) {
            target = app.windows[(index + 1) % app.windows.count]
        }
        client.select(.window(target.id))
        withAnimation(.easeOut(duration: 0.18)) { drawerOpen = false }
    }
}

// MARK: - Larger Picture's view of what streams

extension PhonePortraitLayout.Streaming {
    /// What the Mac's window list says streams (`StreamClient.active`), as Larger Picture's rule
    /// (`PhonePortraitLayout.largerPicture(switchOn:streaming:)`) reads it.
    init(_ source: StreamSource) {
        switch source {
        case .none: self = .nothing
        case .desktop: self = .desktop
        case .window: self = .window
        }
    }
}

#if DEBUG
#Preview("Stream · Atmospheric Landscape") {
    StreamScreen(client: MockCatalog.client())
}

#Preview("Stream · Keyboard Active") {
    StreamScreen(client: MockCatalog.client(), keyboardShown: true)
}
#endif
