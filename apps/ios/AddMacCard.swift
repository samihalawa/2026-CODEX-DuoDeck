import SwiftUI
import StreamProtocol

/// How the connect screen's column sits on this screen (docs/remote-access-plan.md §7.10).
struct ConnectLayout {
    let size: CGSize
    /// The Duo's fold across this screen (iOS 27.1, DuoPosture); `.inferred` before it, and on every
    /// other device, where the rules below are what they were.
    var fold: FoldInfo = .inferred

    /// 380 pt, or the screen's width less 32 pt on one narrower than 412 pt (which also gives the
    /// old column the margin it lacked at 375 pt).
    var columnWidth: CGFloat { size.width < 412 ? max(200, size.width - 32) : 380 }
    /// The column's leading edge: where the 380 pt column sits centred, or, across the book pose's
    /// fold, centred in the leading page. What widens the column (the side-by-side card) grows
    /// towards the trailing edge, so the title never moves sideways.
    var columnX: CGFloat { DuoPosture.columnX(columnWidth: columnWidth, screenWidth: size.width, fold: fold) }
    /// The Duo half-folded upright (the laptop pose): the room above the fold, where the column
    /// lives, so nothing crosses it and the keyboard has the lower half. Before iOS 27.1 the fold
    /// is the middle of a 710×1000-like screen (DuoPosture.crease); open flat there is none.
    var topRoom: CGFloat? { DuoPosture.crease(size, fold)?.top }
    var topHalf: Bool { topRoom != nil }
    /// The laptop pose as the device reports it (iOS 27.1): the room above the fold, all the
    /// connect screen's column has; it scrolls there. Nil elsewhere, the inferred crease included.
    var roomAboveFold: CGFloat? { DuoPosture.roomAboveFold(size, fold) }
    /// The book pose: the leading page's width, which holds what would cross the fold.
    var leadingPage: CGFloat? { DuoPosture.leadingPage(fold) }
    /// Any height under 520 pt (the Duo's outer display on its side, an iPhone in landscape), or a
    /// room above the laptop pose's fold under that (373.5 pt with the status bar): the card goes
    /// side by side.
    var short: Bool { size.height < 520 || (roomAboveFold ?? .infinity) < 520 }
}

/// Add a Mac (docs/remote-access-plan.md §7.7–7.8, §7.10), unfolded in the connect screen's column
/// in place of the rows. Scanning the code on the Mac is the default; Enter Code Instead types its
/// address and 12-digit code. Pairing progress and every error show inline, never in an alert.
///
/// The home card (docs/home-pairing-plan.md §7.5, §7.7–7.8) is the same card for a row whose Mac
/// shows its code because a tap asked (`home`, the row's name): the scanner, or the code alone,
/// both going to the door the ask reached (StreamClient.pairHome, the scanner through `scanned`);
/// one line of words, which is also its collapsed line; every layout rule as above.
struct AddMacCard: View {
    @ObservedObject var client: StreamClient
    let layout: ConnectLayout
    /// The scanner, or the typed path; the connect screen keeps it so the harness can start there.
    @Binding var typed: Bool
    let scannerMode: CodeScanner.Mode
    /// Folds the card back (Cancel, Esc, the VoiceOver escape gesture).
    let close: () -> Void
    /// A field has the keyboard: the column collapses its words to one line.
    @Binding var editing: Bool
    /// The home card's Mac, as its row names it; nil for Add a Mac.
    var home: String? = nil

    @State private var address = ""
    @State private var code = ""
    @State private var showManualAddress = false
    @FocusState private var focus: Field?
    enum Field: Hashable { case address, code }

    private var nearbyMacs: [FoundMac] {
        client.macs.filter { $0.route != .remote && $0.endpoint != nil }
    }

    private var device: String { StreamClient.deviceWord }
    private var working: Bool { if case .working = client.pairing { return true }; if case .paired = client.pairing { return true }; return false }
    private var problem: PairingProblem? { if case .failed(let p) = client.pairing { return p }; return nil }

    /// The Duo's hinge (iOS 27.1): in the laptop pose the reading goes above the fold and the
    /// controls below it.
    @Environment(\.duoEnvironment) private var duoEnvironment

