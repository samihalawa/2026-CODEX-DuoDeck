import SwiftUI
import UIKit
import AVFoundation
import StreamProtocol

// The iPhone Duo's back screen during a session: off, a copy of the Mac's picture, or a trackpad for
// the fingers behind the device.
//
// iOS 27.1 shows an app's scene accessory on the back screen while the app runs a camera capture
// session (CameraCaptureAccessory), so the camera runs only while a mode is on, the app is open on the
// inner screen and a Mac is connected. Nothing is recorded: no output is attached to the session.
//
// The trackpad goes the way the holder feels it. Both screens turn with gravity, each upright for
// whoever looks at it, so the back is the front seen from behind in every pose: left and right swap,
// up stays up (`BackPadView.refreshAxis`). Swipes and scrolling follow the same mapping.

/// What the back screen does during a session.
enum BackScreenMode: String, CaseIterable, Identifiable {
    case off, mirror, mirrorSmart, trackpad, zoom

    static let key = "DuoDeck.backScreen"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: return "Off"
        case .mirror: return "Mirror"
        case .mirrorSmart: return "Mirror Smart"
        case .trackpad: return "Trackpad"
        case .zoom: return "Zoom"
        }
    }

    var symbol: String {
        switch self {
        case .off: return "rectangle.slash"
        case .mirror: return "rectangle.on.rectangle"
        case .mirrorSmart: return "arrow.up.left.and.arrow.down.right"
        case .trackpad: return "rectangle.and.hand.point.up.left"
        case .zoom: return "plus.magnifyingglass"
        }
    }

    static func stored(_ raw: String?) -> BackScreenMode {
        if raw == "mirrorFill" { return .mirrorSmart }
        return BackScreenMode(rawValue: raw ?? "") ?? .off
    }

    static func migrate(_ defaults: UserDefaults = .standard) {
        let migration = "DuoDeck.backScreenModesMigrated"
        guard !defaults.bool(forKey: migration) else { return }
        let raw = defaults.string(forKey: key)
        let legacyStyle = "DuoDeck.backMirrorStyle"
        if raw == "mirrorFill" || (raw == "mirror" && defaults.string(forKey: legacyStyle) != "whole") {
            defaults.set(mirrorSmart.rawValue, forKey: key)
        }
        defaults.removeObject(forKey: legacyStyle)
        defaults.set(true, forKey: migration)
    }

    static var current: BackScreenMode { stored(UserDefaults.standard.string(forKey: key)) }
}

// MARK: - Camera

/// Keeps a capture session running while the back screen is in use. No output, nothing recorded.
final class BackScreenCamera: @unchecked Sendable {
    static let shared = BackScreenCamera()

    private let session = AVCaptureSession()
    /// A preview layer view mounted behind the root view while the app is open, so iOS keeps the
    /// capture session active and presents the CameraCaptureAccessory on the back screen.
    @MainActor let previewView = BackScreenPreviewView()
    private let queue = DispatchQueue(label: "DuoDeck.backScreen.camera")
    private var configured = false
    private var wanted = false
    private var observers: [NSObjectProtocol] = []

    private var previewAttached = false

    func set(running on: Bool) {
        queue.async {
            self.wanted = on
            if !on {
                if self.session.isRunning { self.session.stopRunning() }
            }
        }
        guard on else { return }
        let auth = AVCaptureDevice.authorizationStatus(for: .video)
        if auth == .authorized {
            ensurePreviewAndStart()
            return
        }
        if auth == .denied || auth == .restricted {
            #if DEBUG
            print("backscreen: camera access denied")
            #endif
            return
        }
        Task {
            guard await AVCaptureDevice.requestAccess(for: .video) else {
                #if DEBUG
                print("backscreen: camera access denied")
                #endif
                return
            }
            self.ensurePreviewAndStart()
        }
    }

    func resumeIfWanted() {
        queue.async {
            guard self.wanted else { return }
            self.start()
        }
    }

