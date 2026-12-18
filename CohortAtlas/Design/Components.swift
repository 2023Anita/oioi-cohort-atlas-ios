// OiOi Cohort Atlas · shared components. Buttons and chips never truncate (b7): a label may scale down slightly,
// then wraps to a second line; rows of actions move to a second line (AdaptiveActionRow) when they do not fit.

import SwiftUI
import CohortCore

struct PrimaryButtonStyle: ButtonStyle {
    var prominent = true
    func makeBody(configuration: Configuration) -> some View {
        PrimaryButtonBody(configuration: configuration, prominent: prominent)
    }
}

/// b20 (A3): a disabled button looks disabled — grey fill, faded text (it looked exactly like an enabled one, so a tap
/// on 确认并下一条 before choosing 原文 / 抽取值 seemed to do nothing).
private struct PrimaryButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let prominent: Bool
    @Environment(\.isEnabled) private var isEnabled
    var body: some View {
        configuration.label
            .font(.system(.subheadline, weight: .semibold))
            .lineLimit(2)
            .minimumScaleFactor(0.85)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 16)
            .frame(minHeight: Theme.buttonHeight)
            .foregroundStyle(!isEnabled ? Theme.textTertiary : (prominent ? Color.white : Theme.accent))
            .background(!isEnabled ? Theme.well : (prominent ? Theme.accentFill : Theme.accentSoft),
                        in: RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous))
            .opacity(configuration.isPressed ? 0.8 : 1)
            .contentShape(Rectangle())
    }
}

struct QuietButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        QuietButtonBody(configuration: configuration)
    }
}

private struct QuietButtonBody: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.isEnabled) private var isEnabled
    var body: some View {
        configuration.label
            .font(.system(.subheadline, weight: .medium))
            .lineLimit(2)
            .minimumScaleFactor(0.85)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 14)
            .frame(minHeight: Theme.buttonHeight - 6)
            .foregroundStyle(isEnabled ? Theme.textPrimary : Theme.textTertiary)
            .background(Theme.well, in: RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous).strokeBorder(Theme.hairline, lineWidth: Theme.hairlineWidth))
            .opacity(configuration.isPressed ? 0.75 : (isEnabled ? 1 : 0.6))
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
    /// b15 polish: false for user content (a project name read 演示 · 胸腔积液 WANG 评分 in the sidebar).
    var uppercase: Bool = true
    var body: some View {
        Text(text).font(Theme.overline).foregroundStyle(Theme.textTertiary).textCase(uppercase ? .uppercase : nil).tracking(0.6)
    }
}

/// Number in SF Mono, tabular.
struct MonoText: View {
    let text: String
    var style: Font.TextStyle = .subheadline
    var weight: Font.Weight = .regular
    var body: some View {
        Text(text.noMidBreak).font(Theme.mono(style, weight: weight)).foregroundStyle(Theme.textPrimary)
            .accessibilityLabel(text)
    }
}

extension View {
    /// b11 fix: iPad paints a selected list row in the dark accent, which hid secondary text (research ID, counts,
    /// completeness). Own row background instead: soft accent when selected, the usual surface otherwise.
    func selectableRowBackground(_ selected: Bool) -> some View {
        listRowBackground(selected ? Theme.accentSoft : Theme.surface)
    }
}

extension String {
    /// b11 fix: research IDs, dates and units ("S01-0001", "2030-03-17 17:46", "U/L") wrap only at spaces, never
    /// inside the token (narrow iPad column showed "S01-000/1", "2030-03/-17"). Hyphens become non-breaking
    /// hyphens and a slash is held by word joiners. Display only: the accessibility label keeps the original text.
    var noMidBreak: String {
        let nbHyphen: String = "\u{2011}"
        let joined: String = "\u{2060}/\u{2060}"
        let step: String = replacingOccurrences(of: "-", with: nbHyphen)
        return step.replacingOccurrences(of: "/", with: joined)
    }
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
            if let caption { Text(caption).font(Theme.caption).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true) }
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
        // One line at its natural width; if even that is wider than the row (German at accessibility sizes,
        // "Nicht zugeordnet" = 325 pt), wrap at the word break. Never "…" (b7).
        ViewThatFits(in: .horizontal) {
            chip(Text(text).lineLimit(1).fixedSize(horizontal: true, vertical: false), radius: 100)
            chip(Text(text).lineLimit(3).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true), radius: 8)
        }
    }
    private func chip<V: View>(_ t: V, radius: CGFloat) -> some View {
        t.font(.system(.caption2, weight: .semibold))
            .padding(.horizontal, 7).padding(.vertical, 3)
            .foregroundStyle(tint)
            .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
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
                .fixedSize()
        }
        .accessibilityElement(children: .combine)
    }
}

