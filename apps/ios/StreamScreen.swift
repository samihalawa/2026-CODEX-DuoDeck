import SwiftUI
import UIKit
import TipKit
import StreamProtocol

// MARK: - Screen

/// The session (route `macs/‹mac›/session`, StreamScreen page), presented as a full-screen cover
/// over Macs from the moment a Mac is tapped. One set of controls in every posture, always in the
/// same order: Stage, SessionBar, DeckRow, Trackpad, KeyRow. Connecting, no answer and a lost link
/// are states of the Stage, inside the session; Macs in the bar ends it.
struct StreamScreen: View {
    @ObservedObject var client: StreamClient
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.duoEnvironment) private var duoEnvironment
    @Environment(\.horizontalSizeClass) private var widthClass

    // Panels: one at a time.
    @State private var appsOpen = false
    @State private var settingsOpen = false
    @State private var settingsPath: [SettingsRoute] = []
    /// The keyboard was up when a panel opened: closing the panel puts it back.
    @State private var keyboardBeforePanel = false

    @State private var keyboardShown = false
    /// Modifiers held by the key row until the next key, click or command uses them; `locked` ones
    /// stay held until tapped again.
    @State private var latched: KeyModifiers = []
    @State private var locked: KeyModifiers = []
    /// The Keyboard button drives the picture's input view (first responder) through this.
    @State private var overlay = InputOverlayProxy()
    @State private var menusOpen = false
    @State private var openMenuCount = 0
    @State private var hardwareKeyboard = HardwareKeyboardMonitor.shared.attached
    @StateObject private var keyboardFrame = KeyboardFrameObserver()
    /// Remembered picture-vs-trackpad split ratios (R7).
    @AppStorage(SessionPreferences.splitRatioPortrait) private var splitRatioPortrait: Double = 0.42
    @AppStorage(SessionPreferences.splitRatioUpright) private var splitRatioUpright: Double = 0.50
    @State private var splitDragBase: Double? = nil
    @State private var lastSnapRatio: Double? = nil
    /// Reconnect grace so quick app switches show a subtle chip instead of blocking the held frame (R3).
    @State private var reconnectOverlayVisible = false
    /// Floating Assistant chat panel state (R16).
    @State private var assistantState: AssistantPanel.DisplayState = .hidden

    /// The picture's natural box without the keyboard: the size the Mac fits its window to.
    @State private var panelSize: CGSize = .zero
    /// The picture's pinch zoom, one per session; only the picture's own views watch it.
    @State private var zoom = StreamZoomModel()
    @State private var pendingViewport: Task<Void, Never>? = nil
    @State private var linkLine = LinkLine()
    @State private var linkLineCheck: Task<Void, Never>? = nil

    /// Hide Bar Automatically: the bar is shown now (where it sits above the picture).
    @State private var barRevealed = true
    @State private var barTouch = 0

    /// When the link was lost in this session; Reconnecting… shows for 20 s, then Did Not Answer.
    @State private var lostAt: Date? = nil
    @State private var reconnectExpired = false
    /// The Mac of this session, kept for Try Again after the link went.
    @State private var sessionMacID: String? = nil
    @State private var sessionMacName = ""
    /// The tip owed this session (one per session start).
    @State private var tipIndex: Int? = nil

    @AppStorage(SessionPreferences.tracking) private var trackingRaw = ScreenTrackingMode.trackpad.rawValue
    @AppStorage(SessionPreferences.pointerSpeed) private var pointerSpeed = 1.25
    @AppStorage(SessionPreferences.holdToZoom) private var holdToZoom = true
    @AppStorage(SessionPreferences.showTrackpadArea) private var showTrackpadArea = false
    @AppStorage(SessionPreferences.hideBarAutomatically) private var hideBarAutomatically = SessionPreferences.hideBarAutomaticallyDefault
    @AppStorage(SessionPreferences.showDeckRow) private var showDeckRow = true
    @AppStorage(SessionPreferences.keyRow) private var keyRowOn = true
    @AppStorage(SessionPreferences.keepPictureAboveKeyboard) private var keepPictureAbove = true
    /// The picture's box on screen now (it may be smaller than `panelSize` with the keyboard up).
    @State private var stageBox: CGSize = .zero
    /// Landscape iPhone with the keyboard up: the picture is zoomed in on the pointer and follows it.
    @State private var followingPointer = false

    init(client: StreamClient) {
        self.client = client
    }

    #if DEBUG
    /// The layout harness's entry (ContentView's contract): opens a panel or the keyboard at start.
    /// Arguments of the retired bars are accepted and ignored.
    init(client: StreamClient, drawerOpen: Bool = false, keyboardShown: Bool = false,
         scaleOpen: Bool = false, textScale: Double? = nil, settingsOpen: Bool = false,
         pairingOverlay: Bool = false, scannerOverride: CodeScanner.Mode? = nil) {
        self.client = client
        _appsOpen = State(initialValue: drawerOpen)
        _keyboardShown = State(initialValue: keyboardShown)
        _settingsOpen = State(initialValue: settingsOpen && !drawerOpen)
    }
    #endif

    private enum PanelPlace { case sheet, inspector, pane }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let posture = DuoPosture.read(geo, duoEnvironment)
            let arrangement = SessionArrangement.of(size: size, posture: posture, showTrackpadArea: showTrackpadArea)
            let kb = keyboardOverlap(geo)
            let place = panelPlace(arrangement)
            let foldInfo = posture.info(in: size)
            ZStack(alignment: .bottomTrailing) {
                layout(arrangement, size: size, kb: kb)
                    .animation(.smooth(duration: 0.3), value: arrangement)
                if assistantState != .hidden {
                    AssistantPanel(client: client, state: $assistantState, kb: kb, foldInfo: foldInfo)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: assistantState == .compact ? .bottomTrailing : .bottom)
                        .zIndex(20)
                }
            }
                .sheet(isPresented: Binding(get: { panelOpen && place == .sheet },
                                            set: { if !$0 { closePanels() } })) {
                    panel(arrangement)
                        .presentationDetents(sheetDetents(arrangement, size: size))
                        .presentationDragIndicator(.visible)
                        .presentationBackgroundInteraction(.enabled(upThrough: .large))
                }
                .inspector(isPresented: Binding(get: { panelOpen && place == .inspector },
                                                set: { if !$0 { closePanels() } })) {
                    panel(arrangement).inspectorColumnWidth(375)
                }
                .alert(linkTitle, isPresented: Binding(get: { client.pendingLink != nil && place != .pane },
                                                      set: { if !$0 { client.cancelPendingLink() } })) {
                    Button("Pair") { client.confirmPendingLink() }
                    Button("Cancel", role: .cancel) { client.cancelPendingLink() }
                } message: {
                    Text("Only pair with a code your own Mac shows.")
                }
                .onChange(of: client.pendingLink != nil) { _, waiting in
                    // An outside link: the keyboard goes first, so no key reaches the Mac meanwhile.
                    if waiting { overlay.setKeyboard(shown: false) }
                }
                .duoFold(posture, size: size, screen: "stream screen")
                .duoStatusBar(posture, size: size)
        }
        .ignoresSafeArea(.keyboard)
        .background(Color(.systemGroupedBackground))
        .onAppear {
            let proxy = overlay
            client.onCaretMayMove = { [weak proxy] in proxy?.caretMayHaveMoved() }
            client.pictureZoom = zoom
            rememberMac()
            sendViewport()
            if client.connected { sessionStarted() }
        }
        .onChange(of: client.active) { _, source in
            zoom.reset()
            if source != .none, widthClass == .compact { appsOpen = false }
            overlay.caretMayHaveMoved()
            sendViewport()
        }
        .onChange(of: client.connected) { _, up in
            rememberMac()
            if up {
                lostAt = nil
                reconnectExpired = false
                sendViewport()
                sessionStarted()
            } else if !client.macName.isEmpty || sessionMacID != nil {
                lostAt = Date()
            }
        }
        .task(id: lostAt) {
            reconnectExpired = false
            guard lostAt != nil else { return }
            try? await Task.sleep(for: .seconds(20))
            if !Task.isCancelled { reconnectExpired = true }
        }
        .onChange(of: client.activeConnectMacID) { _, _ in rememberMac() }
        .onReceive(HardwareKeyboardMonitor.shared.$attached) {
            hardwareKeyboard = $0
            overlay.update(attached: $0)
        }
        .onChange(of: keyboardTakers, initial: true) { _, takers in overlay.update(takers: takers) }
        .onChange(of: panelSize) { _, _ in sendViewport(after: 0.25) }
        .onChange(of: client.textScale) { _, _ in sendViewport(after: 0.25) }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange).receive(on: RunLoop.main)) { _ in
            sendViewport(after: 0.25)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIScreen.modeDidChangeNotification).receive(on: RunLoop.main)) { _ in
            sendViewport(after: 0.25)
        }
        .onChange(of: client.remoteRoute) { _, _ in sendViewport() }
        .onChange(of: linkReportLine, initial: true) { _, _ in updateLinkLine() }
        .onChange(of: linkLineAllowed) { _, _ in updateLinkLine() }
        .onChange(of: trackingRaw, initial: true) { _, raw in
            client.setScreenTrackpad((ScreenTrackingMode(rawValue: raw) ?? .direct) == .trackpad)
        }
        .onChange(of: clipboardChipOnScreen, initial: true) { _, onScreen in client.clipboardChipShown(onScreen) }
        .onChange(of: appsOpen) { _, open in client.noteAction(); if open { AppsTip.used = true } }
        .onChange(of: settingsOpen) { _, _ in client.noteAction() }
        .onChange(of: keyboardShown) { _, up in client.noteAction(); if up { KeyboardTip.used = true } }
        .onChange(of: scenePhase) { _, phase in if phase != .active { menusOpen = false } }
    }

    // MARK: Layout

    /// Every posture's arrangement (layouts.md, "The session"). `kb`: how far the keyboard reaches
    /// into this screen; it resizes parts in a fixed order and never changes the arrangement.
    @ViewBuilder
    private func layout(_ arrangement: SessionArrangement, size: CGSize, kb: CGFloat) -> some View {
        switch arrangement {
        case .fullScreen:
            barAbove(size: size, kb: kb, arrangement: arrangement, deckRow: false)
        case .column(let pad):
            column(size: size, kb: kb, arrangement: arrangement, arrows: pad && size.width >= 600)
        case .phoneLandscape:
            barAbove(size: size, kb: kb, arrangement: arrangement, deckRow: false)
        case .padLandscape:
            barAbove(size: size, kb: kb, arrangement: arrangement, deckRow: showDeckRow)
        case .openLandscape(let foldX):
            openLandscape(size: size, kb: kb, foldX: foldX, arrangement: arrangement)
        case .upright(let foldY):
            upright(size: size, kb: kb, foldY: foldY, arrangement: arrangement)
        }
    }

    /// What the controls get, in the order things give way: the trackpad shrinks (and goes under
    /// 60 pt), then the deck row hides, then the picture shrinks; the bar and the key row stay.
    private struct Plan {
        var picture: CGFloat
        var deckRow: Bool
        var trackpad: CGFloat
    }

    private static let barHeight: CGFloat = 52
    private static let rowHeight: CGFloat = 50     // a 44 pt row and its 6 pt gap

    private func plan(height: CGFloat, picture natural: CGFloat, kb: CGFloat, keyRow: Bool, trackpad hasTrackpad: Bool) -> Plan {
        var deck = showDeckRow
        var room = height - kb - natural - Self.barHeight - (keyRow ? Self.rowHeight : 0) - (deck ? Self.rowHeight : 0)
        if kb == 0, deck, hasTrackpad, room < 160 { deck = false; room += Self.rowHeight }
        if kb > 0, deck, room < 60 { deck = false; room += Self.rowHeight }
        var picture = natural
        if room < 0 { picture = max(80, natural + room); room = 0 }
        let trackpad = hasTrackpad && room >= 60 ? room : 0
        return Plan(picture: picture, deckRow: deck, trackpad: trackpad)
    }

    private func keyRowShown(_ arrangement: SessionArrangement, kb: CGFloat) -> Bool {
        keyRowOn && !hardwareKeyboard && (kb > 0 || arrangement.keyRowAlways)
    }

    /// iPhone, the Duo closed, iPad portrait: picture, draggable split grabber (R7), bar, deck row,
    /// trackpad, key row.
    private func column(size: CGSize, kb: CGFloat, arrangement: SessionArrangement, arrows: Bool) -> some View {
        let usable = max(200, size.height - kb)
        let clampedRatio = min(max(splitRatioPortrait, 0.35), 1.0)
        let isFull = clampedRatio >= 0.96
        let natural = isFull ? max(160, usable - Self.barHeight) : max(120, (usable * clampedRatio).rounded())
        let keys = keyRowShown(arrangement, kb: kb)
        let p = plan(height: size.height, picture: natural, kb: kb, keyRow: keys, trackpad: !isFull)
        let snaps: [Double] = [0.35, 0.50, 0.65, 1.0]
        return VStack(spacing: 0) {
            stage(natural: CGSize(width: size.width - (isFull ? 0 : 16), height: max(80, natural - (isFull ? 0 : 16))))
                .padding(isFull ? 0 : 8)
                .frame(height: p.picture)
                .background(Color.black)
            if kb == 0 {
                splitGrabber(ratio: $splitRatioPortrait, usable: usable, snaps: snaps, minRatio: 0.35, maxRatio: 1.0)
            }
            controls(arrangement: arrangement, deckRow: p.deckRow, trackpad: p.trackpad, keyRow: keys, arrows: arrows)
            Color.clear.frame(height: kb)
        }
    }

    /// Landscape iPhone, the Duo closed on its side, iPad landscape, and Picture Only: the bar above
    /// the picture (hiding by itself where Hide Bar Automatically applies), the deck row under it on
    /// Full-screen postures (flat open Duo vertical/horizontal, closed Duo, phone landscape, iPad
    /// landscape): the Mac fills the entire screen (`natural = size`) so the host auto-resizes to fit
    /// the full vertical or horizontal display. The bar overlays the top edge and auto-hides into a
    /// compact Show Bar button without ever resizing or shifting the Mac viewport.
    private func barAbove(size: CGSize, kb: CGFloat, arrangement: SessionArrangement, deckRow: Bool) -> some View {
        let followCursorOnKB: Bool = {
            switch arrangement {
            case .phoneLandscape: return true
            case .fullScreen(let pad): return !pad && size.width > size.height
            default: return false
            }
        }()
        let autoHide = autoHides(arrangement)
        let barShown = !(followCursorOnKB && kb > 0) && (!autoHide || barRevealed || panelOpen || menusOpen)
        let keys = keyRowOn && !hardwareKeyboard && kb > 0
        let natural = CGSize(width: size.width, height: max(120, size.height - (deckRow ? Self.rowHeight : 0)))
        return VStack(spacing: 0) {
            stage(natural: natural)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black)
                .overlay(alignment: .top) {
                    if barShown {
                        bar(arrangement)
                            .background(.bar)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if !barShown && !(followCursorOnKB && kb > 0) { showBarButton }
                }
                .overlay(alignment: .bottomTrailing) {
                    if (keyboardShown || kb > 0) && !barShown {
                        floatingHideKeyboardButton
                    }
                }
            if deckRow && !(kb > 0 && size.height - kb < 400) {
                DeckRow(client: client, addCommand: addCommand).padding(.vertical, 3)
            }
            if keys {
                keyRow(arrows: size.width >= 600).padding(.bottom, 6)
            }
            Color.clear.frame(height: kb)
        }
        .animation(.spring(response: 0.34, dampingFraction: 0.88), value: barShown)
        // Keyboard up on landscape phone/full-screen (B33): the picture is zoomed in on the pointer
        // and follows it while Keep Picture Above Keyboard is on.
        .task(id: followCursorOnKB && kb > 0 && keepPictureAbove) {
            guard followCursorOnKB, kb > 0, keepPictureAbove else {
                if followingPointer { followingPointer = false; zoom.animate(to: StreamZoom()) }
                return
            }
            followingPointer = true
            var last: CGPoint? = nil
            while !Task.isCancelled {
                let pointer = client.shownPointer ?? client.displayView.lastPointer
                if pointer != last, stageBox.width > 0, stageBox.height > 0, !zoom.precisionZoomActive {
                    last = pointer
                    let video = HEVCDisplayView.videoRect(in: CGRect(origin: .zero, size: stageBox), videoSize: client.videoSize)
                    let point = CGPoint(x: video.minX + pointer.x * video.width, y: video.minY + pointer.y * video.height)
                    zoom.animate(to: StreamZoom.centered(on: point, scale: 2, in: stageBox), duration: 0.18)
                }
                try? await Task.sleep(for: .milliseconds(120))
            }
        }
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { barTouch += 1 })
        .task(id: "\(autoHide)-\(barRevealed)-\(barTouch)-\(panelOpen)-\(menusOpen)-\(keyboardShown)") {
            guard autoHide, barRevealed, !panelOpen, !menusOpen, !keyboardShown else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(4))
                if Task.isCancelled { return }
                // Never hide the bar while a SwiftUI Menu, submenu, or scrollable UIMenu list is open (R5).
                if menusOpen || panelOpen || keyboardShown || Self.hasActiveMenuPresentation() {
                    continue
                }
                withAnimation { barRevealed = false }
                return
            }
        }
    }

    /// Always-reachable dismiss button when the keyboard is up and the top bar is hidden (R4).
    private var floatingHideKeyboardButton: some View {
        Button {
            overlay.setKeyboard(shown: false)
        } label: {
            Label("Hide Keyboard", systemImage: "keyboard.chevron.compact.down")
                .labelStyle(.iconOnly)
                .frame(width: 44, height: 44)
        }
        .modifier(GlassIconStyle())
        .padding(.bottom, 10)
        .padding(.trailing, 10)
        .accessibilityLabel("Hide Keyboard")
    }

    /// Draggable divider between picture and trackpad (R7) using global Y coordinates to avoid jitter.
    private func splitGrabber(ratio: Binding<Double>, usable: CGFloat, snaps: [Double], minRatio: Double, maxRatio: Double) -> some View {
        ZStack {
            Color(.systemGroupedBackground).ignoresSafeArea(edges: .horizontal)
            Capsule()
                .fill(Color.secondary.opacity(0.45))
                .frame(width: 38, height: 5)
        }
        .frame(height: 18)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle().inset(by: -13)) // 44 pt touch target
        .gesture(
            DragGesture(minimumDistance: 2, coordinateSpace: .global)
                .onChanged { value in
                    let base = splitDragBase ?? ratio.wrappedValue
                    if splitDragBase == nil { splitDragBase = base; lastSnapRatio = base }
                    let raw = base + Double(value.translation.height / max(usable, 1))
                    let clamped = min(max(raw, minRatio), maxRatio)
                    if let nearest = snaps.min(by: { abs($0 - clamped) < abs($1 - clamped) }), abs(nearest - clamped) < 0.03 {
                        ratio.wrappedValue = nearest
                        if lastSnapRatio != nearest {
                            lastSnapRatio = nearest
                            UISelectionFeedbackGenerator().selectionChanged()
                        }
                    } else {
                        ratio.wrappedValue = clamped
                    }
                }
                .onEnded { _ in
                    let current = ratio.wrappedValue
                    if let nearest = snaps.min(by: { abs($0 - current) < abs($1 - current) }), abs(nearest - current) < 0.05 {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                            ratio.wrappedValue = nearest
                        }
                        if lastSnapRatio != nearest {
                            UISelectionFeedbackGenerator().selectionChanged()
                        }
                    }
                    splitDragBase = nil
                    lastSnapRatio = nil
                }
        )
        .accessibilityLabel("Resize split")
        .accessibilityHint("Drag up or down to resize the Mac picture and trackpad")
    }

    /// Show Bar: one glass button beside the picture, top trailing, in the margin the picture keeps.
    private var showBarButton: some View {
        Button {
            barTouch += 1
            withAnimation { barRevealed = true }
        } label: {
            Label("Show Bar", systemImage: "chevron.down")
                .labelStyle(.iconOnly)
                .frame(width: 44, height: 44)
        }
        .modifier(GlassIconStyle())
        .padding(.top, 8)
        .padding(.trailing, 4)
    }

    /// The open Duo in landscape: the picture and the windows in the leading pane, the controls (or
    /// the open panel) in the trailing one; nothing in the 20 pt gutter on the fold.
    private func openLandscape(size: CGSize, kb: CGFloat, foldX: CGFloat, arrangement: SessionArrangement) -> some View {
        let gutter = SessionArrangement.foldGutter
        let leading = max(0, foldX - gutter / 2)
        let trailing = max(0, size.width - foldX - gutter / 2)
        let natural = ((leading - 16) / 1.6).rounded() + 16
        let keys = keyRowOn && !hardwareKeyboard
        let p = plan(height: size.height, picture: 0, kb: kb, keyRow: keys, trackpad: true)
        return HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                stage(natural: CGSize(width: leading - 16, height: natural - 16))
                    .padding(8)
                    .frame(height: min(natural, max(120, size.height - kb)))
                if kb == 0 {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Windows")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .accessibilityAddTraits(.isHeader)
                            WindowGrid(client: client, showApps: { openApps(true) })
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(width: leading)
            .frame(maxHeight: .infinity, alignment: .top)

            Color(.systemGroupedBackground).frame(width: gutter).accessibilityHidden(true)

            Group {
                if let link = client.pendingLink {
                    linkPage(link)
                } else if panelOpen {
                    panel(arrangement)
                } else {
                    VStack(spacing: 0) {
                        controls(arrangement: arrangement, deckRow: p.deckRow, trackpad: p.trackpad, keyRow: keys, arrows: true)
                        Color.clear.frame(height: kb)
                    }
                }
            }
            .frame(width: trailing)
        }
    }

    /// The open Duo held upright or half-open: the picture fitted in the upper half on black, the
    /// controls (or the open panel) in the lower half; the gutter on the fold stays empty.
    private func upright(size: CGSize, kb: CGFloat, foldY: CGFloat, arrangement: SessionArrangement) -> some View {
        let gutter = SessionArrangement.foldGutter
        let usable = max(200, size.height - gutter)
        let effectiveFold = kb == 0 ? (usable * min(max(splitRatioUpright, 0.35), 0.70)).rounded() : foldY
        let upper = max(120, effectiveFold - gutter / 2)
        let lower = max(120, size.height - upper - gutter)
        let keys = keyRowOn && !hardwareKeyboard
        let lowerKB = max(0, min(kb, lower))
        let p = plan(height: lower, picture: 0, kb: lowerKB, keyRow: keys, trackpad: true)
        return VStack(spacing: 0) {
            stage(natural: CGSize(width: size.width - 16, height: upper - 16))
                .padding(8)
                .frame(height: upper)
                .background(Color.black)
            if kb == 0 {
                splitGrabber(ratio: $splitRatioUpright, usable: usable, snaps: [0.35, 0.50, 0.65], minRatio: 0.35, maxRatio: 0.70)
                    .frame(height: gutter)
            } else {
                Color.black.frame(height: gutter).accessibilityHidden(true)
            }
            Group {
                if panelOpen {
                    panel(arrangement)
                } else {
                    VStack(spacing: 0) {
                        controls(arrangement: arrangement, deckRow: p.deckRow, trackpad: p.trackpad, keyRow: keys, arrows: size.width >= 600)
                        Color.clear.frame(height: lowerKB)
                    }
                }
            }
            .frame(height: lower)
            .background(Color(.systemGroupedBackground))
        }
    }

    /// Bar, deck row, trackpad, key row: the controls in their one order. The clipboard chip and the
    /// session's tip sit at the top of this area, never on the picture.
    private func controls(arrangement: SessionArrangement, deckRow: Bool, trackpad: CGFloat,
                          keyRow keys: Bool, arrows: Bool) -> some View {
        VStack(spacing: 0) {
            bar(arrangement)
            sessionTip
                .padding(.horizontal, 8)
            if deckRow {
                DeckRow(client: client, addCommand: addCommand)
                    .padding(.bottom, 6)
            }
            if trackpad > 0 {
                trackpadView
                    .frame(maxHeight: .infinity)
                    .padding(.horizontal, 8)
                    .padding(.bottom, 6)
            } else {
                Spacer(minLength: 0)
            }
            if keys {
                keyRow(arrows: arrows).padding(.bottom, 6)
            }
        }
        .overlay(alignment: .top) {
            if clipboardChipAllowed, client.clipboardChip || client.clipboardNote != nil {
                ClipboardChip(client: client)
                    .padding(.horizontal, 8)
                    .padding(.top, Self.barHeight + 4)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .transition(.opacity)
            }
        }
    }

    private func bar(_ arrangement: SessionArrangement) -> some View {
        SessionBar(client: client, status: statusLine, appsOpen: appsOpen, keyboardUp: keyboardShown,
                   leave: leave,
                   toggleApps: { openApps(!appsOpen) },
                   toggleKeyboard: {
                       barTouch += 1
                       closePanels(restoreKeyboard: false)
                       overlay.toggleKeyboard()
                   },
                   menusOpened: menusOpened,
                   menusClosed: menusClosed,
                   editDecks: { openSettings(path: [.decks]) },
                   openSettings: { openSettings(path: []) },
                   assistantOpen: assistantState != .hidden,
                   toggleAssistant: {
                       withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                           assistantState = assistantState == .hidden ? .expanded : .hidden
                       }
                   },
                   onTouch: { barTouch += 1 },
                   zoom: zoom, arrangement: arrangement)
            .background(arrangement.barAbovePicture ? Color.clear : Color(.systemGroupedBackground))
    }

    private func keyRow(arrows: Bool) -> some View {
        SessionKeyRow(arrows: arrows, latched: $latched, locked: $locked,
                      send: { client.sendFromKeyRow($0) },
                      dismissKeyboard: keyboardShown ? { overlay.setKeyboard(shown: false) } : nil)
    }

    private var trackpadView: some View {
        Trackpad(send: { client.sendInput($0) },
                 setPointer: { client.setOwnPointer($0, from: .trackpad) },
                 feed: { let f = client.pointerFeedState; return (f.anchor, f.reseeds) },
                 onFingers: { fingers in
                     client.trackpadFingers(fingers)
                     if fingers > 0 { TrackpadTip.used = true }
                 },
                 latched: latched,
                 onModifiersConsumed: { latched = locked },
                 verticalSpan: nil,
                 pointerSensitivity: CGFloat(pointerSpeed),
                 sendGesture: { client.sendGesture($0, fingers: $1) },
                 precisionHoldZoomEnabled: holdToZoom,
                 videoSize: client.videoSize,
                 readZoom: { [zoom] in zoom.zoom },
                 writeZoom: { [zoom] in zoom.set($0) },
                 animateZoom: { [zoom] target, dur in zoom.animate(to: target, duration: dur) },
                 onPrecisionZoomChange: { [zoom] active in zoom.precisionZoomActive = active },
                 onFocusPoint: { _ in })
            .accessibilityLabel("Mac trackpad")
    }

    // MARK: The Stage

    /// The picture on its black letterbox, radius 7, no stroke; the touches go to the Mac. `natural`
    /// is its box without the keyboard, which the viewport sends (so the keyboard never resizes the
    /// Mac's window); the box shown may be smaller, and the picture fits in it.
    private func stage(natural: CGSize) -> some View {
        ZStack {
            ZoomedStreamView(client: client, zoom: zoom, keyboardLift: 0)
            InputOverlay(videoSize: client.videoSize,
                         send: { client.sendInput($0) },
                         setOwnPointer: { client.setOwnPointer($0, from: $1) },
                         proxy: overlay,
                         isKeyboardShown: $keyboardShown,
                         latchedModifiers: latched,
                         onModifiersConsumed: { latched = locked },
                         sendGesture: { client.sendGesture($0, fingers: $1) },
                         macRepeatsKeys: { KeyTyping.macRepeats(keyRepeat: client.hostKeyRepeat) },
                         readZoom: { [zoom] in zoom.zoom },
                         writeZoom: { [zoom] in zoom.set($0) },
                         animateZoom: { [zoom] target, dur in zoom.animate(to: target, duration: dur) },
                         onPrecisionZoomChange: { [zoom] active in zoom.precisionZoomActive = active },
                         onFocusPoint: { _ in },
                         keyboardLift: 0,
                         precisionHoldZoomEnabled: holdToZoom,
                         trackingMode: ScreenTrackingMode(rawValue: trackingRaw) ?? .trackpad,
                         trackpadSensitivity: CGFloat(pointerSpeed),
                         pointerFeed: { let f = client.pointerFeedState; return (f.anchor, f.reseeds) })
            if let state = stageState {
                if case .reconnecting = state, client.hasVideoPicture, !reconnectOverlayVisible {
                    reconnectingChip
                        .transition(.opacity)
                } else {
                    StageStateView(state: state, retrying: client.retryingPicture,
                                   cancel: leave, tryAgain: tryAgain, leave: leave,
                                   showApps: { openApps(true) },
                                   showKeyboard: { overlay.setKeyboard(shown: true) },
                                   retryPicture: { client.retryPicture() })
                        .transition(.opacity)
                }
            }
        }
        .task(id: stageState == .reconnecting && client.hasVideoPicture) {
            guard stageState == .reconnecting, client.hasVideoPicture else {
                reconnectOverlayVisible = false
                return
            }
            try? await Task.sleep(for: .milliseconds(1500))
            if !Task.isCancelled { reconnectOverlayVisible = true }
        }
        .background(Color.black)
        .overlay(alignment: .top) { PrecisionZoomBadge(zoom: zoom) }
        .overlay(alignment: .topTrailing) { ZoomFactorBadge(zoom: zoom) }
        .overlay(alignment: .bottomLeading) { DiagnosticsReadout(client: client) }
        .overlay(alignment: .top) { LinkLineView(text: shownLinkLine) }
        .clipShape(.rect(cornerRadius: 7))
        .animation(.easeOut(duration: 0.2), value: stageState)
        .onChange(of: natural, initial: true) { _, box in
            if box.width > 0, box.height > 0 { panelSize = box }
        }
        .onGeometryChange(for: CGSize.self, of: { $0.size }) { stageBox = $0 }
    }

    /// The one state the Stage shows, if any (Stage page), in the order that decides.
    private var stageState: StageState? {
        let mac = client.macName.isEmpty ? (sessionMacName.isEmpty ? "the Mac" : sessionMacName) : client.macName
        if !client.connected {
            if let name = client.activeConnectMacName { return .connecting(name) }
            if client.dialFailureMessage != nil { return .didNotAnswer(client.activeConnectMacName ?? mac) }
            if lostAt != nil { return reconnectExpired ? .didNotAnswer(mac) : .reconnecting }
            return .connecting(mac)
        }
        if let shade = client.lockShade {
            return .locked(LockedMac.title(mac: client.macName, shade: shade), unlocking: shade == .unlocking)
        }
        if let issue = client.captureIssue, issue != .decoding, client.lockWhy == nil {
            return .captureProblem(issue.title, issue.detail)
        }
        if client.active == .none { return .pickWindow }
        if client.awaitingPicture { return .starting }
        return nil
    }

    /// The bar's status line: only when it matters.
    private var statusLine: String? {
        if !client.connected { return lostAt != nil && !reconnectExpired ? "Reconnecting…" : nil }
        if client.lockWhy != nil { return "Locked" }
        if shownLinkLine != nil { return "Weak connection" }
        if client.remoteRoute != nil { return "Away" }
        return nil
    }

    // MARK: Panels

    private var panelOpen: Bool { appsOpen || settingsOpen }

    /// Rule 5 of layouts.md: a sheet on iPhone, the Duo closed and iPad portrait (at the height of the
    /// controls) and on landscape iPhone (large); the trailing pane or the lower half on the open
    /// Duo; a 375 pt inspector on iPad landscape.
    private func panelPlace(_ arrangement: SessionArrangement) -> PanelPlace {
        switch arrangement {
        case .openLandscape, .upright: return .pane
        case .padLandscape: return .inspector
        default: return .sheet
        }
    }

    private func sheetDetents(_ arrangement: SessionArrangement, size: CGSize) -> Set<PresentationDetent> {
        if case .column = arrangement {
            let natural = ((size.width - 16) / 1.6).rounded() + 16
            return [.height(max(200, size.height - natural)), .large]
        }
        return [.large]
    }

    @ViewBuilder private func panel(_ arrangement: SessionArrangement) -> some View {
        if settingsOpen {
            SettingsView(client: client, path: $settingsPath, close: { closePanels() })
        } else {
            AppsPanel(client: client, open: $appsOpen,
                      showWindows: { if case .openLandscape = arrangement { return false } else { return true } }(),
                      closesOnPick: widthClass == .compact)
        }
    }

    private func openApps(_ open: Bool) {
        if open {
            settingsOpen = false
            takeKeyboardForPanel()
        }
        withAnimation(.easeOut(duration: 0.18)) { appsOpen = open }
        if !open { restoreKeyboardAfterPanel() }
    }

    private func openSettings(path: [SettingsRoute]) {
        appsOpen = false
        takeKeyboardForPanel()
        settingsPath = path
        withAnimation(.easeOut(duration: 0.18)) { settingsOpen = true }
    }

    private func closePanels(restoreKeyboard: Bool = true) {
        guard panelOpen else { return }
        withAnimation(.easeOut(duration: 0.18)) {
            appsOpen = false
            settingsOpen = false
        }
        if restoreKeyboard { restoreKeyboardAfterPanel() } else { keyboardBeforePanel = false }
    }

    /// A panel takes the keyboard down (no key reaches the Mac while it is open, and Esc reaches its
    /// Done); closing it puts the keyboard back.
    private func takeKeyboardForPanel() {
        if !panelOpen { keyboardBeforePanel = keyboardShown }
        overlay.setKeyboard(shown: false)
    }

    private func restoreKeyboardAfterPanel() {
        if keyboardBeforePanel { overlay.setKeyboard(shown: true) }
        keyboardBeforePanel = false
    }

    private func addCommand() {
        let deck = DeckStore.shared.current
        if let command = DeckStore.shared.addCommand(to: deck.id) {
            openSettings(path: [.decks, .deck(deck.id), .command(deck: deck.id, command: command.id)])
        } else {
            openSettings(path: [.decks, .deck(deck.id)])
        }
    }

    private var reconnectingChip: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small).tint(.white)
            Text("Reconnecting…").font(.footnote.weight(.medium)).foregroundStyle(.white)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.ultraThinMaterial, in: Capsule())
        .environment(\.colorScheme, .dark)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.top, 58)
        .allowsHitTesting(false)
    }

    /// The Menus pull-down opened: reference-counted so submenu transitions never clear `menusOpen` (R5).
    private func menusOpened() {
        closePanels(restoreKeyboard: false)
        openMenuCount += 1
        menusOpen = true
        barTouch += 1
    }

    private func menusClosed() {
        openMenuCount = max(0, openMenuCount - 1)
        menusOpen = openMenuCount > 0 || Self.hasActiveMenuPresentation()
        barTouch += 1
    }

    /// Detects any live UIKit / SwiftUI context menu, submenu, or scrollable UIMenu list in active windows (R5).
    static func hasActiveMenuPresentation() -> Bool {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
        func containsMenu(_ view: UIView) -> Bool {
            let name = NSStringFromClass(type(of: view))
            if name.contains("ContextMenu") && !name.contains("Highlight") && !view.isHidden && view.alpha > 0.01 {
                return true
            }
            for sub in view.subviews {
                if containsMenu(sub) { return true }
            }
            return false
        }
        return windows.contains { window in
            containsMenu(window)
        }
    }

    /// What is open over the stream that takes the keyboard for itself (HardwareKeyboardPolicy).
    private var keyboardTakers: Set<HardwareKeyboardPolicy.Taker> {
        var takers: Set<HardwareKeyboardPolicy.Taker> = []
        if settingsOpen { takers.insert(.settings) }
        if appsOpen { takers.insert(.drawer) }
        if menusOpen { takers.insert(.menus) }
        if client.pendingLink != nil { takers.insert(.pairing) }
        return takers
    }

    // MARK: An outside pairing link

    private var linkTitle: String {
        guard let link = client.pendingLink else { return "" }
        let address = link.addresses.first.map { $0.host } ?? "its address"
        return "Pair with \(link.name) at \(address)?"
    }

    /// On the open Duo in landscape the question is a page in the trailing pane, never an alert
    /// centred on the fold.
    private func linkPage(_ link: PairLink) -> some View {
        NavigationStack {
            Form {
                Section {
                    Text(linkTitle).font(.headline)
                } footer: {
                    Text("Only pair with a code your own Mac shows.")
                }
                Section {
                    Button("Pair") { client.confirmPendingLink() }
                        .buttonStyle(.borderedProminent)
                        .frame(maxWidth: .infinity)
                        .listRowBackground(Color.clear)
                }
            }
            .navigationTitle("Pair Mac")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { client.cancelPendingLink() }
                }
            }
        }
    }

    // MARK: Leaving, Try Again

    /// Macs: ends the session (or the attempt) and returns to the list. No confirmation.
    private func leave() {
        overlay.setKeyboard(shown: false)
        if client.connected {
            client.disconnect()
        } else {
            client.cancelConnectionAttempt()
        }
        dismiss()
    }

    /// Try Again: dials the Mac of this session again, as a tap on its row does.
    private func tryAgain() {
        let id = client.dialFailureMacID ?? sessionMacID
        let name = sessionMacName
        lostAt = nil
        reconnectExpired = false
        if let row = client.macs.first(where: { $0.name == name }) {
            client.connect(to: row)
        } else if let id {
            client.dialSaved(id, why: .tap)
        }
    }

    private func rememberMac() {
        if let id = client.activeConnectMacID ?? client.session?.macID { sessionMacID = id }
        if let name = client.activeConnectMacName, !name.isEmpty { sessionMacName = name }
        if !client.macName.isEmpty { sessionMacName = client.macName }
    }

    // MARK: Tips

    /// The tip owed this session, inline under the bar (one per session start, each until its
    /// control is used). Nothing dims; the tip never sits on the picture.
    @ViewBuilder private var sessionTip: some View {
        switch tipIndex {
        case 0?: TipView(TrackpadTip()).padding(.bottom, 6)
        case 1?: TipView(AppsTip()).padding(.bottom, 6)
        case 2?: TipView(DeckRowTip()).padding(.bottom, 6)
        case let n? where n >= 3: TipView(KeyboardTip()).padding(.bottom, 6)
        default: EmptyView()
        }
    }

    /// A session start: one more tip becomes owed (one per session start).
    private func sessionStarted() {
        guard tipIndex == nil else { return }
        SessionStartTip.sessionsStarted += 1
        tipIndex = max(0, SessionStartTip.sessionsStarted - 1)
    }

    // MARK: Hide Bar Automatically

    /// Where the bar sits above the picture: landscape iPhone (on unless turned off) and iPad
    /// landscape (only when turned on).
    private func autoHides(_ arrangement: SessionArrangement) -> Bool {
        switch arrangement {
        case .phoneLandscape, .padLandscape, .fullScreen: return hideBarAutomatically
        default: return false
        }
    }

    // MARK: Keyboard

    /// How far the keyboard reaches into this screen, converted from screen space into the key
    /// window's coordinate space and intersected with window bounds (fixes stale Duo frames, R4).
    private func keyboardOverlap(_ geo: GeometryProxy) -> CGFloat {
        let frame = keyboardFrame.frameInWindow
        guard frame.height >= 80 else { return 0 }
        let mine = geo.frame(in: .global)
        let overlap = mine.intersection(frame)
        return overlap.isNull ? 0 : max(0, overlap.height)
    }

    // MARK: The link's line and the clipboard chip

    private var linkReportLine: String? {
        let host = client.settings.host
        return AwayCopy.streamLine(link: host?.link, away: host?.away, mac: client.macName.isEmpty ? "the Mac" : client.macName)
    }

    private var linkLineAllowed: Bool { !settingsOpen && !appsOpen && client.pendingLink == nil }
    private var clipboardChipAllowed: Bool { linkLineAllowed }
    private var clipboardChipOnScreen: Bool { clipboardChipAllowed && client.clipboardChip && client.clipboardNote == nil }

    private func updateLinkLine() {
        if let words = linkLine.update(report: linkReportLine, allowed: linkLineAllowed, now: ProcessInfo.processInfo.systemUptime) {
            AccessibilityNotification.Announcement(words).post()
        }
        linkLineCheck?.cancel()
        linkLineCheck = nil
        guard let at = linkLine.recheckAt else { return }
        linkLineCheck = Task { @MainActor in
            try? await Task.sleep(for: .seconds(max(0.01, at - ProcessInfo.processInfo.systemUptime)))
            if !Task.isCancelled { updateLinkLine() }
        }
    }

    private var shownLinkLine: String? { linkLine.visible ? linkLine.text : nil }

    // MARK: Viewport

    /// Tells the Mac the picture's box and text size, now or after `delay` (a newer call replaces a
    /// pending one). Nothing goes out until the box is measured, or while disconnected.
    private func sendViewport(after delay: Double = 0) {
        pendingViewport?.cancel()
        pendingViewport = Task { @MainActor in
            if delay > 0 {
                try? await Task.sleep(for: .seconds(delay))
                if Task.isCancelled { return }
            }
            guard client.connected, panelSize.width > 0, panelSize.height > 0 else { return }
            let fps = StreamClient.wantedFPS(remote: client.awayCapsFrameRate)
            client.sendViewport(Viewport(width: Double(panelSize.width),
                                         height: Double(panelSize.height),
                                         scale: client.textScale,
                                         fps: fps))
        }
    }
}

