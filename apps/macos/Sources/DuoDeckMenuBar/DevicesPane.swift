import AppKit
import SwiftUI
import DuoDeckHostCore
import StreamProtocol

/// Settings › Devices, live: Ask for a code from new devices (Require pairing, which the model keeps
/// in the identity store beside the trust list, never in UserDefaults), the pairing window's switch
/// for screen sharing (in UserDefaults, HostSettings), and the paired devices from the host's status
/// (pushed, so nothing polls), with the model's actions.
struct LiveDevicesPane: View {
    let model: AppModel
    @Bindable var settings: HostSettings

    var body: some View {
        DevicesPane(status: model.coordinator?.status.snapshot.remote ?? RemoteStatus(),
                    connected: Set(model.presentation.devices.map(\.title)),
                    requirePairing: Binding(get: { settings.config.requirePairing }, set: { model.setRequirePairing($0) }),
                    showPairingWindowToScreenSharing: $settings.showPairingWindowToScreenSharing,
                    requirePairingProblem: model.requirePairingProblem,
                    actions: DevicesPane.Actions(pair: { model.pairDevice() },
                                                 remove: { model.removeDevice($0) },
                                                 rename: { model.renameDevice($0, to: $1) }))
    }
}

/// The Devices tab (HostSettingsWindow; docs/home-pairing-plan.md §6.1): the devices paired with this
/// Mac at home and from afar (one trust list), each Connected or when it last connected, with Details…,
/// Rename… and Remove… (which asks); Pair iPhone or iPad…; and the two switches, always visible. Values
/// in, actions out, so the previews can draw every state. Problems show in place, never in alerts.
struct DevicesPane: View {
    struct Actions {
        var pair: () -> Void = {}
        /// Nil when the device was removed; otherwise why it is still paired.
        var remove: (String) -> String? = { _ in nil }
        var rename: (String, String) -> Void = { _, _ in }
    }

    static let iosApp = URL(string: "https://apps.apple.com/app/id6832548998")!

    let status: RemoteStatus
    /// The names of the devices connected now, as the host lists them.
    var connected: Set<String> = []
    @Binding var requirePairing: Bool
    /// Screen Sharing and other remote desktop apps show the pairing window (off by default).
    @Binding var showPairingWindowToScreenSharing: Bool
    /// The last Require pairing change the identity store did not keep.
    var requirePairingProblem: AppModel.RequirePairingProblem?
    let actions: Actions
    /// "Last connected 2 minutes ago" counts from here (fixed in the previews).
    var now: Date?

    @State private var removedName: String?
    /// A Remove the keychain did not keep: the device's name and why.
    @State private var removeProblem: (name: String, reason: String)?

    /// Why devices can't connect at all: the identity (the key, the trust list) could not be used,
    /// so the home door has no listener. Nil when it works.
    private var unavailable: String? {
        if let problem = status.identityProblem { return problem }
        if case .unavailable(let why) = status.homeDoor { return why }
        return nil
    }

    var body: some View {
        Form {
            pairedDevices
            if let problem = unavailable {
                Section {
                    Warning("Devices can’t connect because DuoDeck Host couldn’t use its keychain key (\(withoutFullStop(problem))). Reopen DuoDeck Host and choose Always Allow if the keychain asks.")
                }
            } else if let p = requirePairingProblem {
                Section {
                    Warning(p.wanted
                            ? "A code is asked for until DuoDeck Host quits. The keychain couldn’t be updated (\(withoutFullStop(p.reason))). Try again."
                            : "A code is still asked for. The keychain couldn’t be updated (\(withoutFullStop(p.reason))). Try again.")
                }
            }
            Section {
                Toggle(isOn: $requirePairing) {
                    Text("Ask for a code from new devices")
                    Text("Pair each device once with this Mac’s code or over USB. Connections are encrypted.")
                }
                .disabled(unavailable != nil)
                if !requirePairing {
                    Warning("No code is asked for. Any device on your network can see and control this Mac.")
                }
                Toggle(isOn: $showPairingWindowToScreenSharing) {
                    Text("Show the pairing window to screen sharing")
                    Text("For setup through Screen Sharing or another remote desktop app. Anyone viewing that remote screen can read the code. Devices streaming this Mac never show it.")
                }
            }
        }
    }