/// b20 (A1): a row of the read-only record page that still waits — its status and confidence, no buttons (核对 happens
/// in 待处理 only, reached by "N 项待核对 →" at the top of the page).
struct PendingStatusLine: View {
    let confidence: Double
    var body: some View {
        HStack(spacing: 8) {
            ReviewStatusPill(status: .pending)
            ConfidenceBadge(confidence: confidence)
            Spacer()
        }
    }
}

/// b20 (A20): a model value that is not what the report prints (报告原文 77 → 7.7).
enum LabLiteral {
    static func number(_ s: String) -> Double? {
        let half = String(s.unicodeScalars.map { u -> Character in
            if (0xFF10...0xFF19).contains(u.value) { return Character(UnicodeScalar(u.value - 0xFEE0)!) }
            if u.value == 0xFF0E { return "." }
            return Character(u)
        })
        guard let r = half.range(of: #"-?\d+(\.\d+)?"#, options: .regularExpression) else { return nil }
        return Double(half[r])
    }
    static func differs(_ l: LabResult) -> Bool {
        guard !l.valueRaw.isEmpty, l.valueRaw != l.displayValue else { return false }
        guard let a = number(l.valueRaw), let b = number(l.displayValue) else { return false }
        return abs(a - b) > 1e-9 * max(1, abs(a))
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
    /// b10: the one thing to do next (what appears here, why it is empty, one primary action).
    var actionTitle: String? = nil
    var actionId: String? = nil
    var action: (() -> Void)? = nil
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 30, weight: .light)).foregroundStyle(Theme.textTertiary)
            Text(title).font(Theme.headline).foregroundStyle(Theme.textPrimary).multilineTextAlignment(.center)
            Text(message).font(Theme.body).foregroundStyle(Theme.textSecondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.primary)
                    .padding(.top, 6)
                    .accessibilityIdentifier(actionId ?? "empty.action")
            }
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
    /// Secondary caption under the value ("左侧原文为未平移日期"), instead of a parenthesis that wraps awkwardly.
    var note: String? = nil
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        Group {
            if typeSize.isAccessibilitySize {
                // Accessibility text sizes: value under the key.
                VStack(alignment: .leading, spacing: 2) { keyText; valueText; noteText }
            } else {
                HStack(alignment: .firstTextBaseline) {
                    keyText
                    Spacer(minLength: 12)
                    VStack(alignment: .trailing, spacing: 2) { valueText; noteText }
                }
            }
        }
        .padding(.vertical, 6)
    }
    private var keyText: some View { Text(key).font(Theme.body).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true) }
    @ViewBuilder private var valueText: some View {
        if mono { MonoText(text: value) } else { Text(value).font(Theme.body).foregroundStyle(Theme.textPrimary).multilineTextAlignment(.trailing) }
    }
    @ViewBuilder private var noteText: some View {
        if let note { Text(note).font(Theme.caption).foregroundStyle(Theme.textTertiary).multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true) }
    }
}

/// Status chips + action buttons of a row (review queue, export). One line when everything fits at its natural
/// width; else chips on one line and the buttons right-aligned below; else (accessibility text sizes, long German
/// labels) one item per line. Nothing is truncated.
struct AdaptiveActionRow<Leading: View, Actions: View>: View {
    var spacing: CGFloat = 8
    @ViewBuilder var leading: Leading
    @ViewBuilder var actions: Actions
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: spacing) { leading; Spacer(minLength: spacing); actions }
            VStack(alignment: .leading, spacing: spacing) {
                HStack(spacing: spacing) { leading }
                HStack(spacing: spacing) { Spacer(minLength: 0); actions }
            }
            VStack(alignment: .leading, spacing: spacing) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: spacing) { leading }
                    VStack(alignment: .leading, spacing: 4) { leading }
                }
                VStack(alignment: .leading, spacing: spacing) { actions }
            }
        }
    }
}

