import SwiftUI
import UIKit
import StreamProtocol

// MARK: - Decks

/// One command of a deck: an ordinary Mac key chord, sent through the same paired input path as the
/// keyboard, each modifier released after it. The stored field names are the ones the decks were
/// saved with before (`title`, `key`, `modifierBits`), so saved decks keep loading.
struct DeckCommand: Codable, Identifiable, Equatable, Hashable {
    var id = UUID()
    var title = "New Command"
    var key = "a"
    var modifierBits = KeyModifiers.command.rawValue

    static let keys = Array("abcdefghijklmnopqrstuvwxyz0123456789-=[]\\;'`,./").map(String.init)
        + ["Space", "Return", "Tab", "Escape", "↑", "↓", "←", "→"]

    static var allowedModifiers: UInt64 {
        let flags: KeyModifiers = [.command, .option, .control, .shift]
        return flags.rawValue
    }

    var modifiers: KeyModifiers { KeyModifiers(rawValue: modifierBits & Self.allowedModifiers) }

    /// The HID usage of the key, nil for a key outside the table.
    var usage: UInt16? {
        switch key {
        case "Space": return HIDKey.usage(for: " ")
        case "Return": return HIDKey.usage(for: "\n")
        case "Tab": return HIDKey.tab
        case "Escape": return HIDKey.escape
        case "↑": return HIDKey.upArrow
        case "↓": return HIDKey.downArrow
        case "←": return HIDKey.leftArrow
        case "→": return HIDKey.rightArrow
        default:
            guard Self.keys.contains(key), key.count == 1, let character = key.first else { return nil }
            return HIDKey.usage(for: character)
        }
    }

    var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? chordLabel : trimmed
    }

    var chordLabel: String {
        let modifiers = KeyModifiers(rawValue: modifierBits)
        let keyLabel: String
        switch key {
        case "Space", "Return", "Tab", "Escape": keyLabel = key
        default: keyLabel = key.uppercased()
        }
        return (modifiers.contains(.control) ? "⌃" : "")
            + (modifiers.contains(.option) ? "⌥" : "")
            + (modifiers.contains(.shift) ? "⇧" : "")
            + (modifiers.contains(.command) ? "⌘" : "") + keyLabel
    }

    /// Sends the chord to the app in front on the Mac. Returns false when the key is not sendable.
    @MainActor @discardableResult
    func send(via client: StreamClient, haptics: Bool) -> Bool {
        guard let usage else { return false }
        if haptics { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
        KeyChord.press(usage, with: modifiers).forEach { client.sendFromKeyRow($0) }
        return true
    }
}

/// A named list of commands. Field names as saved before (`name`, `controls`).
struct Deck: Codable, Identifiable, Equatable, Hashable {
    var id = UUID()
    var name = "New Deck"
    var controls: [DeckCommand] = []

    var commands: [DeckCommand] {
        get { controls }
        set { controls = newValue }
    }

    var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Deck" : trimmed
    }

    static let maxDecks = 8
    static let maxCommands = 24
}

/// The decks of this device, the same for every Mac. One store: Settings › Decks edits it, the
/// session's Decks menu and deck row read it. Changes save as they are made.
@MainActor
final class DeckStore: ObservableObject {
    static let shared = DeckStore()

    static let decksKey = "DuoDeck.personalControlDecks.v1"
    static let selectedKey = "DuoDeck.selectedControlDeck.v1"
    /// Set once the five former preset groups were added to an existing person's decks.
    static let seededKey = "DuoDeck.decksSeeded.v2"

