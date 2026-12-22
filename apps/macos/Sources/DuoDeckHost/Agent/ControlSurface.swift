import AppKit
import CoreGraphics
import Foundation
import ImageIO
import os
import ScreenCaptureKit
import StreamProtocol
import UniformTypeIdentifiers

/// Captures the Mac screen and injects mouse/keyboard events for MCP and the Assistant agent.
/// Respects LockPolicy: allowed when unlocked, and at `.screenLocked` only when `allowAtLockScreen`
/// is enabled; never allowed when `.offConsole`.
package final class ControlSurface: @unchecked Sendable {
    package struct Screenshot: Sendable {
        package let jpegData: Data
        package let base64: String
        package let width: Int
        package let height: Int
        package let displayID: CGDirectDisplayID
        package let displayBounds: CGRect

        /// Downsample the captured frame without changing the input geometry stored by the Host.
        func modelImage(maxSide: Int) -> (jpeg: Data, width: Int, height: Int) {
            guard max(width, height) > maxSide,
                  let source = CGImageSourceCreateWithData(jpegData as CFData, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                      kCGImageSourceCreateThumbnailFromImageAlways: true,
                      kCGImageSourceThumbnailMaxPixelSize: maxSide,
                  ] as CFDictionary),
                  let jpeg = ControlSurface.encodeJPEG(image, quality: 0.85) else {
                return (jpegData, width, height)
            }
            return (jpeg, image.width, image.height)
        }
    }

    package struct ScreenGeometry: Sendable {
        package let width: Int
        package let height: Int
        package let displayID: CGDirectDisplayID
        package let displayBounds: CGRect

        package func globalPoint(x: Double, y: Double) -> CGPoint {
            let clampedX = min(max(x, 0), Double(max(width, 1)))
            let clampedY = min(max(y, 0), Double(max(height, 1)))
            let nx = clampedX / Double(max(width, 1))
            let ny = clampedY / Double(max(height, 1))
            return CGPoint(
                x: displayBounds.origin.x + nx * displayBounds.width,
                y: displayBounds.origin.y + ny * displayBounds.height
            )
        }
    }

    package enum SurfaceError: LocalizedError {
        case locked(String)
        case noDisplay
        case displayUnavailable(CGDirectDisplayID)
        case captureFailed(String)
        case invalidKeys(String)

        package var errorDescription: String? {
            switch self {
            case .locked(let msg): return msg
            case .noDisplay: return "No online display is available to capture."
            case .displayUnavailable(let id): return "Display \(id) is unavailable. Use screen_info to choose an online display."
            case .captureFailed(let msg): return "Screen capture failed: \(msg)"
            case .invalidKeys(let msg): return "Invalid key chord: \(msg)"
            }
        }
    }

    package static let maxSide: CGFloat = 1568
    package static let jpegQuality: CGFloat = 0.75

    private let geometryLock = OSAllocatedUnfairLock<ScreenGeometry?>(initialState: nil)
    private let activityObserver = OSAllocatedUnfairLock<(@Sendable (AutomationActivity.Action, CGPoint?) -> Void)?>(initialState: nil)

    package func setActivityObserver(_ observer: (@Sendable (AutomationActivity.Action, CGPoint?) -> Void)?) {
        activityObserver.withLock { $0 = observer }
    }

    private func report(_ action: AutomationActivity.Action, at point: CGPoint? = nil) {
        let observer = activityObserver.withLock { $0 }
        observer?(action, point)
    }

    package var allowAtLockScreen: () -> Bool = { true }

    package init() {}

    package func currentGeometry() -> ScreenGeometry? {
        geometryLock.withLock { $0 }
    }

    package func checkAllowed() throws {
        let reading = SessionLock.shared.gate.reading
        switch reading {
        case .unlocked:
            return
        case .screenLocked:
            guard allowAtLockScreen() else {
                throw SurfaceError.locked("Mac screen is locked and 'Allow at lock screen' is off in DuoDeck Host.")
            }
            return
        case .offConsole:
            throw SurfaceError.locked("Another user or the login window owns the console.")
        }
    }

    /// The exclusion affects this capture only. It never hides or moves a real window.
    package static func displayFilter(
        for display: SCDisplay, applications: [SCRunningApplication], excludingBundleID: String?
    ) -> SCContentFilter {
        guard let excludingBundleID, !excludingBundleID.isEmpty else {
            return SCContentFilter(display: display, excludingWindows: [])
        }
        let applicationsToOmit = applications.filter { $0.bundleIdentifier == excludingBundleID }
        return SCContentFilter(display: display, excludingApplications: applicationsToOmit, exceptingWindows: [])
    }

    package func screenshot(
        displayID requestedID: CGDirectDisplayID? = nil,
        updateGeometry: Bool = true,
        excludingBundleID: String? = nil
    ) async throws -> Screenshot {
        try checkAllowed()
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard !content.displays.isEmpty else { throw SurfaceError.noDisplay }

        let chosen: SCDisplay
        let reading = SessionLock.shared.gate.reading
        if let requestedID {
            guard let match = content.displays.first(where: { $0.displayID == requestedID }) else {
                throw SurfaceError.displayUnavailable(requestedID)
            }
            chosen = match
        } else if reading == .screenLocked {
            let infos = content.displays.map {
                LockPolicy.LockDisplayInfo(id: $0.displayID, vendorID: CGDisplayVendorNumber($0.displayID),
                                           isMain: $0.displayID == CGMainDisplayID())
            }
            if let id = LockPolicy.lockDisplayID(displays: infos,
                                                 loginWindowDisplayIDs: StreamCoordinator.loginWindowDisplayIDs(),
                                                 mainDisplayID: CGMainDisplayID()),
               let match = content.displays.first(where: { $0.displayID == id }) {
                chosen = match
            } else {
                chosen = content.displays[0]
            }
        } else {
            chosen = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) ?? content.displays[0]
        }

        let bounds = CGDisplayBounds(chosen.displayID)
        let filter = Self.displayFilter(for: chosen, applications: content.applications, excludingBundleID: excludingBundleID)
        let config = SCStreamConfiguration()
        let rawW = max(2, CGFloat(chosen.width))
        let rawH = max(2, CGFloat(chosen.height))
        let scale = min(1.0, Self.maxSide / max(rawW, rawH))
        config.width = max(2, Int((rawW * scale).rounded()))
        config.height = max(2, Int((rawH * scale).rounded()))
        config.showsCursor = true
        config.capturesAudio = false

        let cgImage: CGImage
        do {
            cgImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        } catch {
            throw SurfaceError.captureFailed(error.localizedDescription)
        }

        guard let jpeg = Self.encodeJPEG(cgImage, quality: Self.jpegQuality) else {
            throw SurfaceError.captureFailed("Could not encode JPEG frame.")
        }

        let geo = ScreenGeometry(width: cgImage.width, height: cgImage.height, displayID: chosen.displayID, displayBounds: bounds)
        if updateGeometry { geometryLock.withLock { $0 = geo } }

        return Screenshot(
            jpegData: jpeg,
            base64: jpeg.base64EncodedString(),
            width: cgImage.width,
            height: cgImage.height,
            displayID: chosen.displayID,
            displayBounds: bounds
        )
    }

    package func ensureGeometry() async throws -> ScreenGeometry {
        if let g = currentGeometry() { return g }
        let shot = try await screenshot()
        return ScreenGeometry(width: shot.width, height: shot.height, displayID: shot.displayID, displayBounds: shot.displayBounds)
    }

    package func screenInfo() -> [String: Any] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        CGGetOnlineDisplayList(16, &ids, &count)
        let displays: [[String: Any]] = ids.prefix(Int(count)).map { id in
            let b = CGDisplayBounds(id)
            return [
                "id": Int(id),
                "main": id == CGMainDisplayID(),
                "virtual": LockPolicy.virtualVendorIDs.contains(CGDisplayVendorNumber(id)),
                "width": Int(b.width),
                "height": Int(b.height),
                "x": Int(b.origin.x),
                "y": Int(b.origin.y),
            ]
        }
        let reading = SessionLock.shared.gate.reading
        let lockState = reading == .unlocked ? "unlocked" : (reading == .screenLocked ? "locked" : "off_console")
        let front = NSWorkspace.shared.frontmostApplication
        var info: [String: Any] = [
            "displays": displays,
            "lock_state": lockState,
            "allow_at_lock_screen": allowAtLockScreen(),
            "frontmost_app": front?.localizedName ?? "",
            "frontmost_bundle_id": front?.bundleIdentifier ?? "",
            "accessibility_trusted": AXIsProcessTrusted(),
        ]
        if let g = currentGeometry() {
            info["screenshot_width"] = g.width
            info["screenshot_height"] = g.height
            info["active_display_id"] = Int(g.displayID)
        }
        return info
    }

    // MARK: - Pointer & Keyboard

    package func move(x: Double, y: Double) async throws {
        try checkAllowed()
        let g = try await ensureGeometry()
        let pt = g.globalPoint(x: x, y: y)
        report(.moving, at: pt)
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: pt, mouseButton: .left)?.post(tap: .cghidEventTap)
    }

    package func click(x: Double, y: Double, button: String = "left", count: Int = 1) async throws {
        try checkAllowed()
        let g = try await ensureGeometry()
        let pt = g.globalPoint(x: x, y: y)
        let isRight = button.lowercased() == "right"
        let downType: CGEventType = isRight ? .rightMouseDown : .leftMouseDown
        let upType: CGEventType = isRight ? .rightMouseUp : .leftMouseUp
        let cgButton: CGMouseButton = isRight ? .right : .left

        // Send a positioned click without a preparatory hover or cursor warp. Local trackpad
        // motion remains live while a model is planning or keyboard input is being posted.
        report(.click, at: pt)
        for clickIndex in 1...max(1, min(count, 3)) {
            if let down = CGEvent(mouseEventSource: nil, mouseType: downType, mouseCursorPosition: pt, mouseButton: cgButton) {
                down.setIntegerValueField(.mouseEventClickState, value: Int64(clickIndex))
                down.post(tap: .cghidEventTap)
            }
            if let up = CGEvent(mouseEventSource: nil, mouseType: upType, mouseCursorPosition: pt, mouseButton: cgButton) {
                up.setIntegerValueField(.mouseEventClickState, value: Int64(clickIndex))
                up.post(tap: .cghidEventTap)
            }
            if clickIndex < count { try? await Task.sleep(for: .milliseconds(45)) }
        }
    }

    package func drag(fromX: Double, fromY: Double, toX: Double, toY: Double, steps: Int = 12) async throws {
        try checkAllowed()
        let g = try await ensureGeometry()
        let start = g.globalPoint(x: fromX, y: fromY)
        let end = g.globalPoint(x: toX, y: toY)
        let n = max(2, min(steps, 60))

        report(.drag, at: start)
        CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: start, mouseButton: .left)?.post(tap: .cghidEventTap)
        for i in 1...n {
            let t = CGFloat(i) / CGFloat(n)
            let p = CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
            CGEvent(mouseEventSource: nil, mouseType: .leftMouseDragged, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
            try? await Task.sleep(for: .milliseconds(16))
        }
        CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: end, mouseButton: .left)?.post(tap: .cghidEventTap)
    }

    package func scroll(x: Double?, y: Double?, dx: Double, dy: Double) async throws {
        try checkAllowed()
        let point: CGPoint?
        if let x, let y {
            point = try await ensureGeometry().globalPoint(x: x, y: y)
        } else {
            point = nil
        }
        report(.scroll, at: point)
        let wheelY = Int32(clamping: Int(dy.rounded()))
        let wheelX = Int32(clamping: Int(dx.rounded()))
        if let ev = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: wheelY, wheel2: wheelX, wheel3: 0) {
            if let point { ev.location = point }
            ev.post(tap: .cghidEventTap)
        }
    }

    /// Checks only focus metadata. It never reads the current field value.
    package func matchesInputTarget(bundleID: String, secureField: Bool) -> Bool {
        guard let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier == bundleID else { return false }
        guard secureField else { return true }

        let application = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(application, 0.2)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(application, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return false }
        let element = focused as! AXUIElement
        var subrole: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole) == .success
            && (subrole as? String) == kAXSecureTextFieldSubrole
    }

    /// Revalidate the secure field and pin input to the approved process before every event.
    func typeCredential(_ value: String, bundleID: String) async throws {
        try checkAllowed()
        guard let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier == bundleID else {
            throw AssistantPlaybook.Failure.wrongTarget
        }
        let pid = app.processIdentifier
        for character in value {
            try Task.checkCancellation()
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  matchesInputTarget(bundleID: bundleID, secureField: true) else {
                throw AssistantPlaybook.Failure.wrongTarget
            }
            if character.isASCII, character.isNumber {
                try await pressKeys(String(character), targetPID: pid)
            } else {
                var units = Array(String(character).utf16)
                for keyDown in [true, false] {
                    guard let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: keyDown) else {
                        throw AssistantPlaybook.Failure.wrongTarget
                    }
                    event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
                    event.postToPid(pid)
                }
            }
        }
    }

    /// Posts Unicode keyboard events for applications that accept synthetic text.
    package func typeText(_ text: String) async throws {
        try checkAllowed()
        guard !text.isEmpty else { return }
        report(.typing)
        let utf16 = Array(text.utf16)
        let chunkSize = 16
        var idx = 0
        while idx < utf16.count {
            let end = min(idx + chunkSize, utf16.count)
            var slice = Array(utf16[idx..<end])
            if let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true) {
                down.keyboardSetUnicodeString(stringLength: slice.count, unicodeString: &slice)
                down.post(tap: .cghidEventTap)
            }
            if let up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false) {
                up.keyboardSetUnicodeString(stringLength: slice.count, unicodeString: &slice)
                up.post(tap: .cghidEventTap)
            }
            idx = end
            if idx < utf16.count { try? await Task.sleep(for: .milliseconds(10)) }
        }
    }

    package func pressKeys(_ chord: String, targetPID: pid_t? = nil) async throws {
        try checkAllowed()
        try Task.checkCancellation()
        guard let (keyCode, flags) = Self.parseKeyChord(chord) else {
            throw SurfaceError.invalidKeys("Unrecognized key or modifier")
        }
        report(.typing)
        if let down = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: true) {
            down.flags = flags
            if let targetPID { down.postToPid(targetPID) }
            else { down.post(tap: .cghidEventTap) }
        }
        try? await Task.sleep(for: .milliseconds(25))
        if let up = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: false) {
            up.flags = flags
            if let targetPID { up.postToPid(targetPID) }
            else { up.post(tap: .cghidEventTap) }
        }
    }

    package static func parseKeyChord(_ chord: String) -> (CGKeyCode, CGEventFlags)? {
        let parts = chord
            .lowercased()
            .split(whereSeparator: { $0 == "+" || $0 == " " || $0 == "-" })
            .map(String.init)
            .filter { !$0.isEmpty }
        guard !parts.isEmpty else { return nil }

        var flags: CGEventFlags = []
        var keyName: String?
        for part in parts {
            switch part {
            case "cmd", "command", "super", "meta": flags.insert(.maskCommand)
            case "shift": flags.insert(.maskShift)
            case "alt", "opt", "option": flags.insert(.maskAlternate)
            case "ctrl", "control": flags.insert(.maskControl)
            case "fn": flags.insert(.maskSecondaryFn)
            default:
                guard keyName == nil else { return nil }
                keyName = part
            }
        }
        guard let name = keyName, let keyCode = Self.virtualKeyCode(for: name) else { return nil }
        return (keyCode, flags)
    }

    private static func encodeJPEG(_ image: CGImage, quality: CGFloat) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    static func virtualKeyCode(for name: String) -> CGKeyCode? {
        switch name {
        case "return", "enter": return 36
        case "tab": return 48
        case "space", "spacebar": return 49
        case "delete", "backspace": return 51
        case "forwarddelete", "del": return 117
        case "escape", "esc": return 53
        case "left": return 123
        case "right": return 124
        case "down": return 125
        case "up": return 126
        case "home": return 115
        case "end": return 119
        case "pageup", "pgup": return 116
        case "pagedown", "pgdn": return 121
        case "f1": return 122
        case "f2": return 120
        case "f3": return 99
        case "f4": return 118
        case "f5": return 96
        case "f6": return 97
        case "f7": return 98
        case "f8": return 100
        case "f9": return 101
        case "f10": return 109
        case "f11": return 103
        case "f12": return 111
        case "a": return 0
        case "s": return 1
        case "d": return 2
        case "f": return 3
        case "h": return 4
        case "g": return 5
        case "z": return 6
        case "x": return 7
        case "c": return 8
        case "v": return 9
        case "b": return 11
        case "q": return 12
        case "w": return 13
        case "e": return 14
        case "r": return 15
        case "y": return 16
        case "t": return 17
        case "1": return 18
        case "2": return 19
        case "3": return 20
        case "4": return 21
        case "6": return 22
        case "5": return 23
        case "=": return 24
        case "9": return 25
        case "7": return 26
        case "-": return 27
        case "8": return 28
        case "0": return 29
        case "]": return 30
        case "o": return 31
        case "u": return 32
        case "[": return 33
        case "i": return 34
        case "p": return 35
        case "l": return 37
        case "j": return 38
        case "'": return 39
        case "k": return 40
        case ";": return 41
        case "\\": return 42
        case ",": return 43
        case "/": return 44
        case "n": return 45
        case "m": return 46
        case ".": return 47
        case "`": return 50
        default: return nil
        }
    }
}
