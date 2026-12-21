import SwiftUI
import UIKit
import StreamProtocol

// The session's parts (StreamScreen page): SessionBar, DeckRow, KeyRow, WindowGrid, the Stage's
// states and its overlays, and the one layout that places them for every posture (layouts.md,
// "The session").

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

// MARK: - Arrangement

/// Where each part of the session goes, from the window's size without the keyboard (so the
/// keyboard never changes the posture or the column count), the Duo's hinge, and `showTrackpadArea`.
enum SessionArrangement: Equatable {
    /// Full-screen Mac picture with an auto-hiding overlay bar (default for flat open Duo, closed Duo,
    /// and standard iPhone in both vertical and horizontal orientations).
    case fullScreen(pad: Bool)
    /// One column with dedicated trackpad area below: picture, bar, deck row, trackpad, key row.
    case column(pad: Bool)
    /// Bar above the picture; no deck row, key row or trackpad (landscape iPhone, Duo closed rotated).
    case phoneLandscape
    /// Bar above the picture, deck row below; no trackpad (iPad landscape).
    case padLandscape
    /// The open Duo in landscape with trackpad area enabled: two panes split at `foldX` with a 20 pt gutter.
    case openLandscape(foldX: CGFloat)
    /// The open Duo half-folded upright (L-shape / laptop) or upright with trackpad area: picture above
    /// the gutter at `foldY`, controls + trackpad below.
    case upright(foldY: CGFloat)

    static let foldGutter: CGFloat = 20

    static func of(size: CGSize, posture: DuoPosture, showTrackpadArea: Bool = false) -> SessionArrangement {
        let info = posture.info(in: size)
        if posture.onInnerDisplay {
            // L-shape / half-folded upright always places the Mac above the hinge and trackpad + controls below.
            if posture.hinge == .partiallyOpen, size.height > size.width, size.width >= 600 {
                let band = info.horizontalBand ?? DuoPosture.standInFold(size)
                return .upright(foldY: band.midY)
            }
            if showTrackpadArea {
                if size.width > size.height, size.width >= 700 {
                    let band = info.verticalBand ?? DuoPosture.standInFold(size)
                    return .openLandscape(foldX: band.midX)
                }
                if size.height > size.width, size.width >= 600 {
                    let band = info.horizontalBand ?? DuoPosture.standInFold(size)
                    return .upright(foldY: band.midY)
                }
            }
            // Flat open (vertical or horizontal) and book horizontal without trackpad area -> full screen!
            return .fullScreen(pad: false)
        }
        if size.width > size.height {
            return size.height < 560 ? .phoneLandscape : .padLandscape
        }
        if showTrackpadArea {
            return .column(pad: size.width >= 600)
        }
        return .fullScreen(pad: size.width >= 600)
    }

    /// The deck row has a place here (Show Deck Row decides the rest).
    var hasDeckRow: Bool {
        switch self {
        case .phoneLandscape, .fullScreen: return false
        default: return true
        }
    }
    /// The trackpad has a place here.
    var hasTrackpad: Bool {
        switch self {
        case .phoneLandscape, .padLandscape, .fullScreen: return false
        default: return true
        }
    }
    /// The key row is always shown here (when Key Row is on); elsewhere only with the keyboard.
    var keyRowAlways: Bool {
        switch self {
        case .openLandscape, .upright: return true
        case .column(let pad): return pad
        default: return false
        }
    }
    /// The bar sits above/over the picture (and may hide by itself).
    var barAbovePicture: Bool {
        switch self {
        case .phoneLandscape, .padLandscape, .fullScreen: return true
        default: return false
        }
    }
    var isDuoOpen: Bool {
        switch self {
        case .openLandscape, .upright: return true
        default: return false
        }
    }
}

// MARK: - SessionBar

