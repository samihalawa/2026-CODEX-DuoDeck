import Foundation
import Network
import StreamProtocol

/// Maintains an outbound WebSocket from DuoDeck Host to the public relay (`wss://duodeck.megawebs.com/relay/host`),
/// so external MCP clients hit `https://duodeck.megawebs.com/mcp/<token>` with zero localhost/port-forwarding setup.
package final class RelayLink: @unchecked Sendable {
    package enum Status: Equatable, Sendable {
        case disabled
        case connecting
        case connected
        case offline(String)

        package var label: String {
            switch self {
            case .disabled: return "Disabled"
            case .connecting: return "Connecting…"
            case .connected: return "Connected to relay"
            case .offline(let why): return why.isEmpty ? "Offline" : "Offline (\(why))"
            }
        }
    }

    private let session: URLSession
    private let server: MCPServer
    private let pathMonitor = NWPathMonitor()
    private let monitorQueue = DispatchQueue(label: "duodeck.relay.path")
    private let lock = NSLock()

    private var task: URLSessionWebSocketTask?
    private var pingTimer: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var backoffSeconds: Double = 1
    private var enabled = false
    private var relayURL: URL?
    private var token: String = ""
    private var tokenHash: String = ""
    private var oauthToken: String = ""
    private var hostID: String
    private let currentScope: @Sendable () async -> String
    private let accountVerifier = RelayAccountVerifier()

    package var onStatusChange: (@Sendable (Status) -> Void)?

    package init(server: MCPServer, hostID: String, currentScope: @escaping @Sendable () async -> String) {
        self.server = server
        self.hostID = hostID
        self.currentScope = currentScope
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 30
        cfg.waitsForConnectivity = true
        self.session = URLSession(configuration: cfg)
        pathMonitor.pathUpdateHandler = { [weak self] path in
            guard let self, path.status == .satisfied else { return }
            self.triggerImmediateReconnectIfNeeded()
        }
        pathMonitor.start(queue: monitorQueue)
    }

    deinit {
        pathMonitor.cancel()
        disconnect()
    }

    package func configure(enabled: Bool, relayURL: URL, token: String, oauthToken: String = "") {
        lock.lock()
        self.enabled = enabled
        self.relayURL = relayURL
        self.token = token
        self.tokenHash = AgentKeychain.sha256Hex(token)
        self.oauthToken = oauthToken.trimmingCharacters(in: .whitespacesAndNewlines)
        lock.unlock()

        if enabled, !token.isEmpty {
            backoffSeconds = 1
            connect()
        } else {
            disconnect()
            onStatusChange?(.disabled)
        }
    }

    package func disconnect() {
        reconnectTask?.cancel(); reconnectTask = nil
        pingTimer?.cancel(); pingTimer = nil
        task?.cancel(with: .normalClosure, reason: nil)
        task = nil
    }

    private func triggerImmediateReconnectIfNeeded() {
        lock.lock()
        let shouldReconnect = enabled && task == nil
        lock.unlock()
        if shouldReconnect {
            backoffSeconds = 1
            connect()
        }
    }

    private func connect() {
        reconnectTask?.cancel(); reconnectTask = nil
        pingTimer?.cancel(); pingTimer = nil
        task?.cancel(with: .normalClosure, reason: nil)

        lock.lock()
        guard enabled, let url = relayURL, !tokenHash.isEmpty else {
            lock.unlock()
            onStatusChange?(.disabled)
            return
        }
        let hash = tokenHash
        let auth = oauthToken
        let id = hostID
        lock.unlock()

        onStatusChange?(.connecting)
        let ws = session.webSocketTask(with: url)
        task = ws
        ws.resume()

        var hello: [String: Any] = [
            "type": "hello",
            "hostId": id,
            "tokenHash": hash,
            "version": "1.5.5",
        ]
        if !auth.isEmpty {
            hello["oauthToken"] = auth
        }
        if let data = try? JSONSerialization.data(withJSONObject: hello),
           let text = String(data: data, encoding: .utf8) {
            ws.send(.string(text)) { [weak self, weak ws] err in
                guard let self, let ws, self.isCurrent(ws) else { return }
                if let err {
                    self.handleDisconnect(why: err.localizedDescription)
                } else {
                    self.backoffSeconds = 1
                    self.onStatusChange?(.connected)
                    self.startPing(ws)
                    self.receiveLoop(ws)
                }
            }
        }
    }

    private func isCurrent(_ ws: URLSessionWebSocketTask) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return task === ws && enabled
    }

    private func startPing(_ ws: URLSessionWebSocketTask) {
        pingTimer?.cancel()
        pingTimer = Task { [weak self, weak ws] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                guard !Task.isCancelled, let self, let ws, self.isCurrent(ws) else { return }
                ws.sendPing { err in
                    if let err {
                        self.handleDisconnect(why: err.localizedDescription)
                    }
                }
            }
        }
    }

    private func receiveLoop(_ ws: URLSessionWebSocketTask) {
        ws.receive { [weak self, weak ws] result in
            guard let self, let ws, self.isCurrent(ws) else { return }
            switch result {
            case .failure(let err):
                self.handleDisconnect(why: err.localizedDescription)
            case .success(let message):
                let data: Data?
                switch message {
                case .string(let s): data = s.data(using: .utf8)
                case .data(let d): data = d
                @unknown default: data = nil
                }
                if let data {
                    Task { await self.handleIncoming(data, on: ws) }
                }
                self.receiveLoop(ws)
            }
        }
    }

    private func handleIncoming(_ data: Data, on ws: URLSessionWebSocketTask) async {
        guard let msg = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = msg["type"] as? String else { return }
        guard type == "rpc",
              let rpcID = msg["id"] as? String,
              let presentedToken = msg["token"] as? String,
              let bodyDict = msg["body"] else { return }

        lock.lock()
        let expected = self.token
        lock.unlock()

        let scope: String?
        if AgentKeychain.constantTimeEqual(presentedToken, expected) {
            scope = nil
        } else {
            let active = await currentScope()
            guard active != AssistantPlaybook.localScope,
                  let verified = await accountVerifier.scope(token: presentedToken),
                  verified == active, await currentScope() == active, isCurrent(ws) else {
                sendResult(id: rpcID, bodyData: Data("{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32000,\"message\":\"Unauthorized\"}}".utf8), on: ws)
                return
            }
            scope = verified
        }
        guard isCurrent(ws) else { return }
        let bodyData = (try? JSONSerialization.data(withJSONObject: bodyDict)) ?? Data()
        let responseData = await server.handleJSON(body: bodyData, profileScope: scope)
        sendResult(id: rpcID, bodyData: responseData, on: ws)
    }

    private func sendResult(id: String, bodyData: Data, on ws: URLSessionWebSocketTask) {
        guard isCurrent(ws) else { return }
        let bodyObj: Any = bodyData.isEmpty
            ? NSNull()
            : ((try? JSONSerialization.jsonObject(with: bodyData)) ?? NSNull())
        let envelope: [String: Any] = [
            "type": "rpc-result",
            "id": id,
            "body": bodyObj,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: envelope),
              let text = String(data: data, encoding: .utf8) else { return }
        ws.send(.string(text)) { _ in }
    }

    private func handleDisconnect(why: String) {
        lock.lock()
        let stillEnabled = enabled
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        let delay = backoffSeconds
        backoffSeconds = min(backoffSeconds * 2, 30)
        lock.unlock()

        pingTimer?.cancel(); pingTimer = nil
        guard stillEnabled else {
            onStatusChange?(.disabled)
            return
        }
        onStatusChange?(.offline(why.prefix(40).description))
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(Int(delay * 1000)))
            guard !Task.isCancelled else { return }
            self?.connect()
        }
    }
}