    @Published private(set) var decks: [Deck] = []
    @Published private(set) var currentID: UUID?

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        load()
    }

    var current: Deck {
        decks.first(where: { $0.id == currentID }) ?? decks.first ?? Deck(name: "Everyday Mac")
    }

    func deck(_ id: UUID) -> Deck? { decks.first(where: { $0.id == id }) }

    func select(_ id: UUID) {
        guard decks.contains(where: { $0.id == id }) else { return }
        currentID = id
        defaults.set(id.uuidString, forKey: Self.selectedKey)
    }

    var canAddDeck: Bool { decks.count < Deck.maxDecks }

    /// Creates "New Deck" at the end and returns it, nil at the limit.
    @discardableResult
    func addDeck(named name: String = "New Deck") -> Deck? {
        guard canAddDeck else { return nil }
        let deck = Deck(name: name)
        decks.append(deck)
        save()
        return deck
    }

    func update(_ deck: Deck) {
        guard let index = decks.firstIndex(where: { $0.id == deck.id }) else { return }
        var changed = deck
        if changed.name.count > 48 { changed.name = String(changed.name.prefix(48)) }
        if changed.controls.count > Deck.maxCommands { changed.controls = Array(changed.controls.prefix(Deck.maxCommands)) }
        decks[index] = changed
        save()
    }

    /// Deletes decks; the last deck is never deleted. If the deck in use goes, the first is in use.
    func delete(_ ids: Set<UUID>) {
        let remaining = decks.filter { !ids.contains($0.id) }
        guard !remaining.isEmpty else { return }
        decks = remaining
        if let currentID, !decks.contains(where: { $0.id == currentID }) {
            self.currentID = decks.first?.id
            defaults.set(decks.first?.id.uuidString ?? "", forKey: Self.selectedKey)
        }
        save()
    }

    func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        decks.move(fromOffsets: source, toOffset: destination)
        save()
    }

    /// Adds a command at the end of a deck and returns it, nil at the limit.
    @discardableResult
    func addCommand(to deckID: UUID) -> DeckCommand? {
        guard var deck = deck(deckID), deck.controls.count < Deck.maxCommands else { return nil }
        let command = DeckCommand()
        deck.controls.append(command)
        update(deck)
        return command
    }

    // MARK: Storage

    private func load() {
        var loaded: [Deck] = []
        if let text = defaults.string(forKey: Self.decksKey), let data = text.data(using: .utf8),
           let decoded = try? JSONDecoder().decode([Deck].self, from: data) {
            loaded = decoded
        }
        if loaded.isEmpty {
            // A fresh install: the six starter decks.
            loaded = Self.starterDecks
            defaults.set(true, forKey: Self.seededKey)
        } else if !defaults.bool(forKey: Self.seededKey) {
            // An upgraded install keeps its decks; the five former preset groups follow them, up
            // to the limit of eight, skipping a name already present.
            let names = Set(loaded.map { $0.displayName.lowercased() })
            for preset in Self.starterDecks.dropFirst() where loaded.count < Deck.maxDecks {
                if !names.contains(preset.displayName.lowercased()) { loaded.append(preset) }
            }
            defaults.set(true, forKey: Self.seededKey)
        }
        decks = loaded
        let stored = defaults.string(forKey: Self.selectedKey).flatMap(UUID.init(uuidString:))
        currentID = stored.flatMap { id in loaded.contains(where: { $0.id == id }) ? id : nil } ?? loaded.first?.id
        save()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(decks), let text = String(data: data, encoding: .utf8) else { return }
        defaults.set(text, forKey: Self.decksKey)
    }

    // MARK: Starter decks

    private static func command(_ title: String, _ key: String, _ modifiers: KeyModifiers = .command) -> DeckCommand {
        DeckCommand(title: title, key: key, modifierBits: modifiers.rawValue)
    }

    /// Everyday Mac (its fixed id from before), then the five former preset groups as ordinary decks.
    static var starterDecks: [Deck] {
        [
            Deck(id: UUID(uuidString: "E39270D0-4DE2-450F-9A20-73C499C30A80")!, name: "Everyday Mac", controls: [
                command("Copy", "c"), command("Paste", "v"), command("Undo", "z"),
                command("Save", "s"), command("Find", "f"), command("Switch Apps", "Tab")
            ]),
            Deck(id: UUID(uuidString: "6F0B1E2A-1C51-4E0B-9C1D-0D1E0A000001")!, name: "Editing", controls: [
                command("Copy", "c"), command("Paste", "v"), command("Undo", "z"),
                command("Find", "f"), command("Switch Apps", "Tab"), command("Spotlight", "Space")
            ]),
            Deck(id: UUID(uuidString: "6F0B1E2A-1C51-4E0B-9C1D-0D1E0A000002")!, name: "Browsing", controls: [
                command("Address", "l"), command("New Tab", "t"), command("Reload", "r"),
                command("Find", "f"), command("Back", "["), command("Forward", "]")
            ]),
            Deck(id: UUID(uuidString: "6F0B1E2A-1C51-4E0B-9C1D-0D1E0A000003")!, name: "Windows", controls: [
                command("Switch Apps", "Tab"), command("Close", "w"), command("Minimize", "m"),
                command("Mission Control", "↑", .control), command("Space Left", "←", .control),
                command("Space Right", "→", .control)
            ]),
            Deck(id: UUID(uuidString: "6F0B1E2A-1C51-4E0B-9C1D-0D1E0A000004")!, name: "Code", controls: [
                command("Run", "r"), command("Build", "b"), command("Save", "s"),
                command("Find All", "f", [.command, .shift]), command("Comment", "/"),
                command("Next Window", "`")
            ]),
            Deck(id: UUID(uuidString: "6F0B1E2A-1C51-4E0B-9C1D-0D1E0A000005")!, name: "Presenting", controls: [
                command("Next Slide", "→", []), command("Previous Slide", "←", []),
                command("Start Slideshow", "p", [.command, .option]), command("Black Screen", "b", []),
                command("White Screen", "w", []), command("Exit Slideshow", "Escape", [])
            ])
        ]
    }
}

