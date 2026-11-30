import SwiftUI
import UIKit
import StreamProtocol

// The design system's components that are drawn rather than the system's: Callout, the plan badge,
// the glyph tile of a row, the pairing code field, and the Account & Plan and DuoDeck Pro sections
// (components/Callout, StatusBadge, MacRow, CodeField, AccountCard, ProGate).

// MARK: - Callout

/// What happened and what to do about it, in the place it concerns: a glyph, a sentence or two and
/// at most one action. The text stays `Palette.text`; only the glyph takes the tone.
struct Callout<Action: View>: View {
    enum Tone { case info, warning, success }

    var tone: Tone = .info
    let text: String
    @ViewBuilder var action: () -> Action

    private var symbol: String {
        switch tone {
        case .info: return "info.circle"
        case .warning: return "exclamationmark.triangle.fill"
        case .success: return "checkmark.circle.fill"
        }
    }

    private var glyph: Color {
        switch tone {
        case .info: return Palette.muted
        case .warning: return Palette.warn
        case .success: return Palette.ok
        }
    }

    private var fill: Color {
        switch tone {
        case .info: return Palette.bar
        case .warning: return Palette.warnSoft
        case .success: return Palette.okSoft
        }
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s3) {
            Image(systemName: symbol)
                .foregroundStyle(glyph)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Space.s2) {
                Text(text)
                    .foregroundStyle(Palette.text)
                    .fixedSize(horizontal: false, vertical: true)
                action()
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Palette.accent)
            }
            Spacer(minLength: 0)
        }
        .font(.subheadline)
        .padding(Space.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(fill, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
    }
}

extension Callout where Action == EmptyView {
    init(tone: Tone = .info, text: String) {
        self.init(tone: tone, text: text) { EmptyView() }
    }
}

// MARK: - Plan badge and glyph tile

/// The plan in a capsule: DuoDeck Pro on the accent's soft fill, Free muted. With `lock`, the badge
/// a feature of the plan carries: a lock while the plan is Free, a checkmark once it is Pro.
struct PlanBadge: View {
    let pro: Bool
    /// A feature's badge (ProGate): always says DuoDeck Pro, with the lock or the checkmark.
    var feature = false

    var body: some View {
        HStack(spacing: Space.s1) {
            if feature {
                Image(systemName: pro ? "checkmark" : "lock.fill")
                    .font(.caption2.weight(.bold))
                    .accessibilityHidden(true)
            }
            Text(feature || pro ? "DuoDeck Pro" : "Free")
        }
        .font(.caption.weight(.semibold))
        .padding(.horizontal, Space.s2)
        .padding(.vertical, Space.s1)
        .foregroundStyle(feature || pro ? Palette.accent : Palette.muted)
        .background(feature || pro ? Palette.accentSoft : Palette.control, in: Capsule())
        .accessibilityLabel(feature ? (pro ? "Included in DuoDeck Pro" : "Needs DuoDeck Pro") : (pro ? "DuoDeck Pro" : "Free"))
    }
}

/// The tinted glyph tile at the start of a row.
struct GlyphTile: View {
    let symbol: String
    var muted = false
    var size: CGFloat = ControlSize.iconTile

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.5, weight: .medium))
            .foregroundStyle(muted ? Palette.muted : Palette.accent)
            .frame(width: size, height: size)
            .background(muted ? Palette.control : Palette.accentSoft,
                        in: RoundedRectangle(cornerRadius: Radius.xs, style: .continuous))
            .accessibilityHidden(true)
    }
}

// MARK: - Code field

/// The pairing code as the Mac prints it: 12 digits in three groups of four, over one hidden number
/// pad field. A pasted code is taken with or without spaces. `text` keeps the grouped form
/// ("4829 1355 7208") the pairing calls already take; `complete` runs once the twelfth digit is in.
struct CodeField: View {
    enum Status: Equatable { case normal, error, done }

    @Binding var text: String
    var status: Status = .normal
    var disabled = false
    var complete: () -> Void = {}

    @FocusState private var focused: Bool

    private var digits: [Character] { Array(text.filter { $0.isASCII && $0.isNumber }.prefix(12)) }
    /// The group being typed: the first that is not full.
    private var activeGroup: Int { min(2, digits.count / 4) }

