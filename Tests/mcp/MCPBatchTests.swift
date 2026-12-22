import DuoDeckHostCore
import Foundation
import XCTest

final class MCPBatchTests: XCTestCase {
    private func makeServer() -> MCPServer {
        let surface = ControlSurface()
        return MCPServer(surface: surface, runner: AgentRunner(surface: surface),
                         getSelection: { AgentModelSelection() }, onLog: { _, _, _, _ in },
                         onAgentEvent: { _ in })
    }

    private func batch(_ server: MCPServer, _ params: [String: Any]) async throws -> (Bool, String) {
        let request: [String: Any] = [
            "id": 1,
            "method": "tools/call",
            "params": ["name": "perform_steps", "arguments": params],
        ]
        let response = await server.handleJSON(body: try JSONSerialization.data(withJSONObject: request))
        let envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: response) as? [String: Any])
        let result = try XCTUnwrap(envelope["result"] as? [String: Any])
        let content = try XCTUnwrap(result["content"] as? [[String: Any]])
        return (try XCTUnwrap(result["isError"] as? Bool), try XCTUnwrap(content.first?["text"] as? String))
    }

    func testCompletesKnownSequence() async throws {
        let (error, message) = try await batch(makeServer(), [
            "steps": [["action": "wait", "seconds": 0.05], ["action": "wait", "seconds": 0.05]],
            "screenshot": false,
        ])
        XCTAssertFalse(error)
        XCTAssertEqual(message, "Completed 2 of 2 steps.")
    }

    func testRejectsInvalidLaterStepBeforeExecutingEarlierStep() async throws {
        let (error, message) = try await batch(makeServer(), [
            "steps": [["action": "wait", "seconds": 0.05], ["action": "press_keys", "keys": "enter+esc"]],
            "screenshot": false,
        ])
        XCTAssertTrue(error)
        XCTAssertEqual(message, "Step 2 is invalid. No actions ran.")
    }

    func testWrongAppStopsBeforeTypingAndDoesNotEchoInput() async throws {
        let (error, message) = try await batch(makeServer(), [
            "frontmost_bundle_id": "com.example.duodeck-test-nonexistent",
            "require_secure_field": true,
            "steps": [["action": "type_text", "text": "sample-private-text"]],
            "screenshot": false,
        ])
        XCTAssertTrue(error)
        XCTAssertTrue(message.hasPrefix("Completed 0 of 1 steps."))
        XCTAssertFalse(message.contains("sample-private-text"))
    }

    func testPlaybookExposesAliasWithoutCredential() {
        var playbook = AssistantPlaybook()
        playbook.instructions = "Use sample-secret when testing."
        XCTAssertTrue(playbook.setCredential(alias: "test-login", bundleID: "com.example.app", password: "sample-secret"))
        XCTAssertFalse(playbook.setCredential(alias: "bad alias", bundleID: "com.example.app", password: "sample-secret"))
        XCTAssertTrue(playbook.modelInstructions.contains("test-login"))
        XCTAssertTrue(playbook.modelInstructions.contains("com.example.app"))
        XCTAssertFalse(playbook.modelInstructions.contains("sample-secret"))
    }

    func testMCPPlaybookScopeDoesNotExposeOtherProfiles() async throws {
        let surface = ControlSurface()
        var configured = AssistantPlaybook()
        XCTAssertTrue(configured.setCredential(alias: "owner-login", bundleID: "com.example.app", password: "example-secret"))
        let playbook = configured
        let server = MCPServer(surface: surface, runner: AgentRunner(surface: surface),
                               getSelection: { AgentModelSelection() },
                               getPlaybook: { $0 == "account:owner" ? playbook : nil },
                               onLog: { _, _, _, _ in }, onAgentEvent: { _ in })
        let request = try JSONSerialization.data(withJSONObject: [
            "id": 1, "method": "tools/call", "params": ["name": "get_playbook", "arguments": [:]],
        ])
        for scope in [nil, "account:other", "account:owner"] as [String?] {
            let response = await server.handleJSON(body: request, profileScope: scope)
            let json = String(decoding: response, as: UTF8.self)
            XCTAssertFalse(json.contains("example-secret"))
            XCTAssertEqual(json.contains("owner-login"), scope == "account:owner")
        }
    }

    func testReadOnlyVisionCoordinatesRemainInScreenshotPixels() {
        XCTAssertEqual(AgentRunner.fullFrameCoordinate(576, modelExtent: 1152, outputExtent: 1568), 784)
        XCTAssertEqual(AgentRunner.fullFrameCoordinate(500, modelExtent: 1000, outputExtent: 1014), 507)
        XCTAssertEqual(AgentRunner.fullFrameCoordinate(2000, modelExtent: 1152, outputExtent: 1568), 1568)
        XCTAssertEqual(AgentRunner.fullFrameCoordinate(-1, modelExtent: 1152, outputExtent: 1568), 0)
    }

    func testUnifiedAssistantRequiresAnExactControlRequest() {
        XCTAssertTrue(AgentManager.requestsDesktop("\n<use_mac/>\n"))
        XCTAssertFalse(AgentManager.requestsDesktop("You can use <use_mac/> to control the Mac."))
        XCTAssertFalse(AgentManager.requestsDesktop("Here’s how to open the app."))
    }

    func testFastDesktopIntentsDoNotPromoteQuestionsOrQuotedCommands() {
        typealias Intent = AgentManager.DesktopIntent
        XCTAssertEqual(Intent.explicit(in: "Please empty the Trash."), .emptyTrash)
        XCTAssertEqual(Intent.explicit(in: "Vacía la papelera"), .emptyTrash)
        XCTAssertEqual(Intent.explicit(in: "Describe my Mac screen"), .describeScreen)
        XCTAssertEqual(Intent.explicit(in: "What’s on my screen?"), .describeScreen)
        XCTAssertNil(Intent.explicit(in: "Try again"))
        XCTAssertNil(Intent.explicit(in: "How do I empty the Trash?"))
        XCTAssertNil(Intent.explicit(in: "Don't empty the Trash"))
        XCTAssertNil(Intent.explicit(in: "I said “empty trash” yesterday"))
        XCTAssertNil(Intent.explicit(in: "Open Calculator and empty the Trash"))
    }

    func testNativeControlLeasePreventsOverlappingMCPInput() async throws {
        let server = makeServer()
        XCTAssertTrue(server.acquireDesktop())
        defer { server.releaseDesktop() }
        let (error, message) = try await batch(server, [
            "steps": [["action": "wait", "seconds": 0.05]], "screenshot": false,
        ])
        XCTAssertTrue(error)
        XCTAssertTrue(message.contains("did not run"))
    }

    func testSecureFieldRequiresSpecificApp() async throws {
        let (error, message) = try await batch(makeServer(), [
            "require_secure_field": true,
            "steps": [["action": "wait", "seconds": 0.05]],
            "screenshot": false,
        ])
        XCTAssertTrue(error)
        XCTAssertEqual(message, "A secure-field batch requires frontmost_bundle_id.")
    }
}
