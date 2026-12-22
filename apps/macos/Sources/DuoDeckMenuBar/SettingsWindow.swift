import AppKit
import SwiftUI
import DuoDeckHostCore

/// The main window's tabs, in the toolbar's order, and the older routes that open a section of one.
enum SettingsTab: String, CaseIterable {
    case chat, general, devices, streaming, network, assistant, advanced, virtualDisplay, permissions, remoteAccess

    /// The saved raw routes stay stable; an older route opens the tab that now holds its section.
    /// Chat comes first: the window is chat-first, and the Assistant tab keeps the model, MCP and
    /// tool settings apart from the conversation.
    static let navigationTabs: [Self] = [.chat, .general, .devices, .streaming, .network, .assistant, .advanced]

    var navigationGroup: Self {
        switch self {
        case .remoteAccess: .network
        case .virtualDisplay: .streaming
        case .permissions: .advanced
        default: self
        }
    }

    var title: String {
        switch self {
        case .chat: "Chat"
        case .general: "General"
        case .devices: "Devices"
        case .streaming: "Streaming"
        case .network: "Network"
        case .assistant: "Model & MCP"
        case .advanced: "Advanced"
        case .virtualDisplay: "Display"
        case .permissions: "Permissions"
        case .remoteAccess: "Away from Home"
        }
    }

    var symbol: String {
        switch self {
        case .chat: "bubble.left.and.text.bubble.right"
        case .general: "gearshape"
        case .devices: "ipad.and.iphone"
        case .streaming: "play.rectangle"
        case .network: "network"
        case .assistant: "cpu"
        case .advanced: "slider.horizontal.3"
        case .virtualDisplay: "display"
        case .permissions: "lock.shield"
        case .remoteAccess: "globe"
        }
    }

    static let configurationTabs: [Self] = [.general, .devices, .streaming, .network, .assistant, .advanced]
}

/// Shared selection state for the main window's sidebar workspace. Keeps the exact route
/// (including older sub-routes like `.permissions`, `.virtualDisplay`, `.remoteAccess`) while
/// highlighting the matching sidebar item.
@MainActor
@Observable
final class WorkspaceNavigator {
    private(set) var route: SettingsTab
    var onUserSelect: ((SettingsTab) -> Void)?

    init(initial: SettingsTab = .chat) {
        self.route = initial
    }

    var sidebarSelection: SettingsTab {
        get { route.navigationGroup }
        set {
            guard newValue != route.navigationGroup || route != newValue else { return }
            route = newValue.navigationGroup
            onUserSelect?(route)
        }
    }

    func select(_ tab: SettingsTab) {
        route = tab
    }
}

