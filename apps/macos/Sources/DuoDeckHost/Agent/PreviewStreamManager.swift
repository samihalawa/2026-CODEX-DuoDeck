import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import os
import ScreenCaptureKit
import UniformTypeIdentifiers

/// Continuous ScreenCaptureKit preview stream for the MCP Apps desktop viewer.
/// Reuses `WindowCapture` (`SCStream`) with bounded single-frame caching, backpressure
/// (dropping frames while an encode is in flight), and automatic lease expiration.
package final class PreviewStreamManager: @unchecked Sendable {
    package struct Frame: Sendable {
        package let sequence: UInt64
        package let jpegData: Data
        package let width: Int
        package let height: Int
        package let displayBounds: CGRect
        package let pointerX: Double?
        package let pointerY: Double?
    }

    package enum StreamError: LocalizedError {
        case noDisplay
        case displayUnavailable(CGDirectDisplayID)
        case stopped(String)

        package var errorDescription: String? {
            switch self {
            case .noDisplay:
                return "No online display is available to stream."
            case .displayUnavailable(let id):
                return "Display \(id) is unavailable."
            case .stopped(let reason):
                return reason
            }
        }
    }

    private static let maxSide: CGFloat = 1280
    private static let targetFPS: Int = 15
    private static let jpegQuality: CGFloat = 0.72
    private static let leaseTTLSeconds: TimeInterval = 20

    private let checkAllowed: @Sendable () throws -> Void
    private let encodeQueue = DispatchQueue(label: "duodeck.preview.encode", qos: .userInitiated)
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private let stateLock = OSAllocatedUnfairLock<State>(initialState: State())

    private struct State {
        var capture: WindowCapture?
        var activeDisplayID: CGDirectDisplayID = 0
        var excludedBundleID: String?
        var generation = UUID()
        var leaseExpiresAt: Date = .distantPast
        var sequence: UInt64 = 0
        var latestFrame: Frame?
        var isEncoding = false
        var starting = false
        var waiters: [UUID: CheckedContinuation<Frame?, Error>] = [:]
        var watchdogTask: Task<Void, Never>?
    }

    package init(checkAllowed: @escaping @Sendable () throws -> Void) {
        self.checkAllowed = checkAllowed
    }

    deinit {
        let captureToStop: WindowCapture? = stateLock.withLock { state in
            state.watchdogTask?.cancel()
            state.watchdogTask = nil
            let cap = state.capture
            state.capture = nil
            for (_, waiter) in state.waiters {
                waiter.resume(returning: nil)
            }
            state.waiters.removeAll()
            return cap
        }
        if let captureToStop {
            Task { await captureToStop.stop() }
        }
    }

    /// Starts (or renews) the continuous capture lease and returns the current sequence number.
    package func start(displayID requestedID: CGDirectDisplayID? = nil, excludingBundleID: String? = nil) async throws -> UInt64 {
        try checkAllowed()
        try await ensureRunning(displayID: requestedID, excludingBundleID: excludingBundleID)
        return stateLock.withLock { state in
            state.leaseExpiresAt = Date().addingTimeInterval(Self.leaseTTLSeconds)
            return state.sequence
        }
    }

    /// Renews the lease and waits for the next frame with `sequence > afterSequence`,
    /// or returns `nil` if the screen is idle until `timeoutMs` elapses.
    package func nextFrame(
        afterSequence: UInt64,
        timeoutMs: Int = 2000,
        displayID requestedID: CGDirectDisplayID? = nil,
        excludingBundleID: String? = nil
    ) async throws -> Frame? {
        try checkAllowed()
        try await ensureRunning(displayID: requestedID, excludingBundleID: excludingBundleID)

        let clampedTimeoutMs = min(max(timeoutMs, 100), 5000)
        let waiterID = UUID()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Frame?, Error>) in
                let registered = stateLock.withLock { state in
                    guard !Task.isCancelled,
                          state.capture != nil,
                          state.excludedBundleID == excludingBundleID,
                          requestedID == nil || state.activeDisplayID == requestedID else {
                        continuation.resume(returning: nil)
                        return false
                    }
                    state.leaseExpiresAt = Date().addingTimeInterval(Self.leaseTTLSeconds)
                    if let latest = state.latestFrame, latest.sequence > afterSequence {
                        continuation.resume(returning: latest)
                        return false
                    }
                    state.waiters[waiterID] = continuation
                    return true
                }
                guard registered else { return }

                Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(clampedTimeoutMs))
                    self?.resolveWaiter(id: waiterID, result: .success(nil))
                }
            }
        } onCancel: {
            resolveWaiter(id: waiterID, result: .success(nil))
        }
    }

    /// Stops the active `WindowCapture` stream and clears cached frame state.
    package func stop() async {
        let captureToStop: WindowCapture? = stateLock.withLock { state in
            state.watchdogTask?.cancel()
            state.watchdogTask = nil
            state.generation = UUID()
            state.starting = false
            state.leaseExpiresAt = .distantPast
            state.latestFrame = nil
            state.isEncoding = false
            let cap = state.capture
            state.capture = nil
            let pending = state.waiters
            state.waiters.removeAll()
            for (_, waiter) in pending {
                waiter.resume(returning: nil)
            }
            return cap
        }
        if let captureToStop {
            await captureToStop.stop()
        }
    }

    private func ensureRunning(displayID requestedID: CGDirectDisplayID?, excludingBundleID: String?) async throws {
        let change: (generation: UUID, capture: WindowCapture?)? = try stateLock.withLock { state in
            if state.capture != nil,
               requestedID == nil || requestedID == state.activeDisplayID,
               excludingBundleID == state.excludedBundleID {
                return nil
            }
            guard !state.starting else { throw StreamError.stopped("The preview is starting. Try again.") }
            let previous = state.capture
            state.capture = nil
            state.generation = UUID()
            state.starting = true
            state.latestFrame = nil
            state.isEncoding = false
            let pending = state.waiters
            state.waiters.removeAll()
            for waiter in pending.values { waiter.resume(returning: nil) }
            return (state.generation, previous)
        }
        guard let change else { return }
        let generation = change.generation
        if let oldCapture = change.capture { await oldCapture.stop() }

        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard !content.displays.isEmpty else {
                throw StreamError.noDisplay
            }

            let chosen: SCDisplay
            if let requestedID {
                guard let match = content.displays.first(where: { $0.displayID == requestedID }) else {
                        throw StreamError.displayUnavailable(requestedID)
                }
                chosen = match
            } else {
                chosen = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) ?? content.displays[0]
            }

            let bounds = CGDisplayBounds(chosen.displayID)
            let rawW = max(2, CGFloat(chosen.width))
            let rawH = max(2, CGFloat(chosen.height))
            let scale = min(1.0, Self.maxSide / max(rawW, rawH))
            let width = max(2, Int((rawW * scale).rounded()) & ~1)
            let height = max(2, Int((rawH * scale).rounded()) & ~1)

            let filter = ControlSurface.displayFilter(for: chosen, applications: content.applications, excludingBundleID: excludingBundleID)
            let capture = WindowCapture()
            capture.onFrame = { [weak self] pixelBuffer, _ in
                self?.handleCapturedBuffer(pixelBuffer, displayBounds: bounds, generation: generation)
            }
            capture.onStopped = { [weak self] error in
                self?.handleStreamStopped(error: error, generation: generation)
            }

            try await capture.start(
                filter: filter,
                width: width,
                height: height,
                fps: Self.targetFPS,
                showsCursor: true,
                sourceRect: nil
            )

            let installed = stateLock.withLock { state in
                guard state.generation == generation else { return false }
                state.capture = capture
                state.activeDisplayID = chosen.displayID
                state.excludedBundleID = excludingBundleID
                state.leaseExpiresAt = Date().addingTimeInterval(Self.leaseTTLSeconds)
                state.starting = false
                if state.watchdogTask == nil {
                    state.watchdogTask = Task { [weak self] in
                        await self?.runWatchdog()
                    }
                }
                return true
            }
            if !installed {
                await capture.stop()
                throw CancellationError()
            }
        } catch {
            stateLock.withLock { if $0.generation == generation { $0.starting = false } }
            throw error
        }
    }

    private func runWatchdog() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            let expired = stateLock.withLock { state in
                state.capture != nil && Date() > state.leaseExpiresAt
            }
            if expired {
                await stop()
                return
            }
        }
    }

    private func handleCapturedBuffer(_ pixelBuffer: CVPixelBuffer, displayBounds: CGRect, generation: UUID) {
        let shouldEncode = stateLock.withLock { state -> Bool in
            guard state.generation == generation, !state.isEncoding else { return false }
            state.isEncoding = true
            return true
        }
        guard shouldEncode else { return }

        encodeQueue.async { [weak self] in
            guard let self else { return }
            let jpegData = Self.encodeJPEG(pixelBuffer: pixelBuffer, ciContext: self.ciContext, quality: Self.jpegQuality)
            let width = CVPixelBufferGetWidth(pixelBuffer)
            let height = CVPixelBufferGetHeight(pixelBuffer)

            var pointerX: Double?
            var pointerY: Double?
            if let cursor = CGEvent(source: nil)?.location,
               displayBounds.width > 0, displayBounds.height > 0,
               displayBounds.contains(cursor) {
                pointerX = (cursor.x - displayBounds.minX) / displayBounds.width
                pointerY = (cursor.y - displayBounds.minY) / displayBounds.height
            }

            let px = pointerX
            let py = pointerY
            let waitersToResume: ([UUID: CheckedContinuation<Frame?, Error>], Frame?) = self.stateLock.withLock { state in
                guard state.generation == generation else { return ([:], nil) }
                state.isEncoding = false
                guard let jpegData else {
                    return ([:], nil)
                }
                state.sequence &+= 1
                let frame = Frame(
                    sequence: state.sequence,
                    jpegData: jpegData,
                    width: width,
                    height: height,
                    displayBounds: displayBounds,
                    pointerX: px,
                    pointerY: py
                )
                state.latestFrame = frame
                let pending = state.waiters
                state.waiters.removeAll()
                return (pending, frame)
            }

            if let frame = waitersToResume.1 {
                for (_, waiter) in waitersToResume.0 {
                    waiter.resume(returning: frame)
                }
            }
        }
    }

    private func handleStreamStopped(error: Error, generation: UUID) {
        let pending = stateLock.withLock { state -> [UUID: CheckedContinuation<Frame?, Error>] in
            guard state.generation == generation else { return [:] }
            state.generation = UUID()
            state.starting = false
            state.capture = nil
            state.watchdogTask?.cancel()
            state.watchdogTask = nil
            state.isEncoding = false
            state.latestFrame = nil
            let waiters = state.waiters
            state.waiters.removeAll()
            return waiters
        }
        for (_, waiter) in pending {
            waiter.resume(throwing: StreamError.stopped(error.localizedDescription))
        }
    }

    private func resolveWaiter(id: UUID, result: Result<Frame?, Error>) {
        let waiter = stateLock.withLock { $0.waiters.removeValue(forKey: id) }
        guard let waiter else { return }
        switch result {
        case .success(let frame):
            waiter.resume(returning: frame)
        case .failure(let error):
            waiter.resume(throwing: error)
        }
    }

    private static func encodeJPEG(pixelBuffer: CVPixelBuffer, ciContext: CIContext, quality: CGFloat) -> Data? {
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        return ciContext.jpegRepresentation(
            of: ciImage,
            colorSpace: colorSpace,
            options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: quality]
        )
    }
}
