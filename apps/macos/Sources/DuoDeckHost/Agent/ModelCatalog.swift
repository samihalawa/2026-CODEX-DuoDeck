import Foundation
import os

/// Mirrors intent-guardian's live model catalog contract (Gemma via litert-lm, Muse Glimmer 1.5,
/// Ollama, LM Studio, custom OpenAI-compatible, OpenRouter, and Antigravity).
package enum AgentModelSourceID: String, CaseIterable, Identifiable, Codable, Sendable {
    case gemmaLocal = "gemma_local"
    case museLocal = "muse_local"
    case ollama = "ollama"
    case lmstudio = "lmstudio"
    case custom = "openai_compatible"
    case megawebsAI = "megawebs_ai"
    case openrouter = "openrouter"
    case antigravity = "antigravity"

    package var id: String { rawValue }

    package var displayName: String {
        switch self {
        case .gemmaLocal: return "Gemma (Local)"
        case .museLocal: return "Muse Glimmer 1.5 (Local)"
        case .ollama: return "Ollama (Local)"
        case .lmstudio: return "LM Studio (Local)"
        case .custom: return "Custom OpenAI-Compatible"
        case .megawebsAI: return "Megawebs AI"
        case .openrouter: return "OpenRouter"
        case .antigravity: return "Antigravity (slower)"
        }
    }

    package var isLocal: Bool {
        switch self {
        case .gemmaLocal, .museLocal, .ollama, .lmstudio: return true
        case .custom, .megawebsAI, .openrouter, .antigravity: return false
        }
    }

    package var defaultBaseURL: String {
        switch self {
        case .gemmaLocal: return "http://127.0.0.1:9379/v1"
        case .museLocal: return "http://127.0.0.1:8000/v1"
        case .ollama: return "http://127.0.0.1:11434/v1"
        case .lmstudio: return "http://127.0.0.1:1234/v1"
        case .megawebsAI: return "https://ai.megawebs.com/v1"
        case .openrouter: return "https://openrouter.ai/api/v1"
        case .custom, .antigravity: return ""
        }
    }
}

package struct AgentModelEntry: Codable, Equatable, Identifiable, Sendable {
    package let id: String
    package let name: String
    package let size: String?
    package let efforts: String?

    package init(id: String, name: String, size: String? = nil, efforts: String? = nil) {
        self.id = id
        self.name = name
        self.size = size
        self.efforts = efforts
    }
}

package struct AgentModelSourceInfo: Codable, Equatable, Identifiable, Sendable {
    package let id: AgentModelSourceID
    package let name: String
    package let isLocal: Bool
    /// "ready" | "missing" | "not_set_up"
    package let state: String
    package let statusLabel: String
    package let note: String
    package let baseURL: String
    package let models: [AgentModelEntry]
}

package struct AgentModelSelection: Codable, Equatable, Sendable {
    package var source: AgentModelSourceID
    package var model: String
    package var customBaseURL: String

    package init(source: AgentModelSourceID = .openrouter, model: String = FreeVision.modelID, customBaseURL: String = "") {
        self.source = source
        self.model = model
        self.customBaseURL = customBaseURL
    }
}

