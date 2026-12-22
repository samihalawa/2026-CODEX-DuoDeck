import Foundation

/// Additive wire messages for DuoDeck Assistant and MCP settings (kinds 46, 47, 48).
/// Older hosts and clients map unknown kinds to `.unknown` and skip them cleanly.

/// Client → host (kind 46): prompt, stop, request config, or update model / lock-screen toggle.
public struct AgentCommand: Codable, Equatable, Sendable {
    public enum Action: String, Codable, Sendable {
        case prompt
        case chat
        case assistantPrompt
        case newChat
        case stop
        case getConfig
        case getConversation
        case setModel
        case setAllowAtLockScreen
        case setMCPEnabled
        case rotateToken
    }

    public var action: Action
    public var id: String?
    public var text: String?
    public var source: String?
    public var model: String?
    public var customBaseURL: String?
    public var enabled: Bool?

    public init(action: Action, id: String? = nil, text: String? = nil, source: String? = nil,
                model: String? = nil, customBaseURL: String? = nil, enabled: Bool? = nil) {
        self.action = action
        self.id = id
        self.text = text
        self.source = source
        self.model = model
        self.customBaseURL = customBaseURL
        self.enabled = enabled
    }
}

/// One in-memory transcript owned by the Mac and read by opted-in paired clients.
public struct AgentConversationSnapshot: Codable, Equatable, Sendable {
    public struct Turn: Codable, Equatable, Identifiable, Sendable {
        public let id: UUID
        public let fromUser: Bool
        public let text: String

        public init(id: UUID = UUID(), fromUser: Bool, text: String) {
            self.id = id
            self.fromUser = fromUser
            self.text = text
        }
    }

    public let turns: [Turn]
    public let activeRunID: String?

    public init(turns: [Turn], activeRunID: String?) {
        self.turns = turns
        self.activeRunID = activeRunID
    }
}

/// Host → client (kind 47): live step, tool call, thumbnail, completion, or error event.
public struct AgentWireEvent: Codable, Equatable, Sendable {
    public var runID: String
    public var kind: String // "step" | "tool" | "thumb" | "done" | "error"
    public var text: String
    public var jpegThumbBase64: String?

    public init(runID: String, kind: String, text: String, jpegThumbBase64: String? = nil) {
        self.runID = runID
        self.kind = kind
        self.text = text
        self.jpegThumbBase64 = jpegThumbBase64
    }
}

/// Host → client (kind 48): model catalog, active selection, and MCP connection info (sent only to paired sessions!).
public struct AgentConfigSnapshot: Codable, Equatable, Sendable {
    public struct ModelItem: Codable, Equatable, Identifiable, Sendable {
        public var id: String
        public var name: String
        public var size: String?
        public init(id: String, name: String, size: String? = nil) {
            self.id = id; self.name = name; self.size = size
        }
    }

    public struct SourceItem: Codable, Equatable, Identifiable, Sendable {
        public var id: String
        public var name: String
        public var isLocal: Bool
        public var state: String
        public var statusLabel: String
        public var note: String
        public var models: [ModelItem]
        public init(id: String, name: String, isLocal: Bool, state: String, statusLabel: String, note: String, models: [ModelItem]) {
            self.id = id; self.name = name; self.isLocal = isLocal; self.state = state
            self.statusLabel = statusLabel; self.note = note; self.models = models
        }
    }

    public var mcpEnabled: Bool
    public var relayStatus: String
    public var mcpURL: String
    public var allowAtLockScreen: Bool
    public var selectedSource: String
    public var selectedModel: String
    public var customBaseURL: String
    public var running: Bool
    public var supportsChat: Bool?
    public var supportsUnifiedAssistant: Bool?
    public var supportsSharedConversation: Bool?
    public var sources: [SourceItem]

    public init(mcpEnabled: Bool, relayStatus: String, mcpURL: String, allowAtLockScreen: Bool,
                selectedSource: String, selectedModel: String, customBaseURL: String, running: Bool,
                supportsChat: Bool? = nil, supportsUnifiedAssistant: Bool? = nil,
                supportsSharedConversation: Bool? = nil, sources: [SourceItem]) {
        self.mcpEnabled = mcpEnabled
        self.relayStatus = relayStatus
        self.mcpURL = mcpURL
        self.allowAtLockScreen = allowAtLockScreen
        self.selectedSource = selectedSource
        self.selectedModel = selectedModel
        self.customBaseURL = customBaseURL
        self.running = running
        self.supportsChat = supportsChat
        self.supportsUnifiedAssistant = supportsUnifiedAssistant
        self.supportsSharedConversation = supportsSharedConversation
        self.sources = sources
    }
}


/// Host → client (kind 49). Coordinates, when present, are fractions of the current stream.
public struct AutomationActivity: Codable, Equatable, Sendable {
    public enum Action: String, Codable, Sendable {
        case click, drag, scroll, typing, moving
    }

    public let action: Action
    public let x: Double?
    public let y: Double?

    public init(action: Action, x: Double? = nil, y: Double? = nil) {
        self.action = action
        self.x = x
        self.y = y
    }
}
