import AppKit
import SwiftUI

/// A single accent for actions and selection; native surfaces and status colors do the rest.
enum DuoDeckHostStyle {
    static let accent = Color(nsColor: NSColor(name: NSColor.Name("DuoDeckAccent")) { appearance in
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            return NSColor(srgbRed: 196.0 / 255, green: 181.0 / 255, blue: 253.0 / 255, alpha: 1)   // #C4B5FD, one accent on every platform
        }
        return NSColor(srgbRed: 109.0 / 255, green: 40.0 / 255, blue: 217.0 / 255, alpha: 1)   // #6D28D9, the mark's violet
    })

    private static func token(_ name: String, light: UInt32, dark: UInt32) -> Color {
        func ns(_ hex: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                    blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
        return Color(nsColor: NSColor(name: NSColor.Name(name)) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? ns(dark) : ns(light)
        })
    }

    /// The design system's status and text tokens (tokens.json): each holds 4.5:1 on a window.
    static let ok = token("DuoDeckOk", light: 0x047857, dark: 0x34d399)
    static let warn = token("DuoDeckWarn", light: 0x9a4b00, dark: 0xffb020)
    static let danger = token("DuoDeckDanger", light: 0xc0271d, dark: 0xff7a70)
    static let muted = token("DuoDeckMuted", light: 0x565e70, dark: 0x98a2b3)
    /// dd-accent-soft: the plan badge's fill.
    static let accentSoft = accent.opacity(0.14)

    /// Summary rows hide the standard model suffix. Details keep the complete stored name.
    static func deviceName(_ name: String) -> String {
        name.replacingOccurrences(of: #" \((iPad|iPhone|iPod)[0-9]+,[0-9]+\)$"#,
                                  with: "", options: .regularExpression)
    }

    static func statusColor(_ state: StatusGlyph.State) -> Color {
        switch state {
        case .attention: warn
        case .streaming, .connected: ok
        case .idle: muted
        }
    }

    static func statusSymbol(_ state: StatusGlyph.State) -> String {
        switch state {
        case .attention: "exclamationmark.circle.fill"
        case .streaming, .connected: "checkmark.circle.fill"
        case .idle: "circle.dotted"
        }
    }
}

/// The menu leads with the Mac's actual state. Branding belongs in the app and window chrome.
struct StatusCard: View {
    let presentation: StatusPresentation

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let name = presentation.advertisedName {
                Text(name)
                    .font(.system(size: 11))
                    .foregroundStyle(DuoDeckHostStyle.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Image(systemName: DuoDeckHostStyle.statusSymbol(presentation.glyph))
                    .foregroundStyle(DuoDeckHostStyle.statusColor(presentation.glyph))
                    .accessibilityHidden(true)
                Text(presentation.header)
                    .font(.system(size: 13, weight: .semibold))
            }
            if let subtitle = presentation.subtitle {
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(DuoDeckHostStyle.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let source = presentation.source { DuoDeckStatusRow(row: source, showDetails: false) }
            ForEach(presentation.devices) { DuoDeckStatusRow(row: $0, showDetails: false) }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(width: 300, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}

struct LiveStatusCard: View {
    let model: AppModel
    var body: some View { StatusCard(presentation: model.presentation) }
}

struct DuoDeckStatusRow: View {
    let row: StatusPresentation.Row
    var showDetails = true

    private var title: String {
        guard !showDetails, row.id != "source" else { return row.title }
        return DuoDeckHostStyle.deviceName(row.title)
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: row.symbol)
                .foregroundStyle(.secondary)
                .frame(width: 17)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let detail = showDetails ? row.detail : row.issue {
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(!showDetails && row.issue != nil ? DuoDeckHostStyle.warn : DuoDeckHostStyle.muted)
                        .monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// The plan in a capsule: DuoDeck Pro in the accent on its soft fill, Free muted (components/StatusBadge).
/// `feature`: the badge a DuoDeck Pro feature carries, a lock while the plan is Free, a checkmark once Pro.
struct PlanBadge: View {
    let pro: Bool
    var feature = false

    var body: some View {
        HStack(spacing: 4) {
            if feature {
                Image(systemName: pro ? "checkmark" : "lock.fill").font(.system(size: 9, weight: .bold)).accessibilityHidden(true)
            }
            Text(feature || pro ? "DuoDeck Pro" : "Free")
        }
        .font(.caption.weight(.semibold))
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .foregroundStyle(feature || pro ? DuoDeckHostStyle.accent : DuoDeckHostStyle.muted)
        .background(feature || pro ? DuoDeckHostStyle.accentSoft : Color.secondary.opacity(0.14), in: Capsule())
        .accessibilityLabel(feature ? (pro ? "Included in DuoDeck Pro" : "Needs DuoDeck Pro") : (pro ? "DuoDeck Pro" : "Free"))
    }
}