    private var pairedDevices: some View {
        Section {
            if let removedName {
                Text("\(removedName) can no longer connect. To use it again, pair it again.")
            }
            if let removeProblem {
                Warning("\(removeProblem.name) is still paired: DuoDeck Host couldn’t update the keychain (\(withoutFullStop(removeProblem.reason))). Try again.")
            }
            if unavailable != nil {
                // The trust list lives with the key: unread, not empty.
                Text("Your paired devices show here once DuoDeck Host can use its key again.").foregroundStyle(.secondary)
            } else if status.paired.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "ipad.and.iphone")
                        .font(.title)
                        .foregroundStyle(.secondary)
                    Text("No Devices Yet").font(.headline)
                    Text("Get DuoDeck on your iPhone or iPad from the App Store, then pair it with this Mac.")
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    Link("DuoDeck on the App Store", destination: Self.iosApp)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }
            ForEach(status.paired) { device in
                PairedDeviceRow(device: device, connected: connected.contains(device.name), now: now,
                                remove: {
                                    // Said only once the keychain kept it: otherwise the device
                                    // would be trusted again at the next launch.
                                    if let reason = actions.remove(device.id) {
                                        removedName = nil
                                        removeProblem = (device.name, reason)
                                    } else {
                                        removedName = device.name
                                        removeProblem = nil
                                    }
                                },
                                rename: { actions.rename(device.id, $0) })
            }
            HStack {
                Spacer()
                Button("Pair iPhone or iPad…") { actions.pair() }
                    .buttonStyle(.borderedProminent)
                    .disabled(unavailable != nil)
            }
        } header: {
            Text("Paired Devices")
        } footer: {
            Footnote("A paired device can see and control this Mac on your network, nearby, and from afar while Away from Home is on. If one is lost, remove it here.")
        }
    }
}

/// One paired device: its name, Connected or when it last connected, and its menu: Details… (a
/// sheet), Rename… (a sheet with one field) and Remove…, which asks first.
struct PairedDeviceRow: View {
    let device: PairedDeviceSummary
    var connected = false
    let now: Date?
    let remove: () -> Void
    let rename: (String) -> Void

    @State private var showDetails = false
    @State private var renaming = false
    @State private var confirmRemove = false
    @State private var text = ""

    var body: some View {
        LabeledContent {
            Menu {
                Button("Details…") { showDetails = true }
                Button("Rename…") {
                    text = device.name
                    renaming = true
                }
                Divider()
                Button("Remove…", role: .destructive) { confirmRemove = true }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Details, rename, or remove \(device.name)")
            .accessibilityLabel("Options for \(device.name)")
        } label: {
            Text(shortDeviceName(device.name))
            Text(connected ? "Connected" : Self.lastConnection(device, now: now ?? Date()))
                .foregroundStyle(connected ? Color.green : Color.secondary)
        }
        .alert("Remove \(shortDeviceName(device.name))?", isPresented: $confirmRemove) {
            Button("Remove \(shortDeviceName(device.name))", role: .destructive, action: remove)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It will need a new code to connect again.")
        }
        .sheet(isPresented: $showDetails) {
            VStack(alignment: .leading, spacing: 12) {
                Text(device.name).font(.headline)
                Text(Self.detail(device, now: now ?? Date()))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("Done") { showDetails = false }
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(20)
            .frame(width: 380, alignment: .leading)
        }
        .sheet(isPresented: $renaming) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Rename \(shortDeviceName(device.name))").font(.headline)
                TextField("Name", text: $text)
                    .onSubmit(commitRename)
                HStack {
                    Spacer()
                    Button("Cancel") { renaming = false }
                        .keyboardShortcut(.cancelAction)
                    Button("Rename", action: commitRename)
                        .keyboardShortcut(.defaultAction)
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(20)
            .frame(width: 340)
        }
    }

    private func commitRename() {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        rename(name)
        renaming = false
    }

    private static func lastConnection(_ device: PairedDeviceSummary, now: Date) -> String {
        guard let seen = device.lastSeen else { return "Paired · not connected yet" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        formatter.dateTimeStyle = .named
        let when = now.timeIntervalSince(seen) < 60 ? "just now" : formatter.localizedString(for: seen, relativeTo: now)
        return "Last connected \(when)"
    }

    /// "Paired Sep 25 over the USB cable · last connected 2 minutes ago over Wi‑Fi", "Paired Sep 24
    /// with the QR code · last connected yesterday through Tailscale".
    static func detail(_ device: PairedDeviceSummary, now: Date) -> String {
        var out = "Paired \(day(device.pairedAt, now: now))"
        if let method = device.displayMethod { out += " \(method)" }
        if let seen = device.lastSeen {
            let formatter = RelativeDateTimeFormatter()
            formatter.unitsStyle = .full
            formatter.dateTimeStyle = .named
            let when = now.timeIntervalSince(seen) < 60 ? "just now" : formatter.localizedString(for: seen, relativeTo: now)
            out += " · last connected \(when)"
            if let route = device.lastRoute { out += " \(route)" }
        }
        return out
    }

    static func day(_ date: Date, now: Date) -> String {
        let sameYear = Calendar.current.component(.year, from: date) == Calendar.current.component(.year, from: now)
        return sameYear ? date.formatted(.dateTime.month(.abbreviated).day()) : date.formatted(.dateTime.month(.abbreviated).day().year())
    }
}
