import SwiftUI
import TipKit

/// The four inline tips of a session (TipKit), one per session start, each shown until its control
/// is used. They replace the old full-screen tour: nothing dims, nothing takes over the screen.
/// Help › Show Tips Again resets them.
enum SessionTips {
    /// Set by Show Tips Again; the datastore is reset at the next configure (TipKit only allows a
    /// reset before `Tips.configure`), which is the next launch.
    static let resetKey = "DuoDeck.tipsResetPending"

    /// Called once at launch.
    static func configure() {
        if UserDefaults.standard.bool(forKey: resetKey) {
            try? Tips.resetDatastore()
            UserDefaults.standard.set(false, forKey: resetKey)
        }
        try? Tips.configure([.displayFrequency(.immediate), .datastoreLocation(.applicationDefault)])
    }

    /// Help › Show Tips Again: every tip is owed again. Takes effect for this run by showing the
    /// tips again from the next session start, and resets TipKit's datastore at the next launch.
    static func showAgain() {
        UserDefaults.standard.set(true, forKey: resetKey)
        SessionStartTip.sessionsStarted = 0
        Task { @MainActor in
            DeckRowTip.used = false
            TrackpadTip.used = false
            KeyboardTip.used = false
            AppsTip.used = false
        }
    }
}

/// Counts session starts: one tip becomes eligible per start.
struct SessionStartTip {
    @Parameter static var sessionsStarted: Int = 0
}

struct TrackpadTip: Tip {
    @Parameter static var used: Bool = false
    var title: Text { Text("Move the Pointer") }
    var message: Text? { Text("Slide one finger on the trackpad. Tap to click, tap with two fingers to right-click.") }
    var image: Image? { Image(systemName: "rectangle.and.hand.point.up.left") }
    var rules: [Rule] { [#Rule(Self.$used) { $0 == false }, #Rule(SessionStartTip.$sessionsStarted) { $0 >= 1 }] }
}

struct AppsTip: Tip {
    @Parameter static var used: Bool = false
    var title: Text { Text("Switch Apps") }
    var message: Text? { Text("Choose Apps to bring any app or window to the front.") }
    var image: Image? { Image(systemName: "square.grid.2x2") }
    var rules: [Rule] { [#Rule(Self.$used) { $0 == false }, #Rule(SessionStartTip.$sessionsStarted) { $0 >= 2 }] }
}

struct DeckRowTip: Tip {
    @Parameter static var used: Bool = false
    var title: Text { Text("Your Shortcuts") }
    var message: Text? { Text("The deck row sends the shortcuts of the deck in use. Change decks in the Decks menu.") }
    var image: Image? { Image(systemName: "square.stack") }
    var rules: [Rule] { [#Rule(Self.$used) { $0 == false }, #Rule(SessionStartTip.$sessionsStarted) { $0 >= 3 }] }
}

struct KeyboardTip: Tip {
    @Parameter static var used: Bool = false
    var title: Text { Text("Type on Your Mac") }
    var message: Text? { Text("Choose Keyboard to type. The key row adds esc, tab and the modifier keys.") }
    var image: Image? { Image(systemName: "keyboard") }
    var rules: [Rule] { [#Rule(Self.$used) { $0 == false }, #Rule(SessionStartTip.$sessionsStarted) { $0 >= 4 }] }
}
