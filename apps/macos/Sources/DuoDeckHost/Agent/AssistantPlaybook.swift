import Foundation
import Security

package struct AssistantPlaybook: Codable, Sendable {
    package struct Credential: Codable, Sendable {
        package var bundleID: String
        var password: String
    }

    package enum Failure: LocalizedError {
        case noCredential, wrongTarget, saveFailed
        package var errorDescription: String? {
            switch self {
            case .noCredential: "This profile has no credential with that alias."
            case .wrongTarget: "Focus the credential’s approved app and its secure password field."
            case .saveFailed: "The playbook could not be saved to macOS Keychain."
            }
        }
    }

    package static let localScope = "local"
    private static let service = "com.agentsai.duodeck.assistant-playbook"
    package var instructions = ""
    package private(set) var credentials: [String: Credential] = [:]
    package var aliases: [String] { credentials.keys.sorted() }

    package init() {}

    package static func validAlias(_ alias: String) -> Bool {
        alias.range(of: #"^[a-zA-Z0-9][a-zA-Z0-9_.-]{0,63}$"#, options: .regularExpression) != nil
    }

    package mutating func setCredential(alias: String, bundleID: String, password: String) -> Bool {
        guard Self.validAlias(alias), bundleID.contains("."), !bundleID.contains(where: \.isWhitespace),
              (1...256).contains(password.utf16.count) else { return false }
        credentials[alias] = Credential(bundleID: bundleID, password: password)
        return true
    }

    package mutating func removeCredential(_ alias: String) { credentials.removeValue(forKey: alias) }

    package func redactingPasswords(in text: String) -> String {
        var safe = text
        for (alias, credential) in credentials.sorted(by: { $0.value.password.count > $1.value.password.count }) {
            safe = safe.replacingOccurrences(of: credential.password, with: "[credential: \(alias)]")
        }
        return safe
    }

    /// The configured passwords never go into the model, relay reply, or tool argument.
    package var modelInstructions: String {
        var safe = redactingPasswords(in: instructions)
        let targets = aliases.compactMap { alias in credentials[alias].map { "\(alias) → \($0.bundleID)" } }
        if !targets.isEmpty { safe += "\n\nAvailable secure-field aliases:\n" + targets.joined(separator: "\n") }
        return safe
    }

    private static func query(_ scope: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: scope]
    }

    package static func load(scope: String) -> Self {
        var q = query(scope)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &value) == errSecSuccess,
              let data = value as? Data, let profile = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return profile
    }

    package func save(scope: String) throws {
        let data = try JSONEncoder().encode(self)
        let q = Self.query(scope)
        let status = SecItemUpdate(q as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw Failure.saveFailed }
        var entry = q
        entry[kSecValueData as String] = data
        guard SecItemAdd(entry as CFDictionary, nil) == errSecSuccess else { throw Failure.saveFailed }
    }

    func fill(_ alias: String, on surface: ControlSurface) async throws {
        guard let credential = credentials[alias] else { throw Failure.noCredential }
        try await surface.typeCredential(credential.password, bundleID: credential.bundleID)
    }
}