/// Cache only the most recent validated bearer briefly to avoid one auth round trip per UI action.
private actor RelayAccountVerifier {
    private var cached: (hash: String, scope: String, expires: Date)?

    func scope(token: String) async -> String? {
        let hash = AgentKeychain.sha256Hex(token)
        if let cached, cached.hash == hash, cached.expires > Date() { return cached.scope }
        let accountID: String
        if let subject = await oauthSubject(token: token) {
            accountID = subject
        } else if let me = try? await MegawebsAuthClient.fetchMe(token: token),
                  me.authenticated, let user = me.user {
            accountID = user.id
        } else {
            return nil
        }
        let scope = "account:" + accountID
        cached = (hash, scope, Date().addingTimeInterval(60))
        return scope
    }

    private func oauthSubject(token: String) async -> String? {
        struct UserInfo: Decodable {
            let sub: String
        }
        let url = MegawebsAuthClient.defaultBaseURL.appending(path: "api/auth/oauth2/userinfo")
        var request = URLRequest(url: url, timeoutInterval: 6)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              let info = try? JSONDecoder().decode(UserInfo.self, from: data) else { return nil }
        let subject = info.sub.trimmingCharacters(in: .whitespacesAndNewlines)
        return subject.isEmpty ? nil : subject
    }
}
