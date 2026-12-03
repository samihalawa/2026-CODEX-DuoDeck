import SwiftUI
import StreamProtocol

// Reusable Native Glass components matching DUODECK/project/components/*.md and FAMILY_RULES.md.

/// Helper for formatting and validating 12-digit Mac pairing codes in native `TextField`s (`R8`).
enum PairingCodeInput {
    static let placeholder = "0000 0000 0000"

    static func grouped(_ text: String) -> String {
        let digits = text.filter { $0.isASCII && $0.isNumber }.prefix(12)
        var groups: [Substring] = []
        var i = digits.startIndex
        while i < digits.endIndex {
            let end = digits.index(i, offsetBy: 4, limitedBy: digits.endIndex) ?? digits.endIndex
            groups.append(digits[i..<end])
            i = end
        }
        return groups.joined(separator: " ")
    }

    static func isComplete(_ text: String) -> Bool {
        text.filter { $0.isASCII && $0.isNumber }.count == 12
    }
}


// MARK: - Callout

/// A message that belongs to the screen it is on (`components/Callout`): one list row in its own
/// `Section` — a symbol whose colour is the tone, a title, one or two sentences, at most one action.
/// No coloured ground, no border. Put it in a `Section { Callout(…) }`.
struct Callout<Action: View>: View {
    enum Tone { case info, warning, success, error }

    var tone: Tone = .info
    var title: String = ""
    var text: String? = nil
    var loading = false
    @ViewBuilder var action: () -> Action

    init(tone: Tone = .info, title: String = "", text: String? = nil, loading: Bool = false,
         @ViewBuilder action: @escaping () -> Action = { EmptyView() }) {
        self.tone = tone
        self.title = title
        self.text = text
        self.loading = loading
        self.action = action
    }

    private var symbol: String {
        switch tone {
        case .info: return "info.circle"
        case .warning: return "exclamationmark.triangle"
        case .success: return "checkmark.circle"
        case .error: return "exclamationmark.circle"
        }
    }

    private var color: Color {
        switch tone {
        case .info: return .secondary
        case .warning: return .orange
        case .success: return .green
        case .error: return .red
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title.isEmpty ? (text ?? "") : title)
                    if !title.isEmpty, let text {
                        Text(text).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            } icon: {
                if loading {
                    ProgressView()
                } else {
                    Image(systemName: symbol).foregroundStyle(color)
                }
            }
            action()
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - StatusBadge

/// A small capsule with one word (`components/StatusBadge`): `Text` in a `Capsule` on
/// `tertiarySystemFill`, caption size. Only next to the plan value.
struct StatusBadge: View {
    let label: String
    var body: some View {
        Text(label)
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(Color(.tertiarySystemFill), in: Capsule())
    }
}

// MARK: - Account

/// The first section of Settings (`components/AccountSection`): one row that pushes Account.
/// Signed out: "Sign In" with "Optional. DuoDeck works without an account." Signed in: initials,
/// name and email. No plan badge here.
struct AccountSection: View {
    @ObservedObject var client: StreamClient

    var body: some View {
        Section {
            NavigationLink(value: SettingsRoute.account) {
                if let account = client.account {
                    AccountHeader(user: account.user)
                } else {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Sign In")
                            Text("Optional. DuoDeck works without an account.")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "person.crop.circle")
                    }
                }
            }
        }
    }
}

/// Initials, name and email: the account's header row.
struct AccountHeader: View {
    let user: MegawebsUser

    private var name: String {
        let trimmed = user.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? user.email : trimmed
    }

    private var initials: String {
        let letters = name.split(separator: " ").prefix(2).compactMap(\.first).map { String($0).uppercased() }
        return letters.isEmpty ? "M" : letters.joined()
    }

