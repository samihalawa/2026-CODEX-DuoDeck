import AppKit
import SwiftUI
import DuoDeckHostCore
import StreamProtocol

/// The everyday controls: host state, one setup action, login, clipboard, and updates.
struct GeneralPane: View {
    /// The four features DuoDeck Pro names, by the entitlement's keys (the website's and the iPhone's).
    static let proFeatures: [(key: String, title: String, symbol: String)] = [
        ("remote_access", "Remote Access", "globe"),
        ("virtual_display", "Virtual Display", "display"),
        ("audio_streaming", "Audio Streaming", "speaker.wave.2"),
        ("cloud_device_sync", "Auto Mac Sync", "arrow.triangle.2.circlepath"),
    ]

    let model: AppModel
    @Bindable var settings: HostSettings
    var previewUpdates: UpdatePolicy.Pane?
    var previewClipboardAccess: ClipboardPolicy.MacAccess?
    var previewFirewall: FirewallRule.Verdict?
    var previewPresentation: StatusPresentation?
    var previewAllPermissionsGranted: Bool?

    private var presentation: StatusPresentation { previewPresentation ?? model.presentation }
    private var allPermissionsGranted: Bool { previewAllPermissionsGranted ?? model.permissions.allGranted }

    @State private var showConnectionDetails = false
    @State private var showUpdates = false

    /// Setup and firewall have dedicated controls below; other real issues remain visible.
    private var attention: [StatusPresentation.Attention] {
        presentation.attention.filter {
            switch $0.action {
            case .allowScreenRecording, .allowAccessibility, .showGeneral: false
            default: true
            }
        }
    }

    private func review(_ action: StatusPresentation.Attention.Action) {
        switch action {
        case .showRemoteAccess: model.showSettings?(.remoteAccess)
        case .showDevices: model.showSettings?(.devices)
        case .pairingRequest(let name, let showing): model.showPairingRequest(name: name, showing: showing)
        case .allowScreenRecording, .allowAccessibility: model.showSettings?(.permissions)
        case .showGeneral: model.showSettings?(.general)
        case .none: break
        }
    }

    var body: some View {
        Form {
            Section {
                LabeledContent {
                    Image(systemName: DuoDeckHostStyle.statusSymbol(presentation.glyph))
                        .foregroundStyle(DuoDeckHostStyle.statusColor(presentation.glyph))
                } label: {
                    Text(presentation.header).fontWeight(.medium)
                    Text(presentation.subtitle ?? "Open DuoDeck on your iPhone or iPad to connect.")
                }
                ForEach(attention) { item in
                    LabeledContent {
                        if item.action != .none {
                            Button("Review…") { review(item.action) }
                                .accessibilityLabel("Review \(item.title)")
                        }
                    } label: {
                        Label(item.title, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(DuoDeckHostStyle.warn)
                        Text(item.subtitle)
                    }
                }
                if let source = presentation.source { DuoDeckStatusRow(row: source, showDetails: false) }
                ForEach(presentation.devices) { DuoDeckStatusRow(row: $0, showDetails: false) }
                HStack(spacing: 10) {
                    if !allPermissionsGranted {
                        Button("Finish Setup…") { model.showSettings?(.permissions) }
                            .buttonStyle(.borderedProminent)
                    } else {
                        Button("Pair iPhone or iPad…") { model.pairDevice() }
                            .buttonStyle(.borderedProminent)
                            .disabled(!presentation.canPair)
                            .keyboardShortcut("p", modifiers: [.command, .shift])
                    }
                    Spacer()
                    Button("Devices…") { model.showSettings?(.devices) }
                }
                if presentation.source != nil || !presentation.devices.isEmpty {
                    DisclosureGroup("Connection details", isExpanded: $showConnectionDetails) {
                        if let source = presentation.source { DuoDeckStatusRow(row: source) }
                        ForEach(presentation.devices) { DuoDeckStatusRow(row: $0) }
                    }
                }
            } header: {
                Text(presentation.advertisedName ?? "This Mac")
            }

            if let firewall = previewFirewall ?? model.coordinator?.status.snapshot.firewall, firewall.blocksDevices {
                FirewallSection(verdict: firewall)
            }

            Section {
                if let account = model.account {
                    LabeledContent {
                        HStack(spacing: 8) {
                            PlanBadge(pro: account.isPro)
                            Button("Refresh") { model.refreshAccount() }
                            Button("Sign Out") { model.signOutOnMac() }
                        }
                    } label: {
                        Text(account.user.email)
                        Text(account.isPro ? "DuoDeck Pro active · syncs automatically from your iPhone." : "Free local mode active · sign in syncs across your devices.")
                    }
                } else {
                    LabeledContent {
                        Button(model.authWorking ? "Signing in…" : "Sign in with Megawebs…") { model.signInOnMac() }
                            .disabled(model.authWorking)
                    } label: {
                        Text("Megawebs account")
                        Text("Optional. Local control is always free; signing in syncs your plan to your Mac automatically.")
                    }
                }
                if let err = model.authError {
                    Text(err).font(.callout).foregroundStyle(DuoDeckHostStyle.warn)
                }
            } header: {
                Text("Account & Plan")
            }

            // What the plan covers, each with the plan badge. A list: it gates nothing.
            Section {
                ForEach(Self.proFeatures, id: \.key) { feature in
                    LabeledContent {
                        PlanBadge(pro: model.account?.hasFeature(feature.key) ?? false, feature: true)
                    } label: {
                        Label(feature.title, systemImage: feature.symbol)
                    }
                }
            } header: {
                Text("DuoDeck Pro")
            } footer: {
                Text("Pairing, streaming on your network and control are free and need no account.")
                    .font(.system(size: 11)).foregroundStyle(DuoDeckHostStyle.muted)
            }

            Section {
                Toggle("Launch at login", isOn: Binding(get: { model.loginItem.isOn }, set: { model.loginItem.set($0) }))
                    .disabled(!model.loginItem.available)
                if model.loginItem.needsApproval {
                    Button("Approve Login Item…") { model.loginItem.openSystemSettings() }
                }
                if let error = model.loginItem.error {
                    Text(error).font(.callout).foregroundStyle(DuoDeckHostStyle.danger)
                }
            }

            ClipboardSection(shareClipboard: $settings.config.shareClipboard,
                             access: previewClipboardAccess ?? model.permissions.clipboardAccess,
                             allow: { model.permissions.allowClipboard() })

            Section {
                DisclosureGroup("Updates", isExpanded: $showUpdates) {
                    if let preview = previewUpdates {
                        UpdatesSection(pane: preview, automatic: .constant(true))
                    } else {
                        UpdatesSection(pane: model.updates.pane, automatic: $settings.updateCheck,
                                       actions: UpdatesSection.Actions(checkNow: { model.updates.checkNow() },
                                                                       openRelease: { NSWorkspace.shared.open($0) }))
                    }
                }
            }
        }
    }
}