    var body: some View {
        GeometryReader { geo in
            // The fold in this card's own space: the laptop pose's band, if it crosses the card (`D2`, `D5`).
            if let band = DuoPosture.read(geo, duoEnvironment).info(in: geo.size).horizontalBand,
               band.minY > 120 + ControlSize.foldClearance, geo.size.height - band.maxY > 120 + ControlSize.foldClearance {
                // Above the fold what is read (the instruction, the code or the camera, whole: never
                // cut by the fold); below it what is touched, the method first. One surface behind
                // both, so the fold is not a band of another colour.
                VStack(spacing: 0) {
                    Form { reading(split: true) }
                        .frame(height: band.minY - ControlSize.foldClearance)
                    Color.clear.frame(height: band.height + ControlSize.foldClearance * 2)
                    Form {
                        Section { methodPicker }
                        controls
                    }
                }
                .scrollContentBackground(.hidden)
                .background(Color(.systemGroupedBackground).ignoresSafeArea())
            } else {
                Form {
                    reading(split: false)
                    controls
                }
            }
        }
        .onChange(of: focus) { _, f in editing = f != nil }
        .accessibilityAction(.escape, close)
        .background(EscapeKey(action: close))
    }

    /// What is read: the instruction, the method, the code or the camera, and the problem.
    /// Scan code or Enter code: with the reading on one page, under the fold in the laptop pose.
    @ViewBuilder private var methodPicker: some View {
        if CodeScanner.isSupported || scannerMode != .live {
            Picker("Pairing method", selection: Binding(get: { typed }, set: { value in
                client.pairing = .idle
                focus = nil
                typed = value
            })) {
                Text("Scan code").tag(false)
                Text("Enter code").tag(true)
            }
            .pickerStyle(.segmented)
            .disabled(working)
        }
    }

