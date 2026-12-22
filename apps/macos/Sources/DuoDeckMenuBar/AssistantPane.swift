import AppKit
import DuoDeckHostCore
import SwiftUI

extension Notification.Name {
    /// New Chat (⌘N), the status menu's chat item: the Chat tab's composer takes the keyboard.
    static let duoDeckFocusChatComposer = Notification.Name("DuoDeckFocusChatComposer")
}

/// The main workspace's primary view: the full native DuoDeck Agent Chat, shared live with
/// paired iPhones and iPads (AgentManager.conversation). Shows real-time agent steps/tools,
/// quick prompts, rich Markdown turns, inline model switching, and a multi-line composer.
/// Full MCP, API keys, and the 100-entry tool log live in Model & MCP (.assistant).
struct ChatPane: View {
    let model: AppModel
    @ObservedObject private var agent = AgentManager.shared
    @State private var draft = ""
    @FocusState private var composerFocused: Bool

    private static let workingID = "working"

    private static let quickPrompts: [(title: String, prompt: String, symbol: String)] = [
        ("What's on my screen?", "What's on my screen?", "macwindow"),
        ("List open windows", "List my open windows and active app.", "rectangle.stack"),
        ("Summarize this view", "Summarize what I'm looking at on my Mac.", "text.alignleft"),
    ]

    private var sourceInfo: AgentModelSourceInfo? {
        agent.sources.first(where: { $0.id == agent.selection.source })
    }

    private var readySources: [AgentModelSourceInfo] {
        agent.sources.filter { $0.state == "ready" }
    }

