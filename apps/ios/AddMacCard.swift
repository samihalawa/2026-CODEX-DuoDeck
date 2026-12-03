import SwiftUI
import StreamProtocol

/// Add Mac (route `macs/add`, AddMacScreen): an "On your Mac" section (one instruction and the
/// download link), Scan Code / Enter Code, the scanner or the 12-digit field, and on Enter Code a row
/// "Mac on Another Network" that pushes `macs/add/address`. There is no Pair button: a scanned code,
/// or the twelfth digit, pairs at once; while it pairs a disabled Pairing… button stands under the
/// field, and a code that did not work is a Callout there. Opened from a nearby Mac (`home`), it is
/// titled "Pair ‹name›", starts on Enter Code and pairs with the code that Mac shows
/// (StreamClient.pairHome). Success closes the sheet and opens the session (ConnectScreen).
struct AddMacView: View {
    @ObservedObject var client: StreamClient
    /// The nearby Mac it pairs, as its row names it; nil for Add Mac.
    let home: String?
    let scannerMode: CodeScanner.Mode
    /// Cancel, swipe down, Esc, the VoiceOver escape gesture.
    let close: () -> Void

    enum Route: Hashable { case address }

    @State private var typed: Bool
    @State private var code = ""
    @State private var address = ""
    @State private var addressCode = ""
    @State private var path: [Route] = []
    @FocusState private var focus: Field?
    enum Field: Hashable { case code, address, addressCode }

    init(client: StreamClient, home: String?, scannerMode: CodeScanner.Mode, typed: Bool, close: @escaping () -> Void) {
        self.client = client
        self.home = home
        self.scannerMode = scannerMode
        self.close = close
        _typed = State(initialValue: typed || home != nil || (scannerMode == .live && !CodeScanner.isSupported))
    }

    private var working: Bool {
        switch client.pairing {
        case .working, .paired: return true
        default: return false
        }
    }
    private var problem: PairingProblem? { if case .failed(let p) = client.pairing { return p }; return nil }
    private var canScan: Bool { CodeScanner.isSupported || scannerMode != .live }