/// DuoDeck Host's primary native macOS workspace: a sidebar-driven app window with Agent Chat
/// first, shared live with paired iPhone/iPad, and all Mac configuration in the same window.
/// Its size belongs to the user and survives navigation and reopening.
@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private let model: AppModel
    private let navigator: WorkspaceNavigator
    private let hostController: NSHostingController<MainWorkspaceView>
    private var releaseWatch: Timer?
    private static let frameName = "DuoDeckMainWindow"

    init(model: AppModel) {
        self.model = model
        let nav = WorkspaceNavigator(initial: model.settings.settingsTab)
        self.navigator = nav
        let root = MainWorkspaceView(model: model, navigator: nav)
        let host = NSHostingController(rootView: root)
        host.sizingOptions = []
        self.hostController = host
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.title = "DuoDeck Host"
        window.titleVisibility = .hidden
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.isExcludedFromWindowsMenu = false
        window.tabbingMode = .disallowed
        window.collectionBehavior.formUnion([.moveToActiveSpace, .fullScreenPrimary])
        window.contentMinSize = NSSize(width: 700, height: 460)
        window.setContentSize(NSSize(width: 920, height: 640))
        super.init(window: window)
        window.delegate = self
        if !window.setFrameUsingName(Self.frameName) {
            window.center()
        } else {
            let currentContent = window.contentRect(forFrameRect: window.frame).size
            if currentContent.width < 700 || currentContent.height < 460 {
                window.setContentSize(NSSize(width: max(currentContent.width, 920), height: max(currentContent.height, 640)))
            }
        }
        window.setFrameAutosaveName(Self.frameName)
        refit()
        nav.onUserSelect = { [weak self] tab in
            guard let self else { return }
            self.window?.title = "DuoDeck Host"
            guard self.window?.isVisible == true else { return }
            self.model.settings.settingsTab = tab
            self.model.visibleSettingsTab = tab
        }
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged(_:)),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    func show(tab: SettingsTab?) {
        let target = tab ?? model.settings.settingsTab
        navigator.select(target)
        guard let window else { return }
        window.title = "DuoDeck Host"
        model.settings.settingsTab = target
        model.visibleSettingsTab = target
        refit()
        WindowPlacement.bringForward(window)
        window.layoutIfNeeded()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        model.permissions.refresh()
        if !model.permissions.allGranted { model.settings.permissionsOnboardingDismissed = true }
        return true
    }

    func windowWillClose(_ notification: Notification) { model.visibleSettingsTab = nil }
    func windowDidMiniaturize(_ notification: Notification) { model.visibleSettingsTab = nil }
    func windowDidDeminiaturize(_ notification: Notification) { model.visibleSettingsTab = navigator.route }

    /// Zoom uses the usable display area; the green button also supports native full screen.
    func windowWillUseStandardFrame(_ window: NSWindow, defaultFrame newFrame: NSRect) -> NSRect {
        fitVisibleFrame() ?? newFrame
    }

    func windowDidChangeScreen(_ notification: Notification) { refit() }
    func windowDidEndLiveResize(_ notification: Notification) { refit() }
    func windowDidExitFullScreen(_ notification: Notification) { refit() }
    @objc private func screensChanged(_ notification: Notification) { refit() }

    private func refit() {
        guard let window, !window.styleMask.contains(.fullScreen), !window.inLiveResize,
              let visible = fitVisibleFrame() else { return }
        guard NSEvent.pressedMouseButtons == 0 else { placeOnRelease(); return }
        var frame = window.frame
        frame.size.width = min(frame.width, visible.width)
        frame.size.height = min(frame.height, visible.height)
        frame.origin.x = min(max(frame.minX, visible.minX), visible.maxX - frame.width)
        frame.origin.y = min(max(frame.minY, visible.minY), visible.maxY - frame.height)
        if frame != window.frame { window.setFrame(frame, display: window.isVisible) }
    }

    private func placeOnRelease() {
        guard releaseWatch == nil else { return }
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard NSEvent.pressedMouseButtons == 0 else { return }
                timer.invalidate()
                self?.releaseWatch = nil
                self?.refit()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        releaseWatch = timer
    }

    private func fitVisibleFrame() -> CGRect? {
        let screens = NSScreen.screens
        let ids = screens.map(Self.displayID)
        let list = zip(screens, ids).map { screen, id in
            SettingsWindowFit.Screen(visible: screen.visibleFrame, duodeckVirtual: id.map(StreamCoordinator.isDuoDeckVirtualDisplay) ?? false)
        }
        let on = window?.screen.flatMap(Self.displayID).flatMap { id in ids.firstIndex(of: id) }
        guard let index = SettingsWindowFit.screenIndex(windowOn: on, screens: list) else { return nil }
        return SettingsWindowFit.visible(list[index].visible, testHeight: DebugHooks.testScreenHeight)
    }

    private static func displayID(_ screen: NSScreen) -> CGDirectDisplayID? {
        screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }

    // MARK: TEST ONLY (-DuoDeckSettingsAfter, -DuoDeckSettingsShot)

    func fitReport() -> String {
        guard let window else { return "no window" }
        func n(_ v: CGFloat) -> String { v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v) }
        func r(_ rect: CGRect) -> String { "\(n(rect.minX)),\(n(rect.minY)) \(n(rect.width))×\(n(rect.height))" }
        let frame = window.frame
        let content = window.contentRect(forFrameRect: frame).height
        let pane = hostController.view.bounds.height
        var shows = "no scroll view"
        if let scroll = Self.firstScrollView(in: hostController.view) {
            let clip = scroll.contentView.bounds, document = scroll.documentView?.frame.height ?? 0
            shows = "shows \(n(clip.height)) of \(n(document))" + (document > clip.height + 0.5 ? ", scrolls" : "")
                + (clip.minY > 0.5 ? " (scrolled \(n(clip.minY)))" : "")
        }
        var screen = "no screen"
        if let used = fitVisibleFrame() {
            let real = window.screen?.visibleFrame
            screen = "screen \(window.screen?.localizedName ?? "none") visible \(real.map(r) ?? "none")"
                + (DebugHooks.testScreenHeight != nil ? ", as \(r(used)) (-DuoDeckTestScreenHeight)" : "")
                + "; \(n(frame.minY - used.minY)) pt over its bottom, \(n(used.maxY - frame.maxY)) under its top"
        }
        let available = fitVisibleFrame().map { SettingsWindowFit.contentLimit(visible: $0, chrome: frame.height - content) } ?? content
        return "\(navigator.route.title): window \(r(frame)) (content \(n(content)), chrome \(n(frame.height - content))); "
            + "pane \(n(pane)) tall, \(shows); available content \(n(available)); \(screen)\(window.isVisible ? "" : "; not on screen")"
    }

    func scrollPaneToEnd() -> Bool {
        guard let scroll = Self.firstScrollView(in: hostController.view), let document = scroll.documentView else { return false }
        let clip = scroll.contentView
        let end = max(0, document.frame.height - clip.bounds.height)
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: document.isFlipped ? end : 0))
        scroll.reflectScrolledClipView(clip)
        return true
    }

    func writeShot(to url: URL) -> Bool {
        guard let frameView = window?.contentView?.superview,
              let rep = frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds) else { return false }
        frameView.cacheDisplay(in: frameView.bounds, to: rep)
        return (try? rep.representation(using: .png, properties: [:])?.write(to: url)) != nil
    }

    private static func firstScrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        for sub in view.subviews { if let scroll = firstScrollView(in: sub) { return scroll } }
        return nil
    }
}