    private var trimmedDraft: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(spacing: 0) {
            chatHeader
            Divider()
            transcript
            Divider()
            composer
        }
        .background(Color(nsColor: .textBackgroundColor))
        .onAppear {
            composerFocused = true
            if agent.sources.isEmpty { Task { await agent.refreshModels() } }
        }
        .onReceive(NotificationCenter.default.publisher(for: .duoDeckFocusChatComposer)) { _ in
            composerFocused = true
        }
    }

    // MARK: Header

    private var chatHeader: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("DuoDeck Assistant")
                    .font(.headline)
                HStack(spacing: 6) {
                    Circle()
                        .fill(relayColor)
                        .frame(width: 6, height: 6)
                    Text(headerSubtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            Spacer(minLength: 8)
            Button {
                startNewChat()
            } label: {
                Label("New Chat", systemImage: "square.and.pencil")
            }
            .controlSize(.small)
            .help("New Chat (⌘N)")
            .disabled(agent.conversation.isEmpty && !agent.isMacConversationRunning)

            Button {
                model.showSettings?(.assistant)
            } label: {
                Label("Model & MCP", systemImage: "cpu")
            }
            .controlSize(.small)
            .help("Open Model & MCP configuration")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.bar)
    }

    private var relayColor: Color {
        switch agent.relayStatus {
        case .connected: return .green
        case .connecting: return .orange
        case .offline: return .red
        case .disabled: return .secondary
        }
    }

    private var headerSubtitle: String {
        let deviceText: String
        if let first = model.presentation.devices.first {
            deviceText = model.presentation.devices.count == 1
                ? "Shared with \(first.title)"
                : "Shared with \(model.presentation.devices.count) devices"
        } else {
            deviceText = "Shared with paired iPhone & iPad"
        }
        if agent.mcpEnabled {
            return "\(deviceText) · MCP \(agent.relayStatus.label)"
        }
        return deviceText
    }

    // MARK: Transcript

    @ViewBuilder private var transcript: some View {
        if agent.conversation.isEmpty && !agent.runningPrompt {
            VStack(spacing: 18) {
                Spacer(minLength: 20)
                Image(systemName: "bubble.left.and.text.bubble.right.fill")
                    .font(.system(size: 38))
                    .foregroundStyle(Color.accentColor.opacity(0.85))
                VStack(spacing: 6) {
                    Text("Ask DuoDeck")
                        .font(.title2.weight(.semibold))
                    Text("Ask a question, inspect what’s on screen, or tell DuoDeck what to do on this Mac.\nThis conversation stays live in sync with your paired iPhone and iPad.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 460)
                }

                if let info = sourceInfo, info.state != "ready" {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(info.note)
                            .font(.caption)
                            .lineLimit(2)
                        Button("Configure…") { model.showSettings?(.assistant) }
                            .buttonStyle(.link)
                            .font(.caption)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.orange.opacity(0.25)))
                }

                HStack(spacing: 8) {
                    ForEach(Self.quickPrompts, id: \.title) { item in
                        Button {
                            send(item.prompt)
                        } label: {
                            Label(item.title, systemImage: item.symbol)
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(agent.runningPrompt)
                    }
                }
                Spacer(minLength: 20)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        ForEach(agent.conversation) { turn in
                            ChatTurnRow(turn: turn).id(turn.id)
                        }
                        if agent.runningPrompt {
                            LiveActivityCard(
                                isMacRun: agent.isMacConversationRunning,
                                events: agent.liveEvents,
                                onStop: { agent.stopMacConversation() }
                            )
                            .id(Self.workingID)
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 20)
                    .frame(maxWidth: 820, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
                .defaultScrollAnchor(.bottom)
                .onChange(of: agent.conversation.last?.id) { _, id in
                    if let id { withAnimation { proxy.scrollTo(id, anchor: .bottom) } }
                }
                .onChange(of: agent.runningPrompt) { _, running in
                    if running { withAnimation { proxy.scrollTo(Self.workingID, anchor: .bottom) } }
                }
                .onChange(of: agent.liveEvents.count) { _, _ in
                    if agent.runningPrompt {
                        withAnimation { proxy.scrollTo(Self.workingID, anchor: .bottom) }
                    }
                }
            }
        }
    }

    // MARK: Composer

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 8) {
                TextField("Message", text: $draft, prompt: Text("Ask a question or tell DuoDeck what to do on this Mac…"), axis: .vertical)
                    .labelsHidden()
                    .lineLimit(1...8)
                    .textFieldStyle(.plain)
                    .font(.body)
                    .focused($composerFocused)
                    .onSubmit { sendDraft() }

                HStack(spacing: 8) {
                    modelPickerMenu
                    if let info = sourceInfo, info.state != "ready" {
                        Label(info.statusLabel, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    if agent.isMacConversationRunning {
                        Button {
                            agent.stopMacConversation()
                        } label: {
                            Label("Stop", systemImage: "stop.fill")
                        }
                        .controlSize(.small)
                        .tint(.red)
                        .keyboardShortcut(".", modifiers: .command)
                    } else {
                        Button(action: sendDraft) {
                            Label("Send", systemImage: "arrow.up")
                        }
                        .controlSize(.small)
                        .buttonStyle(.borderedProminent)
                        .disabled(agent.runningPrompt || trimmedDraft.isEmpty)
                        .help(agent.runningPrompt ? "Assistant is working from another device." : "Send (Return)")
                    }
                }
            }
            .padding(12)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(composerFocused ? Color.accentColor.opacity(0.6) : Color.primary.opacity(0.12), lineWidth: 1)
            )
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .frame(maxWidth: 860)
        .frame(maxWidth: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var modelPickerMenu: some View {
        Menu {
            if !readySources.isEmpty {
                ForEach(readySources) { src in
                    if !src.models.isEmpty {
                        Section(src.name) {
                            ForEach(src.models) { m in
                                Button {
                                    agent.selection.source = src.id
                                    agent.selection.model = m.id
                                } label: {
                                    let label = m.size.map { "\(m.name) (\($0))" } ?? m.name
                                    if agent.selection.source == src.id && agent.selection.model == m.id {
                                        Label(label, systemImage: "checkmark")
                                    } else {
                                        Text(label)
                                    }
                                }
                            }
                        }
                    }
                }
                Divider()
            }
            Button("Refresh Models") {
                Task { await agent.refreshModels() }
            }
            Button("Configure Model & MCP…") {
                model.showSettings?(.assistant)
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "cpu")
                    .font(.caption2)
                Text(modelLine)
                    .font(.caption)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .foregroundStyle(.secondary)
        }
        .menuStyle(.borderlessButton)
        .fixedSize(horizontal: true, vertical: false)
    }

    private var modelLine: String {
        let name = sourceInfo?.models.first(where: { $0.id == agent.selection.model })?.name ?? agent.selection.model
        return name.isEmpty ? agent.selection.source.displayName : "\(agent.selection.source.displayName) · \(name)"
    }

    private func sendDraft() {
        let text = trimmedDraft
        guard !text.isEmpty, !agent.runningPrompt else { return }
        draft = ""
        agent.sendMessage(text: text)
    }

    private func send(_ prompt: String) {
        guard !agent.runningPrompt else { return }
        draft = ""
        agent.sendMessage(text: prompt)
        composerFocused = true
    }

    private func startNewChat() {
        draft = ""
        agent.newChat()
        composerFocused = true
    }
}

/// Live progress card shown in the transcript while the Assistant is thinking or controlling the Mac.
private struct LiveActivityCard: View {
    let isMacRun: Bool
    let events: [AgentStepEvent]
    let onStop: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text(isMacRun ? "Working on your Mac…" : "Working from another device…")
                    .font(.subheadline.weight(.medium))
                Spacer()
                if isMacRun {
                    Button("Stop", action: onStop)
                        .controlSize(.mini)
                        .tint(.red)
                }
            }
            if !events.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(events.suffix(8).enumerated()), id: \.offset) { _, ev in
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: stepSymbol(for: ev.kind))
                                .font(.caption2)
                                .foregroundStyle(stepColor(for: ev.kind))
                                .frame(width: 14)
                            Text(ev.text)
                                .font(ev.kind == "tool" ? .system(.caption, design: .monospaced) : .caption)
                                .foregroundStyle(ev.kind == "error" ? Color.red : Color.secondary)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: 620, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
    }

    private func stepSymbol(for kind: String) -> String {
        switch kind {
        case "tool": return "cursorarrow.click"
        case "control": return "display"
        case "done": return "checkmark.circle.fill"
        case "error": return "exclamationmark.triangle.fill"
        default: return "ellipsis.bubble"
        }
    }

    private func stepColor(for kind: String) -> Color {
        switch kind {
        case "tool": return .accentColor
        case "done": return .green
        case "error": return .red
        default: return .secondary
        }
    }
}