    private func ensurePreviewAndStart() {
        let attachPreview = {
            MainActor.assumeIsolated {
                if !self.previewAttached {
                    self.previewView.previewLayer.session = self.session
                    self.previewView.previewLayer.videoGravity = .resizeAspectFill
                    self.previewAttached = true
                }
            }
            self.queue.async { self.start() }
        }
        if Thread.isMainThread {
            attachPreview()
        } else {
            DispatchQueue.main.async(execute: attachPreview)
        }
    }

    private func start() {
        guard wanted else { return }
        if !configured {
            guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
                  let input = try? AVCaptureDeviceInput(device: device) else { return }
            session.beginConfiguration()
            if session.canSetSessionPreset(.low) { session.sessionPreset = .low }
            if session.canAddInput(input) { session.addInput(input) }
            if session.isMultitaskingCameraAccessSupported { session.isMultitaskingCameraAccessEnabled = true }
            session.commitConfiguration()
            configured = true
            // An interruption or an error would otherwise leave the back screen dark.
            for name in [AVCaptureSession.runtimeErrorNotification, AVCaptureSession.interruptionEndedNotification, AVCaptureSession.wasInterruptedNotification] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: session, queue: nil) { [weak self] _ in
                    guard let self else { return }
                    if name != AVCaptureSession.wasInterruptedNotification {
                        self.queue.async { self.start() }
                    }
                })
            }
        }
        if !session.isRunning { session.startRunning() }
        #if DEBUG
        print("backscreen: camera \(session.isRunning ? "running" : "not running") · multitasking \(session.isMultitaskingCameraAccessEnabled) · inputs \(session.inputs.count)")
        #endif
    }
}

final class BackScreenPreviewView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
}

private struct BackScreenPreviewHost: UIViewRepresentable {
    func makeUIView(context: Context) -> BackScreenPreviewView { BackScreenCamera.shared.previewView }
    func updateUIView(_ uiView: BackScreenPreviewView, context: Context) {}
}

// MARK: - The scene accessory

/// Presents the back screen's surface and runs the camera exactly while it is wanted.
struct BackScreenHost: ViewModifier {
    @ObservedObject var client: StreamClient
    @Environment(\.duoEnvironment) private var duo
    @Environment(\.scenePhase) private var phase
    @AppStorage(BackScreenMode.key) private var raw = BackScreenMode.off.rawValue
    @State private var onInnerDisplay = false

    private var mode: BackScreenMode { BackScreenMode.stored(raw) }
    /// Open on the inner screen with a Mac connected and a mode chosen. Folded shut, DuoDeck itself is
    /// on the outer screen, so nothing is presented there. Guard against a stale `.closed` / `.unknown`
    /// hinge event when the window clearly occupies the inner display (669×951 or 951×669 pt, or a
    /// `.division` reserved region).
    private var isOpenOnInnerDisplay: Bool {
        duo.hinge == .partiallyOpen || duo.hinge == .fullyOpen || onInnerDisplay
    }
    private var wanted: Bool {
        client.connected && mode != .off && phase != .background && isOpenOnInnerDisplay
    }

    func body(content: Content) -> some View {
        presented(content)
            .background {
                GeometryReader { geo in
                    Color.clear
                        .onAppear { updateInnerDisplay(geo) }
                        .onChange(of: geo.size) { _, _ in updateInnerDisplay(geo) }
                }
                .ignoresSafeArea()
            }
            .background {
                BackScreenPreviewHost()
                    .frame(width: 1, height: 1)
                    .opacity(0.01)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .onChange(of: wanted, initial: true) { _, on in
                #if DEBUG
                print("backscreen: wanted \(on) (mode \(mode.rawValue), hinge \(duo.hinge.rawValue), inner \(onInnerDisplay), connected \(client.connected))")
                #endif
                BackScreenCamera.shared.set(running: on)
                if !on { client.setBackPad(false) }
            }
            .onChange(of: phase) { _, newPhase in
                if newPhase == .active, wanted {
                    BackScreenCamera.shared.resumeIfWanted()
                }
            }
    }

    private func updateInnerDisplay(_ geo: GeometryProxy) {
        let shortSide = min(geo.size.width, geo.size.height)
        let longSide = max(geo.size.width, geo.size.height)
        let hasDivision: Bool
        if #available(iOS 27.1, *) {
            hasDivision = geo.reservedRegions(kind: .division, options: .includeInactive).first != nil
        } else {
            hasDivision = false
        }
        let nowInner = hasDivision || (shortSide >= 600 && longSide >= 800)
        if nowInner != onInnerDisplay { onInnerDisplay = nowInner }
    }

