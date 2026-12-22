import AppKit
import DuoDeckHostCore
import StreamProtocol

/// One line of the status menu, as data. `MenuBuilder` makes the list, the status item turns it
/// into standard NSMenuItems, and the previews hook prints it to menu.txt, so the three cannot disagree.
struct MenuEntry: Equatable {
    enum Kind: Equatable { case item, separator }
    enum Action: Equatable {
        case none
        case allowScreenRecording, allowAccessibility
        /// Chat with Assistant: the main window on Chat, its composer focused.
        case showChat
        /// The main window on one tab (Away from Home, Devices, General).
        case showSettingsTab(SettingsTab)
        /// Pair iPhone or iPad…: a pairing window, or the open one brought forward.
        case showPairing
        /// "‹device› Wants to Pair": the window that shows its code brought forward, else one
        /// opened on the Mac, asked by that device.
        case showPairingRequest(name: String, showing: Bool)
        /// Download DuoDeck Host 0.4…: the release's page in the browser (UpdateChecker). Nothing
        /// is downloaded or installed by DuoDeck Host itself.
        case openUpdate(URL)
        case quit
    }

    var kind: Kind
    var title = ""
    var subtitle: String?
    var enabled = true
    /// An orange warning in front: something needs the user.
    var attention = false
    /// ⌘ plus this key.
    var key = ""
    var action: Action = .none

    static let separator = MenuEntry(kind: .separator)
}

/// The status menu, top to bottom (MenuBarMenu): a disabled status line with its subtitle; what
/// needs attention; a newer version; Chat with Assistant; Pair iPhone or iPad…; Quit
/// DuoDeck Host. Standard
/// items only: titles are title case, subtitles sentence case.
enum MenuBuilder {
    /// `update`: a newer release the update check found, and this DuoDeck Host's version: one item
    /// right after anything needing attention. The glyph never changes for it: the attention glyph
    /// means DuoDeck Host needs the person before it can work, and an update needs nothing.
    static func entries(presentation p: StatusPresentation,
                        update: (offer: UpdatePolicy.Offer, running: DuoDeckVersion)? = nil) -> [MenuEntry] {
        var menu: [MenuEntry] = [MenuEntry(kind: .item, title: p.header, subtitle: p.subtitle, enabled: false)]
        for a in p.attention {
            let action: MenuEntry.Action = switch a.action {
            case .allowScreenRecording: .allowScreenRecording
            case .allowAccessibility: .allowAccessibility
            case .showRemoteAccess: .showSettingsTab(.remoteAccess)
            case .showDevices: .showSettingsTab(.devices)
            case .showGeneral: .showSettingsTab(.general)
            case .pairingRequest(let name, let showing): .showPairingRequest(name: name, showing: showing)
            case .none: .none
            }
            menu.append(MenuEntry(kind: .item, title: a.title, subtitle: a.subtitle, enabled: action != .none,
                                  attention: true, action: action))
        }
        if let update {
            menu.append(MenuEntry(kind: .item, title: "Download DuoDeck Host \(update.offer.version)…",
                                  subtitle: UpdatePolicy.menuSubtitle(running: update.running), action: .openUpdate(update.offer.url)))
        }
        menu.append(.separator)
        menu.append(MenuEntry(kind: .item, title: "Chat with Assistant", action: .showChat))
        menu.append(MenuEntry(kind: .item, title: "Pair iPhone or iPad…", enabled: p.canPair, action: .showPairing))
        menu.append(.separator)
        menu.append(MenuEntry(kind: .item, title: "Quit DuoDeck Host", key: "q", action: .quit))
        return menu
    }

    /// The live menu for `model` as it would open now (the status item's rebuild, and
    /// -DuoDeckPrintMenuAfter): its presentation and any update the check found.
    @MainActor
    static func entries(for model: AppModel) -> [MenuEntry] {
        let update = model.updates.offer.flatMap { offer in model.updates.runningVersion.map { (offer: offer, running: $0) } }
        return entries(presentation: model.presentation, update: update)
    }