/// One turn of the transcript: right-aligned subtle bubble for user, left-aligned assistant
/// message with sparkle badge, inline Markdown rendering, selectable text, and Copy.
private struct ChatTurnRow: View {
    let turn: AgentManager.ConversationEntry
    @State private var copied = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            if turn.fromUser {
                Spacer(minLength: 60)
                VStack(alignment: .trailing, spacing: 4) {
                    Text(rendered)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            } else {
                Image(systemName: "sparkles")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 24, height: 24)
                    .background(Color.accentColor.opacity(0.12), in: Circle())
                    .padding(.top, 2)

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text("DuoDeck")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            copyTurn()
                        } label: {
                            Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                                .font(.caption2)
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                    }
                    Text(rendered)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Spacer(minLength: 24)
            }
        }
        .accessibilityElement(children: .combine)
        .contextMenu {
            Button("Copy", action: copyTurn)
        }
    }

    private func copyTurn() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(turn.text, forType: .string)
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            copied = false
        }
    }

    private var rendered: AttributedString {
        guard !turn.fromUser else { return AttributedString(turn.text) }
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: turn.text, options: options)) ?? AttributedString(turn.text)
    }
}

/// The Assistant tab: remote control (MCP), the AI model, and the tool activity log. The
/// conversation itself is the Chat tab's (ChatPane).
struct AssistantPane: View {
    @ObservedObject private var agent = AgentManager.shared
    @State private var confirmRotate = false
    @State private var confirmRevoke = false
    @State private var copiedLabel: String?

    private var selectedSourceInfo: AgentModelSourceInfo? {
        agent.sources.first(where: { $0.id == agent.selection.source })
    }

