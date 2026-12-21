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
            case .imageUnsupported: return "This worker does not accept screen images. Select a vision-capable worker in DuoDeck Host › Assistant."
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
            if !(await ModelCatalog.probeModelsEndpoint(ModelCatalog.museBaseURL)).isEmpty { return }
            let uid = getuid()
            _ = await ModelCatalog.runProcess("/bin/launchctl", ["kickstart", "gui/\(uid)/com.sami.muse-glimmer"], timeout: 10)
            for _ in 0..<30 {
                try? await Task.sleep(for: .milliseconds(500))
                if !(await ModelCatalog.probeModelsEndpoint(ModelCatalog.museBaseURL)).isEmpty { return }
            }
        default:
            return
        }
    }

    package static func complete(
        selection: AgentModelSelection,
        system: String,
        userPrompt: String,
        jpegData: Data?
    ) async throws -> String {
        guard !selection.model.isEmpty else {
            throw ClientError.notConfigured("No AI model selected. Choose one in DuoDeck Host › Assistant.")
        }

        if selection.source == .antigravity {
            return try await callAntigravity(model: selection.model, system: system, prompt: userPrompt, jpegData: jpegData)
        }

        await ensureLocalServer(for: selection.source)

        let rawBase = selection.source == .custom ? selection.customBaseURL : selection.source.defaultBaseURL
        let base = rawBase.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: base + "/chat/completions") else {
            throw ClientError.notConfigured("Invalid model API base URL.")
        }

        let apiKey: String?
        switch selection.source {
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

        var userContent: Any = userPrompt
        if let jpegData {
            let b64 = jpegData.base64EncodedString()
            userContent = [
                ["type": "text", "text": userPrompt],
                ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\(b64)"]],
            ]
        }

        let payload: [String: Any] = [
            "model": selection.model,
            "temperature": 0.1,
            "max_tokens": 600,
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": userContent],
            ],
        ]

        var req = URLRequest(url: url, timeoutInterval: 90)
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

        let (data, resp) = try await URLSession.shared.data(for: req)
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
              let content = message["content"] as? String else {
            throw ClientError.emptyResponse
        }
        return content
    }

    /// Try the selected worker first. The same model ID can point at a text-only or vision
    /// checkpoint, so the image capability comes from the worker's actual response.
    package static func completeVision(
        selection: AgentModelSelection,
        prompt: String,
        jpegData: Data,
        system: (AgentModelSelection) -> String
    ) async throws -> (text: String, selection: AgentModelSelection) {
        do {
            let text = try await complete(selection: selection, system: system(selection),
                                          userPrompt: prompt, jpegData: jpegData)
            return (text, selection)
        } catch ClientError.imageUnsupported {
            let models = await ModelCatalog.probeModelsEndpoint(ModelCatalog.gemmaBaseURL)
                .filter { $0.lowercased().contains("gemma-4") && $0 != selection.model }
            guard let model = models.first(where: { $0.lowercased().contains("e2b") }) ?? models.first else {
                throw ClientError.imageUnsupported
            }
            try Task.checkCancellation()
            let fallback = AgentModelSelection(source: .gemmaLocal, model: model)
            let text = try await complete(selection: fallback, system: system(fallback),
                                          userPrompt: prompt, jpegData: jpegData)
            return (text, fallback)
        }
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

        let output = await ModelCatalog.runProcess(bin, ["--print", combined, "--dangerously-skip-permissions"], timeout: 120)
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ClientError.emptyResponse }
        return trimmed
    }

    /// True for model families that natively emit 0–1000 normalized coordinates (as handled in Midscene).
    package static func usesNormalized1000Coords(_ selection: AgentModelSelection) -> Bool {
        let lower = selection.model.lowercased()
        return lower.contains("gemini") || lower.contains("qwen") || lower.contains("ui-tars") || lower.contains("gemma")
    }
}