    @ViewBuilder private func presented(_ content: Content) -> some View {
        if #available(iOS 27.1, *) {
            content.sceneAccessory {
                CameraCaptureAccessory {
                    BackScreenSurface(client: client)
                }
                .onAvailabilityChange { available in
                    #if DEBUG
                    print("backscreen: accessory available \(available)")
                    #endif
                    if !available && wanted && phase == .active {
                        BackScreenCamera.shared.resumeIfWanted()
                    }
                }
            }
        } else {
            content
        }
    }
}

// MARK: - The surface

struct BackScreenSurface: View {
    @ObservedObject var client: StreamClient
    @AppStorage(BackScreenMode.key) private var raw = BackScreenMode.off.rawValue
    @AppStorage(SessionPreferences.pointerSpeed) private var speed = 1.25
    @AppStorage(SessionPreferences.haptics) private var haptics = true
    /// The trackpad's hint shows until the first touch on it.
    @State private var padUsed = false

    private var mode: BackScreenMode { BackScreenMode.stored(raw) }

    /// Content drawn flat (BackScreen page): black ground, system type in white, nothing else.
    var body: some View {
        ZStack {
            Color.black
            switch client.connected ? mode : .off {
            case .off:
                EmptyView()
            case .mirror:
                BackMirror(client: client, fill: false, smartZoom: false)
                    .id("back-mirror-layer")
            case .mirrorSmart:
                BackMirror(client: client, fill: true, smartZoom: true)
                    .id("back-mirror-layer")
            case .trackpad:
                if !padUsed {
                    VStack {
                        Spacer()
                        Text("Move with one finger · Scroll with two")
                            .font(.footnote)
                            .foregroundStyle(.white.opacity(0.6))
                            .multilineTextAlignment(.center)
                            .padding(24)
                    }
                    .allowsHitTesting(false)
                }
                BackPad(client: client, speed: CGFloat(speed), zoom: false)
                    .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { _ in padUsed = true })
            case .zoom:
                zoomFactor
                BackPad(client: client, speed: CGFloat(speed), zoom: true)
            }
        }
        .ignoresSafeArea()
        .onChange(of: mode == .trackpad && client.connected, initial: true) { _, on in
            client.setBackPad(on)
        }
        .onDisappear { client.setBackPad(false) }
    }

    /// Zoom: the factor in large system type; the whole screen slides it.
    private var zoomFactor: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { _ in
            let scale = client.pictureZoom?.zoom.scale ?? 1
            VStack(spacing: 12) {
                Text(String(format: "%.1f×", scale))
                    .font(.largeTitle.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                Text("Slide up to zoom in, down to zoom out")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.6))
            }
            .multilineTextAlignment(.center)
            .padding(24)
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Mirror

private struct BackMirror: UIViewRepresentable {
    let client: StreamClient
    let fill: Bool
    var smartZoom: Bool = false

    func makeUIView(context: Context) -> BackMirrorView {
        let view = BackMirrorView()
        view.source = client.displayView
        view.automationFocus = { [weak client] in client?.automationFocus }
        view.smartZoom = smartZoom
        view.fill = fill
        view.videoSize = client.videoSize
        return view
    }

    func updateUIView(_ view: BackMirrorView, context: Context) {
        view.source = client.displayView
        view.automationFocus = { [weak client] in client?.automationFocus }
        view.smartZoom = smartZoom
        view.fill = fill
        view.videoSize = client.videoSize
    }

    static func dismantleUIView(_ view: BackMirrorView, coordinator: ()) {
        view.stopFollowing()
        view.detachFromSource()
    }
}

