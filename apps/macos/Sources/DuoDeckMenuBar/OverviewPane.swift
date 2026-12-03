import AppKit
import SwiftUI
import DuoDeckHostCore
import StreamProtocol

/// Settings › General (HostSettingsWindow): Set Up until a device has paired, then one status row;
/// Open at login and Share clipboard; Account; Updates.
struct GeneralPane: View {
    let model: AppModel
    @Bindable var settings: HostSettings
    var previewUpdates: UpdatePolicy.Pane?
    var previewClipboardAccess: ClipboardPolicy.MacAccess?
    var previewFirewall: FirewallRule.Verdict?
    var previewPresentation: StatusPresentation?
    var previewAllPermissionsGranted: Bool?
    /// The previews: whether a device has paired, instead of the host's trust list.
    var previewHasPaired: Bool?

    private var presentation: StatusPresentation { previewPresentation ?? model.presentation }
    private var screenRecording: Bool { previewAllPermissionsGranted ?? model.permissions.screenRecording }
    private var accessibility: Bool { previewAllPermissionsGranted ?? model.permissions.accessibility }
    private var hasPaired: Bool {
        previewHasPaired ?? !(model.coordinator?.status.snapshot.remote?.paired.isEmpty ?? true)
    }
    private var firewall: FirewallRule.Verdict? {
        guard let verdict = previewFirewall ?? model.coordinator?.status.snapshot.firewall, verdict.blocksDevices else { return nil }
        return verdict
    }

    var body: some View {
        Form {
            if hasPaired { status } else { setUp }

            Section {
                Toggle("Open at login", isOn: Binding(get: { model.loginItem.isOn }, set: { model.loginItem.set($0) }))
                    .disabled(!model.loginItem.available)
                if model.loginItem.needsApproval {
                    LabeledContent("macOS is waiting for your approval.") {
                        Button("Approve Login Item…") { model.loginItem.openSystemSettings() }
                    }
                }
                if let error = model.loginItem.error {
                    Text(error).foregroundStyle(.red)
                }
                ClipboardRows(shareClipboard: $settings.config.shareClipboard,
                              access: previewClipboardAccess ?? model.permissions.clipboardAccess,
                              allow: { model.permissions.allowClipboard() })
            }

            AccountSectionMac(model: model)

            if let preview = previewUpdates {
                UpdatesSection(pane: preview, automatic: .constant(true))
            } else {
                UpdatesSection(pane: model.updates.pane, offered: model.updates.offer.map { "\($0.version)" },
                               automatic: $settings.updateCheck,
                               actions: UpdatesSection.Actions(checkNow: { model.updates.checkNow() },
                                                               openRelease: { NSWorkspace.shared.open($0) }))
            }
        }
    }

    // MARK: Set Up

    /// Until the first device has paired: the two permissions and pairing, one prominent button at a
    /// time, the next step's. Each row turns to Allowed by itself (the pane re-reads permissions).
    private var setUp: some View {
        let next: Int = !screenRecording ? 0 : !accessibility ? 1 : 2
        return Section {
            SetUpRow(title: "Screen Recording", detail: "Shows your windows on your iPhone or iPad.",
                     done: screenRecording, button: "Allow…", prominent: next == 0) {
                model.permissions.requestScreenRecording()
            }
            SetUpRow(title: "Accessibility", detail: "Lets your taps and typing reach this Mac.",
                     done: accessibility, button: "Allow…", prominent: next == 1) {
                model.permissions.requestAccessibility()
            }
            LabeledContent {
                if next == 2 {
                    Button("Pair iPhone or iPad…") { model.pairDevice() }
                        .buttonStyle(.borderedProminent)
                        .disabled(!presentation.canPair)
                        .keyboardShortcut("p", modifiers: [.command, .shift])
                } else {
                    Button("Pair iPhone or iPad…") { model.pairDevice() }
                        .disabled(true)
                }
            } label: {
                Text("Pair a device")
                Text("Open DuoDeck on your iPhone or iPad, tap Add Mac and scan the code.")
            }
            if let firewall { FirewallRows(verdict: firewall) }
            attentionRows
        } header: {
            Text("Set Up")
        }
    }