/// The session's toolbar, the same in every posture: Macs (back), the Mac's name with one status
/// line, then Apps, Menus, Keyboard, Decks, More. Icon-only system buttons, 44 pt targets.
struct SessionBar: View {
    @ObservedObject var client: StreamClient
    let status: String?
    let appsOpen: Bool
    let keyboardUp: Bool
    let leave: () -> Void
    let toggleApps: () -> Void
    let toggleKeyboard: () -> Void
    let menusOpened: () -> Void
    let menusClosed: () -> Void
    let editDecks: () -> Void
    let openSettings: () -> Void
    var assistantOpen: Bool = false
    var toggleAssistant: () -> Void = {}
    var onTouch: () -> Void = {}
    let zoom: StreamZoomModel
    let arrangement: SessionArrangement

    var body: some View {
        GeometryReader { geo in
            // Keep the Mac identity readable on regular iPhones too. Six 44 pt controls plus the
            // navigation button otherwise consume nearly the whole 390 pt bar.
            let narrow = geo.size.width < 430
            HStack(spacing: narrow ? 2 : 4) {
                Button(action: leave) {
                    if narrow {
                        Image(systemName: "chevron.backward")
                            .font(.body.weight(.semibold))
                            .frame(width: 36, height: 44)
                    } else {
                        Label("Macs", systemImage: "chevron.backward")
                            .labelStyle(.titleAndIcon)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .frame(minHeight: 44)
                    }
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Macs")
                .accessibilityHint("Ends the session")

                VStack(alignment: .leading, spacing: 0) {
                    Text(client.macName.isEmpty ? "Mac" : client.macName)
                        .font(.headline)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if let status {
                        Text(status)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .layoutPriority(-1)
                .accessibilityElement(children: .combine)

                // Ordered by frequency (R11): Keyboard, Decks, Assistant, Menus, Apps, More.
                barButton(keyboardUp ? "Hide Keyboard" : "Keyboard",
                          keyboardUp ? "keyboard.chevron.compact.down" : "keyboard",
                          open: keyboardUp,
                          action: { onTouch(); toggleKeyboard() })
                DecksMenu(client: client, editDecks: { onTouch(); editDecks() }, onTouch: onTouch)
                if narrow {
                    Menu {
                        Button(assistantOpen ? "Hide Assistant" : "Assistant", systemImage: "text.bubble") {
                            onTouch(); toggleAssistant()
                        }
                        Button(appsOpen ? "Hide Apps" : "Apps", systemImage: "square.grid.2x2") {
                            onTouch(); toggleApps()
                        }
                    } label: {
                        Label("Panels", systemImage: "rectangle.3.group")
                            .labelStyle(.iconOnly)
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Panels")
                    .menuOrder(.fixed)
                } else {
                    barButton("Assistant", "text.bubble", open: assistantOpen, action: { onTouch(); toggleAssistant() })
                }
                SessionMenusButton(client: client, onOpen: { onTouch(); menusOpened() }, onClose: menusClosed)
                if !narrow {
                    barButton("Apps", "square.grid.2x2", open: appsOpen, action: { onTouch(); toggleApps() })
                }
                MoreMenu(client: client, zoom: zoom, arrangement: arrangement, openSettings: { onTouch(); openSettings() }, onTouch: onTouch)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(height: 52)
    }

    private func barButton(_ title: String, _ symbol: String, open: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .labelStyle(.iconOnly)
                .frame(width: 44, height: 44)
        }
        .buttonStyle(.borderless)
        .foregroundStyle(open ? Color.accentColor : Color.primary)
        .accessibilityAddTraits(open ? .isSelected : [])
    }
}

/// Menus: the front app's menu bar as a system menu (MacMenuTrigger runs the UIKit pull-down with
/// deferred elements). Disabled when the front app has no menus or the Mac is locked.
struct SessionMenusButton: View {
    @ObservedObject var client: StreamClient
    let onOpen: () -> Void
    let onClose: () -> Void
    @State private var open = false

    private var enabled: Bool { client.connected && client.menus.hasMenus && client.lockWhy == nil }

    var body: some View {
        Label("Menus", systemImage: MacMenuButton.symbol)
            .labelStyle(.iconOnly)
            .frame(width: 44, height: 44)
            .foregroundStyle(!enabled ? Color.secondary : (open ? Color.accentColor : Color.primary))
            .opacity(enabled ? 1 : 0.5)
            .accessibilityHidden(true)
            .overlay {
                if enabled {
                    MacMenuTrigger(client: client, open: $open, onOpen: onOpen, onClose: onClose)
                        .frame(width: 44, height: 44)
                }
            }
    }
}

/// Decks: pick a deck, fire one of its commands, Show Deck Row, Edit Decks….
struct DecksMenu: View {
    @ObservedObject var client: StreamClient
    @ObservedObject private var store = DeckStore.shared
    @AppStorage(SessionPreferences.showDeckRow) private var showDeckRow = true
    @AppStorage(SessionPreferences.haptics) private var haptics = true
    let editDecks: () -> Void
    var onTouch: () -> Void = {}

    var body: some View {
        Menu {
            Picker("Deck", selection: Binding(get: { store.current.id }, set: { onTouch(); store.select($0) })) {
                ForEach(store.decks) { Text($0.displayName).tag($0.id) }
            }
            Section(store.current.displayName) {
                ForEach(store.current.controls) { command in
                    Button {
                        onTouch()
                        command.send(via: client, haptics: haptics)
                        DeckRowTip.used = true
                    } label: {
                        Text(command.displayTitle)
                        Text(command.chordLabel)
                    }
                    .disabled(command.usage == nil || !client.connected)
                }
            }
            Section {
                Toggle("Show Deck Row", isOn: $showDeckRow)
                Button("Edit Decks…", systemImage: "pencil", action: editDecks)
            }
        } label: {
            Label("Decks", systemImage: "square.stack")
                .labelStyle(.iconOnly)
                .frame(width: 44, height: 44)
        }
        .simultaneousGesture(TapGesture().onEnded { onTouch() })
        .menuOrder(.fixed)
    }
}

/// More: Tracking, Actual Size (while zoomed), Mac Display (with several), Back Screen (iPhone Duo),
/// Picture Only (iPhone and iPad in portrait), Settings…. The mirrors are bound to the settings.
struct MoreMenu: View {
    @ObservedObject var client: StreamClient
    @ObservedObject var zoom: StreamZoomModel
    let arrangement: SessionArrangement
    let openSettings: () -> Void
    var onTouch: () -> Void = {}
    @AppStorage(SessionPreferences.tracking) private var tracking = ScreenTrackingMode.trackpad.rawValue
    @AppStorage(BackScreenMode.key) private var backScreen = BackScreenMode.off.rawValue
    @AppStorage(SessionPreferences.showTrackpadArea) private var showTrackpadArea = false
    @Environment(\.duoEnvironment) private var duo

    var body: some View {
        Menu {
            Picker(selection: Binding(get: { tracking }, set: { onTouch(); tracking = $0 })) {
                Label("Touch", systemImage: "hand.point.up.left").tag(ScreenTrackingMode.direct.rawValue)
                Label("Trackpad", systemImage: "rectangle.and.hand.point.up.left").tag(ScreenTrackingMode.trackpad.rawValue)
            } label: {
                Label("Tracking", systemImage: "cursorarrow.motionlines")
            }
            .pickerStyle(.menu)
            if zoom.zoom.scale > 1.01 {
                Button("Actual Size", systemImage: "1.magnifyingglass") { zoom.animate(to: StreamZoom()) }
            }
            if let shown = client.settings.displayed, let modes = client.settings.host?.displayModes, modes.count > 1 {
                Picker(selection: Binding(
                    get: { shown.displayMode ?? "native" },
                    set: { client.changeSettings(HostSettingsChange(displayMode: $0)) })) {
                    ForEach(modes) { Text($0.label).tag($0.id) }
                } label: {
                    Label("Mac Display", systemImage: "display")
                }
                .pickerStyle(.menu)
            }
            if duo.hinge != .unknown {
                Picker(selection: Binding(get: { BackScreenMode.stored(backScreen).rawValue }, set: { onTouch(); backScreen = $0 })) {
                    ForEach(BackScreenMode.allCases) { Text($0.title).tag($0.rawValue) }
                } label: {
                    Label("Back Screen", systemImage: "iphone.gen3")
                }
                .pickerStyle(.menu)
            }
            Toggle(isOn: Binding(get: { showTrackpadArea }, set: { onTouch(); showTrackpadArea = $0 })) {
                Label("Show Trackpad Area", systemImage: "rectangle.bottomthird.inset.filled")
            }
            Divider()
            Button("Settings…", systemImage: "gearshape", action: openSettings)
        } label: {
            Label("More", systemImage: "ellipsis.circle")
                .labelStyle(.iconOnly)
                .frame(width: 44, height: 44)
        }
        .simultaneousGesture(TapGesture().onEnded { onTouch() })
        .menuOrder(.fixed)
    }
}

// MARK: - DeckRow

/// The commands of the deck in use, a tap sends one at once.
struct DeckRow: View {
    @ObservedObject var client: StreamClient
    @ObservedObject private var store = DeckStore.shared
    @AppStorage(SessionPreferences.haptics) private var haptics = true
    let addCommand: () -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                if store.current.controls.isEmpty {
                    Button("Add Command", systemImage: "plus", action: addCommand)
                        .buttonStyle(.bordered)
                } else {
                    ForEach(store.current.controls) { command in
                        Button {
                            command.send(via: client, haptics: haptics)
                            DeckRowTip.used = true
                        } label: {
                            HStack(spacing: 6) {
                                Text(command.displayTitle)
                                Text(command.chordLabel).foregroundStyle(.secondary)
                            }
                            .font(.subheadline)
                            .lineLimit(1)
                        }
                        .buttonStyle(.bordered)
                        .disabled(command.usage == nil || !client.connected)
                        .accessibilityLabel("\(command.displayTitle), \(command.chordLabel)")
                    }
                }
            }
            .padding(.horizontal, 8)
        }
        .frame(height: 44)
    }
}

// MARK: - KeyRow

/// esc, tab, ctrl, opt, cmd, shift, and the four arrows from 600 pt. Modifiers latch for the next
/// key; a double tap locks one until tapped again. esc, tab and the arrows repeat while held.
struct SessionKeyRow: View {
    let arrows: Bool
    @Binding var latched: KeyModifiers
    @Binding var locked: KeyModifiers
    let send: (InputEvent) -> Void
    var dismissKeyboard: (() -> Void)? = nil
    @State private var heldCap = HeldCap()
    @State private var lastTap: (flag: UInt64, at: Double)? = nil

    var body: some View {
        HStack(spacing: 6) {
            cap("esc", HIDKey.escape, label: "Escape")
            cap("tab", HIDKey.tab, label: "Tab")
            modifier("ctrl", .control, label: "Control")
            modifier("opt", .option, label: "Option")
            modifier("cmd", .command, label: "Command")
            modifier("shift", .shift, label: "Shift")
            if arrows {
                arrow("arrow.left", HIDKey.leftArrow, label: "Left arrow")
                arrow("arrow.down", HIDKey.downArrow, label: "Down arrow")
                arrow("arrow.up", HIDKey.upArrow, label: "Up arrow")
                arrow("arrow.right", HIDKey.rightArrow, label: "Right arrow")
            }
            if let dismissKeyboard {
                Button(action: dismissKeyboard) {
                    Image(systemName: "keyboard.chevron.compact.down")
                        .font(.body)
                        .frame(minWidth: 36, minHeight: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Hide Keyboard")
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 44)
        .onDisappear { heldCap.releaseAll().forEach(send) }
    }

    private func cap(_ title: String, _ usage: UInt16, label: String) -> some View {
        HeldKey(down: { touch(usage, down: $0) }, action: { activate(usage) }) {
            Text(title).font(.subheadline).lineLimit(1).minimumScaleFactor(0.7)
        }
        .accessibilityLabel(label)
    }

    private func arrow(_ symbol: String, _ usage: UInt16, label: String) -> some View {
        HeldKey(down: { touch(usage, down: $0) }, action: { activate(usage) }) {
            Image(systemName: symbol)
        }
        .accessibilityLabel(label)
    }

    private func modifier(_ title: String, _ flag: KeyModifiers, label: String) -> some View {
        let on = latched.contains(flag) || locked.contains(flag)
        return Toggle(isOn: Binding(get: { on }, set: { _ in tapModifier(flag) })) {
            Text(title).font(.subheadline).lineLimit(1).minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .toggleStyle(.button)
        .buttonStyle(.bordered)
        .accessibilityLabel(locked.contains(flag) ? "\(label), locked" : (on ? "\(label), held for the next key" : label))
    }

    /// One tap latches or releases; a second tap within 0.35 s locks.
    private func tapModifier(_ flag: KeyModifiers) {
        let now = ProcessInfo.processInfo.systemUptime
        if locked.contains(flag) {
            locked.remove(flag); latched.remove(flag); lastTap = nil
            return
        }
        if let last = lastTap, last.flag == flag.rawValue, now - last.at < 0.35 {
            locked.insert(flag); latched.insert(flag); lastTap = nil
            return
        }
        latched.formSymmetricDifference(flag)
        lastTap = (flag.rawValue, now)
    }

    private func touch(_ usage: UInt16, down: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        guard down else { heldCap.touchUp(usage, at: now).forEach(send); return }
        let events = heldCap.touchDown(usage, latched: latched, at: now)
        events.forEach(send)
        if HeldCap.spendsLatch(events) { latched = locked }
    }

    private func activate(_ usage: UInt16) {
        let events = heldCap.activated(usage, latched: latched, at: ProcessInfo.processInfo.systemUptime)
        events.forEach(send)
        if HeldCap.spendsLatch(events) { latched = locked }
    }
}

/// A `.bordered` cap that also reports when a finger goes down and up on it (the key stays down on
/// the Mac meanwhile, so the Mac repeats it).
private struct HeldKey<Content: View>: View {
    let down: (Bool) -> Void
    let action: () -> Void
    @ViewBuilder let content: () -> Content
    @GestureState private var pressed = false

    var body: some View {
        Button(action: action) {
            content().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .buttonStyle(.bordered)
        .simultaneousGesture(DragGesture(minimumDistance: 0).updating($pressed) { _, state, _ in state = true })
        .onChange(of: pressed) { _, isDown in down(isDown) }
    }
}

// MARK: - WindowGrid

/// The Mac's open windows: a thumbnail and the app's name; a tap shows the window, a long press
/// offers Close Window and Hide App.
struct WindowGrid: View {
    @ObservedObject var client: StreamClient
    let showApps: () -> Void

    var body: some View {
        if client.windows.isEmpty {
            ContentUnavailableView {
                Label("No Open Windows", systemImage: "macwindow")
            } actions: {
                Button("Show Apps", action: showApps)
            }
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 132, maximum: 160), spacing: 8)], spacing: 8) {
                ForEach(client.windows) { window in
                    tile(window)
                }
            }
        }
    }

    private func tile(_ window: WindowInfo) -> some View {
        let shown = client.active == .window(window.id)
        return Button {
            client.select(.window(window.id))
        } label: {
            VStack(spacing: 4) {
                thumbnail(window)
                    .frame(width: 132, height: 82)
                    .clipShape(.rect(cornerRadius: 7))
                Text(window.appName)
                    .font(.caption2)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .padding(4)
            .background(shown ? AnyShapeStyle(.tint.opacity(0.25)) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Close Window", systemImage: "xmark") { client.command(.close, window: window.id) }
            Button("Hide App", systemImage: "eye.slash") { hide(window) }
        }
        .accessibilityLabel("\(window.appName): \(window.title)")
        .accessibilityAddTraits(shown ? [.isButton, .isSelected] : .isButton)
    }

    @ViewBuilder private func thumbnail(_ window: WindowInfo) -> some View {
        if let image = client.thumbnails[window.id] {
            Image(uiImage: image).resizable().aspectRatio(contentMode: .fill)
        } else {
            ZStack {
                Color(.secondarySystemGroupedBackground)
                AppIcon(image: client.icons[window.bundleID], name: window.appName, size: 28, radius: 7, fontSize: 11)
            }
        }
    }

    /// Hide App: the window's app comes to the front on the Mac, then ⌘H hides it.
    private func hide(_ window: WindowInfo) {
        client.select(.window(window.id))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            if let h = HIDKey.usage(for: "h") {
                KeyChord.press(h, with: .command).forEach { client.sendFromKeyRow($0) }
            }
        }
    }
}

// MARK: - Stage states

/// The one state the Stage shows over the letterbox, if any (Stage page).
enum StageState: Equatable {
    case connecting(String)
    case reconnecting
    case didNotAnswer(String)
    case starting
    case pickWindow
    case locked(String, unlocking: Bool)
    case captureProblem(String, String)
}

struct StageStateView: View {
    let state: StageState
    let retrying: Bool
    let cancel: () -> Void
    let tryAgain: () -> Void
    let leave: () -> Void
    let showApps: () -> Void
    let showKeyboard: () -> Void
    let retryPicture: () -> Void

    var body: some View {
        content
            .foregroundStyle(.white)
            .environment(\.colorScheme, .dark)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(state == .reconnecting ? Color.black.opacity(0.55) : Color.black)
    }

    @ViewBuilder private var content: some View {
        switch state {
        case .connecting(let mac):
            ContentUnavailableView {
                Label { Text("Connecting to \(mac)…") } icon: { ProgressView() }
            } actions: {
                Button("Cancel", action: cancel).buttonStyle(.bordered)
            }
        case .reconnecting:
            ContentUnavailableView {
                Label { Text("Reconnecting…") } icon: { ProgressView() }
            }
        case .didNotAnswer(let mac):
            ContentUnavailableView {
                Label("\(mac) Did Not Answer", systemImage: "wifi.exclamationmark")
            } description: {
                Text("Check that \(mac) is awake and DuoDeck Host is open.")
            } actions: {
                Button("Try Again", action: tryAgain).buttonStyle(.borderedProminent)
                Button("Macs", action: leave).buttonStyle(.bordered)
            }
        case .starting:
            ContentUnavailableView {
                Label { Text("Starting the picture…") } icon: { ProgressView() }
            }
        case .pickWindow:
            ContentUnavailableView {
                Label("Pick a Window", systemImage: "macwindow.on.rectangle")
            } description: {
                Text("Choose what to show here.")
            } actions: {
                Button("Show Apps", action: showApps).buttonStyle(.borderedProminent)
            }
        case .locked(let title, let unlocking):
            ContentUnavailableView {
                if unlocking {
                    Label { Text(title) } icon: { ProgressView() }
                } else {
                    Label(title, systemImage: "lock.fill")
                }
            } actions: {
                if !unlocking { Button("Show Keyboard", action: showKeyboard).buttonStyle(.bordered) }
            }
        case .captureProblem(let title, let detail):
            ContentUnavailableView {
                Label(title, systemImage: "display.trianglebadge.exclamationmark")
            } description: {
                Text(detail)
            } actions: {
                Button("Try Again", action: retryPicture)
                    .buttonStyle(.borderedProminent)
                    .disabled(retrying)
            }
        }
    }
}

// MARK: - Stage overlays

/// Zoom factor: a glass capsule at the picture's top trailing corner while zoomed; a tap returns
/// to actual size.
struct ZoomFactorBadge: View {
    @ObservedObject var zoom: StreamZoomModel

    var body: some View {
        if zoom.zoom.scale > 1.01 {
            Button {
                zoom.animate(to: StreamZoom())
            } label: {
                Text(String(format: "%.1f×", zoom.zoom.scale))
                    .font(.caption.monospacedDigit())
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .floatingGlass(in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(8)
            .accessibilityLabel("Zoomed \(String(format: "%.1f", zoom.zoom.scale)) times. Actual size")
        }
    }
}
