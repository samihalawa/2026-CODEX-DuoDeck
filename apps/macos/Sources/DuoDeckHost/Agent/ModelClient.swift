import Foundation

/// Calls OpenAI-compatible vision endpoints (local Gemma/Muse/Ollama/LM Studio/custom, OpenRouter)
/// or Antigravity CLI (`agy --print`) with a screenshot.
package enum ModelClient {
    package enum ClientError: LocalizedError {
        case notConfigured(String)
        case requestFailed(String)
        case imageUnsupported
        case emptyResponse

        package var errorDescription: String? {
            switch self {
            case .notConfigured(let msg): return msg
            case .requestFailed(let msg): return msg
            case .imageUnsupported: return "The selected worker rejected the screenshot. Enable vision for this worker in DuoDeck Host › Assistant."
            case .emptyResponse: return "The model returned an empty response."
            }
        }
    }

    /// Starts on-demand local servers (Gemma via litert-lm, Muse via LaunchAgent) if not already listening.
    package static func ensureLocalServer(for source: AgentModelSourceID) async {
        switch source {
        case .gemmaLocal:
            if !(await ModelCatalog.probeModelsEndpoint(ModelCatalog.gemmaBaseURL)).isEmpty { return }
            guard let bin = ModelCatalog.firstExecutable([
                "\(NSHomeDirectory())/.local/bin/litert-lm",
                "/opt/homebrew/bin/litert-lm",
                "/usr/local/bin/litert-lm",
            ]) else { return }
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: bin)
            proc.arguments = ["serve", "--host", "127.0.0.1", "--port", "9379"]
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            try? proc.run()
            for _ in 0..<24 {
                try? await Task.sleep(for: .milliseconds(500))
                if !(await ModelCatalog.probeModelsEndpoint(ModelCatalog.gemmaBaseURL)).isEmpty { return }
            }
        case .museLocal:
            _ = await MuseStartup.shared.ready()
        default:
            return
        }
    }

    private actor MuseStartup {
        static let shared = MuseStartup()
        private var inFlight: Task<Bool, Never>?

        func ready() async -> Bool {
            if let inFlight { return await inFlight.value }
            let task = Task {
                if !(await ModelCatalog.probeModelsEndpoint(ModelCatalog.museBaseURL)).isEmpty { return true }
                let domain = "gui/\(getuid())"
                let service = domain + "/com.sami.muse-glimmer"
                let plist = ModelCatalog.musePlistPath
                if FileManager.default.fileExists(atPath: plist) {
                    let registered = await ModelCatalog.runProcess("/bin/launchctl", ["print", service], timeout: 4)
                    if registered.isEmpty {
                        // A present plist does not imply the job is registered in this login session.
                        _ = await ModelCatalog.runProcess("/bin/launchctl", ["bootstrap", domain, plist], timeout: 6)
                    }
                    _ = await ModelCatalog.runProcess("/bin/launchctl", ["kickstart", service], timeout: 6)
                }
                let deadline = ContinuousClock.now.advanced(by: .seconds(45))
                while ContinuousClock.now < deadline {
                    if !(await ModelCatalog.probeModelsEndpoint(ModelCatalog.museBaseURL)).isEmpty { return true }
                    try? await Task.sleep(for: .milliseconds(700))
                }
                return false
            }
            inFlight = task
            defer { inFlight = nil }
            return await task.value
        }
    }

    package static func complete(
        selection: AgentModelSelection,
        system: String,
        userPrompt: String,
        jpegData: Data?,
        quickResponse: Bool = false
    ) async throws -> String {
        guard !selection.model.isEmpty else {
            throw ClientError.notConfigured("No AI model selected. Choose one in DuoDeck Host › Assistant.")
        }

        if selection.source == .antigravity {
            return try await callAntigravity(model: selection.model, system: system, prompt: userPrompt, jpegData: jpegData)
        }

        if usesFreePool(selection) {
            let local = AgentModelSelection(source: .museLocal, model: "glimmer_1_5")
            let hasLocal = FileManager.default.fileExists(atPath: ModelCatalog.musePlistPath)
            if !(hasLocal && FreeVision.isResting()) {
                do {
                    return try await request(selection: selection, system: system, userPrompt: userPrompt,
                                             jpegData: jpegData, quickResponse: quickResponse)
                } catch {
                    try Task.checkCancellation()
                    FreeVision.rest()
                    guard hasLocal else {
                        if case ClientError.notConfigured = error { throw error }
                        throw ClientError.requestFailed("OpenRouter’s free vision models are busy or out of free requests. Try again in a minute, or choose another model in DuoDeck Host › Model & MCP.")
                    }
                }
            }
            return try await request(selection: local, system: system, userPrompt: userPrompt,
                                     jpegData: jpegData, quickResponse: quickResponse)
        }
        return try await request(selection: selection, system: system, userPrompt: userPrompt,
                                 jpegData: jpegData, quickResponse: quickResponse)
    }

    package static func usesFreePool(_ selection: AgentModelSelection) -> Bool {
        selection.source == .openrouter && selection.model == FreeVision.modelID
    }

    private static func request(
        selection: AgentModelSelection,
        system: String,
        userPrompt: String,
        jpegData: Data?,
        quickResponse: Bool
    ) async throws -> String {

        if selection.source == .museLocal {
            guard await MuseStartup.shared.ready() else {
                throw ClientError.requestFailed("Muse Glimmer did not become ready on this Mac. Check its local service in Model & MCP.")
            }
        } else {
            await ensureLocalServer(for: selection.source)
        }

        let rawBase = selection.source == .custom ? selection.customBaseURL : selection.source.defaultBaseURL
        let base = rawBase.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: base + "/chat/completions") else {
            throw ClientError.notConfigured("Invalid model API base URL.")
        }

        let apiKey: String?
        switch selection.source {
        case .megawebsAI:
            apiKey = AgentKeychain.load(.customKey) ?? AgentKeychain.load(.openRouterKey)
        case .openrouter:
            apiKey = AgentKeychain.load(.openRouterKey)
            guard let apiKey, !apiKey.isEmpty else {
                throw ClientError.notConfigured("Add your OpenRouter API key in DuoDeck Host › Assistant.")
            }
        case .custom:
            apiKey = AgentKeychain.load(.customKey)
        default:
            apiKey = nil
        }

        try Task.checkCancellation()
        var userContent: Any = userPrompt
        if let jpegData {
            let b64 = jpegData.base64EncodedString()
            userContent = [
                ["type": "text", "text": userPrompt],
                ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\(b64)"]],
            ]
        }

        var payload: [String: Any] = [
            "model": selection.model,
            "temperature": 0.1,
            "max_tokens": 600,
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": userContent],
            ],
        ]
        if quickResponse, selection.source == .museLocal, selection.model == "glimmer_1_5" {
            payload["reasoning_effort"] = "low"
            if jpegData != nil { payload["max_tokens"] = 1024 }
        }

        if usesFreePool(selection) {
            payload["model"] = nil
            payload["models"] = FreeVision.requestModels
            payload["reasoning"] = ["enabled": false]
        }

        var req = URLRequest(url: url, timeoutInterval: usesFreePool(selection) ? FreeVision.requestTimeout : 90)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let apiKey, !apiKey.isEmpty {
            req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        if selection.source == .openrouter {
            req.setValue("https://duodeck.megawebs.com", forHTTPHeaderField: "HTTP-Referer")
            req.setValue("DuoDeck Host", forHTTPHeaderField: "X-Title")
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, resp): (Data, URLResponse)
        do {
            (data, resp) = try await URLSession.shared.data(for: req)
        } catch let error as URLError where selection.source == .museLocal &&
            (error.code == .cannotConnectToHost || error.code == .notConnectedToInternet) {
            // These failures occur before a request was accepted by the local model.
            guard await MuseStartup.shared.ready() else {
                throw ClientError.requestFailed("Muse Glimmer disconnected on this Mac and could not restart.")
            }
            try Task.checkCancellation()
            (data, resp) = try await URLSession.shared.data(for: req)
        }
        guard let http = resp as? HTTPURLResponse else {
            throw ClientError.requestFailed("No HTTP response from model server.")
        }
        guard (200...299).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8)?.lowercased() ?? ""
            if jpegData != nil && (body.contains("support image") || body.contains("image input")) {
                throw ClientError.imageUnsupported
            }
            throw ClientError.requestFailed("The model server returned HTTP \(http.statusCode). Check the model and connection in DuoDeck Host › Assistant.")
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let content = message["content"] as? String,
              !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ClientError.emptyResponse
        }
        return content
    }

    private static func callAntigravity(model: String, system: String, prompt: String, jpegData: Data?) async throws -> String {
        guard let bin = ModelCatalog.firstExecutable([
            "\(NSHomeDirectory())/.local/bin/agy",
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy",
        ]) else {
            throw ClientError.notConfigured("Antigravity CLI (agy) is not installed on this Mac.")
        }

        var tempURL: URL?
        defer { if let tempURL { try? FileManager.default.removeItem(at: tempURL) } }

        var combined = system + "\n\n" + prompt
        if let jpegData {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("duodeck-agy-\(UUID().uuidString).jpg")
            try jpegData.write(to: url)
            tempURL = url
            combined += "\n\nInspect the screenshot file at: \(url.path)"
        }

        let output = await ModelCatalog.runProcess(bin, ["--print", combined, "--model", model, "--effort", "low",
                                                         "--disable-slash-commands", "--dangerously-skip-permissions"], timeout: 120)
        try Task.checkCancellation()
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ClientError.emptyResponse }
        return trimmed
    }

    /// True for model families that natively emit 0–1000 normalized coordinates (as handled in Midscene).
    package static func usesNormalized1000Coords(_ selection: AgentModelSelection) -> Bool {
        // The free models and the local model that stands in for them share one prompt.
        if usesFreePool(selection) { return true }
        let lower = selection.model.lowercased()
        return lower.contains("gemini") || lower.contains("qwen") || lower.contains("ui-tars") || lower.contains("gemma")
    }
}
