// OiOi Cohort Atlas · b27 一键抽取 card: on 今天 (under the 待处理 card) and at the top of 病历. One big button with the
// number of records not extracted yet; while a run goes the button is grey and the card shows 第 n/N 份 with a
// progress bar and 取消抽取; when nothing is left it reads 全部已抽取. 全部重新抽取… asks first and says what happens to
// values that were already reviewed (ReextractTargets: decided values are never overwritten).

import SwiftUI
import CohortCore

struct OneTapExtractCard: View {
    enum Style { case today, documents }
    let style: Style
    @Environment(AppModel.self) private var model
    @State private var confirmReextract = false

    var body: some View {
        let plan = model.oneTapPlan
        if !plan.isEmpty {
            if style == .today {
                content(plan).card(padding: 16)
            } else {
                content(plan).padding(.vertical, 4)
            }
        }
    }

    @ViewBuilder private func content(_ plan: OneTapExtractPlan) -> some View {
        let q = model.extraction
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "wand.and.stars").foregroundStyle(Theme.accent)
                Text(L("oneTap.title")).font(Theme.headline).foregroundStyle(Theme.textPrimary)
                Spacer(minLength: 4)
                if q.isActive {
                    Button(L("oneTap.detail")) { q.showDetail = true }
                        .buttonStyle(.borderless)
                        .font(Theme.caption.weight(.semibold))
                        .accessibilityIdentifier("oneTap.detail")
                }
            }
            if q.isActive {
                let pos = OneTapProgress.position(finished: q.finishedCount, total: q.jobs.count)
                Text(LF("oneTap.progress", pos.n, pos.total))
                    .font(Theme.body.weight(.semibold)).foregroundStyle(Theme.textPrimary).monospacedDigit()
                    .accessibilityIdentifier("oneTap.progress")
                ProgressView(value: q.fraction).tint(Theme.accent)
                if style == .today, let c = q.current {
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        Text("\(c.title) · \(ExtractionText.step(c, now: ctx.date))")
                            .font(Theme.caption).foregroundStyle(Theme.textSecondary).lineLimit(1).truncationMode(.middle)
                    }
                }
                HStack(spacing: 10) {
                    Button {} label: { Label(L("oneTap.running"), systemImage: "hourglass").frame(maxWidth: .infinity) }
                        .buttonStyle(.primary).disabled(true)
                        .accessibilityIdentifier("oneTap.button")
                    Button { q.cancelAll(model: model) } label: { Text(L("oneTap.cancel")).frame(maxWidth: .infinity) }
                        .buttonStyle(.secondary).frame(maxWidth: 150)
                        .accessibilityIdentifier("oneTap.cancel")
                }
            } else {
                Text(plan.allExtracted ? LF("oneTap.subtitle.done", plan.extracted) : LF("oneTap.subtitle.pending", plan.toExtract.count))
                    .font(Theme.caption).foregroundStyle(Theme.textSecondary)
                    .accessibilityIdentifier("oneTap.subtitle")
                if plan.allExtracted {
                    Button {} label: { Label(L("oneTap.allDone"), systemImage: "checkmark.circle").frame(maxWidth: .infinity) }
                        .buttonStyle(.primary).disabled(true)
                        .accessibilityIdentifier("oneTap.button")
                } else {
                    Button { model.oneTapExtract() } label: {
                        Label(LF("oneTap.button", plan.toExtract.count), systemImage: "wand.and.stars").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.primary)
                    .accessibilityIdentifier("oneTap.button")
                    .editAction()
                }
                if !plan.all.isEmpty && plan.extracted > 0 {
                    Button { confirmReextract = true } label: {
                        Label(L("oneTap.reextract"), systemImage: "arrow.clockwise").font(Theme.body.weight(.semibold))
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(Theme.accent)
                    .accessibilityIdentifier("oneTap.reextract")
                    .editAction()
                }
                if style == .today && q.lastRunFinished > 0 && !q.jobs.isEmpty && !q.barDismissed {
                    Button { model.openInbox(filter: nil) } label: {
                        Label(LF("oneTap.done", q.lastRunFinished), systemImage: "tray").font(Theme.body.weight(.semibold))
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(Theme.accent)
                    .accessibilityIdentifier("oneTap.toInbox")
                }
            }
            if plan.waitingForPatient > 0 {
                Text(LF("oneTap.waiting", plan.waitingForPatient)).font(Theme.caption).foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("oneTap.waiting")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("oneTap.card")
        .confirmationDialog(LF("oneTap.reextract.title", plan.all.count), isPresented: $confirmReextract, titleVisibility: .visible) {
            Button(LF("oneTap.reextract.confirm", plan.all.count)) { model.reextractAll() }
                .accessibilityIdentifier("oneTap.reextract.confirm")
            Button(L("common.cancel"), role: .cancel) {}
        } message: {
            Text(L("oneTap.reextract.message"))
        }
    }
}
