import CoreGraphics
import Foundation

/// JSON-RPC 2.0 MCP server (protocol 2025-06-18; also accepts 2025-03-26 and 2025-11-25).
/// Exposes 14 Mac GUI control tools routed through ControlSurface & AgentRunner.
package final class MCPServer: @unchecked Sendable {
    package static let supportedVersions = ["2025-06-18", "2025-11-25", "2025-03-26"]

    private let surface: ControlSurface
    private let runner: AgentRunner
    private let getSelection: @Sendable () -> AgentModelSelection
    private let onLog: @Sendable (String, String, String, Bool) -> Void
    private let onAgentEvent: @Sendable (AgentStepEvent) -> Void

    package init(
        surface: ControlSurface,
        runner: AgentRunner,
        getSelection: @escaping @Sendable () -> AgentModelSelection,
        onLog: @escaping @Sendable (String, String, String, Bool) -> Void,
        onAgentEvent: @escaping @Sendable (AgentStepEvent) -> Void
    ) {
        self.surface = surface
        self.runner = runner
        self.getSelection = getSelection
        self.onLog = onLog
        self.onAgentEvent = onAgentEvent
    }

    package func handleJSON(body: Data) async -> Data {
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
                "serverInfo": ["name": "duodeck-host", "version": "1.5.1"],
                "instructions": "DuoDeck Host controls the paired macOS computer. Start with screen_info and screenshot to inspect display dimensions, frontmost app, and lock state before clicking or typing. Coordinates match screenshot pixel dimensions. Press Esc twice physically on the Mac to stop agent activity. Use ask/locate to read the screen safely, and prefer direct screenshot -> click/type/press_keys -> verify steps over blind actions.",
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
            return await callTool(id: id, name: name, args: args)
        default:
            return Self.encodeError(id: id, code: -32601, message: "Method not found: \(method)")
        }
    }

    private func callTool(id: Any, name: String, args: [String: Any]) async -> Data {
        let start = CFAbsoluteTimeGetCurrent()
        func finish(content: [[String: Any]], isError: Bool, summary: String) -> Data {
            let ms = Int(((CFAbsoluteTimeGetCurrent() - start) * 1000).rounded())
            onLog("mcp", name, "\(summary) (\(ms) ms)", !isError)
            return Self.encodeResult(id: id, result: ["content": content, "isError": isError])
        }

        do {
            switch name {
            case "screenshot":
                let displayID = (args["display_id"] as? NSNumber).map { CGDirectDisplayID($0.uint32Value) }
                let shot = try await surface.screenshot(displayID: displayID)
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
                              isError: false, summary: keys)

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
                let sel = getSelection()
                let result = await runner.act(instruction: instruction, selection: sel, onEvent: onAgentEvent)
                var content: [[String: Any]] = [
                    ["type": "text", "text": "\(result.summary)\n\nSteps:\n" + result.steps.joined(separator: "\n")],
                ]
                if let shot = result.finalScreenshot {
                    content.append(["type": "image", "mimeType": "image/jpeg", "data": shot.base64])
                }
                return finish(content: content, isError: !result.succeeded, summary: instruction.prefix(40).description)

            case "ask":
                let question = (args["question"] as? String) ?? ""
                let answer = try await runner.ask(question: question, selection: getSelection())
                return finish(content: [["type": "text", "text": answer]],
                              isError: false, summary: question.prefix(40).description)

            case "locate":
                let desc = (args["description"] as? String) ?? ""
                let res = try await runner.locate(description: desc, selection: getSelection())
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
        tool("type_text", "Type Unicode text into the focused field or macOS password prompt.", [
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
            "question": ["type": "string", "description": "Question about the current screen."],
        ], required: ["question"], title: "Ask About Screen", readOnly: true, destructive: false, idempotent: true, openWorld: false),
        tool("locate", "Locate a UI element on the current Mac screen and return its pixel center (x, y).", [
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
        [
            "name": name,
            "title": title,
            "description": description,
            "inputSchema": [
                "type": "object",
                "properties": properties,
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
