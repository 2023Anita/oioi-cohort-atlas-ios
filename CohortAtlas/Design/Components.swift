// OiOi Cohort Atlas · shared components. Buttons never wrap (one line, slight scale-down allowed).

import SwiftUI
import CohortCore

struct PrimaryButtonStyle: ButtonStyle {
    var prominent = true
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(.subheadline, weight: .semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            .padding(.horizontal, 16)
            .frame(minHeight: Theme.buttonHeight)
            .foregroundStyle(prominent ? Color.white : Theme.accent)
            .background(prominent ? Theme.accent : Theme.accentSoft,
                        in: RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous))
            .opacity(configuration.isPressed ? 0.8 : 1)
            .contentShape(Rectangle())
    }
}

struct QuietButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(.subheadline, weight: .medium))
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            .padding(.horizontal, 14)
            .frame(minHeight: Theme.buttonHeight - 6)
            .foregroundStyle(Theme.textPrimary)
            .background(Theme.well, in: RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous).strokeBorder(Theme.hairline, lineWidth: Theme.hairlineWidth))
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}

extension ButtonStyle where Self == PrimaryButtonStyle {
    static var primary: PrimaryButtonStyle { PrimaryButtonStyle() }
    static var secondary: PrimaryButtonStyle { PrimaryButtonStyle(prominent: false) }
}

extension ButtonStyle where Self == QuietButtonStyle {
    static var quiet: QuietButtonStyle { QuietButtonStyle() }
}

/// Small uppercase-ish section label.
struct Overline: View {
    let text: String
    var body: some View {
        Text(text).font(Theme.overline).foregroundStyle(Theme.textTertiary).textCase(.uppercase).tracking(0.6)
    }
}

/// Number in SF Mono, tabular.
struct MonoText: View {
    let text: String
    var style: Font.TextStyle = .subheadline
    var weight: Font.Weight = .regular
    var body: some View { Text(text).font(Theme.mono(style, weight: weight)).foregroundStyle(Theme.textPrimary) }
}

/// Key figure tile ("24 patients", "61 % complete").
struct StatTile: View {
    let label: String
    let value: String
    var caption: String? = nil
    var tint: Color = Theme.textPrimary
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Overline(text: label)
            Text(value).font(Theme.mono(.title2, weight: .semibold)).foregroundStyle(tint).lineLimit(1).minimumScaleFactor(0.7)
            if let caption { Text(caption).font(Theme.caption).foregroundStyle(Theme.textSecondary).lineLimit(2) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: 14)
    }
}

/// Thin progress bar (completeness, missing rate).
struct Meter: View {
    let fraction: Double
    var tint: Color = Theme.accent
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.well)
                Capsule().fill(tint).frame(width: max(0, min(1, fraction)) * geo.size.width)
            }
        }
        .frame(height: 5)
        .accessibilityValue(Text("\(Int((fraction * 100).rounded())) %"))
    }
}

/// Pill for status / codes.
struct Pill: View {
    let text: String
    var tint: Color = Theme.textSecondary
    var body: some View {
        Text(text)
            .font(.system(.caption2, weight: .semibold))
            .lineLimit(1)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .foregroundStyle(tint)
            .background(tint.opacity(0.12), in: Capsule())
    }
}

/// Confidence of an extracted value: dot + percentage, coloured only below the threshold.
struct ConfidenceBadge: View {
    let confidence: Double
    var threshold: Double = 0.8
    var body: some View {
        let low = confidence < threshold
        HStack(spacing: 4) {
            Circle().fill(low ? Theme.caution : Theme.success).frame(width: 6, height: 6)
            Text("\(Int((confidence * 100).rounded()))%").font(Theme.mono(.caption)).foregroundStyle(low ? Theme.caution : Theme.textSecondary)
        }
        .accessibilityElement(children: .combine)
    }
}

struct ReviewStatusPill: View {
    let status: ReviewStatus
    var body: some View {
        switch status {
        case .pending: Pill(text: L("review.status.pending"), tint: Theme.caution)
        case .accepted: Pill(text: L("review.status.accepted"), tint: Theme.success)
        case .edited: Pill(text: L("review.status.edited"), tint: Theme.accent)
        case .rejected: Pill(text: L("review.status.rejected"), tint: Theme.critical)
        }
    }
}

struct EmptyStateView: View {
    let symbol: String
    let title: String
    let message: String
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 30, weight: .light)).foregroundStyle(Theme.textTertiary)
            Text(title).font(Theme.headline).foregroundStyle(Theme.textPrimary)
            Text(message).font(Theme.body).foregroundStyle(Theme.textSecondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: 360)
        .padding(32)
    }
}

/// The research-tool notice shown on first run, in Settings and at the bottom of exports.
struct ResearchNotice: View {
    var compact = false
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "info.circle").foregroundStyle(Theme.accent)
            VStack(alignment: .leading, spacing: 4) {
                Text(L("notice.research")).font(compact ? Theme.caption : Theme.body).foregroundStyle(Theme.textPrimary)
                if !compact {
                    Text(L("notice.ethics")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                    Text(L("notice.physician")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: 14)
    }
}

/// Field label + mono value row used in detail pages.
struct KeyValueRow: View {
    let key: String
    let value: String
    var mono = false
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(key).font(Theme.body).foregroundStyle(Theme.textSecondary)
            Spacer(minLength: 12)
            if mono { MonoText(text: value) } else { Text(value).font(Theme.body).foregroundStyle(Theme.textPrimary).multilineTextAlignment(.trailing) }
        }
        .padding(.vertical, 6)
    }
}

extension MissingCode {
    @MainActor var localized: String { L("missing.\(rawValue)") }
}

extension FieldDefinition {
    /// Label in the in-app language when an English label exists and the UI is not Chinese.
    @MainActor var displayLabel: String {
        let code = AppLanguage.shared.code
        return (code.hasPrefix("zh") || labelEn.isEmpty) ? label : labelEn
    }
}

/// Fields grouped by their group / sheet, in catalog order.
struct FieldGroup: Identifiable {
    let name: String
    let fields: [FieldDefinition]
    var id: String { name }
}

func groupFields(_ fields: [FieldDefinition]) -> [FieldGroup] {
    var order: [String] = []
    var map: [String: [FieldDefinition]] = [:]
    for f in fields {
        if map[f.group] == nil { order.append(f.group) }
        map[f.group, default: []].append(f)
    }
    return order.map { FieldGroup(name: $0, fields: map[$0] ?? []) }
}
