import SwiftUI
import UIKit
import StreamProtocol

// The pages of the Mac's section of Settings (`settings/display`, `settings/connection`,
// `settings/connection/pair`): only in a session. Changes to the Mac's settings flow through the
// host settings ledger, so pending values and refusals stay authoritative.

// MARK: - Display & Sound

/// Display & Sound (DisplaySoundScreen): Quality, Mac Display, Fit to This Device with Text Size,
/// Play Mac Sound Here. DuoDeck chooses bitrate, resolution, frame rate and encoder from Quality; the
/// one place to override them is DuoDeck Host › Streaming on the Mac.
struct DisplaySoundView: View {
    @ObservedObject var client: StreamClient
    /// Two seconds on this connection and still no state: the Mac runs a DuoDeck Host without settings.
    @State private var olderMac = false

    private var mac: String { client.macName.isEmpty ? "the Mac" : client.macName }

    var body: some View {
        let state = client.settings.host
        let shown = client.settings.displayed
        let arriving = shown == nil && !olderMac
        List {
            Section {
                LabeledContent("Quality") {
                    if arriving {
                        ProgressView()
                    } else if let shown {
                        Menu {
                            ForEach(Self.presets, id: \.id) { preset in
                                Button { apply(preset.id) } label: {
                                    if Self.presetID(shown) == preset.id {
                                        Label(preset.title, systemImage: "checkmark")
                                    } else {
                                        Text(preset.title)
                                    }
                                }
                            }
                        } label: {
                            Text(Self.title(Self.presetID(shown)))
                        }
                    } else {
                        Text("–").foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Picture")
            } footer: {
                if client.remoteRoute != nil {
                    Text("Away from home, \(mac) uses its Quality When Away to save data.")
                }
            }

            Section {
                if let shown, let modes = state?.displayModes, modes.count > 1 {
                    Picker("Mac Display", selection: binding(shown.displayMode ?? "native") { HostSettingsChange(displayMode: $0) }) {
                        Text("Mac Default").tag("native")
                        ForEach(modes.filter { $0.id != "native" }) { option in
                            Text(option.detail.map { "\(option.label) (\($0))" } ?? option.label).tag(option.id)
                        }
                    }
                    .pickerStyle(.menu)
                }
                let fitAvailable = state.map { $0.virtualDisplayAvailable || (shown?.virtualDisplay ?? false) } ?? false
                Toggle(isOn: binding(shown?.virtualDisplay ?? false) { HostSettingsChange(virtualDisplay: $0) }) {
                    HStack {
                        Text("Fit to This Device")
                        if arriving || client.settings.pendingSince(.virtualDisplay) != nil { ProgressView() }
                    }
                }
                .disabled(shown == nil || !fitAvailable)
                if shown?.virtualDisplay == true {
                    textSize
                }
            } header: {
                Text("Display")
            } footer: {
                if olderMac && shown == nil {
                    Text("Update DuoDeck Host on \(mac) to change Fit to This Device.")
                } else if let state, !state.virtualDisplayAvailable, shown?.virtualDisplay != true {
                    Text(state.virtualDisplayNote ?? "Update DuoDeck Host on \(mac) to change Fit to This Device.")
                } else {
                    Text("Your Mac’s display takes the shape of this screen while you are connected.")
                }
            }

            Section {
                Toggle("Play Mac Sound Here", isOn: Binding(
                    get: { shown?.sendAudio == true && !client.soundMuted },
                    set: { on in
                        if on, shown?.sendAudio != true { client.changeSettings(HostSettingsChange(sendAudio: true)) }
                        client.setSoundMuted(!on)
                    }))
                .disabled(shown?.sendAudio == nil)
            } header: {
                Text("Sound")
            } footer: {
                if shown != nil, shown?.sendAudio == nil {
                    Text("Update DuoDeck Host on \(mac) to change Play Mac Sound Here.")
                }
            }

            if let problem = client.settingsProblem {
                Section {
                    Callout(tone: .warning, title: problem)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Display & Sound")
        .navigationBarTitleDisplayMode(.inline)
        .sensoryFeedback(.warning, trigger: client.settingsRefusals)
        .onChange(of: client.settingsRefusals) { _, _ in
            AccessibilityNotification.Announcement("\(mac) kept its setting").post()
        }
        .task(id: client.connectedAt) {
            olderMac = false
            let elapsed = client.connectedAt.map { Date().timeIntervalSince($0) } ?? 0
            if elapsed < 2 { try? await Task.sleep(for: .seconds(2 - elapsed)) }
            if !Task.isCancelled { olderMac = true }
        }
    }

    /// Text Size (a `Slider`, small A to large A): the Mac window's text size while fitted, the
    /// detents the bar's Aa had. Applies only while a window streams.
    private var textSize: some View {
        let steps = TextScale.detents(offered: client.textScaleOffersOff)
        let position = TextScale.position(of: client.textScale, offered: client.textScaleOffersOff)
        let index = Double(steps.firstIndex(of: position) ?? steps.firstIndex(of: 1.0) ?? 0)
        return Slider(value: Binding(get: { index }, set: { value in
            let i = min(max(Int(value.rounded()), 0), steps.count - 1)
            client.textScale = TextScale.scale(at: steps[i])
        }), in: 0...Double(max(steps.count - 1, 1)), step: 1) {
            Text("Text Size")
        } minimumValueLabel: {
            Image(systemName: "textformat.size.smaller")
        } maximumValueLabel: {
            Image(systemName: "textformat.size.larger")
        }
        .disabled(!client.textScaleSelectable)
        .accessibilityValue(TextScale.spoken(at: position))
    }

    /// Shows the value the page displays; moving the control sends that one field.
    private func binding<V>(_ value: V, _ change: @escaping (V) -> HostSettingsChange) -> Binding<V> {
        Binding(get: { value }, set: { client.changeSettings(change($0)) })
    }

    private static let presets: [(id: String, title: String)] = [("smooth", "Smooth"), ("balanced", "Balanced"), ("crisp", "Crisp")]

    private static func title(_ id: String) -> String {
        presets.first(where: { $0.id == id })?.title ?? "Custom"
    }

    /// The Display & Sound row's value at the Settings root.
    static func qualityTitle(_ client: StreamClient) -> String {
        client.settings.displayed.map { title(presetID($0)) } ?? ""
    }

    static func presetID(_ shown: StreamSettings) -> String {
        guard shown.maxFPS == 60 else { return "custom" }
        if shown.bitrate == QualityPreset.efficient.rawValue && shown.captureScale == 1 && shown.prioritizeSpeed { return "smooth" }
        if shown.bitrate == QualityPreset.balanced.rawValue && shown.captureScale == 1 && !shown.prioritizeSpeed { return "balanced" }
        if shown.bitrate == QualityPreset.high.rawValue && shown.captureScale == 2 && !shown.prioritizeSpeed { return "crisp" }
        return "custom"
    }

    /// Choosing a preset replaces the Mac's custom values.
    private func apply(_ id: String) {
        switch id {
        case "smooth": client.changeSettings(HostSettingsChange(maxFPS: 60, bitrate: QualityPreset.efficient.rawValue, captureScale: 1, prioritizeSpeed: true))
        case "balanced": client.changeSettings(HostSettingsChange(maxFPS: 60, bitrate: QualityPreset.balanced.rawValue, captureScale: 1, prioritizeSpeed: false))
        case "crisp": client.changeSettings(HostSettingsChange(maxFPS: 60, bitrate: QualityPreset.high.rawValue, captureScale: 2, prioritizeSpeed: false))
        default: break
        }
    }
}

// MARK: - Connection

/// Connection (ConnectionScreen): the only page about the link and its figures.
struct ConnectionView: View {
    @ObservedObject var client: StreamClient
    @Binding var path: [SettingsRoute]
    @AppStorage(DiagnosticsReadout.key) private var showStatistics = false

    private var mac: String { client.macName.isEmpty ? "the Mac" : client.macName }
    private var device: String { StreamClient.deviceWord }

    var body: some View {
        List {
            macSection
            routeChoiceSection
            Section {
                let stream = client.settings.host?.stream
                LabeledContent("Picture", value: stream.map { "\($0.width) × \($0.height) · \($0.fps) fps" } ?? "–")
                LabeledContent("Data", value: stream.map { "\($0.mbps) Mbps" } ?? "–")
                LabeledContent("Delay", value: client.linkStats?.rtt.map { "\($0.median) ms" } ?? "–")
            } header: {
                Text("Now")
            } footer: {
                if client.slowLink { Text("The connection is weak. Quality was lowered to keep up.") }
            }
            .monospacedDigit()
            Section {
                Toggle("Show Statistics on Picture", isOn: $showStatistics)
            }
            if let shown = client.settings.displayed, let direct = shown.directWireless {
                let locked = Self.directLock(remote: client.remoteRoute != nil,
                                             takes: client.settings.host?.takesDirectWireless ?? true, mac: mac)
                Section {
                    Toggle("Direct Connection", isOn: Binding(get: { direct },
                                                              set: { client.changeSettings(HostSettingsChange(directWireless: $0)) }))
                        .disabled(locked != nil)
                } footer: {
                    Text(locked ?? "Like AirDrop, for when there is no Wi\u{2011}Fi.")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Connection")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { client.setProbingNearbyForPicker(true) }
        .onDisappear { client.setProbingNearbyForPicker(false) }
    }

    @ViewBuilder private var routeChoiceSection: some View {
        let options: [(pref: DiscoveryPolicy.RoutePreference, title: String, detail: String?)] = [
            (.automatic, "Automatic", nil),
            (.direct, "Direct Wireless", "AWDL peer\u{2011}to\u{2011}peer, like AirDrop"),
            (.local, "Local Wi\u{2011}Fi or Wired", nil),
            (.internet, "Internet", nil)
        ].filter { item in
            switch item.pref {
            case .automatic: return true
            case .direct: return client.canUseDirectRoute || client.routePreference == .direct
            case .local: return client.canUseLocalRoute || client.routePreference == .local
            case .internet: return client.canUseInternetRoute || client.routePreference == .internet
            }
        }
        if options.count > 1 || client.routePreference != .automatic || client.routeSwitchError != nil {
            Section {
                ForEach(options, id: \.pref) { option in
                    Button {
                        client.selectRoutePreference(option.pref)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(option.title)
                                    .foregroundStyle(.primary)
                                if let detail = option.detail {
                                    Text(detail)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if client.switchingRoute == option.pref {
                                ProgressView()
                            } else if client.routePreference == option.pref {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(.tint)
                                    .fontWeight(.semibold)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .disabled(client.switchingRoute != nil && client.switchingRoute != option.pref)
                }
            } header: {
                Text("Use Connection")
            } footer: {
                if let err = client.routeSwitchError {
                    Text(err)
                } else if client.routePreference == .automatic {
                    Text("Automatically picks wired, Wi\u{2011}Fi, Direct Wireless, or Internet as available.")
                } else {
                    Text("Keeps your chosen connection without switching automatically.")
                }
            }
        }
    }

    /// ‹Mac›: Connection, then Paired and Away from Home, or Pair This iPhone… (DiscoveryPolicy.awayFromHome).
    @ViewBuilder private var macSection: some View {
        let info = client.macInfo
        let away = info.map {
            DiscoveryPolicy.awayFromHome(saved: client.macInfoSaved, remoteSession: client.remoteRoute != nil,
                                         remoteAccess: $0.remoteAccess, tlsAtHome: client.sessionAtHomeOverTLS)
        }
        Section {
            LabeledContent("Connection", value: Self.routeWord(client))
            switch away {
            case .paired?:
                if let date = pairedAt { LabeledContent("Paired", value: date.formatted(date: .abbreviated, time: .omitted)) }
                else { LabeledContent("Paired", value: "Yes") }
                LabeledContent("Away from Home", value: awayReady ? "Ready" : "Off on \(mac)")
            case .pairThisDevice?:
                NavigationLink(value: SettingsRoute.pair) { Text("Pair This \(device)…") }
            case .turnOnRemoteAccess?, nil:
                EmptyView()
            }
        } header: {
            Text(client.macName.isEmpty ? "Mac" : client.macName)
        } footer: {
            switch away {
            case .paired?:
                if awayReady {
                    Text("Away from home, DuoDeck reaches \(mac) \(client.remoteRoute?.phrase ?? info.map(Self.reach) ?? "through your VPN or the internet").")
                } else {
                    Text(Self.turnOnRemoteAccess(mac))
                }
            case .pairThisDevice?:
                Text("Pairing lets this \(device) reach \(mac) from other networks, and connect when \(mac) asks new devices for a code.")
            case .turnOnRemoteAccess?:
                Text(Self.turnOnRemoteAccess(mac))
            case nil:
                EmptyView()
            }
        }
    }

    private var awayReady: Bool { client.remoteRoute != nil || client.macInfo?.remoteAccess == true }

    private var pairedAt: Date? {
        guard let id = client.macInfo?.macID else { return nil }
        return client.savedMacs.first(where: { $0.macID == id })?.pairedAt
    }

    /// Wired, Wi-Fi, Direct or Away.
    static func routeWord(_ client: StreamClient) -> String {
        if client.remoteRoute != nil { return "Away" }
        return client.route?.word ?? ""
    }

    /// With Away from Home off on the Mac: how to reach it from other networks.
    static func turnOnRemoteAccess(_ mac: String) -> String {
        "To reach \(mac) from other networks, turn on Away from Home in DuoDeck Host on \(mac)."
    }

    /// "through Tailscale (mac-mini.tail1234.ts.net)": the first VPN or internet address the Mac
    /// gave; otherwise "through your VPN or the internet".
    static func reach(_ info: MacInfo) -> String {
        guard let a = info.addresses.first(where: { $0.kind == MacAddress.vpn || $0.kind == MacAddress.internet }) else {
            return "through your VPN or the internet"
        }
        if a.kind == MacAddress.internet { return "over the internet (\(a.host))" }
        let name = a.via.isEmpty || a.via.hasPrefix("VPN (") ? "your VPN" : a.via
        return "through \(name) (\(a.host))"
    }

    /// Why Direct Connection cannot be changed from here, or nil while it can.
    static func directLock(remote: Bool, takes: Bool, mac: String) -> String? {
        if remote { return "Change this on \(mac), or from a device near it." }
        if !takes { return "Change this on \(mac), or from a device paired with it." }
        return nil
    }
}

// MARK: - Pair This iPhone

/// Pair This iPhone… (`settings/connection/pair`): a page of the Settings panel, so it is in the
/// trailing pane, the lower half or the inspector, never on the fold. Opening it asks the Mac to show
/// its code (kind 21) and puts the keyboard away; the code is scanned or typed. A pairing here never
/// moves the session: the pairing connection closes and the session goes on. On "Paired" the page
/// returns to Connection after a moment.
struct PairThisDeviceView: View {
    @ObservedObject var client: StreamClient
    @Binding var path: [SettingsRoute]
    @State private var typed = !CodeScanner.isSupported
    @State private var code = ""
    @State private var asked = false
    @FocusState private var codeFocused: Bool

    private var mac: String { client.macName.isEmpty ? "your Mac" : client.macName }
    private var working: Bool { if case .working = client.pairing { return true }; return false }

    var body: some View {
        List {
            Section {
                Text(client.overlayAskLine ?? "\(mac) is showing a code.")
                if CodeScanner.isSupported {
                    Picker("Pairing method", selection: Binding(get: { typed }, set: { value in
                        client.pairing = .idle
                        codeFocused = false
                        typed = value
                    })) {
                        Text("Scan Code").tag(false)
                        Text("Enter Code").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .disabled(working)
                }
            }
            Section {
                if typed {
                    TextField(PairingCodeInput.placeholder, text: $code)
                        .font(.title3.monospacedDigit())
                        .keyboardType(PairingField.codeKeyboard)
                        .textContentType(.oneTimeCode)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.go)
                        .focused($codeFocused)
                        .disabled(working)
                        .onChange(of: code) { _, next in
                            let formatted = PairingCodeInput.grouped(next)
                            if formatted != code { code = formatted }
                            if PairingCodeInput.isComplete(formatted) { pairTyped() }
                        }
                        .onSubmit(pairTyped)
                } else if !working {
                    CodeScanner(mode: CodeScanner.currentMode,
                                onLink: { client.scanned($0, tapped: $1, overlay: true) },
                                retryNeedsTap: client.scanRetryNeedsTap, mac: mac, short: true)
                        .listRowInsets(EdgeInsets())
                }
            } footer: {
                Text(typed ? "The 12-digit code is shown on \(mac)." : "Point the camera at the code on \(mac).")
            }
            status
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Pair This \(StreamClient.deviceWord)")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            // The keyboard goes first, so no key reaches the Mac while the code is typed here.
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            if !asked, client.connected {
                asked = true
                client.cancelPairing()
                client.requestPairingCode(mac: mac)
            }
        }
        .onDisappear {
            // Back before pairing: a code the Mac showed for this ask is withdrawn.
            if case .paired = client.pairing { return }
            client.cancelPairing()
            client.endOverlayAsk(withdraw: true)
        }
        .task(id: client.pairing) {
            guard case .paired = client.pairing else { return }
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled else { return }
            client.pairing = .idle
            client.endOverlayAsk(withdraw: false)
            if path.last == .pair { path.removeLast() }
        }
    }

    private func pairTyped() {
        guard !working, PairingCodeInput.isComplete(code) else { return }
        codeFocused = false
        client.pairOverlayTyped(code: code, mac: mac)
    }

    @ViewBuilder private var status: some View {
        switch client.pairing {
        case .working(let text):
            Section { Callout(tone: .info, title: text, loading: true) }
        case .paired:
            Section { Callout(tone: .success, title: "This \(StreamClient.deviceWord) is paired with \(mac)") }
        case .failed(let problem):
            Section { Callout(tone: .error, title: "That code did not work", text: problem.text) }
        case .idle:
            EmptyView()
        }
    }
}

// MARK: - Statistics on the picture

/// The one-line readout on the Stage, behind Connection › Show Statistics on Picture:
/// "58 fps · age 9 ms · rtt 7 ms · 3024×1898", orange while the link is weak. It never takes a touch.
struct DiagnosticsReadout: View {
    static let key = "DuoDeck.showReadout"
    @ObservedObject var client: StreamClient
    @AppStorage(DiagnosticsReadout.key) private var shown = false

    var body: some View {
        if shown, client.connected {
            let stats = client.linkStats
            let size = client.videoSize == .zero ? "no video" : "\(Int(client.videoSize.width))×\(Int(client.videoSize.height))"
            let age = stats?.frameAge.map { "\($0.median) ms" } ?? "–"
            let rtt = stats?.rtt.map { "\($0.median) ms" } ?? "–"
            Text("\(stats?.fps ?? 0) fps · age \(age) · rtt \(rtt) · \(size)")
                .font(.caption2.monospaced().monospacedDigit())
                .foregroundStyle(client.slowLink ? .white : .primary)
                .lineLimit(1)
                .padding(.horizontal, Space.s2)
                .padding(.vertical, Space.s1)
                .background {
                    if client.slowLink {
                        Capsule(style: .continuous).fill(Color.orange)
                    } else {
                        Capsule(style: .continuous).fill(.ultraThinMaterial)
                    }
                }
                .padding(Space.s2)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

// MARK: - VoiceOver

/// Read by the clipboard chip's timer.
enum HostSettingsPanel {
    /// `UIAccessibility.isVoiceOverRunning`; DEBUG `-DuoDeckVoiceOver 1` says it is.
    static var voiceOverRunning: Bool {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "DuoDeckVoiceOver") { return true }
        #endif
        return UIAccessibility.isVoiceOverRunning
    }
}