extension View {
    /// Segmented when every segment fits at its natural width; otherwise a menu picker (segments would truncate).
    func adaptiveSegmented() -> some View {
        ViewThatFits(in: .horizontal) {
            self.pickerStyle(.segmented).fixedSize(horizontal: true, vertical: false)
            self.pickerStyle(.menu)
        }
    }
}

/// Lab result review row: confidence, "unmapped" chip, 确认 / 修改 / 不采用. Its own view so the hosted layout test
/// (TruncationLayoutTests) measures exactly what the review page shows.
struct LabReviewActions: View {
    let confidence: Double
    var threshold: Double = 0.8
    let unmapped: Bool
    var onAccept: () -> Void = {}
    var onEdit: () -> Void = {}
    var onReject: () -> Void = {}
    var body: some View {
        AdaptiveActionRow {
            ConfidenceBadge(confidence: confidence, threshold: threshold)
            if unmapped { Pill(text: L("review.unmapped"), tint: Theme.caution) }
        } actions: {
            Button(L("review.accept"), action: onAccept).buttonStyle(.primary).editAction().accessibilityIdentifier("lab.accept")
            Button(L("review.edit"), action: onEdit).buttonStyle(.quiet).editAction().accessibilityIdentifier("lab.edit")
            Button(L("review.reject"), action: onReject).buttonStyle(.quiet).editAction().accessibilityIdentifier("lab.reject")
        }
        .controlSize(.small)
    }
}

extension MissingCode {
    @MainActor var localized: String { L("missing.\(rawValue)") }
}

extension FieldDefinition {
    /// Label in the in-app language when an English label exists and the UI is not Chinese.
    @MainActor var displayLabel: String { label(for: AppLanguage.shared.code) }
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

// MARK: b8 — confirmation before anything that deletes data

/// A pending destructive action: what is deleted (title), what it means (message), and the action itself.
/// b11: after the yes, the action waits 10 s behind an undo bar (AppModel.scheduleDelete). `entityId` hides the
/// item meanwhile and, with `entity`, names it in the audit trail; `afterConfirm` runs at once (close a sheet,
/// change the selection); `onUndo` runs when the person undoes. `undoable: false` runs the action at once (model
/// files in Settings: not study data, downloaded again on demand).
struct PendingDelete: Identifiable {
    let id = UUID()
    let title: String
    var message: String? = nil      // nil = L("confirm.delete.message")
    var button: String? = nil       // nil = L("common.delete")
    var entity: String = ""
    var entityId: String? = nil
    var label: String = ""
    /// Audit project when it is not the selected one.
    var auditProjectId: String? = nil
    var undoable = true
    var afterConfirm: (() -> Void)? = nil
    var onUndo: (() -> Void)? = nil
    let action: () -> Void
}

/// Asks before running a PendingDelete (sheet on iPhone, popover-style dialog on iPad), then hands it to the undo
/// window.
struct ConfirmDeleteModifier: ViewModifier {
    @Environment(AppModel.self) private var model
    @Binding var pending: PendingDelete?
    func body(content: Content) -> some View {
        content.confirmationDialog(pending?.title ?? "", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                                   titleVisibility: .visible, presenting: pending) { p in
            Button(p.button ?? L("common.delete"), role: .destructive) {
                pending = nil
                if p.undoable { model.scheduleDelete(p) } else { p.action() }
            }
            Button(L("common.cancel"), role: .cancel) { pending = nil }
        } message: { p in
            Text(p.message ?? L("confirm.delete.message"))
        }
    }
}

extension View {
    func confirmDelete(_ pending: Binding<PendingDelete?>) -> some View {
        modifier(ConfirmDeleteModifier(pending: pending))
    }
}
