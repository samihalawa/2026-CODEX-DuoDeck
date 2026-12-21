import SwiftUI
import UIKit

// The three control pages of Settings: Pointer & Gestures (`settings/pointer`), Keyboard
// (`settings/keyboard`) and Layout (`settings/layout`). Each setting has its one home here; Tracking,
// Show Deck Row, Back Screen and Picture Only have mirrors in the session's menus bound to the same keys.

/// Pointer & Gestures (PointerGesturesScreen). The hold before zoom is fixed at 0.5 s by the app.
struct PointerGesturesView: View {
    @AppStorage(SessionPreferences.tracking) private var tracking = ScreenTrackingMode.trackpad.rawValue
    @AppStorage(SessionPreferences.pointerSpeed) private var speed = 1.25
    @AppStorage(StreamClient.reverseScrollKey) private var reverseScroll = false
    @AppStorage(SessionPreferences.holdToZoom) private var holdToZoom = true
    @AppStorage(StreamClient.gesturesKey) private var gestures = true
    @AppStorage(SessionPreferences.haptics) private var haptics = true

    var body: some View {
        List {
            Section {
                Picker("Tracking", selection: $tracking) {
                    Text("Touch").tag(ScreenTrackingMode.direct.rawValue)
                    Text("Trackpad").tag(ScreenTrackingMode.trackpad.rawValue)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            } header: {
                Text("Tracking")
            } footer: {
                Text(tracking == ScreenTrackingMode.trackpad.rawValue
                     ? "Trackpad: slide anywhere to move the pointer."
                     : "Touch: tap the picture where you want to click.")
            }
            Section("Pointer Speed") {
                Slider(value: $speed, in: 0.65...2.3) {
                    Text("Pointer Speed")
                } minimumValueLabel: {
                    Image(systemName: "cursorarrow")
                } maximumValueLabel: {
                    Image(systemName: "hand.draw")
                }
                .accessibilityValue(String(format: "%.2f times", speed))
            }
            Section {
                Toggle("Natural Scrolling", isOn: Binding(get: { !reverseScroll }, set: { reverseScroll = !$0 }))
                Toggle("Hold to Zoom", isOn: $holdToZoom)
                Toggle("Three-Finger Gestures", isOn: $gestures)
                Toggle("Haptics", isOn: $haptics)
            } header: {
                Text("Gestures")
            } footer: {
                Text("Every gesture is listed in Help, under Gestures.")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Pointer & Gestures")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Keyboard (KeyboardSettingsScreen). DuoDeck uses the system keyboard and nothing else.
struct KeyboardSettingsView: View {
    @AppStorage(SessionPreferences.keepPictureAboveKeyboard) private var keepAbove = true
    @AppStorage(SessionPreferences.keyRow) private var keyRow = true

    var body: some View {
        List {
            Section {
                Toggle("Keep Picture Above Keyboard", isOn: $keepAbove)
                Toggle("Key Row", isOn: $keyRow)
            } footer: {
                Text("The key row adds esc, tab, ctrl, opt, cmd and shift above the keyboard.")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Keyboard")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Layout (LayoutSettingsScreen). The app sizes the bar, the picture and the controls itself.
struct LayoutSettingsView: View {
    @AppStorage(SessionPreferences.showDeckRow) private var showDeckRow = true
    @AppStorage(SessionPreferences.hideBarAutomatically) private var hideBar = SessionPreferences.hideBarAutomaticallyDefault
    @AppStorage(SessionPreferences.showTrackpadArea) private var showTrackpadArea = false
    @AppStorage(BackScreenMode.key) private var backScreen = BackScreenMode.off.rawValue
    @AppStorage(BackMirrorStyle.key) private var mirrorStyle = BackMirrorStyle.smart.rawValue
    @Environment(\.duoEnvironment) private var duo

    private var isDuo: Bool { duo.hinge != .unknown }

    var body: some View {
        List {
            Section {
                Toggle("Show Trackpad Area", isOn: $showTrackpadArea)
                Toggle("Show Deck Row", isOn: $showDeckRow)
                Toggle("Hide Bar Automatically", isOn: $hideBar)
            } footer: {
                Text(isDuo
                     ? "The Mac fills the screen by default. Show Trackpad Area keeps a trackpad below the picture; in L-shape (half-folded upright) it appears automatically."
                     : "The Mac fills the screen by default. Turn on Show Trackpad Area to keep a dedicated trackpad below the picture.")
            }
            if isDuo {
                Section {
                    Picker("Back Screen", selection: Binding(get: { BackScreenMode.stored(backScreen) },
                                                              set: { backScreen = $0.rawValue })) {
                        ForEach(BackScreenMode.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.menu)
                    if BackScreenMode.stored(backScreen) == .mirror {
                        Picker("Mirror Style", selection: Binding(get: { BackMirrorStyle.stored(mirrorStyle) },
                                                                  set: { mirrorStyle = $0.rawValue })) {
                            ForEach(BackMirrorStyle.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.menu)
                    }
                } header: {
                    Text("iPhone Duo")
                } footer: {
                    Text("What the outer screen shows while the Duo is open.")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Layout")
        .navigationBarTitleDisplayMode(.inline)
    }
}