/// The glass icon button of the session (Show Bar): `.glass` from iOS 26, bordered before.
private struct GlassIconStyle: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.buttonStyle(.glass).buttonBorderShape(.circle)
        } else {
            content.buttonStyle(.bordered).buttonBorderShape(.circle)
        }
    }
}

/// The picture's states and overlays need the Desktop's and windows' state in one place.
/// Hold to Zoom's capsule: glass, system type, top centre of the picture's box.
struct PrecisionZoomBadge: View {
    @ObservedObject var zoom: StreamZoomModel

    var body: some View {
        if zoom.precisionZoomActive {
            Label("Precision · release to click", systemImage: "plus.magnifyingglass")
                .font(.caption)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .floatingGlass(in: Capsule())
                .padding(.top, 8)
                .allowsHitTesting(false)
                .transition(.opacity)
        }
    }
}

// MARK: - Apps panel

private struct OpenApp: Identifiable {
    let bundleID: String
    let name: String
    let windows: [WindowInfo]
    var id: String { bundleID }
}

/// Apps (AppsPanelScreen): search; Show (Whole Desktop, Show Desktop); Windows; Open Apps; All Apps.
struct AppsPanel: View {
    @ObservedObject var client: StreamClient
    @Binding var open: Bool
    /// The window grid is already under the picture on the open Duo in landscape.
    var showWindows = true
    /// Choosing closes the panel on a compact width.
    var closesOnPick = true
    @State private var search = ""