// MARK: - Session preferences

/// The keys of this device's session preferences, one home each (Settings), with the session's
/// menus as mirrors bound to the same value.
enum SessionPreferences {
    /// Decks › Show Deck Row (mirror: the Decks menu). On unless turned off.
    static let showDeckRow = "DuoDeck.showDeckRow"
    /// Keyboard › Key Row. On unless turned off; always shown with the keyboard and on the open
    /// Duo, the upright Duo and iPad portrait.
    static let keyRow = "DuoDeck.keyRow"
    /// Layout › Picture Only (mirror: More). Retired in favor of full-screen default + `showTrackpadArea`.
    static let pictureOnly = "DuoDeck.portraitFullScreen"
    /// Layout › Show Trackpad Area (mirror: More). Off by default so the Mac fills the screen in
    /// every flat and closed posture; L-shape (half-folded upright) always shows the lower trackpad.
    static let showTrackpadArea = "DuoDeck.showTrackpadArea"
    /// Layout › Hide Bar Automatically. On by default for landscape iPhone only.
    static let hideBarAutomatically = "DuoDeck.topBarAutoHide"
    /// Layout › Remembered picture-vs-trackpad split fraction (0.35...1.0 in column; 0.35...0.70 upright).
    static let splitRatioPortrait = "DuoDeck.splitRatioPortrait"
    static let splitRatioUpright = "DuoDeck.splitRatioUpright"
    /// Pointer & Gestures › Tracking (mirror: More): "direct" (Touch) or "trackpad".
    static let tracking = "DuoDeck.screenTrackingMode"
    /// Pointer & Gestures › Hold to Zoom.
    static let holdToZoom = "DuoDeck.precisionHoldZoom"
    /// Keyboard › Keep Picture Above Keyboard.
    static let keepPictureAboveKeyboard = "DuoDeck.keyboardLift"
    /// Pointer & Gestures › Pointer Speed.
    static let pointerSpeed = "DuoDeck.pointerSensitivity"
    /// Pointer & Gestures › Haptics.
    static let haptics = "DuoDeck.haptics"
    /// Hide Bar Automatically while never set: on for iPhone (it acts only where the bar sits above
    /// the picture, so on a phone only in landscape), off for iPad.
    static var hideBarAutomaticallyDefault: Bool { UIDevice.current.userInterfaceIdiom == .phone }
}

// MARK: - Settings routes

/// Every page of the one Settings tree (`settings/…`), for its `NavigationStack` path. Edit Decks…
/// in the session's Decks menu opens Settings with the path `[.decks]`.
enum SettingsRoute: Hashable {
    case account
    case plan
    case display
    case connection
    case pair
    case decks
    case deck(UUID)
    case command(deck: UUID, command: UUID)
    case pointer
    case keyboard
    case layout
    case assistant
    case help
    case gestures
    case acknowledgements
}
