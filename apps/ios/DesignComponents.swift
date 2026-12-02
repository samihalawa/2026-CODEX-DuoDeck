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

/// Flat inline notice built as a grouped-list row (`components/Callout`): `Label` toned by symbol
/// and semantic system colours, on `secondarySystemGroupedBackground`, no shadow or custom border.
struct Callout<Action: View>: View {
    enum Tone { case info, warning, success }

    var tone: Tone = .info
    let text: String
    @ViewBuilder var action: () -> Action

    init(tone: Tone = .info, text: String, @ViewBuilder action: @escaping () -> Action = { EmptyView() }) {
        self.tone = tone
        self.text = text
        self.action = action
    }

    private var symbol: String {
        switch tone {
        case .info: return "info.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .success: return "checkmark.circle.fill"
        }
    }

    private var symbolColor: Color {
        switch tone {
        case .info: return .secondary
        case .warning: return .orange
        case .success: return .green
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            Label {
                Text(text)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: symbol)
                    .foregroundStyle(symbolColor)
            }
            action()
                .font(.subheadline.weight(.semibold))
                .tint(Color.accentColor)
        }
        .padding(.vertical, Space.s3)
        .padding(.horizontal, Space.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
    }
}

/// Small tier pill (`Free` / `Pro`) on system fill or soft tint (`components/StatusBadge`, `R9`).
struct PlanBadge: View {
    let pro: Bool
    var feature = false

    var body: some View {
        Text(pro || feature ? "Pro" : "Free")
            .font(.caption.weight(.semibold))
            .padding(.horizontal, Space.s2)
            .padding(.vertical, 3)
            .foregroundStyle(feature || pro ? Color.accentColor : .secondary)
            .background(
                feature || pro ? Color.accentColor.opacity(0.14) : Color(.tertiarySystemFill),
                in: Capsule()
            )
            .accessibilityLabel(feature ? "Included in DuoDeck Pro" : (pro ? "DuoDeck Pro" : "Free tier"))
    }
}

/// 29 pt icon tile used inside grouped Settings/Account rows (`components/GroupedList`, `R10`).
struct GlyphTile: View {
    let symbol: String
    var muted = false
    var size: CGFloat = ControlSize.iconTile

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.52, weight: .semibold))
            .foregroundStyle(muted ? .secondary : Color.accentColor)
            .frame(width: size, height: size)
            .background(
                muted ? Color(.tertiarySystemFill) : Color.accentColor.opacity(0.14),
                in: RoundedRectangle(cornerRadius: Radius.xs, style: .continuous)
            )
            .accessibilityHidden(true)
    }
}

/// Moment-of-need Megawebs sign-in sheet (`components/SignInScreen`, `A1`, `N10`, `D2`).
struct SignInScreen: View {
    @ObservedObject var client: StreamClient
    var splitAcrossFold: FoldInfo? = nil
    @Environment(\.dismiss) private var dismiss

    private static let reasons: [(symbol: String, title: String, detail: String)] = [
        ("sparkles", "Your plan on every device", "DuoDeck Pro follows your account."),
        ("desktopcomputer", "Your Macs on every device", "Saved Macs sync to your other iPhone or iPad."),
        ("laptopcomputer.and.iphone", "Your Mac signs in by itself", "Signing in here signs in the connected Mac."),
    ]

