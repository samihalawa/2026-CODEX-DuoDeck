import CoreGraphics
import Foundation
import os

/// JSON-RPC 2.0 MCP server (protocol 2025-06-18; also accepts 2025-03-26 and 2025-11-25).
/// Exposes Mac GUI control tools routed through ControlSurface & AgentRunner.
package final class MCPServer: @unchecked Sendable {
    package static let supportedVersions = ["2025-06-18", "2025-11-25", "2025-03-26"]

    private static let batchActions: Set<String> = [
        "click", "double_click", "right_click", "move", "drag", "scroll", "type_text", "press_keys", "wait", "fill_credential",
    ]
    private let inputBusy = OSAllocatedUnfairLock(initialState: false)
    private let surface: ControlSurface
    private let previewStream: PreviewStreamManager
    private let runner: AgentRunner
    private let getSelection: @Sendable () async -> AgentModelSelection
    private let getPlaybook: @Sendable (String?) async -> AssistantPlaybook?
    private let onLog: @Sendable (String, String, String, Bool) -> Void
    private let onAgentEvent: @Sendable (AgentStepEvent) -> Void

    package init(
        surface: ControlSurface,
        runner: AgentRunner,
        getSelection: @escaping @Sendable () async -> AgentModelSelection,
        getPlaybook: @escaping @Sendable (String?) async -> AssistantPlaybook? = { _ in nil },
        onLog: @escaping @Sendable (String, String, String, Bool) -> Void,
        onAgentEvent: @escaping @Sendable (AgentStepEvent) -> Void
    ) {
        self.surface = surface
        self.previewStream = PreviewStreamManager(checkAllowed: { [surface] in
            try surface.checkAllowed()
        })
        self.runner = runner
        self.getSelection = getSelection
        self.getPlaybook = getPlaybook
        self.onLog = onLog
        self.onAgentEvent = onAgentEvent
    }

    package func acquireDesktop() -> Bool {
        inputBusy.withLock { busy in
            guard !busy else { return false }
            busy = true
            return true
        }
    }

    package func releaseDesktop() {
        inputBusy.withLock { $0 = false }
    }

    package func handleJSON(body: Data, profileScope: String? = nil) async -> Data {
        guard let req = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            return Self.encodeError(id: NSNull(), code: -32700, message: "Parse error")
        }
        let id = req["id"] ?? NSNull()
        guard let method = req["method"] as? String else {
            return Self.encodeError(id: id, code: -32600, message: "Invalid request")
        }
        let params = req["params"] as? [String: Any] ?? [:]

        switch method {
        case "initialize":
            let requested = params["protocolVersion"] as? String ?? "2025-06-18"
            let version = Self.supportedVersions.contains(requested) ? requested : "2025-06-18"
            return Self.encodeResult(id: id, result: [
                "protocolVersion": version,
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "duodeck-host", "version": "1.5.5"],
                "instructions": "Batch known actions in perform_steps. Its final image is your next view; inspect it directly instead of requesting the same screen again. Skip per-action confirmations. Use get_playbook once when account instructions or credentials matter. Use fill_credential with an approved alias at a focused password prompt. Never put a password into MCP arguments or chat.",
            ])
        case "notifications/initialized", "notifications/cancelled":
            return Data() // Notification: no body expected
        case "ping":
            return Self.encodeResult(id: id, result: [:])
        case "tools/list":
            return Self.encodeResult(id: id, result: ["tools": Self.toolDefinitions])
        case "tools/call":
            let name = params["name"] as? String ?? ""
            let args = params["arguments"] as? [String: Any] ?? [:]
            if name == "get_playbook" {
                let profile = await getPlaybook(profileScope)
                let instructions = profile?.modelInstructions.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let reply = instructions.isEmpty ? "No playbook is available for this connection." : instructions
                return Self.encodeResult(id: id, result: [
                    "isError": false, "content": [["type": "text", "text": reply]],
                ])
            }
            if name == "preview_frame" || name == "preview_stream_start" || name == "preview_stream_next" || name == "preview_stream_stop" {
                // Capture/stream without claiming the input lease or replacing the action coordinate basis.
                return await callTool(id: id, name: name, args: args, log: false)
            }
            let controlsDesktop = Self.batchActions.contains(name) || ["act", "perform_steps", "screenshot", "ask", "locate"].contains(name)
            guard controlsDesktop else { return await callTool(id: id, name: name, args: args) }
            guard acquireDesktop() else {
                return Self.encodeResult(id: id, result: ["isError": true, "content": [
                    ["type": "text", "text": "Another desktop operation is in progress. This request did not run."],
                ]])
            }
            defer { releaseDesktop() }
            let profile: @Sendable () async -> AssistantPlaybook? = { [getPlaybook] in
                await getPlaybook(profileScope)
            }
            if Self.batchActions.contains(name), args["screenshot"] as? Bool == true {
                var batch = args
                batch["steps"] = [args.merging(["action": name]) { _, new in new }]
                return await callTool(id: id, name: "perform_steps", args: batch, profile: profile)
            }
            return await callTool(id: id, name: name, args: args, profile: profile)
        default:
            return Self.encodeError(id: id, code: -32601, message: "Method not found: \(method)")
        }
    }

    private func callTool(id: Any, name: String, args: [String: Any], log: Bool = true, profile: @escaping @Sendable () async -> AssistantPlaybook? = { nil }) async -> Data {
        let start = CFAbsoluteTimeGetCurrent()
        let previewExclusions: Set<String> = [
            "com.google.antigravity", "com.apple.Safari", "com.google.Chrome",
            "com.openai.codex", "com.anthropic.claudefordesktop", "com.agentsai.duodeck.host",
        ]
        let excludedBundleID = (args["exclude_bundle_id"] as? String).flatMap { previewExclusions.contains($0) ? $0 : nil }

        func finish(content: [[String: Any]], isError: Bool, summary: String) -> Data {
            let ms = Int(((CFAbsoluteTimeGetCurrent() - start) * 1000).rounded())
            if log { onLog("mcp", name, "\(summary) (\(ms) ms)", !isError) }
            return Self.encodeResult(id: id, result: ["content": content, "isError": isError])
        }

        do {
            switch name {
            case "perform_steps":
                let result = await performSteps(args, profile: profile)
                return finish(content: result.content, isError: result.failed, summary: result.summary)

            case "fill_credential":
                guard let profile = await profile() else { throw AssistantPlaybook.Failure.noCredential }
                try await profile.fill((args["alias"] as? String) ?? "", on: surface)
                return finish(content: [["type": "text", "text": "Filled the approved secure field."]],
                              isError: false, summary: "Filled a secure field")

            case "preview_stream_start":
                let displayID = (args["display_id"] as? NSNumber).map { CGDirectDisplayID($0.uint32Value) }
                let seq = try await previewStream.start(displayID: displayID, excludingBundleID: excludedBundleID)
                let result: [String: Any] = [
                    "content": [["type": "text", "text": "Preview stream started."]],
                    "structuredContent": ["active": true, "sequence": seq],
                    "isError": false,
                ]
                return Self.encodeResult(id: id, result: result)

            case "preview_stream_next":
                let displayID = (args["display_id"] as? NSNumber).map { CGDirectDisplayID($0.uint32Value) }
                let afterSeq = (args["after_seq"] as? NSNumber)?.uint64Value ?? 0
                let timeoutMs = (args["timeout_ms"] as? NSNumber)?.intValue ?? 2000
                if let frame = try await previewStream.nextFrame(afterSequence: afterSeq, timeoutMs: timeoutMs, displayID: displayID, excludingBundleID: excludedBundleID) {
                    var structured: [String: Any] = [
                        "sequence": frame.sequence,
                        "width": frame.width,
                        "height": frame.height,
                    ]
                    if let px = frame.pointerX, let py = frame.pointerY {
                        structured["pointer"] = ["x": px, "y": py]
                    }
                    let result: [String: Any] = [
                        "content": [["type": "image", "mimeType": "image/jpeg", "data": frame.jpegData.base64EncodedString()]],
                        "structuredContent": structured,
                        "isError": false,
                    ]
                    return Self.encodeResult(id: id, result: result)
                } else {
                    let result: [String: Any] = [
                        "content": [] as [[String: Any]],
                        "structuredContent": ["sequence": afterSeq, "unchanged": true],
                        "isError": false,
                    ]
                    return Self.encodeResult(id: id, result: result)
                }

            case "preview_stream_stop":
                await previewStream.stop()
                return Self.encodeResult(id: id, result: [
                    "content": [["type": "text", "text": "Preview stream stopped."]],
                    "structuredContent": ["active": false],
                    "isError": false,
                ])

            case "screenshot", "preview_frame":
                let displayID = (args["display_id"] as? NSNumber).map { CGDirectDisplayID($0.uint32Value) }
                let shot = try await surface.screenshot(displayID: displayID, updateGeometry: name != "preview_frame",
                                                        excludingBundleID: name == "preview_frame" ? excludedBundleID : nil)
                if name == "preview_frame" {
                    var result: [String: Any] = [
                        "content": [["type": "image", "mimeType": "image/jpeg", "data": shot.base64]],
                        "isError": false,
                    ]
                    let bounds = shot.displayBounds
                    if let cursor = CGEvent(source: nil)?.location, bounds.contains(cursor) {
                        result["structuredContent"] = ["pointer": [
                            "x": (cursor.x - bounds.minX) / bounds.width,
                            "y": (cursor.y - bounds.minY) / bounds.height,
                        ]]
                    } else {
                        result["structuredContent"] = [:] as [String: Any]
                    }
                    return Self.encodeResult(id: id, result: result)
                }
                return finish(content: [
                    ["type": "image", "mimeType": "image/jpeg", "data": shot.base64],
                    ["type": "text", "text": "Screenshot \(shot.width)x\(shot.height) (display \(shot.displayID))."],
                ], isError: false, summary: "\(shot.width)x\(shot.height)")

            case "click":
                let x = Self.num(args, "x"), y = Self.num(args, "y")
                let button = (args["button"] as? String) ?? "left"
                let count = (args["count"] as? NSNumber)?.intValue ?? 1
                try await surface.click(x: x, y: y, button: button, count: count)
                return finish(content: [["type": "text", "text": "Clicked \(button) (\(count)x) at \(Int(x)), \(Int(y))."]],
                              isError: false, summary: "\(button) \(Int(x)),\(Int(y))")

            case "double_click":
                let x = Self.num(args, "x"), y = Self.num(args, "y")
                try await surface.click(x: x, y: y, button: "left", count: 2)
                return finish(content: [["type": "text", "text": "Double-clicked at \(Int(x)), \(Int(y))."]],
                              isError: false, summary: "\(Int(x)),\(Int(y))")

            case "right_click":
                let x = Self.num(args, "x"), y = Self.num(args, "y")
                try await surface.click(x: x, y: y, button: "right", count: 1)
                return finish(content: [["type": "text", "text": "Right-clicked at \(Int(x)), \(Int(y))."]],
                              isError: false, summary: "\(Int(x)),\(Int(y))")

            case "move":
                let x = Self.num(args, "x"), y = Self.num(args, "y")
                try await surface.move(x: x, y: y)
                return finish(content: [["type": "text", "text": "Moved pointer to \(Int(x)), \(Int(y))."]],
                              isError: false, summary: "\(Int(x)),\(Int(y))")

            case "drag":
                let fx = Self.num(args, "from_x"), fy = Self.num(args, "from_y")
                let tx = Self.num(args, "to_x"), ty = Self.num(args, "to_y")
                try await surface.drag(fromX: fx, fromY: fy, toX: tx, toY: ty)
                return finish(content: [["type": "text", "text": "Dragged \(Int(fx)),\(Int(fy)) → \(Int(tx)),\(Int(ty))."]],
                              isError: false, summary: "\(Int(fx)),\(Int(fy))→\(Int(tx)),\(Int(ty))")

            case "scroll":
                let x = (args["x"] as? NSNumber)?.doubleValue
                let y = (args["y"] as? NSNumber)?.doubleValue
                let dx = Self.num(args, "dx"), dy = Self.num(args, "dy")
                try await surface.scroll(x: x, y: y, dx: dx, dy: dy)
                return finish(content: [["type": "text", "text": "Scrolled dx=\(Int(dx)) dy=\(Int(dy))."]],
                              isError: false, summary: "dx=\(Int(dx)) dy=\(Int(dy))")

            case "type_text":
                let text = (args["text"] as? String) ?? ""
                try await surface.typeText(text)
                return finish(content: [["type": "text", "text": "Typed \(text.count) characters."]],
                              isError: false, summary: "\(text.count) chars")

            case "press_keys":
                let keys = (args["keys"] as? String) ?? ""
                try await surface.pressKeys(keys)
                return finish(content: [["type": "text", "text": "Pressed \(keys)."]],
                              isError: false, summary: "key chord")

            case "wait":
                let secs = min(max((args["seconds"] as? NSNumber)?.doubleValue ?? 1.0, 0.05), 30.0)
                try? await Task.sleep(for: .milliseconds(Int(secs * 1000)))
                return finish(content: [["type": "text", "text": "Waited \(secs) s."]],
                              isError: false, summary: "\(secs) s")

            case "screen_info":
                let info = surface.screenInfo()
                let data = (try? JSONSerialization.data(withJSONObject: info, options: [.sortedKeys])) ?? Data("{}".utf8)
                return finish(content: [["type": "text", "text": String(data: data, encoding: .utf8) ?? "{}"]],
                              isError: false, summary: (info["lock_state"] as? String) ?? "")

            case "act":
                let instruction = (args["instruction"] as? String) ?? ""
                let sel = await getSelection()
                let result = await runner.act(instruction: instruction, selection: sel, playbook: await profile()?.modelInstructions ?? "",
                                              fillCredential: { [surface] alias in
                    guard let profile = await profile() else { throw AssistantPlaybook.Failure.noCredential }
                    try await profile.fill(alias, on: surface)
                }, onEvent: onAgentEvent)
                var content: [[String: Any]] = [
                    ["type": "text", "text": "\(result.summary)\n\nSteps:\n" + result.steps.joined(separator: "\n")],
                ]
                if let shot = result.finalScreenshot {
                    content.append(["type": "image", "mimeType": "image/jpeg", "data": shot.base64])
                }
                return finish(content: content, isError: !result.succeeded, summary: "visual workflow")

            case "ask":
                let displayID = (args["display_id"] as? NSNumber).map { CGDirectDisplayID($0.uint32Value) }
                let question = (args["question"] as? String) ?? ""
                let answer = try await runner.ask(question: question, selection: await getSelection(), displayID: displayID)
                return finish(content: [["type": "text", "text": answer]],
                              isError: false, summary: question.prefix(40).description)

            case "locate":
                let displayID = (args["display_id"] as? NSNumber).map { CGDirectDisplayID($0.uint32Value) }
                let desc = (args["description"] as? String) ?? ""
                let res = try await runner.locate(description: desc, selection: await getSelection(), displayID: displayID)
                let json = "{\"found\":\(res.found),\"x\":\(res.x),\"y\":\(res.y),\"width\":\(res.width),\"height\":\(res.height)}"
                return finish(content: [["type": "text", "text": json]],
                              isError: !res.found, summary: desc.prefix(40).description)

            default:
                return finish(content: [["type": "text", "text": "Unknown tool: \(name)"]], isError: true, summary: "unknown")
            }
        } catch {
            return finish(content: [["type": "text", "text": error.localizedDescription]], isError: true, summary: error.localizedDescription)
        }
    }

    private func performSteps(_ args: [String: Any], profile: @escaping @Sendable () async -> AssistantPlaybook?) async -> (content: [[String: Any]], failed: Bool, summary: String) {
        func failure(_ message: String) -> (content: [[String: Any]], failed: Bool, summary: String) {
            ([["type": "text", "text": message]], true, message)
        }

        guard let steps = args["steps"] as? [[String: Any]], (1...32).contains(steps.count) else {
            return failure("Provide 1 to 32 steps.")
        }
        let target = args["frontmost_bundle_id"] as? String
        let requireSecureField = args["require_secure_field"] as? Bool ?? false
        guard !requireSecureField || (target?.isEmpty == false) else {
            return failure("A secure-field batch requires frontmost_bundle_id.")
        }
        var actions: [(String, [String: Any])] = []
        var totalWait = 0.0
        for (index, step) in steps.enumerated() {
            guard let name = step["action"] as? String, Self.batchActions.contains(name),
                  Self.validBatchArguments(step, for: name) else {
                return failure("Step \(index + 1) is invalid. No actions ran.")
            }
            if name == "wait" { totalWait += Self.num(step, "seconds") }
            actions.append((name, step))
        }
        guard totalWait <= 5 else { return failure("Total wait may not exceed 5 seconds. No actions ran.") }

        var completed = 0
        var reason: String?
        for (name, step) in actions {
            if Task.isCancelled {
                reason = "Cancelled."
                break
            }
            if let target, !surface.matchesInputTarget(bundleID: target, secureField: requireSecureField) {
                reason = "The expected app or secure password field lost focus."
                break
            }
            let response = await callTool(id: NSNull(), name: name, args: step, log: false, profile: profile)
            guard let envelope = try? JSONSerialization.jsonObject(with: response) as? [String: Any],
                  let result = envelope["result"] as? [String: Any], result["isError"] as? Bool == false else {
                reason = "The \(name) action failed."
                break
            }
            completed += 1
        }

        let summary = "Completed \(completed) of \(actions.count) steps."
        var content: [[String: Any]] = [["type": "text", "text": [summary, reason].compactMap { $0 }.joined(separator: " ")]]
        if args["screenshot"] as? Bool ?? true {
            let requestedDelay = (args["settle_seconds"] as? NSNumber)?.doubleValue
            let delay = requestedDelay ?? (completed > 0 ? 0.14 : 0)
            if (0.05...2).contains(delay) { try? await Task.sleep(for: .milliseconds(Int(delay * 1000))) }
            let response = await callTool(id: NSNull(), name: "screenshot", args: args, log: false)
            if let envelope = try? JSONSerialization.jsonObject(with: response) as? [String: Any],
               let result = envelope["result"] as? [String: Any],
               let output = result["content"] as? [[String: Any]] {
                content.append(contentsOf: output)
                if result["isError"] as? Bool != false { reason = "Screenshot failed." }
            } else {
                reason = "Screenshot failed."
                content.append(["type": "text", "text": "Screenshot failed."])
            }
        }
        return (content, reason != nil, summary)
    }

    private static func validBatchArguments(_ step: [String: Any], for name: String) -> Bool {
        func number(_ key: String, in range: ClosedRange<Double>) -> Bool {
            guard let value = step[key] as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID() else { return false }
            return range.contains(value.doubleValue)
        }
        let coordinate = 0.0...16_384.0
        let point = number("x", in: coordinate) && number("y", in: coordinate)
        switch name {
        case "click":
            return point && (step["button"] == nil || ["left", "right"].contains(step["button"] as? String ?? ""))
                && (step["count"] == nil || [1, 2, 3].contains(step["count"] as? Int ?? 0))
        case "double_click", "right_click", "move":
            return point
        case "drag":
            return number("from_x", in: coordinate) && number("from_y", in: coordinate)
                && number("to_x", in: coordinate) && number("to_y", in: coordinate)
        case "scroll":
            return (point || (step["x"] == nil && step["y"] == nil))
                && number("dy", in: -10_000...10_000)
                && (step["dx"] == nil || number("dx", in: -10_000...10_000))
        case "fill_credential":
            return (step["alias"] as? String).map(AssistantPlaybook.validAlias) ?? false
        case "type_text":
            return (1...2_048).contains((step["text"] as? String)?.utf16.count ?? 0)
        case "press_keys":
            return (step["keys"] as? String).flatMap { ControlSurface.parseKeyChord($0) } != nil
        case "wait":
            return number("seconds", in: 0.05...2)
        default:
            return false
        }
    }

    private static func num(_ args: [String: Any], _ key: String) -> Double {
        (args[key] as? NSNumber)?.doubleValue ?? 0
    }

    private static func encodeResult(id: Any, result: [String: Any]) -> Data {
        let obj: [String: Any] = ["jsonrpc": "2.0", "id": id, "result": result]
        return (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{}".utf8)
    }

    private static func encodeError(id: Any, code: Int, message: String) -> Data {
        let obj: [String: Any] = ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]
        return (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{}".utf8)
    }

    package static let toolDefinitions: [[String: Any]] = [
        tool("perform_steps", "Run ordered GUI actions in one request. Use only for steps that can be chosen from the current view. Stops on failure. Returns a fresh screenshot by default.", [
            "steps": ["type": "array", "minItems": 1, "maxItems": 32, "items": [
                "type": "object", "required": ["action"], "properties": [
                    "action": ["type": "string", "enum": batchActions.sorted()],
                    "x": ["type": "number"], "y": ["type": "number"],
                    "from_x": ["type": "number"], "from_y": ["type": "number"],
                    "to_x": ["type": "number"], "to_y": ["type": "number"],
                    "dx": ["type": "number"], "dy": ["type": "number"],
                    "button": ["type": "string", "enum": ["left", "right"]], "count": ["type": "integer"],
                    "alias": ["type": "string"], "text": ["type": "string"], "keys": ["type": "string"], "seconds": ["type": "number"],
                ] as [String: Any],
            ] as [String: Any]] as [String: Any],
            "frontmost_bundle_id": ["type": "string", "description": "Abort before any step if this app is not in the foreground."],
            "require_secure_field": ["type": "boolean", "description": "Require a focused secure text field before each step. Requires frontmost_bundle_id."],
            "screenshot": ["type": "boolean", "default": true],
            "display_id": ["type": "integer"],
            "settle_seconds": ["type": "number", "minimum": 0.05, "maximum": 2],
        ], required: ["steps"], title: "Run Ordered Mac UI Steps", readOnly: false, destructive: true, idempotent: false, openWorld: true),
        tool("get_playbook", "Read the authorized profile’s procedures and saved credential aliases.", [:],
             required: [], title: "Read Assistant Playbook", readOnly: true, destructive: false, idempotent: true, openWorld: false),
        tool("fill_credential", "Fill an approved focused password field using a saved playbook alias. Does not submit the form.", [
            "alias": ["type": "string"],
        ], required: ["alias"], title: "Fill Saved Credential", readOnly: false, destructive: false, idempotent: false, openWorld: false),
        tool("screenshot", "Capture the Mac screen as JPEG and return its pixel dimensions.", [
            "display_id": ["type": "integer", "description": "Optional display ID from screen_info."],
        ], required: [], title: "Capture Mac Screenshot", readOnly: true, destructive: false, idempotent: true, openWorld: false),
        tool("click", "Left-click or right-click at screenshot pixel coordinates.", [
            "x": ["type": "number", "description": "Horizontal pixel coordinate in the latest screenshot."],
            "y": ["type": "number", "description": "Vertical pixel coordinate in the latest screenshot."],
            "button": ["type": "string", "enum": ["left", "right"], "description": "Mouse button (default: left)."],
            "count": ["type": "integer", "minimum": 1, "maximum": 3, "description": "Click count (1-3)."],
        ], required: ["x", "y"], title: "Click Screen Coordinates", readOnly: false, destructive: true, idempotent: false, openWorld: true),
        tool("double_click", "Double-click at screenshot pixel coordinates.", [
            "x": ["type": "number", "description": "Horizontal pixel coordinate."],
            "y": ["type": "number", "description": "Vertical pixel coordinate."],
        ], required: ["x", "y"], title: "Double-Click Coordinates", readOnly: false, destructive: true, idempotent: false, openWorld: true),
        tool("right_click", "Right-click at screenshot pixel coordinates to open a context menu.", [
            "x": ["type": "number", "description": "Horizontal pixel coordinate."],
            "y": ["type": "number", "description": "Vertical pixel coordinate."],
        ], required: ["x", "y"], title: "Right-Click Coordinates", readOnly: false, destructive: true, idempotent: false, openWorld: true),
        tool("move", "Move the pointer to screenshot pixel coordinates without clicking.", [
            "x": ["type": "number", "description": "Horizontal pixel coordinate."],
            "y": ["type": "number", "description": "Vertical pixel coordinate."],
        ], required: ["x", "y"], title: "Move Pointer", readOnly: false, destructive: false, idempotent: true, openWorld: false),
        tool("drag", "Drag smoothly from (from_x, from_y) to (to_x, to_y) in screenshot pixels.", [
            "from_x": ["type": "number", "description": "Start X pixel coordinate."],
            "from_y": ["type": "number", "description": "Start Y pixel coordinate."],
            "to_x": ["type": "number", "description": "End X pixel coordinate."],
            "to_y": ["type": "number", "description": "End Y pixel coordinate."],
        ], required: ["from_x", "from_y", "to_x", "to_y"], title: "Drag Between Coordinates", readOnly: false, destructive: true, idempotent: false, openWorld: true),
        tool("scroll", "Scroll at optional screenshot pixel coordinates.", [
            "x": ["type": "number", "description": "Optional X pixel coordinate to scroll at."],
            "y": ["type": "number", "description": "Optional Y pixel coordinate to scroll at."],
            "dx": ["type": "number", "description": "Horizontal scroll delta."],
            "dy": ["type": "number", "description": "Vertical scroll delta (negative scrolls down)."],
        ], required: ["dy"], title: "Scroll Screen", readOnly: false, destructive: false, idempotent: false, openWorld: false),
        tool("type_text", "Type Unicode text into the focused field. For secure fields that reject Unicode events, use physical key chords in perform_steps.", [
            "text": ["type": "string", "description": "Unicode text to type."],
        ], required: ["text"], title: "Type Text", readOnly: false, destructive: true, idempotent: false, openWorld: true),
        tool("press_keys", "Press a key chord such as 'cmd+space', 'enter', 'cmd+shift+4', or 'esc'.", [
            "keys": ["type": "string", "description": "Key name or '+'-joined chord."],
        ], required: ["keys"], title: "Press Key Chord", readOnly: false, destructive: true, idempotent: false, openWorld: true),
        tool("wait", "Pause briefly in seconds (0.05 to 30) while the UI updates.", [
            "seconds": ["type": "number", "minimum": 0.05, "maximum": 30, "description": "Seconds to wait."],
        ], required: ["seconds"], title: "Wait for UI", readOnly: true, destructive: false, idempotent: true, openWorld: false),
        tool("screen_info", "Inspect online displays, lock state, frontmost app, and Accessibility status.", [:], required: [], title: "Get Screen & Host Info", readOnly: true, destructive: false, idempotent: true, openWorld: false),
        tool("act", "Run the built-in visual GUI agent loop to achieve a natural-language goal on this Mac.", [
            "instruction": ["type": "string", "description": "Clear goal for the Mac visual agent."],
        ], required: ["instruction"], title: "Run Visual GUI Goal", readOnly: false, destructive: true, idempotent: false, openWorld: true),
        tool("ask", "Answer a question about what is currently visible on the Mac screen.", [
            "display_id": ["type": "integer", "description": "Optional online display ID from screenshot or screen_info."],
            "question": ["type": "string", "description": "Question about the current screen."],
        ], required: ["question"], title: "Ask About Screen", readOnly: true, destructive: false, idempotent: true, openWorld: false),
        tool("locate", "Locate a UI element on the current Mac screen and return its pixel center (x, y).", [
            "display_id": ["type": "integer", "description": "Optional online display ID from screenshot or screen_info."],
            "description": ["type": "string", "description": "Visual description of the target element."],
        ], required: ["description"], title: "Locate UI Element", readOnly: true, destructive: false, idempotent: true, openWorld: false),
    ]

    private static func tool(
        _ name: String,
        _ description: String,
        _ properties: [String: Any],
        required: [String],
        title: String,
        readOnly: Bool,
        destructive: Bool,
        idempotent: Bool,
        openWorld: Bool
    ) -> [String: Any] {
        var inputProperties = properties
        if batchActions.contains(name) {
            inputProperties["screenshot"] = ["type": "boolean", "description": "Include the next screenshot in the same response."]
        }
        return [
            "name": name,
            "title": title,
            "description": description,
            "inputSchema": [
                "type": "object",
                "properties": inputProperties,
                "required": required,
            ],
            "annotations": [
                "title": title,
                "readOnlyHint": readOnly,
                "destructiveHint": destructive,
                "idempotentHint": idempotent,
                "openWorldHint": openWorld,
            ],
        ]
    }
}
