import AppKit
import DuoDeckHostCore
import SwiftUI

/// Native macOS Form for remote MCP control, AI model selection, and Assistant activity log.
struct AssistantPane: View {
    @ObservedObject private var agent = AgentManager.shared
    @State private var confirmRotate = false
    @State private var confirmRevoke = false
    @State private var copiedLabel: String?
    @State private var draft = ""

    private var selectedSourceInfo: AgentModelSourceInfo? {
        agent.sources.first(where: { $0.id == agent.selection.source })
    }

    var body: some View {
        Form {
            Section {
                if agent.conversation.isEmpty {
                    Text("Ask a question or tell DuoDeck what to do on this Mac.")
                        .foregroundStyle(.secondary)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(alignment: .leading, spacing: 10) {
                                ForEach(agent.conversation) { entry in
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(entry.fromUser ? "You" : "DuoDeck")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.secondary)
                                        Text(entry.text).textSelection(.enabled)
                                    }
                                    .id(entry.id)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 180)
                        .onChange(of: agent.conversation.last?.id) { _, id in
                            if let id { proxy.scrollTo(id, anchor: .bottom) }
                        }
                    }
                }
                HStack {
                    TextField("Message Assistant", text: $draft, prompt: Text("Ask a question or control this Mac…"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(sendDraft)
                    if agent.isMacConversationRunning {
                        ProgressView().controlSize(.small)
                        Button("Stop") { agent.stopMacConversation() }
                    } else {
                        Button("Send", action: sendDraft)
                            .disabled(agent.runningPrompt || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            .help(agent.runningPrompt ? "Assistant is working from another device." : "Send message")
                    }
                }
            } header: {
                HStack {
                    Text("Assistant")
                    Spacer()
                    Button {
                        draft = ""
                        agent.newChat()
                    } label: {
                        Label("New Chat", systemImage: "square.and.pencil")
                    }
                    .buttonStyle(.borderless)
                }
            }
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

    private func sendDraft() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !agent.runningPrompt else { return }
        draft = ""
        agent.sendMessage(text: text)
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