    var body: some View {
        Group {
            if let band = splitAcrossFold?.horizontalBand {
                GeometryReader { geo in
                    let frame = geo.frame(in: .global)
                    let above = max(0, band.minY - frame.minY - ControlSize.foldClearance)
                    let below = max(0, frame.maxY - band.maxY - ControlSize.foldClearance)
                    VStack(spacing: 0) {
                        ScrollView {
                            reasonsHeader
                                .padding(.horizontal, Space.s5)
                                .padding(.vertical, Space.s4)
                        }
                        .frame(height: above)
                        Spacer(minLength: band.height + ControlSize.foldClearance * 2)
                        VStack(spacing: Space.s3) {
                            actionsBlock
                        }
                        .padding(.horizontal, Space.s5)
                        .padding(.vertical, Space.s4)
                        .frame(height: below, alignment: .top)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(.systemGroupedBackground))
                }
            } else {
                NavigationStack {
                    ScrollView {
                        VStack(alignment: .leading, spacing: Space.s6) {
                            reasonsHeader
                            actionsBlock
                        }
                        .padding(Space.s5)
                    }
                    .background(Color(.systemGroupedBackground))
                    .navigationTitle("Account")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Close") { dismiss() }
                        }
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .onChange(of: client.account) { _, account in
            if account != nil { dismiss() }
        }
    }

    private var reasonsHeader: some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            VStack(alignment: .leading, spacing: Space.s1) {
                Text("Sign in with Megawebs")
                    .font(.title2.weight(.semibold))
                Text("Optional. DuoDeck always works over your network without an account.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(spacing: 0) {
                ForEach(Array(Self.reasons.enumerated()), id: \.offset) { index, reason in
                    HStack(alignment: .top, spacing: Space.s3) {
                        GlyphTile(symbol: reason.symbol)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(reason.title)
                                .font(.body.weight(.medium))
                            Text(reason.detail)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, Space.s3)
                    .padding(.horizontal, Space.s4)
                    if index < Self.reasons.count - 1 {
                        Divider().padding(.leading, Space.s4 + ControlSize.iconTile + Space.s3)
                    }
                }
            }
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
        }
    }

    private var actionsBlock: some View {
        VStack(spacing: Space.s3) {
            if let error = client.authError {
                Callout(tone: .warning, text: error)
            }
            if client.authWorking {
                HStack(spacing: Space.s2) {
                    ProgressView()
                    Text("Signing in…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .frame(minHeight: ControlSize.hit)
            } else {
                GlassButton(title: "Sign in with Megawebs", systemImage: "person.badge.key.fill", prominent: true, fullWidth: true) {
                    client.signInWithMegawebs()
                }
            }
            Button("Continue Without an Account") {
                dismiss()
            }
            .frame(maxWidth: .infinity)
            .frame(minHeight: ControlSize.hit)
            .tint(Color.accentColor)
        }
    }
}

/// Shared grouped `"Account"` section matching iOS and Mac (`components/AccountSection`, `A2`, `A7`, `A8`, `N6`).
struct AccountSection: View {
    @ObservedObject var client: StreamClient
    var mac: String? = nil

    @State private var showSignIn = false
    @State private var confirmSignOut = false
    @State private var confirmDelete = false
    @Environment(\.duoFold) private var duoFold

    private var deviceWord: String {
        UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
    }

    private var signOutPrompt: String {
        if let mac, !mac.isEmpty {
            return "Sign out of DuoDeck on this \(deviceWord) and on \(mac)?"
        }
        return "Sign out of DuoDeck on this \(deviceWord)?"
    }

    var body: some View {
        Section {
            if let account = client.account {
                HStack(spacing: Space.s3) {
                    accountAvatar(account.user)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(displayName(for: account.user))
                            .font(.headline)
                        Text(account.user.email)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    PlanBadge(pro: account.isPro)
                }
                .padding(.vertical, 2)

                NavigationLink {
                    ProPlansScreen(client: client)
                } label: {
                    LabeledContent("Plan", value: account.tierLabel)
                }

                NavigationLink {
                    AccountDevicesScreen(client: client)
                } label: {
                    LabeledContent(
                        "Macs and devices",
                        value: "\(client.accountDevices.count)"
                    )
                }

                Button {
                    client.refreshMegawebsAccount()
                } label: {
                    HStack {
                        Text("Refresh")
                        Spacer()
                        if client.authWorking { ProgressView().controlSize(.small) }
                    }
                }
                .disabled(client.authWorking || client.authDeleting)

                Button("Switch Account…") {
                    client.switchAccountMegawebs()
                }
                .disabled(client.authWorking || client.authDeleting)

                Button("Sign Out", role: .destructive) {
                    confirmSignOut = true
                }
                .disabled(client.authDeleting)
                .confirmationDialog(signOutPrompt, isPresented: $confirmSignOut, titleVisibility: .visible) {
                    Button("Sign Out", role: .destructive) {
                        client.signOutMegawebs()
                    }
                    Button("Cancel", role: .cancel) {}
                }

                Button("Delete Account…", role: .destructive) {
                    confirmDelete = true
                }
                .disabled(client.authDeleting)
                .confirmationDialog(
                    "Delete this account? Your plan and synced Macs are removed from every device.",
                    isPresented: $confirmDelete,
                    titleVisibility: .visible
                ) {
                    Button("Delete Account", role: .destructive) {
                        Task { _ = await client.deleteAccountMegawebs() }
                    }
                    Button("Cancel", role: .cancel) {}
                }
            } else {
                HStack(spacing: Space.s3) {
                    GlyphTile(symbol: "person.crop.circle", muted: true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Not signed in")
                            .font(.headline)
                        Text("Sign in to keep your plan and Macs together.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 2)

                Button("Sign in with Megawebs") {
                    showSignIn = true
                }
                .tint(Color.accentColor)
                .disabled(client.authWorking)

                NavigationLink {
                    ProPlansScreen(client: client)
                } label: {
                    LabeledContent("Plan", value: "Free")
                }
            }

            if let error = client.authError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
        } header: {
            Text("Account")
        } footer: {
            if client.account != nil {
                Text("Deletes your Megawebs account and removes synced Macs from every device.")
            } else {
                Text("Optional. DuoDeck always works over your network without an account.")
            }
        }
        .sheet(isPresented: $showSignIn) {
            SignInScreen(client: client, splitAcrossFold: duoFold.horizontalBand != nil ? duoFold : nil)
        }
    }

    private func displayName(for user: MegawebsUser) -> String {
        let trimmed = user.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? user.email : trimmed
    }

    private func accountAvatar(_ user: MegawebsUser) -> some View {
        let source = displayName(for: user)
        let letter = source.first.map { String($0).uppercased() } ?? "M"
        return Text(letter)
            .font(.headline)
            .foregroundStyle(Color.accentColor)
            .frame(width: ControlSize.iconTile, height: ControlSize.iconTile)
            .background(Color.accentColor.opacity(0.14), in: Circle())
            .accessibilityHidden(true)
    }
}

/// Registered Megawebs devices & per-account Saved Macs summary (`A2`, `A4`).
struct AccountDevicesScreen: View {
    @ObservedObject var client: StreamClient
    /// The device a swipe asked to sign out; the dialog confirms it.
    @State private var removing: (id: String, name: String)?

    var body: some View {
        List {
            Section {
                if client.accountDevices.isEmpty {
                    Text("No devices registered on this account yet.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(client.accountDevices) { device in
                        HStack(spacing: Space.s3) {
                            GlyphTile(symbol: device.platform == "macos" ? "laptopcomputer" : "iphone")
                            VStack(alignment: .leading, spacing: 2) {
                                Text(device.deviceName)
                                    .font(.body)
                                Text(device.platform.capitalized)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .swipeActions(edge: .trailing) {
                            Button("Remove", role: .destructive) { removing = (device.deviceId, device.deviceName) }
                        }
                    }
                }
            } header: {
                Text("Signed-in devices")
            }

            Section {
                if client.savedMacs.isEmpty {
                    Text("No saved Macs in this account on this device.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(client.savedMacs) { mac in
                        LabeledContent(client.displayName(mac.macID), value: "Saved locally")
                    }
                }
            } header: {
                Text("Saved Macs")
            } footer: {
                Text("Saved Macs stay isolated per Megawebs account on this device. Cross-device Mac list sync is not enabled on the account service yet.")
            }
        }
        .navigationTitle("Macs and devices")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { client.refreshMegawebsAccount() }
        .confirmationDialog("Remove \(removing?.name ?? "this device")?",
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible) {
            if let target = removing {
                Button("Remove Device", role: .destructive) {
                    Task { await client.revokeAccountDevice(target.id) }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It is signed out of your account and has to sign in again.")
        }
    }
}

/// Presentation-only DuoDeck Pro plans & features screen (`components/ProPlans`, `A5`, `A6` — purchases stay OFF).
struct ProPlansScreen: View {
    @ObservedObject var client: StreamClient

    private static let plans: [(id: String, title: String, subtitle: String, price: String)] = [
        ("duodeck.pro.monthly", "Monthly", "Flexible monthly plan", "€4.99"),
        ("duodeck.pro.annual", "Annual", "Billed yearly", "€29.99"),
        ("duodeck.pro.lifetime", "Lifetime", "One-time unlock", "€59.99"),
    ]

    var body: some View {
        List {
            Section {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(client.isPro ? "DuoDeck Pro" : "Free")
                            .font(.headline)
                        Text(client.account?.user.email ?? "Local mode")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "checkmark")
                        .foregroundStyle(Color.accentColor)
                }
            } header: {
                Text("Current plan")
            }

            Section {
                ForEach(Self.plans, id: \.id) { plan in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(plan.title)
                                .font(.body)
                            Text(plan.subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(plan.price)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("DuoDeck Pro plans")
            } footer: {
                Text("Purchases are turned off in this build.")
            }

            ProSection(account: client.account)
        }
        .navigationTitle("Plan")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// DuoDeck Pro presentation list (presentation only; gating & purchases stay OFF).
struct ProSection: View {
    let account: MegawebsAccountState?

    static let features: [(key: String, title: String, symbol: String)] = [
        ("remote_access", "Remote Access (Away from Home)", "network"),
        ("virtual_display", "Virtual Display", "display.2"),
        ("send_audio", "Mac Audio Streaming", "speaker.wave.2"),
        ("touch_control_decks", "Custom Control Decks", "square.grid.2x2"),
    ]

    var body: some View {
        Section {
            ForEach(Self.features, id: \.key) { item in
                HStack(spacing: Space.s3) {
                    GlyphTile(symbol: item.symbol, muted: false)
                    Text(item.title)
                        .font(.body)
                    Spacer()
                    PlanBadge(pro: account?.isPro == true, feature: true)
                }
            }
        } header: {
            Text("DuoDeck Pro")
        } footer: {
            Text("Manage your plan on megawebs.com. Core local streaming and input controls always remain free.")
        }
    }
}

struct AccountPlanPage: View {
    @ObservedObject var client: StreamClient

    var body: some View {
        List {
            AccountSection(client: client)
            ProSection(account: client.account)
        }
        .navigationTitle("Account")
        .navigationBarTitleDisplayMode(.inline)
    }
}