    /// The menu as text, for the previews: "⚠" attention, "(off)" disabled.
    static func dump(_ entries: [MenuEntry]) -> String {
        var out = ""
        for e in entries {
            switch e.kind {
            case .separator:
                out += "────────\n"
            case .item:
                var line = (e.attention ? "⚠ " : "  ") + e.title
                if !e.key.isEmpty { line += "  ⌘" + e.key.uppercased() }
                if !e.enabled { line += "  (off)" }
                if let s = e.subtitle { line += "  — \(s)" }
                out += line + "\n"
            }
        }
        return out
    }
}

/// The menu bar item and its menu. The menu is rebuilt each time it opens (permissions and the
/// login item re-read first) from standard items.
///
/// Its actions are AppKit target/action, the one safe place to start what may run a modal loop
/// (NSApp.terminate): see AppDelegate.
@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {
    private let item: NSStatusItem
    private let menu = NSMenu()
    private let model: AppModel
    private var glyph: StatusGlyph.State?

    private static let attentionImage: NSImage? = {
        let config = NSImage.SymbolConfiguration(paletteColors: [.systemOrange])
        let image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: "Needs attention")?
            .withSymbolConfiguration(config)
        image?.isTemplate = false
        return image
    }()

    init(model: AppModel) {
        self.model = model
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()
        item.autosaveName = "DuoDeckHostStatusItem"
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        show(model.presentation)
    }

    /// The glyph, tooltip and accessibility label for a new presentation.
    func show(_ p: StatusPresentation) {
        guard let button = item.button else { return }
        if glyph != p.glyph {
            glyph = p.glyph
            button.image = StatusGlyph.image(p.glyph)
        }
        button.toolTip = p.tooltip
        button.setAccessibilityLabel(p.accessibilityLabel)
    }

    // MARK: NSMenuDelegate

    func menuNeedsUpdate(_ menu: NSMenu) {
        model.permissions.refresh()
        model.loginItem.refresh()
        // The macOS firewall asked again (FirewallCheck: read-only, a few ms, off the main thread), so
        // a block that came after launch (a Deny in the firewall's own prompt, Block all incoming
        // connections turned on) is told where the user looks when devices can't connect: the glyph at
        // once, Devices Can’t Connect from the menu's next opening (it is built before the answer).
        model.coordinator?.checkFirewall()
        rebuild()
    }

    private func rebuild() {
        menu.removeAllItems()
        for entry in MenuBuilder.entries(for: model) {
            menu.addItem(makeItem(entry))
        }
    }

    private func makeItem(_ e: MenuEntry) -> NSMenuItem {
        switch e.kind {
        case .separator:
            return .separator()
        case .item:
            let menuItem = NSMenuItem(title: e.title, action: e.action == .none ? nil : #selector(menuAction(_:)), keyEquivalent: e.key)
            menuItem.target = self
            menuItem.representedObject = e.action
            menuItem.isEnabled = e.enabled
            if let subtitle = e.subtitle {
                if #available(macOS 14.4, *) { menuItem.subtitle = subtitle } else { menuItem.toolTip = subtitle }
            }
            if e.attention { menuItem.image = Self.attentionImage }
            return menuItem
        }
    }

    @objc private func menuAction(_ sender: NSMenuItem) {
        guard let action = sender.representedObject as? MenuEntry.Action else { return }
        switch action {
        case .none: break
        case .allowScreenRecording: model.permissions.requestScreenRecording()
        case .allowAccessibility: model.permissions.requestAccessibility()
        case .showChat:
            model.showSettings?(.chat)
            NotificationCenter.default.post(name: .duoDeckFocusChatComposer, object: nil)
        case .showSettingsTab(let tab): model.showSettings?(tab)
        case .showPairing: model.pairDevice()
        case .showPairingRequest(let name, let showing): model.showPairingRequest(name: name, showing: showing)
        case .openUpdate(let url): NSWorkspace.shared.open(url)   // the browser; no modal loop
        case .quit: NSApp.terminate(nil)
        }
    }
}