/// The back screen's copy of the picture. Fitted, it is the whole picture inside the view. Filling, it
/// covers the view whatever its shape, and the part that does not fit slides so the pointer stays in
/// view: an upright Mac picture on a back screen held sideways shows the band around the pointer,
/// eased at the screen's rate, instead of a strip between two black margins.
final class BackMirrorView: UIView {
    let displayLayer = AVSampleBufferDisplayLayer()
    weak var source: HEVCDisplayView? {
        didSet {
            guard source !== oldValue else { return }
            oldValue?.detachMirror(displayLayer)
            if window != nil {
                source?.attachMirror(displayLayer)
            }
        }
    }
    var fill = false { didSet { if fill != oldValue { modeChanged() } } }
    var smartZoom = false { didSet { if smartZoom != oldValue { modeChanged() } } }
    var videoSize: CGSize = .zero { didSet { if videoSize != oldValue { setNeedsLayout() } } }
    private var link: CADisplayLink?
    private var lastTick: CFTimeInterval = 0
    private var hadNonZeroBounds = false
    private var sceneObserver: NSObjectProtocol?
    /// Where the filled picture is centred, a fraction of the picture (0…1).
    private var focus = CGPoint(x: 0.5, y: 0.5)
    private var focusVelocity = CGPoint.zero
    /// Dynamic zoom factor above aspect-fill (1.0 when idle, easing up to ~1.6 while moving).
    private var zoomScale: CGFloat = 1.0
    private var zoomVelocity: CGFloat = 0
    var automationFocus: (() -> (point: CGPoint, at: CFTimeInterval)?)?
    private var lastRawPointer: CGPoint = CGPoint(x: 0.5, y: 0.5)
    private var moveStartedAt: CFTimeInterval = 0
    private var lastMovedAt: CFTimeInterval = 0
    private var delayedTarget: CGPoint = CGPoint(x: 0.5, y: 0.5)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = true
        displayLayer.videoGravity = .resizeAspect
        layer.addSublayer(displayLayer)
        isUserInteractionEnabled = false
        sceneObserver = NotificationCenter.default.addObserver(
            forName: UIScene.didActivateNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.window != nil else { return }
            self.source?.refreshMirror(self.displayLayer)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit {
        if let sceneObserver { NotificationCenter.default.removeObserver(sceneObserver) }
        stopFollowing()
    }

    func detachFromSource() {
        source?.detachMirror(displayLayer)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            hadNonZeroBounds = bounds.width > 0 && bounds.height > 0
            source?.attachMirror(displayLayer)
        } else {
            hadNonZeroBounds = false
            source?.detachMirror(displayLayer)
        }
        modeChanged()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        place(animated: false)
        let nonZero = bounds.width > 0 && bounds.height > 0
        if nonZero && !hadNonZeroBounds && window != nil {
            hadNonZeroBounds = true
            source?.refreshMirror(displayLayer)
        }
    }

