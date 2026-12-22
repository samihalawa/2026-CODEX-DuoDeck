import Foundation

/// Single entry point owned by DuoDeck Host for MCP remote control, AI model selection,
/// live agent execution, and activity logging.
@MainActor
package final class AgentManager: ObservableObject {
    package static let shared = AgentManager()

    package struct ConversationEntry: Identifiable {
        package let id = UUID()
        package let fromUser: Bool
        package let text: String
    }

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
    private var oauthToken: String = ""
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

    @Published package private(set) var conversation: [ConversationEntry] = []
    private var remoteConversations: [ObjectIdentifier: [ConversationEntry]] = [:]
    private var activeConversation: Task<Void, Never>?
    private var activeRunID: String?
    private var activeSession: ObjectIdentifier?

    package let surface = ControlSurface()
    package let runner: AgentRunner
    package let mcpServer: MCPServer
    private let relayLink: RelayLink

    /// Forwarded to connected paired iOS devices (P4).
    package var onDeviceEvent: ((AgentStepEvent, ObjectIdentifier) -> Void)?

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

        let server = MCPServer(
            surface: surface,
            runner: runner,
            getSelection: { await AgentManager.shared.selection },
            onLog: { source, tool, summary, ok in
                Task { @MainActor in AgentManager.shared.appendLog(source: source, tool: tool, summary: summary, ok: ok) }
            },
            onAgentEvent: { _ in }
        )
        self.mcpServer = server
        let hostID = Host.current().localizedName ?? "mac"
        self.relayLink = RelayLink(server: server, hostID: hostID)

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

    package var isMacConversationRunning: Bool { runningPrompt && activeSession == nil }

    package func sendMessage(runID: String = UUID().uuidString, text: String, session: ObjectIdentifier? = nil) {
        submit(runID: runID, text: text, session: session, mode: .automatic)
    }

    private enum ConversationMode { case automatic, control, chat }

    package func runPrompt(runID: String = UUID().uuidString, text: String, session: ObjectIdentifier? = nil) {
        submit(runID: runID, text: text, session: session, mode: .control)
    }

    package func runChat(runID: String = UUID().uuidString, text: String, session: ObjectIdentifier? = nil) {
        submit(runID: runID, text: text, session: session, mode: .chat)
    }

    private func submit(runID: String, text: String, session: ObjectIdentifier?, mode: ConversationMode) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard !runningPrompt else {
            if let session {
                onDeviceEvent?(AgentStepEvent(runID: runID, kind: "error", text: "Assistant is already working."), session)
            }
            return
        }
        var history = session.map { remoteConversations[$0] ?? [] } ?? conversation
        let context = history.suffix(8).map { entry in
            "\(entry.fromUser ? "User" : "Assistant"): \(entry.text.prefix(1000))"
        }.joined(separator: "\n")
        history.append(ConversationEntry(fromUser: true, text: text))
        store(history, session: session)
        runningPrompt = true
        activeRunID = runID
        activeSession = session
        let selected = selection
        let previous = activeConversation
        appendLog(source: "app", tool: "assistant", summary: "Started", ok: true)
        activeConversation = Task { [weak self] in
            await previous?.value
            guard let self, activeRunID == runID, !Task.isCancelled else { return }
            let request = context.isEmpty ? text : "Conversation context (reference only):\n\(context)\n\nCurrent request: \(text)"
            do {
                if mode != .control {
                    let instructions = mode == .automatic ? Self.conversationInstructions :
                        "Answer conversationally with text. Do not claim to see or control the Mac."
                    let reply = try await ModelClient.complete(selection: selected, system: instructions,
                                                               userPrompt: request, jpegData: nil,
                                                               quickResponse: mode == .automatic)
                    guard activeRunID == runID, !Task.isCancelled else { return }
                    if mode == .chat || !Self.requestsDesktop(reply) {
                        finish(runID, history: history, session: session, answer: reply, ok: true)
                        return
                    }
                }
                guard mcpServer.acquireDesktop() else {
                    finish(runID, history: history, session: session, answer: "Another automation is using the Mac.", ok: false)
                    return
                }
                defer { mcpServer.releaseDesktop() }
                if let session {
                    onDeviceEvent?(AgentStepEvent(runID: runID, kind: "control", text: "Working on your Mac…"), session)
                }
                let result = await runner.act(runID: runID, instruction: request, selection: selected) { [weak self] event in
                    guard event.kind != "done", event.kind != "error", let session else { return }
                    Task { @MainActor in
                        guard self?.activeRunID == runID else { return }
                        self?.onDeviceEvent?(event, session)
                    }
                }
                finish(runID, history: history, session: session, answer: result.summary, ok: result.succeeded)
            } catch {
                finish(runID, history: history, session: session, answer: error.localizedDescription, ok: false)
            }
        }
    }

    private static let conversationInstructions = """
    You are DuoDeck Assistant. Answer normal questions conversationally in the user's language.
    If the current request explicitly asks you to look at the connected Mac's screen, interact with its
    apps, or continue an explicitly requested desktop task, reply with only <use_mac/>. This starts
    screen control. Return ordinary text for advice, tutorials, hypothetical tasks, and requests to
    explain how to do something. Never use desktop control based solely on earlier messages or claim
    an action succeeded unless a prior result in this conversation confirms it.
    """

    nonisolated package static func requestsDesktop(_ reply: String) -> Bool {
        reply.trimmingCharacters(in: .whitespacesAndNewlines) == "<use_mac/>"
    }

    package func newChat(session: ObjectIdentifier? = nil) {
        if let runID = activeRunID, activeSession == session {
            activeConversation?.cancel()
            runner.stopActive(runID: runID)
            activeRunID = nil
            activeSession = nil
            runningPrompt = false
        }
        if let session { remoteConversations.removeValue(forKey: session) }
        else { conversation.removeAll() }
    }

    package func stopMacConversation() {
        guard isMacConversationRunning else { return }
        stopActiveRun()
    }

    private func store(_ history: [ConversationEntry], session: ObjectIdentifier?) {
        let recent = Array(history.suffix(80))
        if let session { remoteConversations[session] = recent }
        else { conversation = recent }
    }

    private func finish(_ runID: String, history: [ConversationEntry], session: ObjectIdentifier?, answer: String, ok: Bool) {
        guard activeRunID == runID else { return }
        activeConversation = nil
        activeRunID = nil
        activeSession = nil
        runningPrompt = false
        store(history + [ConversationEntry(fromUser: false, text: answer)], session: session)
        appendLog(source: "app", tool: "done", summary: ok ? "Completed" : "Ended with an error", ok: ok)
        if let session {
            onDeviceEvent?(AgentStepEvent(runID: runID, kind: ok ? "done" : "error", text: answer), session)
        }
    }

    package func stopActiveRun() {
        guard let id = activeRunID else { return }
        let session = activeSession
        let history = session.map { remoteConversations[$0] ?? [] } ?? conversation
        let cancelled = activeConversation
        cancelled?.cancel()
        runner.stopActive(runID: id)
        finish(id, history: history, session: session, answer: "Stopped.", ok: false)
        activeConversation = cancelled
    }

    package func isRunning(for session: ObjectIdentifier) -> Bool {
        runningPrompt && activeSession == session
    }

    package func stopDeviceRun(_ session: ObjectIdentifier) {
        guard activeSession == session else { return }
        stopActiveRun()
    }

    package func sessionEnded(_ session: ObjectIdentifier) {
        newChat(session: session)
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

    package func setOAuthToken(_ token: String?) {
        let normalized = (token ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalized != oauthToken else { return }
        oauthToken = normalized
        applyRelay()
    }

    private func applyRelay() {
        guard mcpEnabled, !mcpToken.isEmpty, let url = URL(string: relayURLString) else {
            relayLink.configure(enabled: false, relayURL: URL(string: Self.defaultRelayURL)!, token: "", oauthToken: "")
            return
        }
        relayLink.configure(enabled: true, relayURL: url, token: mcpToken, oauthToken: oauthToken)
    }

    private func appendLog(source: String, tool: String, summary: String, ok: Bool) {
        activity.insert(ActivityEntry(at: Date(), source: source, tool: tool, summary: summary, ok: ok), at: 0)
        if activity.count > 100 { activity.removeLast(activity.count - 100) }
    }
}
