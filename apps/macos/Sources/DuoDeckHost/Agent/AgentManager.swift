import Foundation

/// Single entry point owned by DuoDeck Host for MCP remote control, AI model selection,
/// live agent execution, and activity logging.
@MainActor
package final class AgentManager: ObservableObject {
    package static let shared = AgentManager()

    package struct ActivityEntry: Identifiable, Equatable, Sendable {
        package let id = UUID()
        package let at: Date
        package let source: String // "mcp" | "app"
        package let tool: String
        package let summary: String
        package let ok: Bool
    }

    private enum Defaults {
        static let mcpEnabled = "agent.mcpEnabled"
        static let allowAtLockScreen = "agent.allowAtLockScreen"
        static let selection = "agent.modelSelection"
        static let relayURL = "agent.relayURL"
    }

    package static let defaultRelayURL = "wss://duodeck.megawebs.com/relay/host"
    package static let defaultPublicOrigin = "https://duodeck.megawebs.com"

    @Published package var mcpEnabled: Bool {
        didSet {
            UserDefaults.standard.set(mcpEnabled, forKey: Defaults.mcpEnabled)
            if mcpEnabled && mcpToken.isEmpty {
                mcpToken = AgentKeychain.generateToken()
                AgentKeychain.save(mcpToken, for: .mcpToken)
            }
            applyRelay()
        }
    }
    @Published package var allowAtLockScreen: Bool {
        didSet {
            UserDefaults.standard.set(allowAtLockScreen, forKey: Defaults.allowAtLockScreen)
            let allowed = allowAtLockScreen
            surface.allowAtLockScreen = { allowed }
        }
    }
    @Published package private(set) var mcpToken: String = ""
    @Published package var relayStatus: RelayLink.Status = .disabled
    @Published package var sources: [AgentModelSourceInfo] = []
    @Published package var selection: AgentModelSelection {
        didSet {
            if let data = try? JSONEncoder().encode(selection) {
                UserDefaults.standard.set(data, forKey: Defaults.selection)
            }
        }
    }
    @Published package var openRouterKeyDraft: String = ""
    @Published package var customKeyDraft: String = ""
    @Published package var refreshingModels = false
    @Published package var testResult: String?
    @Published package var runningPrompt = false
    @Published package private(set) var activity: [ActivityEntry] = []

    package let surface = ControlSurface()
    package let runner: AgentRunner
    package let mcpServer: MCPServer
    private let relayLink: RelayLink

    /// Forwarded to connected paired iOS devices (P4).
    package var onEventBroadcast: ((AgentStepEvent) -> Void)?

    private init() {
        let defaults = UserDefaults.standard
        let savedEnabled = defaults.bool(forKey: Defaults.mcpEnabled) // false by default!
        let savedLock = defaults.object(forKey: Defaults.allowAtLockScreen) as? Bool ?? true
        self.mcpEnabled = savedEnabled
        self.allowAtLockScreen = savedLock
        if let data = defaults.data(forKey: Defaults.selection),
           let decoded = try? JSONDecoder().decode(AgentModelSelection.self, from: data) {
            self.selection = decoded
        } else {
            self.selection = AgentModelSelection(source: .openrouter, model: "google/gemini-2.5-flash")
        }
        var loadedToken = AgentKeychain.load(.mcpToken) ?? ""
        if savedEnabled && loadedToken.isEmpty {
            loadedToken = AgentKeychain.generateToken()
            AgentKeychain.save(loadedToken, for: .mcpToken)
        }
        self.mcpToken = loadedToken
        self.openRouterKeyDraft = AgentKeychain.load(.openRouterKey) ?? ""
        self.customKeyDraft = AgentKeychain.load(.customKey) ?? ""

        let runner = AgentRunner(surface: surface)
        self.runner = runner

        var managerRef: AgentManager?
        let server = MCPServer(
            surface: surface,
            runner: runner,
            getSelection: { MainActor.assumeIsolated { managerRef?.selection ?? AgentModelSelection() } },
            onLog: { source, tool, summary, ok in
                Task { @MainActor in managerRef?.appendLog(source: source, tool: tool, summary: summary, ok: ok) }
            },
            onAgentEvent: { event in
                Task { @MainActor in managerRef?.onEventBroadcast?(event) }
            }
        )
        self.mcpServer = server
        let hostID = Host.current().localizedName ?? "mac"
        self.relayLink = RelayLink(server: server, hostID: hostID)
        managerRef = self

        surface.allowAtLockScreen = { savedLock }
        relayLink.onStatusChange = { [weak self] status in
            Task { @MainActor in self?.relayStatus = status }
        }
        applyRelay()
        Task { await refreshModels() }
    }

    package var relayURLString: String {
        if let env = ProcessInfo.processInfo.environment["DUODECK_RELAY_URL"], !env.isEmpty { return env }
        if let stored = UserDefaults.standard.string(forKey: Defaults.relayURL), !stored.isEmpty { return stored }
        return Self.defaultRelayURL
    }

    package var publicOrigin: String {
        guard let url = URL(string: relayURLString), let host = url.host else { return Self.defaultPublicOrigin }
        let scheme = (url.scheme == "ws") ? "http" : "https"
        let portPart = url.port.map { ":\($0)" } ?? ""
        return "\(scheme)://\(host)\(portPart)"
    }

    package var mcpURL: String {
        guard !mcpToken.isEmpty else { return "" }
        return "\(publicOrigin)/mcp/\(mcpToken)"
    }

    package func rotateToken() {
        let next = AgentKeychain.generateToken()
        AgentKeychain.save(next, for: .mcpToken)
        mcpToken = next
        applyRelay()
    }

    package func revokeToken() {
        mcpEnabled = false
        mcpToken = ""
        AgentKeychain.delete(.mcpToken)
        applyRelay()
    }

    package func saveOpenRouterKey() {
        let trimmed = openRouterKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            AgentKeychain.delete(.openRouterKey)
        } else {
            AgentKeychain.save(trimmed, for: .openRouterKey)
        }
        Task { await refreshModels() }
    }

    package func saveCustomKey() {
        let trimmed = customKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            AgentKeychain.delete(.customKey)
        } else {
            AgentKeychain.save(trimmed, for: .customKey)
        }
        Task { await refreshModels() }
    }

    package func refreshModels() async {
        refreshingModels = true
        defer { refreshingModels = false }
        let list = await ModelCatalog.discover(customBaseURL: selection.customBaseURL)
        sources = list
        // If current selection is not ready or missing, pick the first ready local model (or OpenRouter).
        let currentReady = list.first(where: { $0.id == selection.source })?.state == "ready"
        if !currentReady, let fallback = ModelCatalog.chooseDefault(from: list) {
            selection = fallback
        }
    }

    package func testSelectedModel() async {
        testResult = "Testing…"
        do {
            let reply = try await ModelClient.complete(
                selection: selection,
                system: "Reply with the single word OK.",
                userPrompt: "Health check.",
                jpegData: nil
            )
            testResult = "OK: \(reply.prefix(80))"
        } catch {
            testResult = "Error: \(error.localizedDescription)"
        }
    }

    package func runPrompt(runID: String = UUID().uuidString, text: String) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        runningPrompt = true
        appendLog(source: "app", tool: "act", summary: String(text.prefix(60)), ok: true)
        let sel = selection
        Task { [weak self] in
            guard let self else { return }
            let result = await self.runner.act(runID: runID, instruction: text, selection: sel) { [weak self] ev in
                Task { @MainActor in self?.onEventBroadcast?(ev) }
            }
            self.runningPrompt = false
            self.appendLog(source: "app", tool: "done", summary: String(result.summary.prefix(60)), ok: result.succeeded)
        }
    }

    package func stopActiveRun() {
        runner.stopActive()
        runningPrompt = false
    }

    package func clearActivity() {
        activity.removeAll()
    }

    package func configSnippet(for target: String) -> String {
        let url = mcpURL
        switch target {
        case "claude-cli":
            return "claude mcp add --transport http duodeck \(url)"
        case "claude-json":
            return """
            {
              "mcpServers": {
                "duodeck": {
                  "type": "http",
                  "url": "\(url)"
                }
              }
            }
            """
        case "cursor":
            return """
            {
              "mcpServers": {
                "duodeck": {
                  "url": "\(url)"
                }
              }
            }
            """
        case "codex":
            return """
            [mcp_servers.duodeck]
            url = "\(url)"
            """
        default:
            return url
        }
    }

    private func applyRelay() {
        guard mcpEnabled, !mcpToken.isEmpty, let url = URL(string: relayURLString) else {
            relayLink.configure(enabled: false, relayURL: URL(string: Self.defaultRelayURL)!, token: "")
            return
        }
        relayLink.configure(enabled: true, relayURL: url, token: mcpToken)
    }

    private func appendLog(source: String, tool: String, summary: String, ok: Bool) {
        activity.insert(ActivityEntry(at: Date(), source: source, tool: tool, summary: summary, ok: ok), at: 0)
        if activity.count > 100 { activity.removeLast(activity.count - 100) }
    }
}