    private func modeChanged() {
        if fill && window != nil {
            if link == nil {
                let link = CADisplayLink(target: self, selector: #selector(step))
                link.preferredFrameRateRange = CAFrameRateRange(minimum: 20, maximum: 30, preferred: 30)
                link.add(to: .main, forMode: .common)
                self.link = link
            }
        } else {
            stopFollowing()
        }
        setNeedsLayout()
    }

    func stopFollowing() {
        link?.invalidate()
        link = nil
    }

    /// Smart Mirror: aspect-fills the outer screen and smoothly zooms (~1.6×) around the pointer
    /// after a 0.25 s delay with a 15% dead zone, critically damped smoothing (~0.35 s), and a
    /// gentle ease back to 1.0× after 2.5 s idle. Driven entirely by CADisplayLink.
    @objc private func step(_ displayLink: CADisplayLink) {
        let now = displayLink.timestamp
        let dt: CGFloat = lastTick > 0 ? CGFloat(min(max(now - lastTick, 1.0 / 120.0), 0.05)) : (1.0 / 60.0)
        lastTick = now

        let recent = automationFocus?()
        let target = recent.flatMap { now - $0.at < 0.85 ? $0.point : nil }
        let raw = target ?? source?.pointerFraction ?? CGPoint(x: 0.5, y: 0.5)
        let clamped = CGPoint(x: min(max(raw.x, 0), 1), y: min(max(raw.y, 0), 1))
        let movedDist = hypot(clamped.x - lastRawPointer.x, clamped.y - lastRawPointer.y)
        if movedDist > 0.004 {
            if now - lastMovedAt > 0.6 { moveStartedAt = now }
            lastMovedAt = now
            lastRawPointer = clamped
        }

        let isActive = smartZoom && lastMovedAt > 0 && (now - lastMovedAt) < 2.5
        let pastFollowDelay = isActive && (now - moveStartedAt) >= 0.25

        // Dead zone (15% diameter = 0.075 radius around target) keeps panning calm for small nudges.
        if pastFollowDelay {
            let dx = clamped.x - delayedTarget.x
            let dy = clamped.y - delayedTarget.y
            if hypot(dx, dy) > 0.075 {
                delayedTarget = clamped
            }
        } else if !smartZoom {
            delayedTarget = clamped
        }

        let targetZoom: CGFloat = (isActive && pastFollowDelay) ? 1.6 : 1.0
        // Critically damped spring: omega = 2/tau. Faster in (~0.35 s), softer out (~0.6 s).
        let zoomTau: CGFloat = targetZoom > zoomScale ? 0.35 : 0.60
        let zoomOmega = 2.0 / zoomTau
        let zAcc = zoomOmega * zoomOmega * (targetZoom - zoomScale) - 2.0 * zoomOmega * zoomVelocity
        zoomVelocity += zAcc * dt
        zoomScale = min(max(zoomScale + zoomVelocity * dt, 1.0), 1.8)

        let panTarget = (smartZoom && !isActive && zoomScale < 1.03) ? clamped : delayedTarget
        let panOmega: CGFloat = 2.0 / 0.35
        let fxAcc = panOmega * panOmega * (panTarget.x - focus.x) - 2.0 * panOmega * focusVelocity.x
        let fyAcc = panOmega * panOmega * (panTarget.y - focus.y) - 2.0 * panOmega * focusVelocity.y
        focusVelocity.x += fxAcc * dt
        focusVelocity.y += fyAcc * dt
        let next = CGPoint(x: min(max(focus.x + focusVelocity.x * dt, 0), 1),
                           y: min(max(focus.y + focusVelocity.y * dt, 0), 1))

        let zoomChanged = abs(zoomVelocity) > 0.0005 || abs(targetZoom - zoomScale) > 0.0005
        let panChanged = abs(next.x - focus.x) > 0.0003 || abs(next.y - focus.y) > 0.0003
        guard zoomChanged || panChanged else { return }
        focus = next
        place(animated: false)
    }

    private func place(animated: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        defer { CATransaction.commit() }
        guard fill, videoSize.width > 0, videoSize.height > 0, bounds.width > 0, bounds.height > 0 else {
            displayLayer.frame = bounds
            return
        }
        let base = Self.fillSize(video: videoSize, in: bounds.size)
        let scale = smartZoom ? zoomScale : 1.0
        let size = CGSize(width: base.width * scale, height: base.height * scale)
        displayLayer.frame = CGRect(origin: Self.fillOrigin(size: size, in: bounds.size, focus: focus), size: size)
    }

    /// The picture's size when it covers `view` at its own shape.
    static func fillSize(video: CGSize, in view: CGSize) -> CGSize {
        let scale = max(view.width / video.width, view.height / video.height)
        return CGSize(width: video.width * scale, height: video.height * scale)
    }

    /// Where the covering picture sits so that `focus` (a fraction of the picture) is as near the
    /// view's middle as its edges allow: never a gap at any edge.
    static func fillOrigin(size: CGSize, in view: CGSize, focus: CGPoint) -> CGPoint {
        func axis(_ length: CGFloat, _ room: CGFloat, _ f: CGFloat) -> CGFloat {
            let over = length - room
            guard over > 0 else { return 0 }
            return -min(max(f * length - room / 2, 0), over)
        }
        return CGPoint(x: axis(size.width, view.width, focus.x), y: axis(size.height, view.height, focus.y))
    }
}

// MARK: Trackpad

private struct BackPad: UIViewRepresentable {
    let client: StreamClient
    let speed: CGFloat
    /// Zoom: the back drives the front picture's zoom instead of the pointer (BackZoomDriver).
    let zoom: Bool

    func makeUIView(context: Context) -> BackPadView {
        let view = BackPadView()
        configure(view)
        return view
    }

