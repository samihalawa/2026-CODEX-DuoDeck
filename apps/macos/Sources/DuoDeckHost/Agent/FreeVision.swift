import Foundation
import os

/// OpenRouter's free vision models behind one choice, "Fastest Free Vision". Free models are often
/// rate limited, so a request names several and OpenRouter takes the first that answers. When none
/// does, the Mac's own Muse Glimmer answers if it is set up, and the free models rest for a minute.
package enum FreeVision {
    package static let modelID = "duodeck/fastest-free-vision"
    /// OpenRouter takes at most three models in one request's `models`.
    static let requestLimit = 3
    static let requestTimeout: TimeInterval = 25
    static let cooldown: TimeInterval = 60

    /// Best first; used until OpenRouter's live list is read, and for the order after.
    package static let preferred = [
        "nvidia/nemotron-3.5-super-vl:free",
        "google/gemma-4-26b-a4b-it:free",
        "google/gemma-4-31b-it:free",
        "nvidia/nemotron-3-nano-omni-30b-a3b-reasoning:free",
    ]
    /// Free and listed with vision, but its reply to a plain screenshot was a run of "#" (2026-12-22).
    static let excluded: Set<String> = ["particle-ai/particle-1:free"]

    private struct State {
        var live: [AgentModelEntry] = []
        var restUntil = Date.distantPast
    }
    private static let state = OSAllocatedUnfairLock(initialState: State())

    package static var liveModels: [AgentModelEntry] { state.withLock { $0.live } }

    static func isResting(now: Date = Date()) -> Bool { state.withLock { now < $0.restUntil } }
    static func rest(now: Date = Date()) { state.withLock { $0.restUntil = now.addingTimeInterval(cooldown) } }

    package static func pool(live: [String]) -> [String] {
        guard !live.isEmpty else { return Array(preferred.prefix(requestLimit)) }
        let known = preferred.filter(live.contains)
        let others = live.filter { !preferred.contains($0) }
        return Array((known + others).prefix(requestLimit))
    }

    static var requestModels: [String] { pool(live: liveModels.map(\.id)) }

    /// The free models of an OpenRouter `/models` reply that read images and write only text.
    package static func parse(_ data: Data) -> [AgentModelEntry] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = json["data"] as? [[String: Any]] else { return [] }
        return list.compactMap { model in
            guard let id = model["id"] as? String, id.hasSuffix(":free"), !excluded.contains(id),
                  let architecture = model["architecture"] as? [String: Any],
                  (architecture["input_modalities"] as? [String])?.contains("image") == true,
                  (architecture["output_modalities"] as? [String]) == ["text"] else { return nil }
            return AgentModelEntry(id: id, name: (model["name"] as? String) ?? id)
        }
    }

    static func refresh() async {
        guard let url = URL(string: "https://openrouter.ai/api/v1/models"),
              let (data, response) = try? await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 6)),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return }
        let found = parse(data)
        if !found.isEmpty { state.withLock { $0.live = found } }
    }
}
