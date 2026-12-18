// OiOi Cohort Atlas · b11: the 下一步 board on the overview — values waiting for review, the variable with the most
// unexplained gaps, and the last export — each with a button straight to its page. It only opens pages; it never
// confirms, fills or exports anything by itself.

import SwiftUI
import CohortCore

struct NextStepBoardView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let b = model.nextStepBoard
        VStack(alignment: .leading, spacing: 0) {
            Overline(text: L("next.title")).padding(.bottom, 8)
                .accessibilityIdentifier("next.board")
            ForEach(Array(b.ordered.enumerated()), id: \.element) { i, item in
                if i > 0 { Divider().overlay(Theme.hairline) }
                row(item, board: b)
            }
            // b13 (P0-1): days since the last whole-library backup (the library is not in iCloud / Finder backups).
            if model.hasStudyData {
                Divider().overlay(Theme.hairline)
                backupRow
            }
        }
        .card()
    }

    @ViewBuilder private var backupRow: some View {
        let last = model.lastBackupAt
        let hot = LibraryBackup.reminderDue(lastBackup: last, hasStudyData: true)
        let detail: String = LibraryBackup.daysSince(last).map { LF("next.backup.days", $0) } ?? L("next.backup.never")
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 12) {
                label(symbol: "externaldrive.badge.timemachine", title: L("next.backup.title"), detail: detail, hot: hot)
                Spacer(minLength: 8)
                backupButton(hot: hot)
            }
            VStack(alignment: .leading, spacing: 8) {
                label(symbol: "externaldrive.badge.timemachine", title: L("next.backup.title"), detail: detail, hot: hot)
                backupButton(hot: hot)
            }
        }
        .padding(.vertical, 10)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("next.backup.row")
    }

    private func backupButton(hot: Bool) -> some View {
        Button(L("next.backup.action")) { model.showBackup = true }
            .buttonStyle(PrimaryButtonStyle(prominent: hot))
            .accessibilityIdentifier("next.backup")
    }

    private struct RowText { let symbol, title, detail, action: String; let section: ProjectSection }

    private func text(_ item: NextStepBoard.Item, _ b: NextStepBoard) -> RowText {
        switch item {
        case .review:
            return RowText(symbol: "checkmark.rectangle.stack", title: L("next.review.title"),
                           detail: b.pendingReview > 0 ? LF("next.review.count", b.pendingReview) : L("next.review.none"),
                           action: L("next.review.action"), section: .review)
        case .missing:
            return RowText(symbol: "chart.bar.xaxis", title: L("next.missing.title"),
                           detail: b.topMissingKey != nil ? LF("next.missing.text", b.topMissingLabel, b.topMissingCount) : L("next.missing.none"),
                           action: L("next.missing.action"), section: .missing)
        case .export:
            var detail = L("next.export.never")
            if let d = b.lastExportAt {
                let when = d.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(Locale(identifier: AppLanguage.shared.code)))
                var text: String = LF("next.export.last", when)
                if b.changedSinceExport {
                    text += " · "
                    text += L("next.export.changed")
                }
                detail = text
            }
            return RowText(symbol: "square.and.arrow.up", title: L("next.export.title"), detail: detail,
                           action: L("next.export.action"), section: .export)
        }
    }

    @ViewBuilder private func row(_ item: NextStepBoard.Item, board b: NextStepBoard) -> some View {
        let hot = b.needsAttention(item)
        let t = text(item, b)
        let symbol = t.symbol, title = t.title, detail = t.detail, action = t.action, section = t.section
        // Text and button side by side; stacked at large text sizes (ViewThatFits), so nothing is cut off.
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 12) {
                label(symbol: symbol, title: title, detail: detail, hot: hot)
                Spacer(minLength: 8)
                button(action, item: item, section: section, hot: hot)
            }
            VStack(alignment: .leading, spacing: 8) {
                label(symbol: symbol, title: title, detail: detail, hot: hot)
                button(action, item: item, section: section, hot: hot)
            }
        }
        .padding(.vertical, 10)
    }

    private func label(symbol: String, title: String, detail: String, hot: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(hot ? Theme.caution : Theme.textTertiary).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Theme.headline).foregroundStyle(Theme.textPrimary).fixedSize(horizontal: false, vertical: true)
                Text(detail).font(Theme.body).foregroundStyle(hot ? Theme.textPrimary : Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func button(_ title: String, item: NextStepBoard.Item, section: ProjectSection, hot: Bool) -> some View {
        Button(title) {
            // b20 (A12): 核对 and 缺失 open their 待处理 segment (the sidebar pages are folded into it).
            switch section {
            case .review: model.openInbox(bucket: .review)
            case .missing: model.openInbox(bucket: .missing)
            default: model.section = section
            }
        }
            .buttonStyle(PrimaryButtonStyle(prominent: hot))
            .accessibilityIdentifier("next.\(item.rawValue)")
    }
}
