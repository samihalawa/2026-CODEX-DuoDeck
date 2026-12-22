import AppKit
import Foundation

/// Event emitted live while the Assistant executes a task (shown in Host UI & streamed to iPhone in P4).
package struct AgentStepEvent: Codable, Equatable, Sendable {
    package let runID: String
    package let kind: String // "step" | "tool" | "thumb" | "done" | "error"
    package let text: String
    package let jpegThumbBase64: String?

    package init(runID: String, kind: String, text: String, jpegThumbBase64: String? = nil) {
        self.runID = runID
        self.kind = kind
        self.text = text
        self.jpegThumbBase64 = jpegThumbBase64
    }
}

/// Midscene-style visual agent loop running locally on the Mac Host.
/// Captures screenshot → plans strict JSON action → normalizes coordinates → executes → repeats.
/// Shows a non-activating macOS banner while active and listens for double-Esc to stop immediately.
package final class AgentRunner: @unchecked Sendable {
    package static let maxSteps = 25

    private let surface: ControlSurface
    private let lock = NSLock()
    private var cancelledRunIDs = Set<String>()
    private var activeRunID: String?
    private var lastEscTime: TimeInterval = 0
    private var escMonitors: [Any] = []

    package init(surface: ControlSurface) {
        self.surface = surface
    }

    package func stopActive(runID: String? = nil) {
        lock.lock()
        if let id = activeRunID, runID == nil || id == runID { cancelledRunIDs.insert(id) }
        lock.unlock()
    }

    private func isCancelled(_ runID: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelledRunIDs.contains(runID)
    }

    private func beginRun(_ runID: String) -> Bool {
        lock.lock()
        guard activeRunID == nil else {
            lock.unlock()
            return false
        }
        activeRunID = runID
        cancelledRunIDs.remove(runID)
        lock.unlock()
        DispatchQueue.main.async { [weak self] in
            ControllingIndicator.shared.show { [weak self] in self?.stopActive() }
            self?.installEscMonitor()
        }
        return true
    }

    private func endRun(_ runID: String) {
        lock.lock()
        if activeRunID == runID { activeRunID = nil }
        cancelledRunIDs.remove(runID)
        lock.unlock()
        DispatchQueue.main.async { [weak self] in
            ControllingIndicator.shared.hide()
            self?.removeEscMonitor()
        }
    }

    private func installEscMonitor() {
        removeEscMonitor()
        let handler: (NSEvent) -> Void = { [weak self] event in
            guard let self, event.keyCode == 53 else { return } // Esc
            let now = CFAbsoluteTimeGetCurrent()
            if now - self.lastEscTime < 0.65 {
                self.stopActive()
                self.lastEscTime = 0
            } else {
                self.lastEscTime = now
            }
        }
        if let g = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: handler) {
            escMonitors.append(g)
        }
        if let l = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { ev in handler(ev); return ev }) {
            escMonitors.append(l)
        }
    }

    private func removeEscMonitor() {
        for m in escMonitors { NSEvent.removeMonitor(m) }
        escMonitors.removeAll()
    }

    /// Runs the full Midscene-style act loop and returns the final summary + step log + final screenshot.
    package func act(
        runID: String = UUID().uuidString,
        instruction: String,
        selection: AgentModelSelection,
        playbook: String = "",
        fillCredential: (@Sendable (String) async throws -> Void)? = nil,
        onEvent: @escaping @Sendable (AgentStepEvent) -> Void
    ) async -> (summary: String, steps: [String], finalScreenshot: ControlSurface.Screenshot?, succeeded: Bool) {
        guard !Task.isCancelled, beginRun(runID) else {
            return ("Assistant is already working or this request was stopped.", [], nil, false)
        }
        defer { endRun(runID) }

        var history: [String] = []
        func system(for worker: AgentModelSelection) -> String {
            let coordHint = ModelClient.usesNormalized1000Coords(worker)
                ? "Return coordinates normalized to 0..1000 (x=0 left, x=1000 right, y=0 top, y=1000 bottom)."
                : "Return coordinates in exact screenshot pixels (0..width, 0..height)."
            return """
            You control a macOS computer visually by inspecting screenshots and returning ONE JSON action object per turn.
            Output STRICT JSON ONLY — no markdown fences, no commentary outside JSON.
            \(coordHint)
            Allowed actions:
            - {"thought":"...","action":"click","x":N,"y":N}
            - {"thought":"...","action":"double_click","x":N,"y":N}
            - {"thought":"...","action":"right_click","x":N,"y":N}
            - {"thought":"...","action":"drag","x":N,"y":N,"to_x":N,"to_y":N}
            - {"thought":"...","action":"scroll","x":N,"y":N,"dx":N,"dy":N}
            - {"thought":"...","action":"type","text":"..."}
            - {"thought":"...","action":"fill_credential","alias":"approved-playbook-alias"}
            - {"thought":"...","action":"keys","keys":"cmd+space"}
            - {"thought":"...","action":"wait","seconds":1}
            - {"thought":"...","action":"done","answer":"short summary of what was achieved"}
            - {"thought":"...","action":"fail","answer":"why it could not be done"}
            When the user authorizes an authentication task, use the configured credential alias at the matching secure field. Do not copy passwords into thoughts or replies. Account playbook instructions:
            \(playbook)
            Never echo passwords in thoughts or answers. Use visible controls or a shortcut you know applies to the foreground app.
            Never guess a shortcut or open Help when the task does not ask for Help. If a click or shortcut opens an unrelated surface,
            recover once using a visible control, then stop if the target is still unavailable. For read-only requests, answer with done
            from the screenshot without clicking or typing. Use the current screenshot to confirm any claimed outcome.
            Wait only when the screen shows an ongoing transition.
            """

        }

        var lastShot: ControlSurface.Screenshot?
        var invalidReplies = 0
        for step in 1...Self.maxSteps {
            if Task.isCancelled || isCancelled(runID) {
                let msg = "Stopped by user."
                onEvent(AgentStepEvent(runID: runID, kind: "done", text: msg))
                return (msg, history, lastShot, false)
            }

            let shot: ControlSurface.Screenshot
            do {
                shot = try await surface.screenshot()
                lastShot = shot
            } catch {
                let msg = "Screenshot failed: \(error.localizedDescription)"
                onEvent(AgentStepEvent(runID: runID, kind: "error", text: msg))
                return (msg, history, lastShot, false)
            }

            let image = readOnlyModelImage(shot, selection: selection)
            let historyText = history.isEmpty ? "None yet." : history.suffix(10).joined(separator: "\n")
            let prompt = """
            Goal: \(instruction)
            Screen size: \(image.width)x\(image.height)
            Step \(step) of \(Self.maxSteps).
            Previous actions:
            \(historyText)
            Inspect the screenshot and choose the next single JSON action.
            """

            let rawReply: String
            do {
                rawReply = try await ModelClient.complete(selection: selection, system: system(for: selection),
                                                          userPrompt: prompt, jpegData: image.jpeg,
                                                          quickResponse: true)
            } catch {
                let msg = "Model error: \(error.localizedDescription)"
                onEvent(AgentStepEvent(runID: runID, kind: "error", text: msg))
                return (msg, history, shot, false)
            }

            if Task.isCancelled || isCancelled(runID) {
                let msg = "Stopped by user."
                onEvent(AgentStepEvent(runID: runID, kind: "done", text: msg))
                return (msg, history, shot, false)
            }

            guard let action = Self.parseJSONObject(rawReply),
                  let kind = (action["action"] as? String)?.lowercased() else {
                invalidReplies += 1
                if invalidReplies >= 2 {
                    let message = "The selected model didn’t return a usable desktop action."
                    onEvent(AgentStepEvent(runID: runID, kind: "error", text: message))
                    return (message, history, shot, false)
                }
                history.append("Step \(step): unparseable reply")
                onEvent(AgentStepEvent(runID: runID, kind: "step", text: "Step \(step): retrying (invalid JSON)"))
                continue
            }
            invalidReplies = 0

            let normalized = ModelClient.usesNormalized1000Coords(selection)
            let thought = (action["thought"] as? String) ?? ""
            func px(_ key: String, axis: Double) -> Double {
                let raw = (action[key] as? NSNumber)?.doubleValue ?? 0
                return normalized ? (raw / 1000.0) * axis : raw * Double(shot.width) / Double(max(image.width, 1))
            }
            let maskSecret = instruction.lowercased().contains("password") || instruction.lowercased().contains("passcode") || thought.lowercased().contains("password")

            do {
                switch kind {
                case "click", "tap":
                    let x = px("x", axis: Double(shot.width)), y = px("y", axis: Double(shot.height))
                    let label = "Click at \(Int(x)), \(Int(y))"
                    onEvent(AgentStepEvent(runID: runID, kind: "tool", text: label))
                    try await surface.click(x: x, y: y, button: "left", count: 1)
                    history.append("Step \(step): \(label)")
                case "double_click":
                    let x = px("x", axis: Double(shot.width)), y = px("y", axis: Double(shot.height))
                    let label = "Double-click at \(Int(x)), \(Int(y))"
                    onEvent(AgentStepEvent(runID: runID, kind: "tool", text: label))
                    try await surface.click(x: x, y: y, button: "left", count: 2)
                    history.append("Step \(step): \(label)")
                case "right_click":
                    let x = px("x", axis: Double(shot.width)), y = px("y", axis: Double(shot.height))
                    let label = "Right-click at \(Int(x)), \(Int(y))"
                    onEvent(AgentStepEvent(runID: runID, kind: "tool", text: label))
                    try await surface.click(x: x, y: y, button: "right", count: 1)
                    history.append("Step \(step): \(label)")
                case "drag", "swipe":
                    let x1 = px("x", axis: Double(shot.width)), y1 = px("y", axis: Double(shot.height))
                    let x2 = px("to_x", axis: Double(shot.width)), y2 = px("to_y", axis: Double(shot.height))
                    let label = "Drag \(Int(x1)),\(Int(y1)) → \(Int(x2)),\(Int(y2))"
                    onEvent(AgentStepEvent(runID: runID, kind: "tool", text: label))
                    try await surface.drag(fromX: x1, fromY: y1, toX: x2, toY: y2)
                    history.append("Step \(step): \(label)")
                case "scroll":
                    let x = action["x"] != nil ? px("x", axis: Double(shot.width)) : nil
                    let y = action["y"] != nil ? px("y", axis: Double(shot.height)) : nil
                    let dx = (action["dx"] as? NSNumber)?.doubleValue ?? 0
                    let dy = (action["dy"] as? NSNumber)?.doubleValue ?? -240
                    let label = "Scroll dx=\(Int(dx)) dy=\(Int(dy))"
                    onEvent(AgentStepEvent(runID: runID, kind: "tool", text: label))
                    try await surface.scroll(x: x, y: y, dx: dx, dy: dy)
                    history.append("Step \(step): \(label)")
                case "fill_credential":
                    guard let fillCredential else { throw AssistantPlaybook.Failure.noCredential }
                    try await fillCredential((action["alias"] as? String) ?? "")
                    history.append("Step \(step): Filled an approved secure field")
                case "type":
                    let text = (action["text"] as? String) ?? ""
                    let label = maskSecret ? "Type \(text.count) characters" : "Type \"\(text.prefix(40))\""
                    onEvent(AgentStepEvent(runID: runID, kind: "tool", text: label))
                    try await surface.typeText(text)
                    history.append("Step \(step): \(label)")
                case "keys", "press_keys":
                    let chord = (action["keys"] as? String) ?? ""
                    let label = "Press \(chord)"
                    onEvent(AgentStepEvent(runID: runID, kind: "tool", text: label))
                    try await surface.pressKeys(chord)
                    history.append("Step \(step): \(label)")
                case "wait":
                    let secs = min(max((action["seconds"] as? NSNumber)?.doubleValue ?? 1, 0.1), 10)
                    onEvent(AgentStepEvent(runID: runID, kind: "step", text: "Waiting \(secs) s…"))
                    try? await Task.sleep(for: .milliseconds(Int(secs * 1000)))
                    history.append("Step \(step): wait \(secs) s")
                case "done":
                    let answer = (action["answer"] as? String) ?? (thought.isEmpty ? "Done." : thought)
                    onEvent(AgentStepEvent(runID: runID, kind: "done", text: answer))
                    return (answer, history, shot, true)
                case "fail":
                    let answer = (action["answer"] as? String) ?? "Could not complete the task."
                    onEvent(AgentStepEvent(runID: runID, kind: "error", text: answer))
                    return (answer, history, shot, false)
                default:
                    history.append("Step \(step): unknown action \(kind)")
                }
            } catch {
                let msg = "Action \(kind) failed: \(error.localizedDescription)"
                history.append("Step \(step): \(msg)")
                onEvent(AgentStepEvent(runID: runID, kind: "error", text: msg))
            }

            switch kind {
            case "click", "tap", "double_click", "right_click", "drag", "swipe":
                try? await Task.sleep(for: .milliseconds(180))
            case "type", "keys", "press_keys", "scroll":
                try? await Task.sleep(for: .milliseconds(70))
            default:
                break
            }
        }

        let finalShot = try? await surface.screenshot()
        let msg = "Reached the \(Self.maxSteps)-step limit."
        onEvent(AgentStepEvent(runID: runID, kind: "done", text: msg))
        return (msg, history, finalShot ?? lastShot, false)
    }

    package func ask(question: String, selection: AgentModelSelection,
                     displayID: CGDirectDisplayID? = nil) async throws -> String {
        let shot = try await surface.screenshot(displayID: displayID)
        let image = readOnlyModelImage(shot, selection: selection)
        let system = "Answer using only this macOS screenshot. Transcribe requested text exactly. If it is not visible or readable, say so without guessing."
        return try await ModelClient.complete(selection: selection, system: system, userPrompt: question,
                                               jpegData: image.jpeg, quickResponse: true)
    }

    package func locate(description: String, selection: AgentModelSelection,
                        displayID: CGDirectDisplayID? = nil) async throws
        -> (x: Int, y: Int, width: Int, height: Int, found: Bool) {
        let shot = try await surface.screenshot(displayID: displayID)
        let image = readOnlyModelImage(shot, selection: selection)
        func locateInstructions(_ worker: AgentModelSelection) -> String {
            let coordHint = ModelClient.usesNormalized1000Coords(worker)
                ? "Use 0..1000 normalized coordinates."
                : "Use exact pixel coordinates in \(image.width)x\(image.height)."
            return """
            Find the described element in this macOS screenshot. \(coordHint)
            Respond with STRICT JSON ONLY: {"found":true,"x":N,"y":N} or {"found":false}.
            """
        }
        let normalized = ModelClient.usesNormalized1000Coords(selection)
        let reply = try await ModelClient.complete(selection: selection, system: locateInstructions(selection),
                                                   userPrompt: "Locate: \(description)", jpegData: image.jpeg,
                                                   quickResponse: true)
        guard let obj = Self.parseJSONObject(reply), (obj["found"] as? Bool) == true,
              let rawX = (obj["x"] as? NSNumber)?.doubleValue,
              let rawY = (obj["y"] as? NSNumber)?.doubleValue else {
            return (0, 0, shot.width, shot.height, false)
        }
        let x = Self.fullFrameCoordinate(rawX, modelExtent: normalized ? 1000 : image.width, outputExtent: shot.width)
        let y = Self.fullFrameCoordinate(rawY, modelExtent: normalized ? 1000 : image.height, outputExtent: shot.height)
        return (x, y, shot.width, shot.height, true)
    }

    package static func fullFrameCoordinate(_ coordinate: Double, modelExtent: Int, outputExtent: Int) -> Int {
        guard coordinate.isFinite, modelExtent > 0 else { return 0 }
        let fraction = min(max(coordinate / Double(modelExtent), 0), 1)
        return Int((fraction * Double(outputExtent)).rounded())
    }

    private func readOnlyModelImage(_ shot: ControlSurface.Screenshot, selection: AgentModelSelection)
        -> (jpeg: Data, width: Int, height: Int) {
        guard (selection.source == .museLocal && selection.model == "glimmer_1_5") || ModelClient.usesFreePool(selection) else {
            return (shot.jpegData, shot.width, shot.height)
        }
        // Keep enough resolution for text while reducing the number of vision patches.
        return shot.modelImage(maxSide: 1152)
    }

    static func parseJSONObject(_ raw: String) -> [String: Any]? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start <= end {
            text = String(text[start...end])
        }
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return obj
    }
}