    // MARK: Status

    /// After the first pairing: Ready, Streaming to ‹device› (with its route, frames and delay), or
    /// what is needed with its one button.
    private var status: some View {
        Section {
            LabeledContent {
                Image(systemName: statusSymbol)
                    .foregroundStyle(statusColor)
                    .accessibilityHidden(true)
            } label: {
                Text(presentation.header)
                if let subtitle = presentation.subtitle {
                    Text(subtitle)
                } else if presentation.glyph == .idle {
                    Text("Open DuoDeck on your iPhone or iPad to connect.")
                }
            }
            if let source = presentation.source { DuoDeckStatusRow(row: source) }
            ForEach(presentation.devices) { DuoDeckStatusRow(row: $0) }
            if let firewall { FirewallRows(verdict: firewall) }
            attentionRows
        } header: {
            Text(presentation.advertisedName ?? "This Mac")
        }
    }

    /// What needs the person, each with its one button; the firewall has its own rows, and in Set
    /// Up the two permissions are rows of their own.
    @ViewBuilder private var attentionRows: some View {
        ForEach(presentation.attention.filter { item in
            switch item.action {
            case .showGeneral: false
            case .allowScreenRecording, .allowAccessibility: hasPaired
            default: true
            }
        }) { item in
            LabeledContent {
                if let title = buttonTitle(item.action) {
                    Button(title) { perform(item.action) }
                        .accessibilityLabel("\(title) \(item.title)")
                }
            } label: {
                Label(item.title.replacingOccurrences(of: "…", with: ""), systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(item.subtitle)
            }
        }
    }

    private func buttonTitle(_ action: StatusPresentation.Attention.Action) -> String? {
        switch action {
        case .allowScreenRecording, .allowAccessibility: "Allow…"
        case .showRemoteAccess, .showDevices: "Review…"
        case .pairingRequest: "Show Code…"
        case .showGeneral, .none: nil
        }
    }

    private func perform(_ action: StatusPresentation.Attention.Action) {
        switch action {
        case .allowScreenRecording: model.permissions.requestScreenRecording()
        case .allowAccessibility: model.permissions.requestAccessibility()
        case .showRemoteAccess: model.showSettings?(.remoteAccess)
        case .showDevices: model.showSettings?(.devices)
        case .pairingRequest(let name, let showing): model.showPairingRequest(name: name, showing: showing)
        case .showGeneral, .none: break
        }
    }

    private var statusSymbol: String {
        switch presentation.glyph {
        case .attention: "exclamationmark.circle.fill"
        case .streaming, .connected: "checkmark.circle.fill"
        case .idle: "circle.dotted"
        }
    }

    private var statusColor: Color {
        switch presentation.glyph {
        case .attention: .orange
        case .streaming, .connected: .green
        case .idle: .secondary
        }
    }
}

/// One Set Up step: a checkmark and Allowed once done, else its button (prominent while it is the
/// next step).
private struct SetUpRow: View {
    let title: String
    let detail: String
    let done: Bool
    let button: String
    let prominent: Bool
    let action: () -> Void