    /// `split`: the laptop pose, where the method is the first control under the fold and the
    /// camera keeps to the room above it.
    @ViewBuilder private func reading(split: Bool) -> some View {
        Section {
            Text(home.map { "Enter or scan the code shown on \($0)." }
                 ?? "On your Mac, open DuoDeck Host and choose Pair iPhone or iPad…")
                .font(.body)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !split { methodPicker }
        }
        if typed {
            Section {
                TextField(PairingCodeInput.placeholder, text: $code)
                    .font(.title3.monospacedDigit())
                    .keyboardType(PairingField.codeKeyboard)
                    .textContentType(.oneTimeCode)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .focused($focus, equals: .code)
                    .disabled(working)
                    .onChange(of: code) { _, next in
                        let formatted = PairingCodeInput.grouped(next)
                        if formatted != code { code = formatted }
                        if PairingCodeInput.isComplete(formatted), !working {
                            pair()
                        }
                    }
                    .onSubmit(pair)
            } footer: {
                VStack(alignment: .leading, spacing: Space.s2) {
                    if case .paired(let name) = client.pairing {
                        Label("Paired with \(name).", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    } else if let problem, problem.field == .code {
                        ProblemLine(text: problem.text)
                    }
                    if home != nil {
                        Text("The 12-digit code is shown on your Mac.")
                    } else if let first = nearbyMacs.first {
                        Text(nearbyMacs.count == 1
                             ? "Pairs automatically with \(first.name). No address needed."
                             : "Pairs automatically with \(nearbyMacs.count) nearby Macs. No address needed.")
                    } else {
                        Text("Enter the 12-digit code shown on your Mac. DuoDeck finds Macs on Wi-Fi or USB automatically.")
                    }
                }
                .foregroundStyle(.secondary)
            }
        } else if !working {
            Section {
                CodeScanner(mode: scannerMode,
                            onLink: { client.scanned($0, tapped: $1, overlay: false) },
                            retryNeedsTap: client.scanRetryNeedsTap, mac: home)
                    .frame(height: layout.short || split ? 210 : 280)
                    .listRowInsets(EdgeInsets())
            } footer: {
                Text("Point the camera at the pairing code on your Mac.").foregroundStyle(.secondary)
            }
        }
    }

    /// What is acted on: the address, Pair Mac and the progress.
    @ViewBuilder private var controls: some View {
        if typed {
            if home == nil {
                Section {
                    DisclosureGroup("Different network? Enter address (optional)", isExpanded: $showManualAddress) {
                        PairingField(prompt: "Mac address (optional)", label: "Address", text: $address,
                                     keyboard: .URL, submit: .go)
                            .focused($focus, equals: .address)
                            .onSubmit(pair)
                        if let problem, problem.field == .address { ProblemLine(text: problem.text) }
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                }
                .disabled(working)
                .onChange(of: problem?.field) { _, field in
                    if field == .address { showManualAddress = true }
                }
            }
            Section {
                Button(action: pair) {
                    Text("Pair Mac").font(.headline).frame(maxWidth: .infinity)
                }
                .glassButton(prominent: true)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .disabled(working || !PairingCodeInput.isComplete(code))
                .keyboardShortcut(.defaultAction)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }
        }
        Section { progress }
    }

    private func pair() {
        guard !working else { return }
        focus = nil
        if home != nil {
            client.pairHome(code: code)
        } else if address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            client.pairCodeWithoutAddress(code: code, overlay: false)
        } else {
            client.pairTyped(code: code, address: address, overlay: false)
        }
    }

    // MARK: Progress and errors

    @ViewBuilder private var progress: some View {
        switch client.pairing {
        case .working(let text):
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(text)
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .frame(minHeight: 24)
            .accessibilityElement(children: .combine)
        case .paired(let name) where !typed:
            Label("Paired with \(name).", systemImage: "checkmark.circle.fill")
                .font(.footnote)
                .foregroundStyle(.green)
        case .failed(let p) where p.field == .card || !typed:
            ProblemLine(text: p.text)
        default:
            EmptyView()
        }
    }

}

/// A 48 pt field on the drawer's control colour, like the app drawer's search field.
struct PairingField: View {
    let prompt: String
    let label: String
    @Binding var text: String
    var keyboard: UIKeyboardType = .default
    var submit: SubmitLabel = .done
    var monospaced = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label).font(.subheadline).foregroundStyle(.secondary)
            TextField("", text: $text, prompt: Text(prompt))
                .font(monospaced ? .body.monospacedDigit() : .body)
                .foregroundStyle(.primary)
                .textFieldStyle(.plain)
                .keyboardType(keyboard)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(submit)
                .accessibilityLabel(label)
                .frame(minHeight: 32)
        }
        .padding(.vertical, 4)
    }

    /// The number pad on a phone (the Duo's is what the digits are for). On an iPad the number pad
    /// floats as a popover that swallows the next tap outside it, so Pair took two taps (measured
    /// on the simulator): the docked keyboard's numbers and punctuation instead, whose Return
    /// pairs.
    static var codeKeyboard: UIKeyboardType {
        UIDevice.current.userInterfaceIdiom == .pad ? .numbersAndPunctuation : .numberPad
    }

    /// "4829 1355 7208" as it is typed or pasted: digits only, at most 12, in groups of 4.
    static func grouped(_ text: String) -> String {
        let digits = text.filter { $0.isASCII && $0.isNumber }.prefix(12)
        return stride(from: 0, to: digits.count, by: 4).map { i -> String in
            let start = digits.index(digits.startIndex, offsetBy: i)
            return String(digits[start..<digits.index(start, offsetBy: min(4, digits.count - i))])
        }.joined(separator: " ")
    }
}

/// An inline problem, in the warning colour, under the field it belongs to; VoiceOver announces it.
struct ProblemLine: View {
    let text: String
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .font(.footnote)
        .foregroundStyle(.orange)
        .accessibilityElement(children: .combine)
        .onAppear { AccessibilityNotification.Announcement(text).post() }
        .onChange(of: text) { _, t in AccessibilityNotification.Announcement(t).post() }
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

/// A duodeck://pair link from outside the app, waiting for the person (§7.7): shown in the card's
/// place on the connect screen, or over the stream. Never acted on by itself: a poster or a message
/// could otherwise add a look-alike "Mac" that collects keystrokes.
struct LinkConfirmation: View {
    let link: PairLink
    let pair: () -> Void
    let cancel: () -> Void

    private var at: String { link.addresses.first?.text ?? "its address" }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Pair with \(link.name) at \(at)?")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text("Only pair with a code your own Mac shows.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 16) {
                GlassButton(title: "Pair", prominent: true, action: pair)
                Button("Cancel", action: cancel)
                    .glassButton(prominent: false)
                    .frame(minHeight: 44)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .accessibilityAction(.escape, cancel)
    }
}