    var body: some View {
        HStack(spacing: 12) {
            Text(initials)
                .font(.headline)
                .foregroundStyle(.white)
                .frame(minWidth: 44, minHeight: 44)
                .background(Color(.systemGray), in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.headline)
                Text(user.email)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

/// Account (`settings/account`, AccountScreen): the sign-in page while signed out; signed in, the
/// header, Plan, Signed-In Devices, Switch Account…, Sign Out and Delete Account…. Pull to refresh.
struct AccountView: View {
    @ObservedObject var client: StreamClient
    @Environment(\.dismiss) private var dismiss
    @State private var confirmSignOut = false
    @State private var confirmDelete = false
    /// The device a swipe asked to remove; the dialog confirms it.
    @State private var removing: MegawebsDevice?

    var body: some View {
        Group {
            if let account = client.account {
                signedIn(account)
            } else {
                SignInView(client: client, notNow: { dismiss() })
            }
        }
        .navigationTitle("Account")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// This device's own entry: the name and platform it registered with.
    private func isThisDevice(_ device: MegawebsDevice) -> Bool {
        device.platform == "ios" && device.deviceName == UIDevice.current.name
    }

    private func signedIn(_ account: MegawebsAccountState) -> some View {
        List {
            Section { AccountHeader(user: account.user) }
            Section {
                NavigationLink(value: SettingsRoute.plan) {
                    LabeledContent("Plan") { StatusBadge(label: account.isPro ? "Pro" : "Free") }
                }
            }
            if !client.accountDevices.isEmpty {
                Section("Signed-In Devices") {
                    ForEach(client.accountDevices) { device in
                        LabeledContent {
                            Text(isThisDevice(device) ? "This \(StreamClient.deviceWord)"
                                 : device.platform == "macos" ? "Mac" : device.platform == "ios" ? "iPhone or iPad" : device.platform)
                        } label: {
                            Label(device.deviceName, systemImage: device.platform == "macos" ? "desktopcomputer" : "iphone")
                        }
                        .swipeActions(edge: .trailing) {
                            if !isThisDevice(device) {
                                Button("Remove", role: .destructive) { removing = device }
                            }
                        }
                        .confirmationDialog("Remove \(device.deviceName)?",
                                            isPresented: Binding(get: { removing?.deviceId == device.deviceId },
                                                                 set: { if !$0 { removing = nil } }),
                                            titleVisibility: .visible) {
                            Button("Remove \(device.deviceName)", role: .destructive) {
                                Task { await client.revokeAccountDevice(device.deviceId) }
                            }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text("\(device.deviceName) will be signed out of your account.")
                        }
                    }
                }
            }
            if let error = client.authError {
                Section { Callout(tone: .error, title: error) }
            }
            Section {
                Button("Switch Account…") { client.switchAccountMegawebs() }
                    .disabled(client.authWorking || client.authDeleting)
                Button("Sign Out", role: .destructive) { confirmSignOut = true }
                    .disabled(client.authDeleting)
                    .confirmationDialog("Sign Out?", isPresented: $confirmSignOut, titleVisibility: .visible) {
                        Button("Sign Out", role: .destructive) { client.signOutMegawebs() }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("Your saved Macs stay on this \(StreamClient.deviceWord).")
                    }
                Button("Delete Account…", role: .destructive) { confirmDelete = true }
                    .disabled(client.authDeleting)
                    .confirmationDialog("Delete Your Account?", isPresented: $confirmDelete, titleVisibility: .visible) {
                        Button("Delete Account…", role: .destructive) {
                            Task { _ = await client.deleteAccountMegawebs() }
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("Your Megawebs account and plan are deleted on every device. You confirm on the next page.")
                    }
            }
        }
        .listStyle(.insetGrouped)
        .refreshable { client.refreshMegawebsAccount() }
    }
}

/// The signed-out state of Account (`components/SignInScreen`): the app icon, "Sign In to DuoDeck",
/// three things the account gives, Sign In with Megawebs (the system web sign-in) and Not Now.
/// A failure is a `Callout` in place with Try Again, never an alert.
struct SignInView: View {
    @ObservedObject var client: StreamClient
    let notNow: () -> Void

    var body: some View {
        List {
            Section {
                VStack(spacing: 8) {
                    Image(systemName: "person.crop.circle")
                        .font(.largeTitle)
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                    Text("Sign In to DuoDeck")
                        .font(.title2.weight(.semibold))
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
            }
            Section {
                Label {
                    reason("Your plan on every device", "Sign in once on each.")
                } icon: { Image(systemName: "checkmark.circle") }
                Label {
                    reason("Your devices in one list", "See and remove the devices signed in.")
                } icon: { Image(systemName: "ipad.and.iphone") }
                Label {
                    reason("Your Mac signs in by itself", "Signing in here signs in the connected Mac.")
                } icon: { Image(systemName: "laptopcomputer") }
            } footer: {
                Text("Optional. DuoDeck works without an account.")
            }
            if let error = client.authError {
                Section {
                    Callout(tone: .error, title: "Sign-in did not finish", text: error) {
                        Button("Try Again") { client.signInWithMegawebs() }
                    }
                }
            }
            Section {
                VStack(spacing: 8) {
                    signInButton
                        .controlSize(.large)
                        .disabled(client.authWorking)
                    Button("Not Now", action: notNow)
                        .frame(minHeight: 44)
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
            }
        }
        .listStyle(.insetGrouped)
    }

    @ViewBuilder private var signInButton: some View {
        let button = Button {
            client.signInWithMegawebs()
        } label: {
            HStack {
                if client.authWorking { ProgressView() }
                Text("Sign In with Megawebs")
            }
            .frame(maxWidth: .infinity)
        }
        if #available(iOS 26.0, *) {
            button.buttonStyle(.glassProminent)
        } else {
            button.buttonStyle(.borderedProminent)
        }
    }

    private func reason(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(detail).font(.subheadline).foregroundStyle(.secondary)
        }
    }
}

/// Plan (`settings/account/plan`): the current plan and what Pro includes, as plain rows. Purchases
/// are off in this version: no prices and no buttons. Nothing is gated anywhere.
struct PlanView: View {
    @ObservedObject var client: StreamClient

    var body: some View {
        List {
            Section {
                LabeledContent("Current Plan") { StatusBadge(label: client.isPro ? "Pro" : "Free") }
            } footer: {
                Text("Everything is included for now.")
            }
            Section("Pro Includes") {
                Label("Away from Home", systemImage: "network")
                Label("Fit to This Device", systemImage: "rectangle.inset.filled")
                Label("Mac Sound", systemImage: "speaker.wave.2")
                Label("Your Own Decks", systemImage: "command")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Plan")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Transitional shims for ContentView (removed with its Help section and row tiles)

/// Former icon tile: now a plain SF Symbol, no tile (C3).
struct GlyphTile: View {
    let symbol: String
    var muted = false
    var size: CGFloat = 29
    var body: some View {
        Image(systemName: symbol)
            .foregroundStyle(muted ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
            .accessibilityHidden(true)
    }
}

/// Former plan pill: the plan's StatusBadge.
struct PlanBadge: View {
    let pro: Bool
    var feature = false
    var body: some View { StatusBadge(label: pro ? "Pro" : "Free") }
}

/// Former Account page reached from the Macs list.
struct AccountPlanPage: View {
    @ObservedObject var client: StreamClient
    var body: some View { AccountView(client: client) }
}