package enum ModelCatalog {
    package static let gemmaBaseURL = "http://127.0.0.1:9379/v1"
    package static let museBaseURL = "http://127.0.0.1:8000/v1"
    package static let ollamaBaseURL = "http://127.0.0.1:11434/v1"
    package static let lmStudioBaseURL = "http://127.0.0.1:1234/v1"
    package static let musePlistPath = (NSHomeDirectory() as NSString).appendingPathComponent("Library/LaunchAgents/com.sami.muse-glimmer.plist")

    package static func discover(customBaseURL: String = "") async -> [AgentModelSourceInfo] {
        async let gemma = discoverGemma()
        async let muse = discoverMuse()
        async let ollama = discoverOpenAIProbe(id: .ollama, baseURL: ollamaBaseURL, missingNote: "Ollama is not running on port 11434.")
        async let lmstudio = discoverOpenAIProbe(id: .lmstudio, baseURL: lmStudioBaseURL, missingNote: "LM Studio server is not running on port 1234.")
        async let agy = discoverAntigravity()
        async let openrouter = discoverOpenRouter()
        let custom = await discoverCustom(baseURL: customBaseURL)

        return await [gemma, muse, ollama, lmstudio, custom, openrouter, agy]
    }

    package static func chooseDefault(from sources: [AgentModelSourceInfo]) -> AgentModelSelection? {
        for localID in [AgentModelSourceID.gemmaLocal, .museLocal, .ollama, .lmstudio] {
            if let src = sources.first(where: { $0.id == localID && $0.state == "ready" }),
               let first = src.models.first {
                return AgentModelSelection(source: src.id, model: first.id)
            }
        }
        if let or = sources.first(where: { $0.id == .openrouter && $0.state == "ready" }) {
            return AgentModelSelection(source: .openrouter, model: FreeVision.modelID)
        }
        return nil
    }

    private static func discoverGemma() async -> AgentModelSourceInfo {
        guard let bin = firstExecutable([
            "\(NSHomeDirectory())/.local/bin/litert-lm",
            "/opt/homebrew/bin/litert-lm",
            "/usr/local/bin/litert-lm",
        ]) else {
            return AgentModelSourceInfo(id: .gemmaLocal, name: AgentModelSourceID.gemmaLocal.displayName,
                                        isLocal: true, state: "missing", statusLabel: "Not on your Mac",
                                        note: "litert-lm is not installed.", baseURL: gemmaBaseURL, models: [])
        }
        let listing = await runProcess(bin, ["list"], timeout: 10)
        var models = parseLitertModels(listing)
        if models.isEmpty {
            let probed = await probeModelsEndpoint(gemmaBaseURL)
            models = probed.map { AgentModelEntry(id: $0, name: $0) }
        }
        if models.isEmpty {
            return AgentModelSourceInfo(id: .gemmaLocal, name: AgentModelSourceID.gemmaLocal.displayName,
                                        isLocal: true, state: "missing", statusLabel: "Not on your Mac",
                                        note: "No Gemma model is installed locally.", baseURL: gemmaBaseURL, models: [])
        }
        return AgentModelSourceInfo(id: .gemmaLocal, name: AgentModelSourceID.gemmaLocal.displayName,
                                    isLocal: true, state: "ready", statusLabel: "Ready",
                                    note: "Runs on your Mac. Starts automatically when used.", baseURL: gemmaBaseURL, models: models)
    }

    private static func discoverMuse() async -> AgentModelSourceInfo {
        let fm = FileManager.default
        let up = !(await probeModelsEndpoint(museBaseURL)).isEmpty
        if up {
            return AgentModelSourceInfo(id: .museLocal, name: AgentModelSourceID.museLocal.displayName,
                                        isLocal: true, state: "ready", statusLabel: "Ready",
                                        note: "Running on your Mac.", baseURL: museBaseURL,
                                        models: [AgentModelEntry(id: "glimmer_1_5", name: "Muse Glimmer 1.5", efforts: "low,medium,high,xhigh")])
        }
        guard fm.fileExists(atPath: musePlistPath) else {
            return AgentModelSourceInfo(id: .museLocal, name: AgentModelSourceID.museLocal.displayName,
                                        isLocal: true, state: "missing", statusLabel: "Not on your Mac",
                                        note: "Muse is not set up on this Mac.", baseURL: museBaseURL, models: [])
        }
        if let bin = firstExecutable(["\(NSHomeDirectory())/.local/bin/muse-inference"]) {
            let listing = await runProcess(bin, ["pull", "--list"], timeout: 10)
            if listing.range(of: "Artifact:.*\\[missing\\]", options: [.regularExpression, .caseInsensitive]) != nil {
                return AgentModelSourceInfo(id: .museLocal, name: AgentModelSourceID.museLocal.displayName,
                                            isLocal: true, state: "missing", statusLabel: "Not on your Mac",
                                            note: "Model file is missing (needs ~17 GB).", baseURL: museBaseURL, models: [])
            }
        }
        return AgentModelSourceInfo(id: .museLocal, name: AgentModelSourceID.museLocal.displayName,
                                    isLocal: true, state: "ready", statusLabel: "Ready",
                                    note: "Runs on your Mac. Starts automatically when used.", baseURL: museBaseURL,
                                    models: [AgentModelEntry(id: "glimmer_1_5", name: "Muse Glimmer 1.5", efforts: "low,medium,high,xhigh")])
    }

    private static func discoverOpenAIProbe(id: AgentModelSourceID, baseURL: String, missingNote: String) async -> AgentModelSourceInfo {
        let ids = await probeModelsEndpoint(baseURL)
        let models = ids.map { AgentModelEntry(id: $0, name: $0) }
        return AgentModelSourceInfo(id: id, name: id.displayName, isLocal: true,
                                    state: models.isEmpty ? "missing" : "ready",
                                    statusLabel: models.isEmpty ? "Not on your Mac" : "Ready",
                                    note: models.isEmpty ? missingNote : "Runs on your Mac.",
                                    baseURL: baseURL, models: models)
    }

    private static func discoverCustom(baseURL: String) async -> AgentModelSourceInfo {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return AgentModelSourceInfo(id: .custom, name: AgentModelSourceID.custom.displayName,
                                        isLocal: false, state: "not_set_up", statusLabel: "Not set up",
                                        note: "Enter an OpenAI-compatible /v1 base URL.", baseURL: "", models: [])
        }
        let ids = await probeModelsEndpoint(trimmed, apiKey: AgentKeychain.load(.customKey))
        let models = ids.map { AgentModelEntry(id: $0, name: $0) }
        return AgentModelSourceInfo(id: .custom, name: AgentModelSourceID.custom.displayName,
                                    isLocal: trimmed.contains("127.0.0.1") || trimmed.contains("localhost"),
                                    state: models.isEmpty ? "not_set_up" : "ready",
                                    statusLabel: models.isEmpty ? "Not answering" : "Ready",
                                    note: models.isEmpty ? "Could not reach /models." : "Connected.",
                                    baseURL: trimmed, models: models)
    }

    private static func discoverOpenRouter() async -> AgentModelSourceInfo {
        await FreeVision.refresh()
        let hasKey = AgentKeychain.load(.openRouterKey) != nil
        let free = FreeVision.liveModels.map { AgentModelEntry(id: $0.id, name: $0.name) }
        let defaults = [AgentModelEntry(id: FreeVision.modelID, name: "Fastest Free Vision")] + free + [
            AgentModelEntry(id: "google/gemini-2.5-flash", name: "Gemini 2.5 Flash"),
            AgentModelEntry(id: "google/gemini-2.5-pro", name: "Gemini 2.5 Pro"),
            AgentModelEntry(id: "anthropic/claude-sonnet-4", name: "Claude Sonnet 4"),
            AgentModelEntry(id: "openai/gpt-4.1", name: "GPT-4.1"),
            AgentModelEntry(id: "qwen/qwen2.5-vl-72b-instruct", name: "Qwen 2.5 VL 72B"),
        ]
        return AgentModelSourceInfo(id: .openrouter, name: AgentModelSourceID.openrouter.displayName,
                                    isLocal: false,
                                    state: hasKey ? "ready" : "not_set_up",
                                    statusLabel: hasKey ? "Ready" : "Not set up",
                                    note: hasKey ? "Free models cost nothing but have a daily limit, and their providers may keep what you send, screenshots included. Others use your credits." : "Add an OpenRouter API key below.",
                                    baseURL: AgentModelSourceID.openrouter.defaultBaseURL,
                                    models: defaults)
    }

    private static func discoverAntigravity() async -> AgentModelSourceInfo {
        guard let bin = firstExecutable([
            "\(NSHomeDirectory())/.local/bin/agy",
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy",
        ]) else {
            return AgentModelSourceInfo(id: .antigravity, name: AgentModelSourceID.antigravity.displayName,
                                        isLocal: false, state: "missing", statusLabel: "Not on your Mac",
                                        note: "Antigravity CLI (agy) is not installed.", baseURL: "", models: [])
        }
        let text = await runProcess(bin, ["models"], timeout: 15)
        let models = parseAgyModels(text)
        return AgentModelSourceInfo(id: .antigravity, name: AgentModelSourceID.antigravity.displayName,
                                    isLocal: false,
                                    state: models.isEmpty ? "not_set_up" : "ready",
                                    statusLabel: models.isEmpty ? "Not set up" : "Ready",
                                    note: models.isEmpty ? "Sign in to Antigravity CLI first." : "Uses your Antigravity plan (slower per step).",
                                    baseURL: "", models: models)
    }

    static func parseLitertModels(_ text: String) -> [AgentModelEntry] {
        var out: [AgentModelEntry] = []
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            let parts = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard parts.count >= 2 else { continue }
            let id = parts[0]
            let lower = id.lowercased()
            guard lower.contains("gemma") || lower.contains("qwen") || lower.contains("llama") || lower.contains("phi") || lower.contains("mistral") else {
                continue
            }
            let size = parts.count >= 3 ? "\(parts[1]) \(parts[2])" : parts[1]
            let pretty = id.replacingOccurrences(of: "-it", with: "")
                .split(separator: "-")
                .map { w -> String in
                    let s = String(w)
                    if s.range(of: "^e?\\d+b$", options: [.regularExpression, .caseInsensitive]) != nil { return s.uppercased() }
                    return s.prefix(1).uppercased() + s.dropFirst()
                }
                .joined(separator: " ")
            out.append(AgentModelEntry(id: id, name: pretty, size: size))
        }
        return out
    }

    static func parseAgyModels(_ text: String) -> [AgentModelEntry] {
        var grouped: [String: (name: String, efforts: [String])] = [:]
        var order: [String] = []
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            let comps = line.split(maxSplits: 1, whereSeparator: \.isWhitespace).map(String.init)
            guard comps.count == 2 else { continue }
            let fullID = comps[0]
            guard fullID.hasPrefix("gemini-") || fullID.hasPrefix("claude-") || fullID.hasPrefix("gpt-") else { continue }
            let suffixes = ["low", "medium", "high", "xhigh", "max"]
            var baseID = fullID
            var effort: String?
            for s in suffixes where fullID.hasSuffix("-\(s)") {
                baseID = String(fullID.dropLast(s.count + 1))
                effort = s
                break
            }
            let cleanName = comps[1].replacingOccurrences(of: "\\s*\\((?:x?high|low|medium|max)\\)\\s*$",
                                                          with: "", options: [.regularExpression, .caseInsensitive])
                .trimmingCharacters(in: .whitespaces)
            if grouped[baseID] == nil {
                order.append(baseID)
                grouped[baseID] = (cleanName, effort.map { [$0] } ?? [])
            } else if let effort, !grouped[baseID]!.efforts.contains(effort) {
                grouped[baseID]!.efforts.append(effort)
            }
        }
        return order.map { id in
            let item = grouped[id]!
            return AgentModelEntry(id: id, name: item.name, efforts: item.efforts.joined(separator: ","))
        }
    }

    package static func probeModelsEndpoint(_ baseURL: String, apiKey: String? = nil) async -> [String] {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: trimmed + "/models") else { return [] }
        var req = URLRequest(url: url, timeoutInterval: 2.5)
        if let apiKey, !apiKey.isEmpty {
            req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = json["data"] as? [[String: Any]] else {
            return []
        }
        return list.compactMap { $0["id"] as? String }
    }

    package static func firstExecutable(_ paths: [String]) -> String? {
        paths.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Runs a tool and returns its output; cancelling the task ends the tool, so Stop never leaves
    /// one running for the next request to wait on.
    package static func runProcess(_ path: String, _ args: [String], timeout: TimeInterval) async -> String {
        let proc = Process()
        let started = OSAllocatedUnfairLock(initialState: false)
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    proc.executableURL = URL(fileURLWithPath: path)
                    proc.arguments = args
                    let pipe = Pipe()
                    proc.standardOutput = pipe
                    proc.standardError = FileHandle.nullDevice
                    let timer = DispatchSource.makeTimerSource(queue: .global())
                    timer.schedule(deadline: .now() + timeout)
                    timer.setEventHandler { if proc.isRunning { proc.terminate() } }
                    timer.resume()
                    defer { timer.cancel() }
                    do {
                        try proc.run()
                        started.withLock { $0 = true }
                        if cancelled.withLock({ $0 }) { proc.terminate() }
                        let data = pipe.fileHandleForReading.readDataToEndOfFile()
                        proc.waitUntilExit()
                        continuation.resume(returning: String(data: data, encoding: .utf8) ?? "")
                    } catch {
                        continuation.resume(returning: "")
                    }
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
            if started.withLock({ $0 }), proc.isRunning { proc.terminate() }
        }
    }
}
