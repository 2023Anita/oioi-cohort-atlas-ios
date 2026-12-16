// OiOi Cohort Atlas · b17 extraction progress: a slim bar above the tab bar (iPhone) / at the bottom of the window
// (iPad) while records are extracted in the background, and a detail sheet with the overall progress, each record
// (admission segment) with its step (读页 n/N → 规则 → 大模型 第 k/N 块), quick → full state and the remaining time
// (估算中 until enough is measured), plus a diagnostics section with the measured stage timings.

import SwiftUI
import CohortCore

enum ExtractionText {
    @MainActor static func step(_ j: ExtractionJobProgress) -> String {
        switch j.step {
        case .queued: return L("extract.step.queued")
        case .reading: return LF("extract.step.reading", j.pagesRead, j.pageCount)
        case .rules: return L("extract.step.rules")
        case .quickReady: return L("extract.step.quickReady")
        case .model: return LF("extract.step.model", min(j.modelTotal, j.modelDone + 1), max(1, j.modelTotal))
        case .saving: return L("extract.step.saving")
        case .done:
            if j.error != nil { return L("extract.step.doneModelFailed") }
            if !j.usesModel { return L("extract.step.doneQuick") }
            return j.modelSkippedReason == nil ? L("extract.step.doneFull") : L("extract.step.doneRulesOnly")
        case .failed: return L("extract.step.failed")
        }
    }

    @MainActor static func duration(_ s: Double) -> String {
        let t = max(1, Int(s.rounded()))
        return t < 60 ? LF("extract.eta.seconds", t) : LF("extract.eta.minutes", t / 60, t % 60)
    }

    @MainActor static func eta(_ q: ExtractionQueue) -> String {
        guard let r = q.remainingSeconds else { return L("extract.eta.estimating") }
        return LF("extract.eta.remaining", duration(r))
    }

    static func secs(_ v: Double?) -> String { v.map { String(format: "%.1f s", $0) } ?? "—" }
}

/// The bar: overall progress + current step + remaining time; tap → detail.
struct ExtractionStatusBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let q = model.extraction
        if !q.jobs.isEmpty && (q.isActive || !q.barDismissed) {
            HStack(spacing: 10) {
                Button { q.showDetail = true } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Image(systemName: q.isActive ? "text.viewfinder" : "checkmark.circle.fill")
                                .foregroundStyle(q.isActive ? Theme.accent : Theme.success)
                            Text(q.isActive ? LF("extract.bar.title", q.finishedCount, q.jobs.count) : LF("extract.bar.done", q.jobs.count))
                                .font(Theme.headline).foregroundStyle(Theme.textPrimary).lineLimit(1)
                            Spacer(minLength: 4)
                            if q.isActive {
                                Text(ExtractionText.eta(q)).font(Theme.caption).foregroundStyle(Theme.textSecondary).lineLimit(1)
                                    .accessibilityIdentifier("extract.bar.eta")
                            }
                        }
                        if let c = q.current, q.isActive {
                            Text("\(c.title) · \(ExtractionText.step(c))")
                                .font(Theme.caption).foregroundStyle(Theme.textSecondary).lineLimit(1).truncationMode(.middle)
                                .accessibilityIdentifier("extract.bar.step")
                        }
                        ProgressView(value: q.fraction).tint(q.isActive ? Theme.accent : Theme.success)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("extract.bar")
                if !q.isActive {
                    Button { withAnimation { q.barDismissed = true } } label: {
                        Image(systemName: "xmark").font(.footnote.weight(.semibold)).foregroundStyle(Theme.textSecondary)
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L("extract.bar.close"))
                    .accessibilityIdentifier("extract.bar.close")
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .frame(maxWidth: 560)
            .barSurface()
            .padding(.horizontal, 16)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

/// The detail sheet.
struct ExtractionProgressView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @AppStorage("ca.model.prefixReuse") private var prefixReuse = true
    @State private var diagOpen = false

    var body: some View {
        let q = model.extraction
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(q.isActive ? LF("extract.bar.title", q.finishedCount, q.jobs.count) : LF("extract.bar.done", q.jobs.count))
                                .font(Theme.headline)
                            Spacer()
                            Text("\(Int((q.fraction * 100).rounded())) %").font(Theme.caption.monospacedDigit()).foregroundStyle(Theme.textSecondary)
                        }
                        ProgressView(value: q.fraction).tint(Theme.accent)
                            .accessibilityIdentifier("extract.overall")
                        Text(LF("extract.detail.quickCount", q.quickCount, q.jobs.count))
                            .font(Theme.caption).foregroundStyle(Theme.textSecondary)
                        if q.isActive {
                            Text(ExtractionText.eta(q)).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                                .accessibilityIdentifier("extract.eta")
                        }
                    }
                    .padding(.vertical, 4)
                } footer: {
                    Text(L("extract.detail.footer"))
                }

                Section(L("extract.detail.records")) {
                    ForEach(Array(q.jobs.enumerated()), id: \.element.id) { i, j in
                        JobRow(job: j).accessibilityElement(children: .contain).accessibilityIdentifier("extract.job.\(i)")
                    }
                }

                Section {
                    // A plain full-width button row rather than a DisclosureGroup: the List folded the group's label
                    // (and its id) into its own expand control, which XCUITest found but never saw as hittable
                    // (demo-video 49801325428, iPhone + iPad). The row keeps the chevron look of a disclosure.
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) { diagOpen.toggle() }
                    } label: {
                        HStack {
                            Text(L("extract.diag.title")).font(Theme.body).foregroundStyle(Theme.textPrimary)
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Theme.textTertiary)
                                .rotationEffect(.degrees(diagOpen ? 90 : 0))
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("extract.diag")
                    .accessibilityAddTraits(diagOpen ? .isSelected : [])
                    if diagOpen {
                        Toggle(L("extract.diag.prefixReuse"), isOn: $prefixReuse)
                            .font(Theme.body)
                        if q.recentStages.isEmpty {
                            Text(L("extract.diag.none")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                                .accessibilityIdentifier("extract.diag.none")
                        }
                        ForEach(Array(q.recentStages.enumerated()), id: \.offset) { i, r in
                            StageTable(title: r.title, s: r.stages)
                                .accessibilityElement(children: .combine)
                                .accessibilityIdentifier("extract.diag.stages.\(i)")
                        }
                        Text(LF("extract.diag.rates", ExtractionText.secs(q.rates.secondsPerPage),
                                q.rates.secondsPerUnit.map { String(format: "%.2f s", $0 * 1000) } ?? "—"))
                            .font(Theme.caption).foregroundStyle(Theme.textSecondary)
                    }
                } footer: {
                    Text(L("extract.diag.footer"))
                }
            }
            .navigationTitle(L("extract.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("common.done")) { dismiss() }.accessibilityIdentifier("extract.detail.done")
                }
            }
        }
    }
}

