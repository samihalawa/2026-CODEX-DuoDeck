import AppKit
import Combine
import SwiftUI
import DuoDeckHostCore
import StreamProtocol

/// One toolbar tab: a native grouped Form in a 620 pt column, centred in the resizable main window.
/// The controls bind straight to `settings.config`, whose didSet is the one path to the host (see
/// HostSettings).
struct SettingsPane: View {
    let tab: SettingsTab
    let model: AppModel
    /// The previews (DebugHooks): General's update section in this state instead of the live one,
    /// so a render does not depend on what an earlier run stored.
    var previewUpdates: UpdatePolicy.Pane?
    /// …and its clipboard section with macOS's answer as given, never read from this Mac.
    var previewClipboardAccess: ClipboardPolicy.MacAccess?
    /// …and what the macOS firewall does as given (FirewallRule), never asked.
    var previewFirewall: FirewallRule.Verdict?

    var body: some View {
        Group {
            if tab.navigationGroup == .chat {
                // The conversation uses the whole window: a transcript above a composer, no Form column.
                ChatPane(model: model)
            } else {
                form
                    .formStyle(.grouped)
                    .frame(maxWidth: 620)
            }
        }
        .frame(minWidth: 460, maxWidth: .infinity, minHeight: 360, maxHeight: .infinity)
        // Permissions and the login item change behind DuoDeck Host's back, in System Settings. Re-read
        // them once a second, only while General or Advanced is on screen, and when DuoDeck Host
        // becomes active; an idle app with its window closed wakes for nothing. The other tabs follow
        // the host's status, which is pushed, so they poll nothing.
        .task(id: model.visibleSettingsTab) {
            // General on screen: whether the macOS firewall blocks DuoDeck Host, asked again (FirewallCheck).
            if model.visibleSettingsTab?.navigationGroup == tab, tab == .general { model.coordinator?.checkFirewall() }
            guard let visible = model.visibleSettingsTab, visible.navigationGroup == tab.navigationGroup,
                  tab.navigationGroup == .general || tab.navigationGroup == .advanced else { return }
            while !Task.isCancelled {
                model.permissions.refresh()
                model.loginItem.refresh()
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.permissions.refresh()
            model.loginItem.refresh()
            // Back from Terminal with the command run: General's firewall line follows.
            if model.visibleSettingsTab?.navigationGroup == tab, tab == .general { model.coordinator?.checkFirewall() }
        }
    }

    /// The settings tabs, each a grouped Form in the 620 pt column.
    @ViewBuilder private var form: some View {
        switch tab.navigationGroup {
        case .devices: LiveDevicesPane(model: model, settings: model.settings)
        case .streaming: StreamingPane(model: model, settings: model.settings)
        case .network: LiveNetworkPane(model: model, settings: model.settings)
        case .assistant: AssistantPane()
        case .advanced: AdvancedPane(model: model)
        default: GeneralPane(model: model, settings: model.settings, previewUpdates: previewUpdates,
                             previewClipboardAccess: previewClipboardAccess, previewFirewall: previewFirewall)
        }
    }
}

/// "DuoDeck" as the Mac app's name in a line made elsewhere becomes "DuoDeck Host" (the iOS app keeps
/// its own name, so only the shared policy lines that speak of this app go through here).
func hostWording(_ text: String) -> String {
    text.replacingOccurrences(of: "DuoDeck’s executable", with: "DuoDeck Host")
        .replacingOccurrences(of: "DuoDeck Host", with: "DuoDeck")
        .replacingOccurrences(of: "DuoDeck", with: "DuoDeck Host")
}

/// "8 Mbps": a bitrate as the Bitrate and Quality when away menus name it.
func bitrateTitle(_ bitrate: Int) -> String {
    let mbps = Double(bitrate) / 1_000_000
    return mbps == mbps.rounded() ? "\(Int(mbps)) Mbps" : String(format: "%.1f Mbps", mbps)
}

/// Footer text the way System Settings sets it: small, secondary, from the leading edge.
struct Footnote: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// An orange problem line with its sign.
struct Warning: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A system error message inside a sentence of ours: without its own full stop.
func withoutFullStop(_ text: String) -> String {
    text.hasSuffix(".") ? String(text.dropLast()) : text
}

// MARK: Firewall

/// The macOS firewall keeps devices out (FirewallRule; a user's report of 2026-10-29): General's
/// status row says so in place, with Open Firewall Settings…, and the Terminal command that unblocks
/// DuoDeck Host (the running executable's path in it) with Copy; or, for Block all incoming
/// connections, where to turn it off. Nothing while the firewall lets devices in. DuoDeck Host never
/// runs the command itself (it needs an administrator). Drawn alone in the previews in each verdict.
struct FirewallRows: View {
    let verdict: FirewallRule.Verdict
    @State private var copied = false