    var body: some View {
        ZStack {
            // The field that takes the keyboard: there, never seen.
            TextField("", text: $text)
                .keyboardType(CodeField.keyboard)
                .textContentType(.oneTimeCode)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($focused)
                .foregroundStyle(.clear)
                .tint(.clear)
                .opacity(0.02)
                .accessibilityLabel("Pairing code")
                .accessibilityValue(digits.isEmpty ? "Empty" : digits.map(String.init).joined(separator: " "))
                .disabled(disabled)
            HStack(spacing: Space.s3) {
                ForEach(0..<3, id: \.self) { group in
                    well(group)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { if !disabled { focused = true } }
            .accessibilityHidden(true)
        }
        .frame(height: 56)
        .onChange(of: text) { old, typed in
            let grouped = CodeField.grouped(typed)
            if grouped != typed { text = grouped; return }
            let count = typed.filter(\.isNumber).count
            if count == 12, old.filter(\.isNumber).count < 12 { complete() }
        }
    }

    private func well(_ group: Int) -> some View {
        let shape = RoundedRectangle(cornerRadius: Radius.sm, style: .continuous)
        let start = group * 4
        let typed = digits.count > start ? String(digits[start..<min(digits.count, start + 4)]) : ""
        let active = focused && status == .normal && group == activeGroup && digits.count < 12
        let edge: Color = {
            switch status {
            case .error: return Palette.warn
            case .done: return Palette.ok
            case .normal: return active ? Palette.accent : Palette.borderControl
            }
        }()
        return HStack(spacing: 0) {
            Text(typed).foregroundStyle(Palette.text)
            Text(String(repeating: "0", count: 4 - typed.count)).foregroundStyle(Palette.muted.opacity(typed.isEmpty ? 1 : 0.55))
        }
        .font(.system(size: 22, weight: .regular, design: .monospaced).monospacedDigit())
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.control, in: shape)
        .overlay(shape.strokeBorder(edge, lineWidth: active || status != .normal ? 2 : 1))
    }

    /// The number pad on a phone; on an iPad the docked keyboard's numbers (the floating number pad
    /// swallows the next tap outside it).
    static var keyboard: UIKeyboardType {
        UIDevice.current.userInterfaceIdiom == .pad ? .numbersAndPunctuation : .numberPad
    }

    /// "4829 1355 7208" as it is typed or pasted: digits only, at most 12, in groups of 4.
    static func grouped(_ text: String) -> String {
        let digits = text.filter { $0.isASCII && $0.isNumber }.prefix(12)
        return stride(from: 0, to: digits.count, by: 4).map { i -> String in
            let start = digits.index(digits.startIndex, offsetBy: i)
            return String(digits[start..<digits.index(start, offsetBy: min(4, digits.count - i))])
        }.joined(separator: " ")
    }

    /// Whether the text holds all 12 digits.
    static func isComplete(_ text: String) -> Bool { text.filter { $0.isASCII && $0.isNumber }.count == 12 }
}

// MARK: - Account & Plan

/// Account & Plan: the one section that knows about the optional Megawebs account and the DuoDeck
/// Pro plan. A standard grouped section, last on Macs and before Disconnect in Settings. Local
/// control never waits on it.
struct AccountSection: View {
    @ObservedObject var client: StreamClient
    /// The Mac a session is connected to, for the line that says where the plan syncs; nil on Macs.
    var mac: String? = nil

    var body: some View {
        Section {
            if let account = client.account {
                LabeledContent {
                    PlanBadge(pro: account.isPro)
                } label: {
                    Text(account.user.email).font(.headline).foregroundStyle(Palette.text)
                }
                Text(account.isPro ? "DuoDeck Pro active · syncs automatically to \(mac ?? "your Mac")."
                                   : "Free local mode active · sign in syncs across your devices.")
                    .font(.subheadline)
                    .foregroundStyle(Palette.muted)
                Button("Refresh") { client.refreshMegawebsAccount() }
                Button("Sign out", role: .destructive) { client.signOutMegawebs() }
                    .foregroundStyle(Palette.danger)
            } else {
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text("Megawebs account").font(.headline).foregroundStyle(Palette.text)
                    Text("Optional. Local control is always free; signing in syncs your plan to your Mac automatically.")
                        .font(.subheadline)
                        .foregroundStyle(Palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button {
                    client.signInWithMegawebs()
                } label: {
                    HStack(spacing: Space.s2) {
                        if client.authWorking { ProgressView().controlSize(.small) }
                        Text(client.authWorking ? "Signing in…" : "Sign in with Megawebs")
                    }
                    .frame(maxWidth: .infinity)
                }
                .prominentAction()
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .disabled(client.authWorking)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }
        } header: {
            Text("Account & Plan")
        } footer: {
            if let error = client.authError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(Palette.warn)
            }
        }
        .textCase(nil)
    }
}

/// DuoDeck Pro: what the plan covers, each feature with the plan badge (a lock while the plan is
/// Free, a checkmark once it is Pro). It lists; it gates nothing. Purchases are off in
/// store/product.json, so there are no plan options and no price here.
struct ProSection: View {
    let account: MegawebsAccountState?

    /// The four features the plan names, by the entitlement's keys.
    static let features: [(key: String, title: String, symbol: String)] = [
        ("remote_access", "Remote Access", "globe"),
        ("virtual_display", "Virtual Display", "display"),
        ("audio_streaming", "Audio Streaming", "speaker.wave.2"),
        ("cloud_device_sync", "Auto Mac Sync", "arrow.triangle.2.circlepath"),
    ]

    var body: some View {
        Section {
            ForEach(Self.features, id: \.key) { feature in
                LabeledContent {
                    PlanBadge(pro: account?.hasFeature(feature.key) ?? false, feature: true)
                } label: {
                    Label(feature.title, systemImage: feature.symbol)
                }
            }
        } header: {
            Text("DuoDeck Pro")
        } footer: {
            Text("Pairing, streaming on your network, the trackpad, keys and shortcuts are free and need no account.")
        }
        .textCase(nil)
    }
}

/// Account & Plan as its own page (pushed from Macs; the trailing page on the open Duo).
struct AccountPlanPage: View {
    @ObservedObject var client: StreamClient

    var body: some View {
        Form {
            ProSection(account: client.account)
            AccountSection(client: client)
        }
        .navigationTitle("Account & Plan")
        .navigationBarTitleDisplayMode(.inline)
    }
}