    func updateUIView(_ view: BackPadView, context: Context) { configure(view) }

    private func configure(_ view: BackPadView) {
        let client = self.client
        let pad = view.pad
        pad.send = { client.sendInput($0) }
        pad.setPointer = { client.setOwnPointer($0, from: .trackpad) }
        pad.feed = { let f = client.pointerFeedState; return (f.anchor, f.reseeds) }
        pad.onFingers = { client.trackpadFingers($0) }
        pad.latchedModifiers = []
        pad.travel = min(2.3, max(0.65, speed))
        pad.sendGesture = { client.sendGesture($0, fingers: $1) }
        view.setZoom(zoom ? client : nil)
        view.setNeedsLayout()
    }

    static func dismantleUIView(_ view: BackPadView, coordinator: ()) { view.setZoom(nil) }
}

/// Holds the pad and keeps its mapping current as either screen turns.
final class BackPadView: UIView, UIGestureRecognizerDelegate {
    let pad = TrackpadSurface(frame: .zero)
    private var lastKey = ""

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        pad.backgroundColor = .clear
        isMultipleTouchEnabled = true
        addSubview(pad)
        zoomPinch.delegate = self
        zoomPan.delegate = self
        zoomPan.maximumNumberOfTouches = 1
        zoomReset.numberOfTapsRequired = 2
        for g in [zoomPinch, zoomPan, zoomReset] as [UIGestureRecognizer] {
            g.isEnabled = false
            addGestureRecognizer(g)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(turned),
                                               name: UIDevice.orientationDidChangeNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    @objc private func turned() { lastKey = ""; setNeedsLayout() }

    // MARK: Zoom

    private lazy var zoomPinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched))
    private lazy var zoomPan = UIPanGestureRecognizer(target: self, action: #selector(slid))
    private lazy var zoomReset = UITapGestureRecognizer(target: self, action: #selector(wholePicture))
    private var driver: BackZoomDriver?
    private var zoomFrom: CGFloat = 1
    private let detent = UISelectionFeedbackGenerator()
    private var lastWhole = 1

    /// A client: the back is the front picture's zoom dial; nil: the trackpad (and the zoom, if this
    /// view had it, goes back to the whole picture).
    func setZoom(_ client: StreamClient?) {
        let on = client != nil
        pad.isHidden = on
        pad.isUserInteractionEnabled = !on
        [zoomPinch, zoomPan, zoomReset].forEach { $0.isEnabled = on }
        if let client {
            if driver == nil || driver?.client !== client {
                driver?.stop(reset: false)
                driver = BackZoomDriver(client: client)
                driver?.start()
            }
        } else if let driver {
            driver.stop(reset: true)
            self.driver = nil
        }
    }

    @objc private func pinched(_ g: UIPinchGestureRecognizer) {
        guard let driver else { return }
        switch g.state {
        case .began: zoomFrom = driver.target
        case .changed: steer(zoomFrom * g.scale)
        default: break
        }
    }

    /// One finger, up and down: a dial. Up is in (up stays up on the back), a 240 pt slide is e×.
    @objc private func slid(_ g: UIPanGestureRecognizer) {
        guard let driver else { return }
        switch g.state {
        case .began: zoomFrom = driver.target
        case .changed: steer(zoomFrom * exp(-g.translation(in: self).y / 240))
        default: break
        }
    }

    @objc private func wholePicture() { steer(1) }

    private func steer(_ scale: CGFloat) {
        guard let driver else { return }
        driver.setTarget(scale)
        let whole = Int(driver.target.rounded(.down))
        if whole != lastWhole {
            lastWhole = whole
            if UserDefaults.standard.object(forKey: "DuoDeck.haptics") as? Bool ?? true { detent.selectionChanged() }
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        lastKey = ""
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        pad.frame = bounds
        refreshAxis()
    }

    private func refreshAxis() {
        guard bounds.width > 0 else { return }
        let key = "\(bounds.size)"
        guard key != lastKey else { return }
        lastKey = key
        // Both screens turn with gravity, each the right way up for whoever looks at it (measured on
        // the Duo: the back screen follows the phone's orientation 1:1, the front follows it a
        // quarter turn over because its panel sits sideways in the body, and both reach all four).
        // So in their own coordinates the back is always the front seen from behind: left and right
        // swap, up stays up — upright, upside down, either side, book or L shape alike.
        pad.axis = CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 0, ty: 0)
        // One measure for both axes and every orientation: the back panel's short side, so the same
        // finger travel moves the pointer as far however the phone is held.
        let along = min(bounds.width, bounds.height)
        pad.axisSpan = CGSize(width: along, height: along / 1.6)
    }
}

// MARK: - The session's View menu

/// How big the Mac's pointer is drawn on this device (HEVCDisplayView), about its tip.
enum PointerSize: String, CaseIterable, Identifiable {
    case normal, large, huge

    static let key = "DuoDeck.pointerSize"
    /// Large: on a phone the Mac's own arrow is a speck, so a session starts with it bigger.
    static let fallback = PointerSize.large
    static var current: PointerSize {
        PointerSize(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? fallback
    }

    var id: String { rawValue }
    var scale: CGFloat {
        switch self {
        case .normal: return 1
        case .large: return 1.8
        case .huge: return 2.6
        }
    }
    var title: String {
        switch self {
        case .normal: return "Normal"
        case .large: return "Large"
        case .huge: return "Extra large"
        }
    }
}

/// The session's live view options, beside Keyboard and Shortcuts rather than in Settings: the back
/// screen (iPhone Duo), the pointer's size, the window's text size (bigger text means a smaller Mac
/// window, as Aa) and the stream's resolution (Standard is lighter and quicker than Retina).
// MARK: - Zoom from the back

/// Eases the front picture's zoom (StreamClient.pictureZoom) toward the back's dial and keeps the
/// pointer in its middle, every frame, so zooming in, out and aiming are one smooth motion while the
/// front's trackpad and picture keep driving the Mac. A pinch on the front wins: its scale becomes the
/// dial's.
@MainActor
final class BackZoomDriver: NSObject {
    weak var client: StreamClient?
    private(set) var target: CGFloat = 1
    private var link: CADisplayLink?
    private var lastSet: StreamZoom?

    init(client: StreamClient) {
        self.client = client
        super.init()
        target = client.pictureZoom?.zoom.scale ?? 1
    }

    func setTarget(_ scale: CGFloat) {
        target = min(StreamZoom.maxScale, max(StreamZoom.minScale, scale))
    }

    func start() {
        guard link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop(reset: Bool) {
        link?.invalidate()
        link = nil
        if reset { client?.pictureZoom?.reset() }
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard let client, let model = client.pictureZoom else { return }
        var z = model.zoom
        if let lastSet, lastSet != z { target = z.scale }       // the front pinched
        let pane = z.pane
        guard pane.width > 0, pane.height > 0 else { return }
        let dt = max(1 / 240, min(1 / 20, link.targetTimestamp - link.timestamp))
        let ease = 1 - exp(-dt * 14)
        let follow = 1 - exp(-dt * 9)
        let scale = abs(target - z.scale) < 0.0005 ? target : z.scale + (target - z.scale) * ease
        let mid = CGPoint(x: pane.width / 2, y: pane.height / 2)
        var want = CGSize(width: z.offset.width * scale / max(1, z.scale),
                          height: z.offset.height * scale / max(1, z.scale))
        if let p = client.shownPointer, client.videoSize.width > 0 {
            let r = HEVCDisplayView.videoRect(in: CGRect(origin: .zero, size: pane), videoSize: client.videoSize)
            let at = CGPoint(x: r.minX + p.x * r.width, y: r.minY + p.y * r.height)
            want = CGSize(width: -(at.x - mid.x) * scale, height: -(at.y - mid.y) * scale)
        }
        let offset = CGSize(width: z.offset.width + (want.width - z.offset.width) * follow,
                            height: z.offset.height + (want.height - z.offset.height) * follow)
        if target <= StreamZoom.minScale + 0.001 && scale < StreamZoom.minScale + 0.004 {
            z.reset()
        } else {
            z.aim(scale: scale, offset: offset, in: pane)
        }
        model.set(z)
        lastSet = model.zoom
    }
}