    var body: some View {
        Form {
            Section {
                Toggle("Enable Remote Control (MCP)", isOn: $agent.mcpEnabled)
                LabeledContent("Relay Status") {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(statusColor)
                            .frame(width: 8, height: 8)
                        Text(agent.relayStatus.label)
                            .foregroundStyle(.secondary)
                    }
                }
                Toggle("Allow at Lock Screen", isOn: $agent.allowAtLockScreen)
                    .help("Permits MCP and Assistant actions on the login/unlock screen so password prompts can be completed remotely. Never allows access to another user's console.")
            } header: {
                Text("Remote Control (MCP)")
            } footer: {
                Text("Exposes a Streamable HTTP endpoint over DuoDeck's outbound relay so agents can see the screen and click/type—including system dialogs and password prompts—with no localhost setup.")
            }

            if agent.mcpEnabled && !agent.mcpURL.isEmpty {
                Section("Connection URL") {
                    HStack {
                        Text(maskedURL)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button(copiedLabel == "url" ? "Copied" : "Copy URL") {
                            copy(agent.mcpURL, tag: "url")
                        }
                        Menu("Copy Config…") {
                            Button("Claude Code CLI") { copy(agent.configSnippet(for: "claude-cli"), tag: "cfg") }
                            Button("Claude Code JSON") { copy(agent.configSnippet(for: "claude-json"), tag: "cfg") }
                            Button("Cursor JSON") { copy(agent.configSnippet(for: "cursor"), tag: "cfg") }
                            Button("Codex TOML") { copy(agent.configSnippet(for: "codex"), tag: "cfg") }
                        }
                    }
                    HStack {
                        Button("Rotate Token") { confirmRotate = true }
                        Button("Revoke & Disable", role: .destructive) { confirmRevoke = true }
                    }
                }
            }

            AssistantPlaybookSection(agent: agent)

            Section("AI Model") {
                Picker("Source", selection: $agent.selection.source) {
                    ForEach(AgentModelSourceID.allCases) { id in
                        let info = agent.sources.first(where: { $0.id == id })
                        Text("\(id.displayName)\(info.map { " — \($0.statusLabel)" } ?? "")").tag(id)
                    }
                }

                if let info = selectedSourceInfo {
                    Text(info.note)
                        .font(.caption)
                        .foregroundStyle(info.state == "ready" ? Color.secondary : Color.orange)
                }

                if agent.selection.source == .custom {
                    TextField("Base URL (e.g. http://127.0.0.1:8080/v1)", text: $agent.selection.customBaseURL)
                        .textFieldStyle(.roundedBorder)
                    SecureField("API Key (optional)", text: $agent.customKeyDraft)
                        .textFieldStyle(.roundedBorder)
                    Button("Save Custom Key") { agent.saveCustomKey() }
                }

                if agent.selection.source == .openrouter {
                    HStack {
                        SecureField("OpenRouter API Key", text: $agent.openRouterKeyDraft)
                            .textFieldStyle(.roundedBorder)
                        Button("Save") { agent.saveOpenRouterKey() }
                    }
                }

                if let models = selectedSourceInfo?.models, !models.isEmpty {
                    Picker("Model", selection: $agent.selection.model) {
                        ForEach(models) { m in
                            Text(m.size.map { "\(m.name) (\($0))" } ?? m.name).tag(m.id)
                        }
                    }
                } else {
                    TextField("Model ID", text: $agent.selection.model)
                        .textFieldStyle(.roundedBorder)
                }

                HStack {
                    Button(agent.refreshingModels ? "Refreshing…" : "Refresh Models") {
                        Task { await agent.refreshModels() }
                    }
                    .disabled(agent.refreshingModels)
                    Button("Test Model") {
                        Task { await agent.testSelectedModel() }
                    }
                    if let res = agent.testResult {
                        Text(res)
                            .font(.caption)
                            .foregroundStyle(res.hasPrefix("OK") ? Color.green : Color.secondary)
                            .lineLimit(1)
                    }
                }
            }

            Section {
                if agent.activity.isEmpty {
                    Text("No recent tool calls.")
                        .foregroundStyle(.secondary)
                        .font(.caption)
                } else {
                    ForEach(agent.activity.prefix(100)) { entry in
                        HStack(spacing: 8) {
                            Image(systemName: entry.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(entry.ok ? Color.green : Color.orange)
                                .font(.caption)
                            Text(entry.at, style: .time)
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Text(entry.source.uppercased())
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Text(entry.tool)
                                .font(.system(.caption, design: .monospaced))
                            Text(entry.summary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }
                    Button("Clear Log") { agent.clearActivity() }
                }
            } header: {
                Text("Activity Log")
            }
        }
        .formStyle(.grouped)
        .onAppear {
            if agent.sources.isEmpty {
                Task { await agent.refreshModels() }
            }
        }
        .alert("Rotate MCP Token?", isPresented: $confirmRotate) {
            Button("Rotate", role: .destructive) { agent.rotateToken() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The current URL will stop working immediately. You will need to update connected clients.")
        }
        .alert("Revoke Token & Disable MCP?", isPresented: $confirmRevoke) {
            Button("Revoke", role: .destructive) { agent.revokeToken() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Remote control will turn off and the stored token will be deleted from the Keychain.")
        }
    }

    private var statusColor: Color {
        switch agent.relayStatus {
        case .connected: return .green
        case .connecting: return .orange
        case .offline: return .red
        case .disabled: return .secondary
        }
    }

    private var maskedURL: String {
        let token = agent.mcpToken
        guard token.count > 10 else { return agent.mcpURL }
        return "\(agent.publicOrigin)/mcp/\(token.prefix(6))…\(token.suffix(4))"
    }

    private func copy(_ value: String, tag: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        copiedLabel = tag
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            if copiedLabel == tag { copiedLabel = nil }
        }
    }
}


/// The password editor writes straight to the current account’s local Keychain profile.
private struct AssistantPlaybookSection: View {
    @ObservedObject var agent: AgentManager
    @State private var draft = AssistantPlaybook()
    @State private var alias = ""
    @State private var bundleID = ""
    @State private var password = ""
    @State private var message = ""
    @State private var editingScope = ""

    var body: some View {
        Section("Assistant Playbook") {
            Text("Save procedures, preferences, and credential aliases for the current DuoDeck profile.")
                .foregroundStyle(.secondary)
            TextEditor(text: $draft.instructions)
                .font(.body.monospaced())
                .frame(minHeight: 160)
                .accessibilityLabel("Playbook instructions")
            Button("Save Playbook") { save(draft) }
                .disabled(editingScope != agent.playbookScope || draft.instructions.utf8.count > 24_000)
            ForEach(draft.aliases, id: \.self) { name in
                LabeledContent(name) {
                    HStack {
                        Text(draft.credentials[name]?.bundleID ?? "")
                        Button("Remove", role: .destructive) {
                            var next = agent.playbook
                            next.removeCredential(name)
                            save(next, preserveInstructions: true)
                        }
                    }
                }
            }
            TextField("Credential alias", text: $alias, prompt: Text("mac-admin"))
            TextField("Approved app bundle ID", text: $bundleID, prompt: Text("com.apple.SecurityAgent"))
            SecureField("Password", text: $password)
            Button("Save Credential") {
                var next = agent.playbook
                let target = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
                let name = alias.trimmingCharacters(in: .whitespacesAndNewlines)
                guard next.setCredential(alias: name, bundleID: target, password: password) else {
                    message = "Enter an alias, app bundle ID, and password."
                    return
                }
                if save(next, preserveInstructions: true) {
                    password = ""
                    alias = ""
                    bundleID = ""
                    message = "Credential saved to Keychain."
                }
            }
            .disabled(editingScope != agent.playbookScope || password.isEmpty)
            if !message.isEmpty { Text(message).foregroundStyle(.secondary) }
        }
        .task(id: agent.playbookScope) {
            editingScope = agent.playbookScope
            draft = agent.playbook
            password = ""
            alias = ""
            bundleID = ""
            message = ""
        }
    }

    @discardableResult
    private func save(_ profile: AssistantPlaybook, preserveInstructions: Bool = false) -> Bool {
        guard editingScope == agent.playbookScope else { return false }
        do {
            try agent.savePlaybook(profile)
            let instructions = draft.instructions
            draft = profile
            if preserveInstructions { draft.instructions = instructions }
            message = "Saved for this profile."
            return true
        } catch {
            message = error.localizedDescription
            return false
        }
    }
}
