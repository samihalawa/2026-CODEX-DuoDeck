import StreamProtocol
import SwiftUI
import UIKit

/// Floating glass Assistant chat over the live Mac session (R16, R17).
/// Automatically compacts into a draggable step pill while actions run so the desktop stays visible.
struct AssistantPanel: View {
    @ObservedObject var client: StreamClient
    @Binding var state: DisplayState
    let kb: CGFloat
    let availableHeight: CGFloat
    let foldInfo: FoldInfo

    enum DisplayState: Equatable {
        case hidden
        case compact
        case expanded
    }

    @State private var draft = ""
    @State private var pillOffset: CGSize = .zero
    @State private var dragBase: CGSize = .zero
    @FocusState private var inputFocused: Bool

    var body: some View {
        switch state {
        case .hidden:
            EmptyView()
        case .compact:
            compactPill
                .offset(pillOffset)
                .gesture(
                    DragGesture(minimumDistance: 4)
                        .onChanged { value in
                            pillOffset = CGSize(width: dragBase.width + value.translation.width,
                                                height: dragBase.height + value.translation.height)
                        }
                        .onEnded { _ in dragBase = pillOffset }
                )
                .padding(.bottom, max(16, kb + 12))
                .padding(.trailing, 14)
                .transition(.scale.combined(with: .opacity))
        case .expanded:
            expandedSheet
                .padding(.horizontal, 12)
                .padding(.bottom, max(10, kb + 8))
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private var lastEventText: String {
        if let last = client.agentEvents.last { return last.text }
        if client.agentRunning { return "Working…" }
        return client.agentConversation?.turns.last?.text ?? "Assistant"
    }

    private var canChat: Bool {
        guard let config = client.agentConfig, config.supportsUnifiedAssistant == true else { return false }
        return config.supportsSharedConversation != true || client.agentConversation != nil
    }

    private var compactPill: some View {
        Button {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                state = .expanded
            }
        } label: {
            HStack(spacing: 8) {
                if client.agentRunning {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "text.bubble.fill")
                        .foregroundStyle(Color.accentColor)
                }
                Text(lastEventText)
                    .font(.footnote.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 220, alignment: .leading)
                if client.agentRunning {
                    Button {
                        client.stopAgent()
                    } label: {
                        Image(systemName: "stop.circle.fill")
                            .foregroundStyle(.red)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Stop Assistant")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(.ultraThinMaterial, in: Capsule())
            .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Assistant: \(lastEventText)")
    }

    private var expandedSheet: some View {
        VStack(spacing: 0) {
            HStack {
                Label("Assistant", systemImage: "text.bubble.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                if client.agentRunning {
                    ProgressView().controlSize(.small).padding(.leading, 4)
                }
                Spacer()
                Button {
                    draft = ""
                    client.startAgentChat()
                    inputFocused = canChat
                } label: {
                    Image(systemName: "square.and.pencil")
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("New Chat")
                if client.agentRunning {
                    Button("Stop") { client.stopAgent() }
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.red)
                        .buttonStyle(.borderless)
                }
                Button {
                    inputFocused = false
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                        state = .compact
                    }
                } label: {
                    Image(systemName: "arrow.down.right.and.arrow.up.left")
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Minimize Assistant")
                Button {
                    inputFocused = false
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.9)) {
                        state = .hidden
                    }
                } label: {
                    Image(systemName: "xmark")
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Close Assistant")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)

            Divider()

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        let turns = client.agentConversation?.turns ?? []
                        if turns.isEmpty && client.agentEvents.isEmpty {
                            Text(canChat
                                 ? "Ask a question or tell DuoDeck what to do on your Mac."
                                 : client.agentConfig == nil || client.agentConfig?.supportsSharedConversation == true
                                    ? "Connecting to Assistant…"
                                    : "Assistant needs a paired Mac with DuoDeck Host 1.5.4 or later.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 12)
                        }
                        ForEach(turns) { turn in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(turn.fromUser ? "You" : "Assistant")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                Text(turn.text).font(.footnote).textSelection(.enabled)
                            }
                            .id(turn.id)
                        }
                        let events = client.agentConversation == nil ? client.agentEvents : Array(client.agentEvents.suffix(1))
                        ForEach(Array(events.enumerated()), id: \.offset) { idx, ev in
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: icon(for: ev.kind))
                                    .font(.caption)
                                    .foregroundStyle(color(for: ev.kind))
                                    .frame(width: 16)
                                Text(ev.text)
                                    .font(ev.kind == "tool" ? .system(.caption, design: .monospaced) : .footnote)
                                    .foregroundStyle(ev.kind == "error" ? .red : .primary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .id(idx)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }
                .onChange(of: client.agentEvents.count) { _, count in
                    if client.agentConversation == nil, count > 0 {
                        withAnimation { proxy.scrollTo(count - 1, anchor: .bottom) }
                    }
                }
                .onChange(of: client.agentConversation?.turns.last?.id, initial: true) { _, id in
                    if let id { proxy.scrollTo(id, anchor: .bottom) }
                }
            }

            Divider()

            HStack(spacing: 8) {
                TextField("Message Assistant…", text: $draft)
                    .textFieldStyle(.plain)
                    .font(.subheadline)
                    .submitLabel(.send)
                    .focused($inputFocused)
                    .disabled(!canChat)
                    .onSubmit { sendDraft() }
                Button {
                    sendDraft()
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title2)
                        .foregroundStyle(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Color.secondary : Color.accentColor)
                }
                .buttonStyle(.plain)
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !client.connected || client.agentRunning
                          || !canChat)
                .accessibilityLabel("Send instruction")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .frame(maxWidth: foldInfo.band != nil ? 380 : 520)
        .frame(height: min(320, max(0, availableHeight - 20)))
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(.primary.opacity(0.08)))
        .shadow(color: .black.opacity(0.22), radius: 14, y: 6)
        .onAppear { client.sendAgentCommand(AgentCommand(action: .getConfig)) }
        .onChange(of: client.agentEvents.last?.kind) { _, kind in
            if kind == "control", state == .expanded {
                inputFocused = false
                withAnimation(.spring(response: 0.3, dampingFraction: 0.88)) {
                    state = .compact
                }
            }
        }
        .onChange(of: client.connected) { _, connected in
            if connected { client.sendAgentCommand(AgentCommand(action: .getConfig)) }
        }
    }

    private func sendDraft() {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, client.connected, !client.agentRunning,
              canChat else { return }
        draft = ""
        client.sendAgentPrompt(trimmed)
    }

    private func icon(for kind: String) -> String {
        switch kind {
        case "tool": return "cursorarrow.click"
        case "done": return "checkmark.circle.fill"
        case "error": return "exclamationmark.triangle.fill"
        default: return "ellipsis.bubble"
        }
    }

    private func color(for kind: String) -> Color {
        switch kind {
        case "tool": return .accentColor
        case "done": return .green
        case "error": return .red
        default: return .secondary
        }
    }
}

/// Settings › Assistant (R14, R15, R18): live model catalog, MCP URL copy, and lock-screen toggle.
struct AssistantSettingsView: View {
    @ObservedObject var client: StreamClient
    @State private var copiedTag: String?
    @AppStorage(StreamClient.automationActivityKey) private var showAutomationActivity = false

    var body: some View {
        List {
            Section {
                Toggle("Show Automation Activity", isOn: $showAutomationActivity)
            } footer: {
                Text("Briefly marks clicks and other Assistant or plugin activity on your stream.")
            }
            if !client.connected {
                Section {
                    ContentUnavailableView(
                        "Connect to a Mac First",
                        systemImage: "desktopcomputer",
                        description: Text("Assistant models and remote MCP settings are managed on your Mac Host.")
                    )
                }
            } else if let cfg = client.agentConfig {
                Section {
                    Toggle("Remote Control (MCP)", isOn: Binding(
                        get: { cfg.mcpEnabled },
                        set: { client.sendAgentCommand(AgentCommand(action: .setMCPEnabled, enabled: $0)) }
                    ))
                    LabeledContent("Relay Status", value: cfg.relayStatus)
                    Toggle("Allow at Lock Screen", isOn: Binding(
                        get: { cfg.allowAtLockScreen },
                        set: { client.sendAgentCommand(AgentCommand(action: .setAllowAtLockScreen, enabled: $0)) }
                    ))
                } header: {
                    Text("Remote Control (MCP)")
                } footer: {
                    Text("Allows remote agents to see dialogs, password prompts, and System Settings over DuoDeck's relay.")
                }

                if cfg.mcpEnabled && !cfg.mcpURL.isEmpty {
                    Section("Copy Connection") {
                        Button(copiedTag == "url" ? "Copied MCP URL" : "Copy MCP URL") {
                            UIPasteboard.general.string = cfg.mcpURL
                            flash("url")
                        }
                        Button(copiedTag == "cli" ? "Copied Claude Code Command" : "Copy Claude Code Command") {
                            UIPasteboard.general.string = "claude mcp add --transport http duodeck \(cfg.mcpURL)"
                            flash("cli")
                        }
                        Button(copiedTag == "json" ? "Copied JSON Config" : "Copy JSON Config") {
                            UIPasteboard.general.string = """
                            {"mcpServers":{"duodeck":{"type":"http","url":"\(cfg.mcpURL)"}}}
                            """
                            flash("json")
                        }
                    }
                }

                Section("AI Model") {
                    Picker("Source", selection: Binding(
                        get: { cfg.selectedSource },
                        set: { newSrc in
                            let firstModel = cfg.sources.first(where: { $0.id == newSrc })?.models.first?.id ?? cfg.selectedModel
                            client.sendAgentCommand(AgentCommand(action: .setModel, source: newSrc, model: firstModel, customBaseURL: cfg.customBaseURL))
                        }
                    )) {
                        ForEach(cfg.sources) { src in
                            Text("\(src.name) — \(src.statusLabel)").tag(src.id)
                        }
                    }
                    if let activeSrc = cfg.sources.first(where: { $0.id == cfg.selectedSource }), !activeSrc.models.isEmpty {
                        Picker("Model", selection: Binding(
                            get: { cfg.selectedModel },
                            set: { newModel in
                                client.sendAgentCommand(AgentCommand(action: .setModel, source: cfg.selectedSource, model: newModel, customBaseURL: cfg.customBaseURL))
                            }
                        )) {
                            ForEach(activeSrc.models) { m in
                                Text(m.size.map { "\(m.name) (\($0))" } ?? m.name).tag(m.id)
                            }
                        }
                    }
                }
            } else {
                Section {
                    HStack {
                        ProgressView()
                        Text("Loading Assistant settings from Mac…")
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Assistant")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if client.connected {
                client.sendAgentCommand(AgentCommand(action: .getConfig))
            }
        }
    }

    private func flash(_ tag: String) {
        copiedTag = tag
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            if copiedTag == tag { copiedTag = nil }
        }
    }
}