    var body: some View {
        NavigationStack(path: $path) {
            GeometryReader { geo in
                // A short sheet (the Duo upright, an iPhone on its side): the scanner is a strip and the
                // On your Mac section goes under the code, so the camera or the field comes first.
                let short = geo.size.height < 600
                Form {
                    if !short && home == nil { onYourMac }
                    method
                    if typed { enterCode } else { scanCode(short: short) }
                    if short && home == nil { onYourMac }
                }
            }
            .navigationTitle(home.map { "Pair \($0)" } ?? "Add Mac")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: close).keyboardShortcut(.cancelAction)
                }
            }
            .navigationDestination(for: Route.self) { _ in anotherNetwork }
        }
        .accessibilityAction(.escape, close)
        .background(EscapeKey(action: close))
    }

    private var onYourMac: some View {
        Section("On your Mac") {
            Label("Open DuoDeck Host and choose Pair iPhone or iPad", systemImage: "macwindow")
            ShareLink(item: DuoDeckLinks.download) {
                Label("Send Download Link to Your Mac", systemImage: "square.and.arrow.up")
            }
        }
    }

    @ViewBuilder private var method: some View {
        if canScan {
            Section {
                Picker("Pairing method", selection: Binding(get: { typed }, set: { value in
                    client.pairing = .idle
                    focus = nil
                    typed = value
                })) {
                    Text("Scan Code").tag(false)
                    Text("Enter Code").tag(true)
                }
                .pickerStyle(.segmented)
                .disabled(working)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }
        }
    }

    private func scanCode(short: Bool) -> some View {
        Section {
            if working {
                pairingButton
            } else {
                CodeScanner(mode: scannerMode,
                            onLink: { client.scanned($0, tapped: $1, overlay: false) },
                            retryNeedsTap: client.scanRetryNeedsTap, mac: home, short: short)
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
            }
            if let problem { failure(problem) }
        } footer: {
            Text("Point the camera at the code on your Mac.")
        }
    }

    @ViewBuilder private var enterCode: some View {
        Section {
            codeField($code, focused: .code)
                .onChange(of: code) { _, next in
                    let formatted = PairingCodeInput.grouped(next)
                    if formatted != code { code = formatted }
                    if PairingCodeInput.isComplete(formatted), !working { pair() }
                }
            if working { pairingButton }
            if let problem { failure(problem) }
        } footer: {
            Text(footer)
        }
        if home == nil {
            Section {
                NavigationLink("Mac on Another Network", value: Route.address)
                    .disabled(working)
            }
        }
    }

    private var footer: String {
        if let home, client.homeAsk?.phase == .asking { return "Asking \(home) to show its code…" }
        return "The 12-digit code is shown on your Mac."
    }

    /// `macs/add/address`: a Mac reached through a VPN or a forwarded port (Away from Home).
    private var anotherNetwork: some View {
        Form {
            Section {
                TextField("studio.example.net or 203.0.113.7", text: $address)
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.next)
                    .focused($focus, equals: .address)
                    .onSubmit { focus = .addressCode }
                    .disabled(working)
            } header: {
                Text("Address")
            } footer: {
                Text("The address DuoDeck Host shows under Network, Away from Home. Add :port if it is not the usual one.")
            }
            Section {
                codeField($addressCode, focused: .addressCode)
                    .onChange(of: addressCode) { _, next in
                        let formatted = PairingCodeInput.grouped(next)
                        if formatted != addressCode { addressCode = formatted }
                        if PairingCodeInput.isComplete(formatted), !working { pairAtAddress() }
                    }
                if working { pairingButton }
                if let problem { failure(problem) }
            } header: {
                Text("Code")
            } footer: {
                Text("The 12-digit code from Pair iPhone or iPad on that Mac.")
            }
        }
        .navigationTitle("Mac on Another Network")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { client.pairing = .idle; focus = .address }
    }

    private func codeField(_ text: Binding<String>, focused field: Field) -> some View {
        TextField(PairingCodeInput.placeholder, text: text)
            .font(.title3.monospacedDigit())
            .keyboardType(PairingField.codeKeyboard)
            .textContentType(.oneTimeCode)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .focused($focus, equals: field)
            .disabled(working)
            .accessibilityLabel("Pairing code")
            .onAppear { if field == .code { focus = .code } }
    }

    /// Pairing…: the prominent button, disabled, with the spinner (AddMacScreen "States").
    private var pairingButton: some View {
        Button {} label: {
            HStack(spacing: Space.s2) {
                ProgressView()
                Text("Pairing…")
            }
            .frame(maxWidth: .infinity)
        }
        .systemGlass(prominent: true)
        .controlSize(.large)
        .disabled(true)
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets())
    }

    private func failure(_ problem: PairingProblem) -> some View {
        Group {
            if problem.field == .code {
                Callout(tone: .error, title: "That code did not work", text: problem.text)
            } else {
                Callout(tone: .error, title: problem.text)
            }
        }
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets())
        .onAppear { AccessibilityNotification.Announcement(problem.text).post() }
    }

    private func pair() {
        guard !working else { return }
        if home != nil {
            client.pairHome(code: code)
        } else {
            client.pairCodeWithoutAddress(code: code, overlay: false)
        }
    }

    private func pairAtAddress() {
        guard !working else { return }
        if address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            client.pairCodeWithoutAddress(code: addressCode, overlay: false)
        } else {
            client.pairTyped(code: addressCode, address: address, overlay: false)
        }
    }
}

/// The pairing code's keyboard, for every field that takes a code.
enum PairingField {
    /// The number pad on a phone (the Duo's is what the digits are for). On an iPad the number pad
    /// floats as a popover that swallows the next tap outside it, so Pair took two taps (measured
    /// on the simulator): the docked keyboard's numbers and punctuation instead.
    static var codeKeyboard: UIKeyboardType {
        UIDevice.current.userInterfaceIdiom == .pad ? .numbersAndPunctuation : .numberPad
    }
}

