import SwiftUI
import StreamProtocol

/// The one Settings tree (route `settings`, SettingsScreen), with its own `NavigationStack`. Opened
/// by the gear on Macs and by Settings… in the session's More menu; the section named after the Mac
/// appears only while connected. `path` lets Edit Decks… open it at `[.decks]`: Back then goes to
/// this root and Done closes. Every row pushes one page; nothing here ends the session.
struct SettingsView: View {
    @ObservedObject var client: StreamClient
    @Binding var path: [SettingsRoute]
    /// Done, Esc or ⌘., and the VoiceOver escape gesture.
    let close: () -> Void

    @ObservedObject private var decks = DeckStore.shared
    @AppStorage(StreamClient.clipboardKey) private var clipboardOn = true
    @AppStorage(StreamClient.pasteRightAwayKey) private var pasteRightAway = true

    private var mac: String { client.macName.isEmpty ? "Mac" : client.macName }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                AccountSection(client: client)
                if client.connected {
                    Section(mac) {
                        NavigationLink(value: SettingsRoute.display) {
                            LabeledContent {
                                Text(DisplaySoundView.qualityTitle(client))
                            } label: {
                                Label("Display & Sound", systemImage: "desktopcomputer")
                            }
                        }
                        NavigationLink(value: SettingsRoute.connection) {
                            LabeledContent {
                                Text(ConnectionView.routeWord(client))
                            } label: {
                                Label("Connection", systemImage: "network")
                            }
                        }
                    }
                }
                Section("Controls") {
                    NavigationLink(value: SettingsRoute.decks) {
                        LabeledContent {
                            Text("\(decks.decks.count)")
                        } label: {
                            Label("Decks", systemImage: "command")
                        }
                    }
                    NavigationLink(value: SettingsRoute.pointer) {
                        Label("Pointer & Gestures", systemImage: "hand.draw")
                    }
                    NavigationLink(value: SettingsRoute.keyboard) {
                        Label("Keyboard", systemImage: "keyboard")
                    }
                    NavigationLink(value: SettingsRoute.layout) {
                        Label("Layout", systemImage: "rectangle.on.rectangle")
                    }
                    NavigationLink(value: SettingsRoute.assistant) {
                        Label("Assistant & MCP", systemImage: "text.bubble")
                    }
                }
                Section {
                    Toggle("Share Clipboard", isOn: $clipboardOn)
                        .onChange(of: clipboardOn) { _, _ in client.clipboardSwitchChanged() }
                    Toggle("Paste Right Away", isOn: $pasteRightAway)
                        .disabled(!clipboardOn)
                } header: {
                    Text("Clipboard")
                } footer: {
                    Text("What you copy on one device can be pasted on the other.")
                }
                Section {
                    NavigationLink(value: SettingsRoute.help) {
                        Label("Help", systemImage: "questionmark.circle")
                    }
                } footer: {
                    Text("DuoDeck \(Self.version)")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .settingsDone(close)
            .navigationDestination(for: SettingsRoute.self) { route in
                destination(route).settingsDone(close)
            }
        }
        .accessibilityAction(.escape, close)
        .background(EscapeKey(action: close))
    }

    @ViewBuilder private func destination(_ route: SettingsRoute) -> some View {
        switch route {
        case .account: AccountView(client: client)
        case .plan: PlanView(client: client)
        case .display: DisplaySoundView(client: client)
        case .connection: ConnectionView(client: client, path: $path)
        case .pair: PairThisDeviceView(client: client, path: $path)
        case .decks: DecksView(path: $path)
        case .deck(let id): DeckView(deckID: id, path: $path)
        case .command(let deck, let command): CommandView(deckID: deck, commandID: command)
        case .pointer: PointerGesturesView()
        case .keyboard: KeyboardSettingsView()
        case .layout: LayoutSettingsView()
        case .assistant: AssistantSettingsView(client: client)
        case .help: HelpView()
        case .gestures: GesturesView()
        case .acknowledgements: AcknowledgementsView()
        }
    }

    /// "1.2", the version under Help.
    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }
}

extension View {
    /// The trailing Done of every Settings page: it closes the whole panel.
    func settingsDone(_ close: @escaping () -> Void) -> some View {
        toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done", action: close).keyboardShortcut(.cancelAction)
            }
        }
    }
}
