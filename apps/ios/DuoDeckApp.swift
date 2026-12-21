import SwiftUI

@main
struct DuoDeckApp: App {
    /// Only `buildMenu(with:)`: the Mac's menus in the iPad's menu bar on iPadOS 26 (DuoDeckAppDelegate).
    @UIApplicationDelegateAdaptor(DuoDeckAppDelegate.self) var appDelegate

    init() {
        BackScreenMode.migrate()
        // The session's inline tips (TipKit), one per session start.
        SessionTips.configure()
    }

    var body: some Scene {
        WindowGroup {
            // iOS 27.1 on the iPhone Duo: the hinge for the layouts (DuoPostureReader); nothing
            // before iOS 27.1 or on a device without a hinge.
            ContentView()
                .readsDuoPosture()
        }
    }
}