/// Esc on a hardware keyboard, also while a field has the keyboard. The text system may claim a
/// key before any key command sees it, and SwiftUI's `.cancelAction` shortcut does not ask for
/// priority, so while this view is on screen a key command that does sits on the hosting
/// controller, which every responder chain in the window passes through. ⌘. stays with the
/// Cancel buttons' shortcuts (verified in the simulator). XCUITest's Escape never reaches the app on
/// the iPadOS 27 simulator, but a virtual keyboard's does (Tests/keyrig): there this command closed the
/// Settings panel and skipped the tour, with nothing sent to the Mac (docs/hardware-keyboard-plan.md).
/// A real keyboard on a device decides (R12).
struct EscapeKey: UIViewRepresentable {
    let action: () -> Void

    /// An EscapeKey is on screen in `window` (the tour, the pairing overlay, the Settings panel, the Add a
    /// Mac card): Esc pressed there is its, and the stream's input view in that window leaves Esc alone
    /// (InputOverlayView.keyCommands; docs/hardware-keyboard-plan.md §1). Only that window's: each DuoDeck
    /// window has its own responder chain, and a key pressed in one never reaches an EscapeKey's command
    /// in another, so Settings open in a window behind leaves Esc to the stream in front.
    static func onScreen(in window: UIWindow?) -> Bool {
        guard let window else { return false }
        return Anchor.live.contains { $0.window === window }
    }

    func makeUIView(context: Context) -> Anchor { Anchor() }
    func updateUIView(_ anchor: Anchor, context: Context) { anchor.action = action }
    static func dismantleUIView(_ anchor: Anchor, coordinator: ()) { anchor.detach() }

    /// A zero-size view that finds its view controller when it joins a window.
    final class Anchor: UIView {
        var action: (() -> Void)?
        /// The anchors on screen in every DuoDeck window, newest last: in one window the pairing overlay
        /// over a card answers first.
        fileprivate static var live: [Anchor] = []
        private weak var host: UIViewController?
        private let command: UIKeyCommand = {
            let command = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [],
                                       action: #selector(UIViewController.duodeckEscapeKey(_:)))
            command.wantsPriorityOverSystemBehavior = true
            return command
        }()

        init() {
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            isAccessibilityElement = false
        }
        required init?(coder: NSCoder) { fatalError("not used") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { detach() } else { attach() }
        }

        private func attach() {
            guard host == nil else { return }
            var responder: UIResponder? = next
            while let r = responder, !(r is UIViewController) { responder = r.next }
            guard let controller = responder as? UIViewController else { return }
            host = controller
            controller.addKeyCommand(command)
            Self.live.append(self)
        }

        func detach() {
            host?.removeKeyCommand(command)
            host = nil
            Self.live.removeAll { $0 === self }
        }

        /// Esc pressed in `window`: the newest anchor there answers, never one in another DuoDeck window,
        /// whose panel the person is not looking at.
        fileprivate static func fire(in window: UIWindow?) {
            guard let window, let anchor = live.last(where: { $0.window === window }) else {
                #if DEBUG
                print("escape: Esc, and no EscapeKey in its window: nothing")
                #endif
                return
            }
            #if DEBUG
            let elsewhere = live.filter { $0.window !== window }.count
            print("escape: Esc to what is on screen in its window (its EscapeKey), not to the Mac"
                  + (elsewhere == 0 ? "" : "; \(elsewhere) in other windows, left alone"))
            #endif
            anchor.action?()
        }
    }
}

extension UIViewController {
    /// EscapeKey's command: the chain from whichever responder has the keyboard reaches a view
    /// controller in the window where the key was pressed, which hands the key to the newest anchor in
    /// that window.
    @objc fileprivate func duodeckEscapeKey(_ sender: UIKeyCommand) {
        EscapeKey.Anchor.fire(in: viewIfLoaded?.window)
    }
}