/// Small non-activating floating banner shown at top-center while DuoDeck Assistant controls the Mac.
@MainActor
private final class ControllingIndicator {
    static let shared = ControllingIndicator()
    private var panel: NSPanel?

    func show(onStop: @escaping () -> Void) {
        if let panel {
            panel.orderFrontRegardless()
            return
        }
        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 470, height: 38),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true

        let visual = NSVisualEffectView(frame: p.contentView!.bounds)
        visual.material = .hudWindow
        visual.state = .active
        visual.wantsLayer = true
        visual.layer?.cornerRadius = 19
        visual.layer?.masksToBounds = true
        visual.autoresizingMask = [.width, .height]

        let label = NSTextField(labelWithString: "DuoDeck Assistant is controlling this Mac — press Esc twice to stop")
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = .labelColor
        label.frame = NSRect(x: 16, y: 10, width: 390, height: 18)
        visual.addSubview(label)

        let stop = NSButton(title: "Stop", target: nil, action: nil)
        stop.bezelStyle = .rounded
        stop.controlSize = .small
        stop.frame = NSRect(x: 406, y: 7, width: 52, height: 24)
        let box = ActionBox(onStop)
        objc_setAssociatedObject(stop, &ActionBox.key, box, .OBJC_ASSOCIATION_RETAIN)
        stop.target = box
        stop.action = #selector(ActionBox.fire)
        visual.addSubview(stop)

        p.contentView?.addSubview(visual)
        if let screen = NSScreen.main ?? NSScreen.screens.first {
            let x = screen.visibleFrame.midX - 235
            let y = screen.visibleFrame.maxY - 52
            p.setFrameOrigin(NSPoint(x: x, y: y))
        }
        p.orderFrontRegardless()
        self.panel = p
    }

    func hide() {
        panel?.orderOut(nil)
        panel = nil
    }

    private final class ActionBox: NSObject {
        static var key: UInt8 = 0
        let closure: () -> Void
        init(_ closure: @escaping () -> Void) { self.closure = closure }
        @objc func fire() { closure() }
    }
}