    var body: some View {
        LabeledContent {
            if done {
                Label("Allowed", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else if prominent {
                Button(button, action: action).buttonStyle(.borderedProminent)
            } else {
                Button(button, action: action)
            }
        } label: {
            Text(title)
            Text(detail)
        }
    }
}

/// The stream's source or one device, with its live figures (route, frames, delay).
struct DuoDeckStatusRow: View {
    let row: StatusPresentation.Row

    var body: some View {
        LabeledContent {
            if let issue = row.issue {
                Text(issue).foregroundStyle(.orange)
            }
        } label: {
            Label(row.id == "source" ? row.title : shortDeviceName(row.title), systemImage: row.symbol)
                .lineLimit(1)
                .truncationMode(.middle)
            if let detail = row.detail {
                Text(detail).monospacedDigit()
            }
        }
    }
}

/// Summary rows hide the standard model suffix ("iPad (iPad14,1)" → "iPad"). Details keep the
/// complete stored name.
func shortDeviceName(_ name: String) -> String {
    name.replacingOccurrences(of: #" \((iPad|iPhone|iPod)[0-9]+,[0-9]+\)$"#, with: "", options: .regularExpression)
}

/// Settings › General › Account (HostSettingsWindow). Optional: DuoDeck Host works on the network
/// without an account. Signed out: "Not signed in" with Sign In…. Signed in: name and email with
/// Switch Account… and Sign Out (asks), the plan, Signed-in devices (count; Show… opens the list,
/// whose Remove asks) and Delete Account… (asks). Refreshed whenever the tab appears.
private struct AccountSectionMac: View {
    let model: AppModel
    @State private var confirmSignOut = false
    @State private var confirmDelete = false
    @State private var showDevices = false

    var body: some View {
        Section {
            if let account = model.account {
                let name = account.user.name.trimmingCharacters(in: .whitespacesAndNewlines)
                LabeledContent {
                    HStack(spacing: 8) {
                        Button("Switch Account…") { model.switchAccountOnMac() }
                            .disabled(model.authWorking || model.authDeleting)
                        Button("Sign Out") { confirmSignOut = true }
                            .disabled(model.authDeleting)
                    }
                } label: {
                    Text(name.isEmpty ? account.user.email : name)
                    if !name.isEmpty { Text(account.user.email) }
                }
                LabeledContent("Plan", value: "Everything is included for now.")
                LabeledContent("Signed-in devices") {
                    HStack(spacing: 8) {
                        Text("\(model.accountDevices.count)").monospacedDigit()
                        Button("Show…") { showDevices = true }
                    }
                }
                LabeledContent {
                    Button("Delete Account…", role: .destructive) { confirmDelete = true }
                        .disabled(model.authDeleting)
                } label: {
                    Text("Delete Account")
                    Text("Deletes your Megawebs account and the Macs it lists on every device.")
                }
            } else {
                LabeledContent {
                    Button(model.authWorking ? "Signing In…" : "Sign In…") { model.signInOnMac() }
                        .disabled(model.authWorking)
                } label: {
                    Text("Not signed in")
                }
            }
            if let err = model.authError {
                Label(err, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
        } header: {
            Text("Account")
        } footer: {
            Footnote("Optional. DuoDeck Host works on your network without an account.")
        }
        .task(id: model.account?.user.id) {
            if model.account != nil { model.refreshAccount() }
        }
        .alert("Sign Out of DuoDeck Host?", isPresented: $confirmSignOut) {
            Button("Sign Out", role: .destructive) { model.signOutOnMac() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("DuoDeck Host keeps working on your network without an account.")
        }
        .alert("Delete Your Account?", isPresented: $confirmDelete) {
            Button("Delete Account", role: .destructive) { Task { await model.deleteAccountOnMac() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your Megawebs account and the Macs it lists are removed from every device.")
        }
        .sheet(isPresented: $showDevices) {
            SignedInDevicesSheet(model: model)
        }
    }
}

/// Signed-in devices: the account's devices, each with Remove (asks), and Done.
private struct SignedInDevicesSheet: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var removing: MegawebsDevice?

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    if model.accountDevices.isEmpty {
                        Text("No devices are signed in to this account yet.").foregroundStyle(.secondary)
                    }
                    ForEach(model.accountDevices) { device in
                        LabeledContent {
                            Button("Remove…") { removing = device }
                        } label: {
                            Text(device.deviceName)
                            Text(device.platform.capitalized)
                        }
                    }
                } header: {
                    Text("Signed-in devices")
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(width: 440, height: 360)
        .alert(removing.map { "Remove \($0.deviceName)?" } ?? "", isPresented: Binding(get: { removing != nil },
                                                                                        set: { if !$0 { removing = nil } })) {
            Button(removing.map { "Remove \($0.deviceName)" } ?? "Remove", role: .destructive) {
                if let id = removing?.deviceId { Task { await model.revokeAccountDevice(id) } }
                removing = nil
            }
            Button("Cancel", role: .cancel) { removing = nil }
        } message: {
            Text("It is signed out of your account. Signing in again adds it back.")
        }
    }
}