private struct JobRow: View {
    let job: ExtractionJobProgress

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(job.title).font(Theme.body).foregroundStyle(Theme.textPrimary).lineLimit(1).truncationMode(.middle)
            HStack(spacing: 6) {
                Text(ExtractionText.step(job))
                    .font(Theme.caption).foregroundStyle(job.step == .failed ? Theme.critical : Theme.textSecondary)
                    .lineLimit(2)
                    .accessibilityIdentifier("extract.step.\(job.step.rawValue)")
                Spacer(minLength: 4)
                Chip(text: L("extract.mode.quick"), state: job.quickReady || job.isFinished ? .done : (job.step == .queued ? .waiting : .running))
                if job.usesModel {
                    Chip(text: L("extract.mode.full"), state: fullState)
                }
            }
            ProgressView(value: job.fraction).tint(job.step == .failed ? Theme.critical : Theme.accent)
            if let e = job.error, job.step == .failed || job.step == .done {
                Text(e).font(Theme.caption).foregroundStyle(Theme.critical).lineLimit(3)
            }
        }
        .padding(.vertical, 2)
    }

    private var fullState: Chip.Mode {
        switch job.step {
        case .done: return job.modelSkippedReason == nil && job.error == nil ? .done : .skipped
        case .model, .saving: return .running
        case .failed: return .skipped
        default: return .waiting
        }
    }
}

private struct Chip: View {
    enum Mode { case waiting, running, done, skipped }
    let text: String
    let state: Mode

    var body: some View {
        HStack(spacing: 3) {
            switch state {
            case .done: Image(systemName: "checkmark").font(.caption2.weight(.bold))
            case .running: Image(systemName: "circle.dotted").font(.caption2.weight(.bold))
            case .skipped: Image(systemName: "minus").font(.caption2.weight(.bold))
            case .waiting: EmptyView()
            }
            Text(text).font(Theme.overline)
        }
        .padding(.horizontal, 7).padding(.vertical, 3)
        .foregroundStyle(color)
        .background(Capsule().fill(color.opacity(0.12)))
        .fixedSize()
    }

    private var color: Color {
        switch state {
        case .done: Theme.success
        case .running: Theme.accent
        case .skipped, .waiting: Theme.textTertiary
        }
    }
}

private struct StageTable: View {
    let title: String
    let s: ExtractionStages

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(Theme.caption.weight(.semibold)).lineLimit(1).truncationMode(.middle)
            row(LF("extract.diag.read", s.pages), ExtractionText.secs(s.readSeconds))
            row(L("extract.diag.rules"), ExtractionText.secs(s.ruleSeconds))
            row(LF("extract.diag.ruleFields", s.fieldsByRules), ExtractionText.secs(s.ruleFieldSeconds))
            row(L("extract.diag.route"), ExtractionText.secs(s.routeSeconds))
            row(L("extract.diag.quick"), ExtractionText.secs(s.quickReadySeconds))
            if s.modelCalls > 0 {
                row(LF("extract.diag.plan", s.pagesToModel, s.pages, s.modelCalls), "≤ \(s.maxTokensTotal) tok")
                row(LF("extract.diag.model", s.modelCallSeconds.count), ExtractionText.secs(s.modelSeconds))
                if let l = s.modelLoadSeconds { row(L("extract.diag.load"), ExtractionText.secs(l)) }
                if let p = s.prefixReuse { row(L("extract.diag.prefix"), p) }
            }
            row(L("extract.diag.total"), ExtractionText.secs(s.totalSeconds))
        }
        .padding(.vertical, 2)
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack {
            Text(k).font(Theme.caption).foregroundStyle(Theme.textSecondary).lineLimit(2)
            Spacer(minLength: 8)
            Text(v).font(Theme.caption.monospacedDigit()).foregroundStyle(Theme.textPrimary)
        }
    }
}
