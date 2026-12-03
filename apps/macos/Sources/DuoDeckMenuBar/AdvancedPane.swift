import AppKit
import SwiftUI
import DuoDeckHostCore

/// Settings › Advanced (HostSettingsWindow): Permissions (Screen Recording, Accessibility, Local
/// Network, and the repair rows only when their condition holds) and Log, always open; the version
/// and build as the footer. The older Permissions route opens here.
struct AdvancedPane: View {
    let model: AppModel

    var body: some View {
        let permissions = model.permissions
        Form {
            Section {
                PermissionRow(title: "Screen Recording", allowed: permissions.screenRecording,
                              // Not "on this network": a device connected directly shares none.
                              explanation: "Lets DuoDeck Host capture the windows you pick on your iPhone or iPad, and their sound when Send Mac sound is on. Nothing is recorded or saved; frames and sound go straight to your devices.") {
                    permissions.requestScreenRecording()
                }
                PermissionRow(title: "Accessibility", allowed: permissions.accessibility,
                              explanation: "Lets your iPhone or iPad click, scroll and type on this Mac, and lets DuoDeck Host move and size the window it streams.") {
                    permissions.requestAccessibility()
                }
                LabeledContent {
                    Button("Open Local Network…") { permissions.openPrivacyPane("Privacy_LocalNetwork") }
                } label: {
                    Text("Local Network")
                    Text("If your iPhone or iPad can’t find this Mac, allow DuoDeck Host in Privacy & Security › Local Network.")
                }
                if !permissions.allGranted {
                    LabeledContent {
                        Button("Repair Permissions") { permissions.repairPermissions() }
                    } label: {
                        Text("Already on in System Settings?")
                        Text("DuoDeck Host clears the old macOS record and asks again for this copy.")
                    }
                    LabeledContent {
                        Button("Show App in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                        }
                    } label: {
                        Text("App requesting access")
                        Text(Bundle.main.bundlePath)
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                    }
                }
                if permissions.outsideApplications {
                    LabeledContent {
                        Button("Move to Applications") { permissions.moveToApplications() }
                    } label: {
                        Text("DuoDeck Host isn’t in Applications")
                        Text("Permissions stay with the copy you allowed. Move it to Applications and allow that copy.")
                    }
                }
                if !permissions.otherCopies.isEmpty {
                    LabeledContent {
                        Button("Move to Trash") { permissions.trashOtherCopies() }
                    } label: {
                        Text(permissions.otherCopies.count == 1 ? "Another copy of DuoDeck Host" : "\(permissions.otherCopies.count) other copies of DuoDeck Host")
                        Text(permissions.otherCopies.map { $0.path }.joined(separator: "\n"))
                            .textSelection(.enabled)
                    }
                }
                if let note = permissions.repairNote {
                    Text(note)
                }
                if permissions.relaunchSuggested {
                    LabeledContent(permissions.screenRecording
                                   ? "If sharing has not started, reopen DuoDeck Host to apply the change."
                                   : "After enabling Screen Recording, reopen DuoDeck Host to apply the change.") {
                        Button(permissions.canRelaunch ? "Relaunch DuoDeck Host" : "Quit DuoDeck Host") { permissions.relaunch() }
                    }
                }
            } header: {
                Text("Permissions")
            } footer: {
                Footnote("In System Settings, allow DuoDeck Host itself. macOS decides whether access is granted.")
            }

            Section {
                LabeledContent("Log") {
                    HStack(spacing: 8) {
                        Button("Show Log…") { model.showLog?() }
                        Button("Reveal in Finder") {
                            if let url = HostLog.shared.fileURL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                        }
                        .disabled(HostLog.shared.fileURL == nil)
                    }
                }
                LabeledContent("Running from") {
                    Text(Bundle.main.bundlePath)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
            } header: {
                Text("Log")
            } footer: {
                Footnote("DuoDeck Host \(AppModel.version) (\(AppModel.build)). By Agents AI Ltd, Apache 2.0 licensed.")
            }
        }
    }
}

/// A permission: Allowed, or Allow….
private struct PermissionRow: View {
    let title: String
    let allowed: Bool
    let explanation: String
    let action: () -> Void

    var body: some View {
        LabeledContent {
            if allowed {
                Label("Allowed", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else {
                Button("Allow…", action: action)
            }
        } label: {
            Text(title)
            Text(explanation)
        }
    }
}
