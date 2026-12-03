import SwiftUI
import AVFoundation
import VisionKit
import StreamProtocol

/// The code scanner (CodeScanner component, B13): VisionKit's DataScannerViewController restricted to
/// QR codes, with the system's own highlight and nothing drawn on top, 4:3 and at most 340 pt wide,
/// clipped to the 16 pt radius; a 120 pt strip on a short sheet (`short`: the Duo upright, an iPhone on
/// its side, Pair This iPhone). A duodeck://pair link goes to `onLink`; anything else says "That’s not a
/// DuoDeck pairing code." under it for 2 s. The person chose to point the camera, so there is no
/// confirmation step. With the camera refused, Camera Is Off takes its place; Enter Code still works.
struct CodeScanner: View {
    /// What the viewfinder shows.
    enum Mode: Equatable {
        /// The live scanner (on a device that supports it, with the camera allowed or not yet asked).
        case live
        /// A drawn stand-in: the DEBUG harness, whose simulator has no scanner.
        case placeholder
        /// The camera was refused: Camera Is Off in the viewfinder's place.
        case denied
    }

    let mode: Mode
    /// A duodeck://pair link, and whether the person tapped the code rather than the scanner finding it.
    let onLink: (PairLink, _ tapped: Bool) -> Void
    /// A scan failed and the same code is held: the line under it says a tap on it tries again.
    var retryNeedsTap = false
    /// The Mac whose code it reads, for VoiceOver; nil for "your Mac".
    var mac: String? = nil
    /// The 120 pt strip instead of the 4:3 viewfinder.
    var short = false
    @State private var notDuoDeck = false
    @State private var notDuoDeckToken = 0
    /// The camera as this view knows it. DataScannerViewController never asks by itself (it only
    /// reports itself unavailable until the camera is allowed), so the first live viewfinder asks.
    @State private var access = AVCaptureDevice.authorizationStatus(for: .video)

    /// Whether this device can scan at all; false in the simulator.
    static var isSupported: Bool { DataScannerViewController.isSupported }

    /// The camera as it stands: refused (or restricted) means the typed path and a way to Settings.
    static var cameraDenied: Bool {
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        return status == .denied || status == .restricted
    }

    /// The mode for this device now.
    static var currentMode: Mode { cameraDenied ? .denied : .live }

    /// Refused, now or just now in answer to this view's own question.
    private var denied: Bool { mode == .denied || (mode == .live && (access == .denied || access == .restricted)) }

    var body: some View {
        VStack(spacing: Space.s2) {
            if denied {
                ContentUnavailableView {
                    Label("Camera Is Off", systemImage: "camera")
                } description: {
                    Text("Allow the camera in Settings, or enter the code.")
                } actions: {
                    Button("Open Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                    .systemGlass(prominent: false)
                }
            } else {
                viewfinder
                    .modifier(ViewfinderShape(short: short))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(mac.map(DiscoveryPolicy.HomeCopy.viewfinderLabel) ?? "Camera. Point it at the code on your Mac.")
                if notDuoDeck {
                    Label("That’s not a DuoDeck pairing code.", systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                } else if retryNeedsTap {
                    Text("Tap the code to try again.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .task(id: notDuoDeckToken) {
            guard notDuoDeckToken > 0 else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { notDuoDeck = false }
        }
        .task {
            // The person opened the scanner, so this is the moment to ask for the camera.
            guard mode == .live, Self.isSupported, access == .notDetermined else { return }
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            access = granted ? .authorized : .denied
        }
    }

    @ViewBuilder private var viewfinder: some View {
        ZStack {
            Color.black
            if mode == .live {
                // Not yet asked: black while the system's question is up.
                if access == .authorized {
                    ScannerRepresentable(onPayload: { handle($0, tapped: $1) })
                }
            } else {
                Image(systemName: "qrcode.viewfinder")
                    .font(.largeTitle)
                    .foregroundStyle(.white.opacity(0.7))
            }
        }
    }

    private func handle(_ payload: String, tapped: Bool) {
        if case .success(let link) = PairLink.parse(payload) {
            onLink(link, tapped)
        } else if !notDuoDeck {
            notDuoDeck = true
            notDuoDeckToken += 1
            AccessibilityNotification.Announcement("That’s not a DuoDeck pairing code.").post()
        }
    }

    /// 4:3 at most 340 pt wide, or the 120 pt strip; the 16 pt clip (D2: the scanner's radius).
    private struct ViewfinderShape: ViewModifier {
        let short: Bool
        func body(content: Content) -> some View {
            Group {
                if short {
                    content.frame(maxWidth: .infinity).frame(height: 120)
                } else {
                    content.aspectRatio(4 / 3, contentMode: .fit).frame(maxWidth: 340)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }
}

/// DataScannerViewController for QR codes, started once the view is on screen and stopped when it
/// leaves.
private struct ScannerRepresentable: UIViewControllerRepresentable {
    /// A code's text, and whether it came from a tap on its highlight.
    let onPayload: (String, Bool) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], qualityLevel: .balanced,
                                                recognizesMultipleItems: false, isHighFrameRateTrackingEnabled: false,
                                                isPinchToZoomEnabled: true, isGuidanceEnabled: false, isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        context.coordinator.onPayload = onPayload
        if !scanner.isScanning, DataScannerViewController.isAvailable { try? scanner.startScanning() }
    }

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        scanner.stopScanning()
    }

    func makeCoordinator() -> Coordinator { Coordinator(onPayload: onPayload) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var onPayload: (String, Bool) -> Void
        init(onPayload: @escaping (String, Bool) -> Void) { self.onPayload = onPayload }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            for item in addedItems {
                if case .barcode(let code) = item, let text = code.payloadStringValue { onPayload(text, false) }
            }
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didTapOn item: RecognizedItem) {
            if case .barcode(let code) = item, let text = code.payloadStringValue { onPayload(text, true) }
        }
    }
}