    var body: some View {
        if let line = FirewallRule.Copy.paneLine(verdict) {
            let command = FirewallRule.Copy.command(verdict)
            LabeledContent {
                Button("Open Firewall Settings…") { Self.openFirewallSettings() }
            } label: {
                Label("The firewall is blocking DuoDeck Host", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(hostWording(line))
            }
            if let lines = FirewallRule.Copy.commandLines(verdict) {
                LabeledContent {
                    if let command {
                        Button(copied ? "Copied" : "Copy") { copy(command) }
                            .help("Copies the command, to paste into Terminal")
                    }
                } label: {
                    // A line for the tool and one for each option, never "--" over "unblockapp".
                    Text(verbatim: lines.joined(separator: "\n"))
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(command ?? "")
                }
            }
        }
    }

    static func openFirewallSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Network-Settings.extension?Firewall") {
            NSWorkspace.shared.open(url)
        }
    }

    /// The command onto the clipboard, and "Copied" on the button for 2 s (VoiceOver hears it).
    private func copy(_ command: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)
        copied = true
        AccessibilityNotification.Announcement("Copied").post()
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            copied = false
        }
    }
}

// MARK: Clipboard

/// Share clipboard (HostClipboard, docs/clipboard-plan.md): the switch, and while it is on and macOS
/// does not allow every read DuoDeck Host makes on its own (ClipboardPolicy.MacAccess), why what is
/// copied here stays on this Mac and the way to allow it. Rows of General's section beside Open at
/// login; drawn alone in the previews in each of macOS's answers (DebugHooks).
struct ClipboardRows: View {
    @Binding var shareClipboard: Bool
    let access: ClipboardPolicy.MacAccess
    var allow: () -> Void = {}

    var body: some View {
        Toggle(isOn: $shareClipboard) {
            Text("Share clipboard")
            Text(ClipboardPolicy.Copy.macFootnote)
        }
        if shareClipboard, let warning = ClipboardPolicy.Copy.macAccessWarning(access) {
            VStack(alignment: .leading, spacing: 6) {
                Warning(hostWording(warning))
                if let hint = ClipboardPolicy.Copy.macAccessHint(access) {
                    Text(hostWording(hint))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button(ClipboardPolicy.Copy.macAccessButton, action: allow)
            }
        }
    }
}

// MARK: Updates

/// Settings › General's Updates section, always open: Check automatically; the installed version
/// with Check Now and the last check's line (or why DuoDeck Host cannot check); and, while a newer
/// release is offered, "DuoDeck Host ‹v› is available" with Download…, which opens the release page
/// in the browser. DuoDeck Host downloads and installs nothing itself (UpdatePolicy). Plain values in,
/// so the previews draw every state. Errors show here and in the log, never in an alert.
struct UpdatesSection: View {
    struct Actions {
        var checkNow: () -> Void = {}
        var openRelease: (URL) -> Void = { _ in }
    }

    let pane: UpdatePolicy.Pane
    /// The newer version offered, when there is one.
    var offered: String?
    @Binding var automatic: Bool
    var actions = Actions()

    var body: some View {
        Section {
            Toggle("Check automatically", isOn: $automatic)
            LabeledContent {
                Button("Check Now") { actions.checkNow() }
                    .disabled(!pane.canCheck)
            } label: {
                Text("DuoDeck Host \(AppModel.version)")
                Text(hostWording(pane.line))
                    .foregroundStyle(pane.failed ? Color.orange : Color.secondary)
            }
            // VoiceOver hears Check Now's result, which arrives after the click.
            .onChange(of: pane.resultID) { _, _ in
                AccessibilityNotification.Announcement(hostWording(pane.line)).post()
            }
            if let url = pane.releasePage {
                LabeledContent {
                    Button("Download…") { actions.openRelease(url) }
                } label: {
                    Text(offered.map { "DuoDeck Host \($0) is available" } ?? "A newer DuoDeck Host is available")
                }
            }
        } header: {
            Text("Updates")
        } footer: {
            Footnote(hostWording(UpdatePolicy.footnote))
        }
    }
}
