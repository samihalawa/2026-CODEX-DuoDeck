@testable import DuoDeckHostCore
import Foundation
import XCTest

final class FreeVisionTests: XCTestCase {
    func testKeepsOnlyFreeModelsThatReadImagesAndWriteText() throws {
        func model(_ id: String, _ input: [String], _ output: [String]) -> [String: Any] {
            ["id": id, "name": id, "architecture": ["input_modalities": input, "output_modalities": output]]
        }
        let data = try JSONSerialization.data(withJSONObject: ["data": [
            model("a/vision:free", ["text", "image"], ["text"]),
            model("a/vision", ["text", "image"], ["text"]),
            model("a/text:free", ["text"], ["text"]),
            model("a/music:free", ["text", "image"], ["text", "audio"]),
            model("particle-ai/particle-1:free", ["text", "image"], ["text"]),
        ]])
        XCTAssertEqual(FreeVision.parse(data).map(\.id), ["a/vision:free"])
        XCTAssertEqual(FreeVision.parse(Data("oops".utf8)), [])
    }

    func testPoolDropsRetiredModelsAndStaysWithinTheRequestLimit() {
        XCTAssertEqual(FreeVision.pool(live: []), Array(FreeVision.preferred.prefix(3)))
        XCTAssertEqual(FreeVision.pool(live: ["new/one:free", FreeVision.preferred[1]]),
                       [FreeVision.preferred[1], "new/one:free"])
        XCTAssertEqual(FreeVision.pool(live: FreeVision.preferred + ["new/one:free"]).count, 3)
    }

    func testPoolUsesOneCoordinateSystemForEveryFallback() {
        XCTAssertTrue(ModelClient.usesNormalized1000Coords(AgentModelSelection()))
        XCTAssertFalse(ModelClient.usesFreePool(AgentModelSelection(source: .antigravity, model: FreeVision.modelID)))
    }

    func testCancellingEndsTheToolAtOnce() async {
        let clock = ContinuousClock()
        let start = clock.now
        let task = Task { await ModelCatalog.runProcess("/bin/sleep", ["20"], timeout: 30) }
        try? await Task.sleep(for: .milliseconds(300))
        task.cancel()
        _ = await task.value
        XCTAssertLessThan(clock.now - start, .seconds(8))
    }
}

/// Runs a real screenshot file through the free choice's local fallback; only when asked, as it needs the model.
final class FreeVisionLiveTests: XCTestCase {
    func testLocalModelAnswersWhileFreeModelsRest() async throws {
        guard let path = ProcessInfo.processInfo.environment["DUODECK_TEST_VISION_IMAGE"] else {
            throw XCTSkip("Set DUODECK_TEST_VISION_IMAGE to a screenshot file.")
        }
        FreeVision.rest()
        let clock = ContinuousClock()
        let start = clock.now
        let reply = try await ModelClient.complete(
            selection: AgentModelSelection(), system: "Answer from this Mac screenshot. Be brief.",
            userPrompt: "What's on my screen?", jpegData: try Data(contentsOf: URL(fileURLWithPath: path)), quickResponse: true)
        print("live reply in \(clock.now - start): \(reply)")
        XCTAssertFalse(reply.isEmpty)
    }
}
