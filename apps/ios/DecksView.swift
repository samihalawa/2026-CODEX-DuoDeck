import SwiftUI
import StreamProtocol

// Decks (DecksScreen): `settings/decks`, `settings/decks/‹deck›`, `settings/decks/‹deck›/‹command›`,
// pages of the one Settings stack. Reached from Settings › Decks and from Edit Decks… in the
// session's Decks menu. Changes save as they are made; editing needs no Mac.

/// The list of decks: each with its number of commands, a checkmark on the one in use; New Deck.
struct DecksView: View {
    @Binding var path: [SettingsRoute]
    @ObservedObject private var store = DeckStore.shared
    @State private var renaming: Deck?
    @State private var newName = ""
    @State private var deleting: Deck?

    var body: some View {
        List {
            Section {
                ForEach(store.decks) { deck in
                    NavigationLink(value: SettingsRoute.deck(deck.id)) {
                        HStack {
                            Text(deck.displayName)
                            Spacer()
                            if deck.id == store.current.id {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(.tint)
                                    .accessibilityLabel("In use")
                            }
                            Text("\(deck.commands.count)").foregroundStyle(.secondary)
                        }
                    }
                    .contextMenu {
                        Button("Rename", systemImage: "pencil") { newName = deck.name; renaming = deck }
                        if store.decks.count > 1 {
                            Button("Delete", systemImage: "trash", role: .destructive) { deleting = deck }
                        }
                    }
                    .swipeActions(edge: .trailing) {
                        if store.decks.count > 1 {
                            Button("Delete", role: .destructive) { deleting = deck }
                        }
                    }
                }
                .onMove { store.move(fromOffsets: $0, toOffset: $1) }
                Button {
                    if let deck = store.addDeck() { path.append(.deck(deck.id)) }
                } label: {
                    Label("New Deck", systemImage: "plus")
                }
                .disabled(!store.canAddDeck)
            } footer: {
                Text(store.canAddDeck ? "The deck in use shows above the trackpad."
                     : "The deck in use shows above the trackpad. You have \(Deck.maxDecks) decks, the most there can be.")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Decks")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .primaryAction) { EditButton() } }
        .foldSafeAlert("Rename Deck", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                if var deck = renaming { deck.name = newName; store.update(deck) }
            }
        }
        .foldSafeConfirmationDialog(deckDeleteTitle(deleting), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button("Delete Deck", role: .destructive) {
                if let deck = deleting { store.delete([deck.id]) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(deckDeleteMessage(deleting))
        }
    }
}

/// "Delete “Browsing”?"
func deckDeleteTitle(_ deck: Deck?) -> String { "Delete “\(deck?.displayName ?? "Deck")”?" }
/// "Its 6 commands will be deleted."
func deckDeleteMessage(_ deck: Deck?) -> String {
    let count = deck?.commands.count ?? 0
    return count == 1 ? "Its command will be deleted." : count == 0 ? "The deck is empty." : "Its \(count) commands will be deleted."
}

/// A deck: Name, Commands with Add Command, Use This Deck, Delete Deck. Edit reorders and deletes commands.
struct DeckView: View {
    let deckID: UUID
    @Binding var path: [SettingsRoute]
    @ObservedObject private var store = DeckStore.shared
    @State private var confirmDelete = false
    @FocusState private var nameFocused: Bool

    var body: some View {
        if let deck = store.deck(deckID) {
            content(deck)
        } else {
            ContentUnavailableView("Deck Deleted", systemImage: "command")
        }
    }

    private func content(_ deck: Deck) -> some View {
        List {
            Section("Name") {
                TextField("Name", text: Binding(get: { deck.name }, set: { name in
                    var changed = deck; changed.name = name; store.update(changed)
                }))
                .focused($nameFocused)
                .submitLabel(.done)
            }
            Section {
                if deck.commands.isEmpty {
                    ContentUnavailableView {
                        Label("No Commands", systemImage: "command")
                    } description: {
                        Text("Add the shortcuts you use in your Mac apps.")
                    }
                }
                ForEach(deck.commands) { command in
                    NavigationLink(value: SettingsRoute.command(deck: deck.id, command: command.id)) {
                        LabeledContent(command.displayTitle, value: command.chordLabel)
                    }
                }
                .onDelete { offsets in
                    var changed = deck; changed.controls.remove(atOffsets: offsets); store.update(changed)
                }
                .onMove { source, destination in
                    var changed = deck; changed.controls.move(fromOffsets: source, toOffset: destination); store.update(changed)
                }
                Button {
                    if let command = store.addCommand(to: deck.id) { path.append(.command(deck: deck.id, command: command.id)) }
                } label: {
                    Label("Add Command", systemImage: "plus")
                }
                .disabled(deck.commands.count >= Deck.maxCommands)
            } header: {
                Text("Commands")
            } footer: {
                if deck.commands.count >= Deck.maxCommands {
                    Text("A deck holds up to \(Deck.maxCommands) commands.")
                }
            }
            Section {
                if deck.id != store.current.id {
                    Button("Use This Deck") { store.select(deck.id) }
                }
                if store.decks.count > 1 {
                    Button("Delete Deck", role: .destructive) { confirmDelete = true }
                        .foldSafeConfirmationDialog(deckDeleteTitle(deck), isPresented: $confirmDelete, titleVisibility: .visible) {
                            Button("Delete Deck", role: .destructive) {
                                store.delete([deck.id])
                                if case .deck(deckID)? = path.last { path.removeLast() }
                            }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text(deckDeleteMessage(deck))
                        }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(deck.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .primaryAction) { EditButton() } }
        .onAppear {
            // A deck just made: its name is ready to be typed over.
            if deck.name == "New Deck" && deck.commands.isEmpty { nameFocused = true }
        }
    }
}

/// A command: Name, Key (a menu of keys) and four modifier switches; the footer shows the chord.
struct CommandView: View {
    let deckID: UUID
    let commandID: UUID
    @ObservedObject private var store = DeckStore.shared
    @FocusState private var nameFocused: Bool

    private var command: DeckCommand? { store.deck(deckID)?.commands.first(where: { $0.id == commandID }) }

    var body: some View {
        if let command {
            content(command)
        } else {
            ContentUnavailableView("Command Deleted", systemImage: "command")
        }
    }

    private func change(_ edit: (inout DeckCommand) -> Void) {
        guard var deck = store.deck(deckID), let index = deck.controls.firstIndex(where: { $0.id == commandID }) else { return }
        edit(&deck.controls[index])
        store.update(deck)
    }

    private func content(_ command: DeckCommand) -> some View {
        List {
            Section("Name") {
                TextField("Name", text: Binding(get: { command.title }, set: { title in
                    change { $0.title = String(title.prefix(40)) }
                }))
                .focused($nameFocused)
                .submitLabel(.done)
            }
            Section {
                Picker("Key", selection: Binding(get: { command.key }, set: { key in change { $0.key = key } })) {
                    ForEach(DeckCommand.keys, id: \.self) { key in
                        Text(key.count == 1 ? key.uppercased() : key).tag(key)
                    }
                }
                .pickerStyle(.menu)
                modifier("Command", .command, command)
                modifier("Option", .option, command)
                modifier("Control", .control, command)
                modifier("Shift", .shift, command)
            } header: {
                Text("Shortcut")
            } footer: {
                Text("Sends \(command.chordLabel) to the Mac.")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(command.displayTitle)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if command.title == "New Command" { nameFocused = true } }
    }

    private func modifier(_ title: String, _ flag: KeyModifiers, _ command: DeckCommand) -> some View {
        Toggle(title, isOn: Binding(
            get: { command.modifierBits & flag.rawValue != 0 },
            set: { on in change { if on { $0.modifierBits |= flag.rawValue } else { $0.modifierBits &= ~flag.rawValue } } }))
    }
}