/// The main native macOS workspace: left sidebar with Chat + Configuration, right detail area
/// showing either the full-bleed Agent Chat or the selected configuration pane.
struct MainWorkspaceView: View {
    let model: AppModel
    @Bindable var navigator: WorkspaceNavigator
    @ObservedObject private var agent = AgentManager.shared

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    if let icon = NSApp.applicationIconImage {
                        Image(nsImage: icon)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 24, height: 24)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text("DuoDeck")
                            .font(.headline)
                        Text("Host \(AppModel.version)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.top, 10)
                .padding(.bottom, 8)

                List(selection: Binding(
                    get: { navigator.sidebarSelection },
                    set: { if let tab = $0 { navigator.sidebarSelection = tab } }
                )) {
                    Section {
                        sidebarRow(.chat, badge: agent.runningPrompt)
                    }
                    Section("Configuration") {
                        ForEach(SettingsTab.configurationTabs, id: \.self) { tab in
                            sidebarRow(tab, badge: false)
                        }
                    }
                }
                .listStyle(.sidebar)

                Divider()
                sidebarFooter
            }
            .navigationSplitViewColumnWidth(min: 196, ideal: 216, max: 260)
        } detail: {
            SettingsPane(tab: navigator.route, model: model)
        }
        .navigationSplitViewStyle(.balanced)
    }

    private func sidebarRow(_ tab: SettingsTab, badge: Bool) -> some View {
        Label {
            HStack {
                Text(tab.title)
                Spacer(minLength: 4)
                if badge {
                    ProgressView()
                        .controlSize(.mini)
                }
            }
        } icon: {
            Image(systemName: tab.symbol)
        }
        .tag(tab)
    }

    private var sidebarFooter: some View {
        let presentation = model.presentation
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle()
                    .fill(statusDotColor(for: presentation))
                    .frame(width: 7, height: 7)
                Text(presentation.header)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            if let subtitle = presentation.subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            if !presentation.devices.isEmpty {
                Text(presentation.devices.map(\.title).joined(separator: ", "))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Button {
                model.pairDevice()
            } label: {
                Label("Pair Device…", systemImage: "qrcode")
                    .frame(maxWidth: .infinity)
            }
            .controlSize(.small)
            .disabled(!presentation.canPair)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func statusDotColor(for p: StatusPresentation) -> Color {
        if !p.attention.isEmpty { return .orange }
        switch p.glyph {
        case .connected, .streaming: return .green
        case .idle: return .accentColor
        case .attention: return .orange
        }
    }
}

/// Where DuoDeck's windows appear, and how they come forward.
@MainActor
enum WindowPlacement {
    /// Restore and activate an app window on a real display, including a Dock-reopened window.
    static func bringForward(_ window: NSWindow) {
        if window.isMiniaturized { window.deminiaturize(nil) }
        if onNoUsefulScreen(window), let area = NSScreen.screens.first?.visibleFrame {
            let size = window.frame.size
            window.setFrameOrigin(NSPoint(x: area.midX - size.width / 2, y: area.midY - size.height / 2))
        }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                if !window.isKeyWindow { window.orderFrontRegardless() }
            }
        }
    }

    /// A window a device put up (a pairing window it asked for, the cable notice): in front of every
    /// app's windows (over a full-screen app too, with `.fullScreenAuxiliary` in its collection
    /// behavior), off the virtual display, without activating DuoDeck or taking the keyboard, so a
    /// device's request can never swallow what is being typed in another app. A click makes it key.
    /// (docs/home-pairing-plan.md §6.3)
    static func showInFront(_ window: NSWindow) {
        if onNoUsefulScreen(window), let area = NSScreen.screens.first?.visibleFrame {
            let size = window.frame.size
            window.setFrameOrigin(NSPoint(x: area.midX - size.width / 2, y: area.midY - size.height / 2))
        }
        window.orderFrontRegardless()
    }

    private static func onNoUsefulScreen(_ window: NSWindow) -> Bool {
        guard let screen = window.screen else { return true }
        guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return false }
        return StreamCoordinator.isDuoDeckVirtualDisplay(id)
    }
}