    var body: some View {
        NavigationStack {
            List {
                if let why = client.lockWhy {
                    ContentUnavailableView {
                        Label(LockedMac.line(mac: client.macName, why: why), systemImage: "lock.fill")
                    }
                    .listRowBackground(Color.clear)
                } else if loading {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("Loading apps…").foregroundStyle(.secondary)
                    }
                } else if !query.isEmpty && openApps.isEmpty && closedApps.isEmpty {
                    ContentUnavailableView.search(text: query)
                        .listRowBackground(Color.clear)
                } else {
                    if query.isEmpty {
                        Section("Show") {
                            Button {
                                client.select(.desktop)
                                picked()
                            } label: {
                                HStack {
                                    Label("Whole Desktop", systemImage: "desktopcomputer")
                                    Spacer()
                                    if client.active == .desktop {
                                        Image(systemName: "checkmark").foregroundStyle(.tint)
                                    }
                                }
                            }
                            .foregroundStyle(.primary)
                            Button {
                                // macOS Show Desktop (⌘F3): the windows move aside on the Mac.
                                KeyChord.press(0x3C, with: .command).forEach { client.sendFromKeyRow($0) }
                            } label: {
                                Label("Show Desktop", systemImage: "rectangle.dashed")
                            }
                            .foregroundStyle(.primary)
                        }
                        if showWindows && !client.windows.isEmpty {
                            Section("Windows") {
                                WindowGrid(client: client, showApps: {})
                                    .padding(.vertical, 4)
                            }
                        }
                    }
                    if !openApps.isEmpty {
                        Section("Open Apps") {
                            ForEach(openApps) { app in
                                Button { show(app) } label: { appLabel(app.name, app.bundleID) }
                                    .foregroundStyle(.primary)
                            }
                        }
                    }
                    if !closedApps.isEmpty {
                        Section("All Apps") {
                            ForEach(closedApps) { app in
                                Button {
                                    client.launch(bundleID: app.bundleID)
                                    picked()
                                } label: { appLabel(app.name, app.bundleID) }
                                    .foregroundStyle(.primary)
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search apps")
            .navigationTitle("Apps")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { open = false }
                }
            }
        }
    }

    private var query: String { search.trimmingCharacters(in: .whitespaces) }
    private var loading: Bool { client.apps.isEmpty && client.windows.isEmpty }

    private func appLabel(_ name: String, _ bundleID: String) -> some View {
        Label {
            Text(name)
        } icon: {
            AppIcon(image: client.icons[bundleID], name: name, size: 28, radius: 7, fontSize: 11)
        }
    }

    private func picked() {
        if closesOnPick { open = false }
    }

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

    private func matches(_ name: String) -> Bool {
        query.isEmpty || name.range(of: query, options: .caseInsensitive) != nil
    }

    /// The app's first window, or its next one if the app is already showing.
    private func show(_ app: OpenApp) {
        guard !app.windows.isEmpty else { return }
        var target = app.windows[0]
        if case .window(let id) = client.active, let index = app.windows.firstIndex(where: { $0.id == id }) {
            target = app.windows[(index + 1) % app.windows.count]
        }
        client.select(.window(target.id))
        picked()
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
    @Published private(set) var frameInWindow: CGRect = .zero
    @Published private(set) var duration: Double = 0.25
    private var tokens: [NSObjectProtocol] = []

    init() {
        let center = NotificationCenter.default
        let handler: (Notification) -> Void = { [weak self] note in
            guard let self else { return }
            let endScreen = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect) ?? .zero
            let dur = (note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0.25
            let isHide = note.name == UIResponder.keyboardWillHideNotification
            DispatchQueue.main.async {
                self.duration = dur
                let nextFrame: CGRect
                if isHide || endScreen.isEmpty {
                    nextFrame = .zero
                } else if let window = Self.activeWindow() {
                    let converted = window.convert(endScreen, from: window.screen.coordinateSpace)
                    let clipped = converted.intersection(window.bounds)
                    nextFrame = (clipped.isNull || clipped.height < 80) ? .zero : clipped
                } else {
                    nextFrame = endScreen.height < 80 ? .zero : endScreen
                }
                if self.frameInWindow != nextFrame { self.frameInWindow = nextFrame }
            }
        }
        for name in [UIResponder.keyboardWillChangeFrameNotification,
                     UIResponder.keyboardDidChangeFrameNotification,
                     UIResponder.keyboardWillHideNotification] {
            tokens.append(center.addObserver(forName: name, object: nil, queue: nil, using: handler))
        }
    }

    private static func activeWindow() -> UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }?
            .windows.first { $0.isKeyWindow }
            ?? UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows)
                .first { $0.isKeyWindow }
    }

    deinit {
        tokens.forEach(NotificationCenter.default.removeObserver)
    }
}
// MARK: - Spotlight

enum Spotlight {
    /// The sparkle magnifier where the system has it. The Apps button already uses the plain
    /// magnifier, so the fallback must still look different from it.
    static let symbol: String = UIImage(systemName: "sparkle.magnifyingglass") != nil
        ? "sparkle.magnifyingglass" : "magnifyingglass.circle"

    static func press(send: (InputEvent) -> Void) {
        KeyChord.spotlight.forEach(send)
    }
}

// MARK: - App icon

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
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

#if DEBUG
extension StreamScreen {
    /// The harness's line for a zoom (ContentView's input script).
    static func zoomLine(_ z: StreamZoom) -> String {
        String(format: "%.2f×, offset (%.1f, %.1f) in a %.1f×%.1f pt pane", z.scale, z.offset.width, z.offset.height,
               Double(z.pane.width), Double(z.pane.height))
    }
}
#endif
