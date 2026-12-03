import SwiftUI
import StreamProtocol

/// The one Settings tree (route `settings`), with its own `NavigationStack`. Opened by the gear on
/// Macs and by Settings… in the session's More menu; the section named after the Mac appears only
/// while connected. `path` lets Edit Decks… open it at `[.decks]`.
struct SettingsView: View {
    @ObservedObject var client: StreamClient
    @Binding var path: [SettingsRoute]
    /// Done, Esc or ⌘., and the VoiceOver escape gesture.
    let close: () -> Void

    var body: some View {
        HostSettingsPanel(client: client, close: close)
    }
}
