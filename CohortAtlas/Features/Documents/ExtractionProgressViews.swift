// OiOi Cohort Atlas · b17 extraction progress: a slim bar above the tab bar (iPhone) / at the bottom of the window
// (iPad) while records are extracted in the background, and a detail sheet with the overall progress, each record
// (admission segment) with its step (读页 n/N → 规则 → 大模型 第 k/N 块), quick → full state and the remaining time
// (估算中 until enough is measured), plus a diagnostics section with the measured stage timings.
// b18: the running part shows its phase (加载模型 / 准备 / 读入 / 生成 / 等待回到前台) and the seconds waited; 跳过大模型
// (this record / all) ends the model step and keeps the quick result; diagnostics list each part's end (完成 / 超时 /
// 回前台重试 / 已跳过 / 无响应), its time limit and the number of timeouts and retries.
// b22: the seconds count from the part's start time (TimelineView — they keep moving even when nothing ticks); a part
// that hangs in 准备中 / 等待上一块, or whose watchdog stopped ticking, shows 大模型无响应 · 强制跳过; records whose model
// step is still to be done are 待补全 with 补跑大模型; an unresponsive engine says so at the top.

import SwiftUI
import CohortCore

enum ExtractionText {
    @MainActor static func step(_ j: ExtractionJobProgress, now: Date = Date()) -> String {
        switch j.step {
        case .queued: return L("extract.step.queued")
        case .reading: return LF("extract.step.reading", j.pagesRead, j.pageCount)
        case .rules: return L("extract.step.rules")
        case .quickReady: return L("extract.step.quickReady")
        case .model:
            let k = min(j.modelTotal, j.modelDone + 1), n = max(1, j.modelTotal)
            if let p = j.callPhase {
                // b20: waiting for the previous part / the template designer is its own state, not counted in the limit.
                let shown = p == .waitingForEngine && j.waitingForDesigner ? L("extract.phase.waitingForDesigner") : phase(p)
                return LF("extract.step.modelLive", k, n, shown, duration(ModelStall.shownSeconds(startedAt: j.callStartedAt, fallback: j.callWaited, now: now)))
            }
            return LF("extract.step.model", k, n)
        case .saving: return L("extract.step.saving")
        case .done:
            if j.modelDeferred { return L("extract.step.doneDeferred") }
            if j.error != nil { return L("extract.step.doneModelFailed") }
            if !j.usesModel { return L("extract.step.doneQuick") }
            if j.modelSkippedByUser { return L("extract.step.doneModelSkipped") }
            if j.modelSkippedReason != nil { return L("extract.step.doneRulesOnly") }
            let skipped = j.timeouts + j.busyParts
            if skipped > 0 {
                let answered = (j.stages.modelCallEnds ?? []).contains(.ok)
                return answered ? LF("extract.step.donePartial", skipped) : L("extract.step.doneModelTimeout")
            }
            return L("extract.step.doneFull")
        case .failed: return L("extract.step.failed")
        }
    }

    @MainActor static func phase(_ p: ModelCallPhase) -> String {
        switch p {
        case .waitingForeground: return L("extract.phase.waitingForeground")
        case .waitingForEngine: return L("extract.phase.waitingForEngine")
        case .loading: return L("extract.phase.loading")
        case .preparing: return L("extract.phase.preparing")
        case .prefill: return L("extract.phase.prefill")
        case .generating: return L("extract.phase.generating")
        }
    }

    /// b20 diagnostics line of one native call: "调用 2 · 排队 3.1 s · 建会话 2.0 s · 运行 41 s · 取消后 0.1 s 停 · 重发 1 · 已重置 ·
    /// 模板设计在用".
    @MainActor static func trace(_ n: Int, _ t: ModelCallTrace) -> String {
        let kind: String
        switch t.kind {
        case .extraction: kind = L("extract.trace.kind.extraction")
        case .design: kind = L("extract.trace.kind.design")
        case .deviceTest: kind = L("extract.trace.kind.deviceTest")
        }
        var parts = [LF("extract.trace.call", n, kind)]
        parts.append(LF("extract.trace.queue", secs(t.queueSeconds)))
        if let l = t.loadSeconds { parts.append(LF("extract.trace.load", secs(l))) }
        if let c = t.createSeconds { parts.append(LF("extract.trace.create", secs(c))) }
        if let r = t.runSeconds { parts.append(LF("extract.trace.run", secs(r))) }
        if t.cancelled { parts.append(t.stopSeconds.map { LF("extract.trace.stop", secs($0)) } ?? L("extract.trace.cancelled")) }
        if t.cancelResends > 0 { parts.append(LF("extract.trace.resends", t.cancelResends)) }
        if t.reset { parts.append(L("extract.trace.reset")) }
        if t.designerBusy { parts.append(L("extract.trace.designer")) }
        if let r = t.reaperSeconds { parts.append(LF("extract.trace.reaper", secs(r))) }
        if t.onModelThread == true { parts.append(L("extract.trace.modelThread")) }
        switch t.outcome {
        case "ok": parts.append(L("extract.trace.outcome.ok"))
        case "busy": parts.append(L("extract.trace.outcome.busy"))
        case "error": parts.append(L("extract.trace.outcome.error"))
        default: parts.append(L("extract.trace.outcome.cancelled"))
        }
        return parts.joined(separator: " · ")
    }

    @MainActor static func end(_ e: ModelCallEnd) -> String {
        switch e {
        case .ok: return L("extract.end.ok")
        case .timeout: return L("extract.end.timeout")
        case .suspended: return L("extract.end.suspended")
        case .skipped: return L("extract.end.skipped")
        case .busy: return L("extract.end.busy")
        case .error: return L("extract.end.error")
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

/// b19 (优化建议 v2 #6): the progress is a row at the top of 收集 (and a badge on the 收集 tab), never a floating bar
/// over the content. Overall progress + current step + remaining time; tap → detail; when done, 去核对 opens 待处理.
struct ExtractionStatusBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let _ = B22MainProbe.shared.count("bar")
        let q = model.extraction
        if !q.jobs.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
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
                            } else {
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(Theme.textTertiary)
                            }
                        }
                        if let c = q.current, q.isActive {
                            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                                Text("\(c.title) · \(ExtractionText.step(c, now: ctx.date))")
                                    .font(Theme.caption).foregroundStyle(Theme.textSecondary).lineLimit(1).truncationMode(.middle)
                            }
                            .accessibilityIdentifier("extract.bar.step")
                        }
                        ProgressView(value: q.fraction).tint(q.isActive ? Theme.accent : Theme.success)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("extract.bar")
                if !q.isActive && !q.deferredJobs.isEmpty && !q.engineUnresponsive {
                    // b22 (P6): records whose model step is still to be done (after a force quit / an unresponsive engine).
                    Button { q.resumeDeferred(model: model) } label: {
                        Label(LF("extract.deferred.resumeCount", q.deferredJobs.count), systemImage: "arrow.clockwise")
                            .font(Theme.body.weight(.semibold))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.accent)
                    .accessibilityIdentifier("extract.bar.resume")
                }
                if !q.isActive && model.workQueue.review.count > 0 {
                    Button { model.openInbox(filter: nil) } label: {
                        Label(L("extract.row.review"), systemImage: "tray").font(Theme.body.weight(.semibold))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.accent)
                    .accessibilityIdentifier("extract.row.review")
                }
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("extract.row")
        }
    }
}

/// b19: 收集 tab badge while records are being read ("2/5").
struct ExtractionTabBadge: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        let q = model.extraction
        if q.isActive && !q.jobs.isEmpty {
            Text("\(q.finishedCount)/\(q.jobs.count)")
                .font(.system(size: 10, weight: .bold)).monospacedDigit()
                .foregroundStyle(.white)
                .padding(.horizontal, 5).frame(minWidth: 19, minHeight: 17)
                .background(Theme.accentFill, in: Capsule())
                .fixedSize()
                .accessibilityIdentifier("tab.collect.badge")
        }
    }
}

/// The detail sheet.
struct ExtractionProgressView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @AppStorage("ca.model.prefixReuse") private var prefixReuse = false
    @State private var diagOpen = false

    var body: some View {
        let _ = B22MainProbe.shared.count("sheet")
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
                        if B22MainProbe.enabled {
                            // b22 UI tests only: the queue's inner state and the main-thread probe (read by the test).
                            Text(q.uiTestState).font(.system(size: 1)).foregroundStyle(.clear).frame(height: 1)
                                .accessibilityIdentifier("extract.debug")
                        }
                    }
                    .padding(.vertical, 4)
                } footer: {
                    Text(L("extract.detail.footer"))
                }

                // b22 (P4/P6): engine unresponsive / records 待补全.
                if q.engineUnresponsive || !q.deferredJobs.isEmpty {
                    Section {
                        if q.engineUnresponsive {
                            Label(L("extract.unresponsive.banner"), systemImage: "exclamationmark.triangle")
                                .font(Theme.body).foregroundStyle(Theme.textPrimary)
                                .accessibilityIdentifier("extract.unresponsive")
                        }
                        if !q.deferredJobs.isEmpty {
                            Text(LF("extract.deferred.title", q.deferredJobs.count))
                                .font(Theme.body).foregroundStyle(Theme.textPrimary)
                                .accessibilityIdentifier("extract.deferred")
                            if q.suggestsDeviceTest {
                                Text(L("extract.deferred.deviceTest")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                            }
                            if !q.engineUnresponsive && !q.isActive {
                                Button { q.resumeDeferred(model: model) } label: {
                                    Label(L("extract.deferred.resume"), systemImage: "arrow.clockwise")
                                }
                                .accessibilityIdentifier("extract.resume")
                            }
                        }
                    } footer: {
                        Text(L("extract.deferred.footer"))
                    }
                }

                // b18: 跳过大模型 — this record's model step, or every record's; the quick results stay for review.
                if q.isActive && q.canSkipModel {
                    Section {
                        if let j = q.modelJob {
                            Button { q.skipModel(j.id) } label: {
                                Label(L("extract.skip.current"), systemImage: "forward.end")
                            }
                            .accessibilityIdentifier("extract.skip.current")
                        }
                        Button { q.skipModelForAll() } label: {
                            Label(L("extract.skip.all"), systemImage: "forward.end.alt")
                        }
                        .accessibilityIdentifier("extract.skip.all")
                    } footer: {
                        Text(L("extract.skip.footer"))
                    }
                }

                Section(L("extract.detail.records")) {
                    ForEach(Array(q.jobs.enumerated()), id: \.element.id) { i, j in
                        JobRow(job: j, stallSeconds: q.stallSeconds) { q.forceSkip(j.id) }
                            .accessibilityElement(children: .contain).accessibilityIdentifier("extract.job.\(i)")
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
                        // Only while a part is running (between parts the limit of the next part is not known yet).
                        if let j = q.modelJob, j.callPhase != nil, j.callLimit > 0 {
                            LiveCallRow(job: j)
                                .accessibilityElement(children: .combine)
                                .accessibilityIdentifier("extract.diag.live")
                        }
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
                    Text(L("extract.diag.footer") + "\n" + L("extract.diag.phaseNote"))
                }
            }
            .navigationTitle(L("extract.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    // b20 (A25): the extraction goes on — the button only folds the sheet away.
                    Button(model.extraction.isActive ? L("extract.detail.hide") : L("common.done")) { dismiss() }
                        .accessibilityIdentifier("extract.detail.done")
                }
            }
        }
    }
}

private struct JobRow: View {
    let job: ExtractionJobProgress
    var stallSeconds: Double = ModelStall.defaultStallSeconds
    var forceSkip: () -> Void = {}

    var body: some View {
        // b22 (P5): redrawn every second from the part's start time, so the seconds move and 强制跳过 appears even when
        // nothing else updates the row.
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            content(now: ctx.date)
        }
    }

    private func content(now: Date) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(job.title).font(Theme.body).foregroundStyle(Theme.textPrimary).lineLimit(1).truncationMode(.middle)
            HStack(spacing: 6) {
                Text(ExtractionText.step(job, now: now))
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
            if job.step == .model && !job.modelSkippedByUser,
               ModelStall.offersForceSkip(phase: job.callPhase, phaseSeconds: job.phaseSince.map { now.timeIntervalSince($0) } ?? 0,
                                          lastHeartbeat: job.lastHeartbeat, now: now, stallSeconds: stallSeconds) {
                Button(action: forceSkip) {
                    Label(L("extract.forceSkip"), systemImage: "forward.end.fill")
                        .font(Theme.caption.weight(.semibold))
                }
                .buttonStyle(.borderless)
                .foregroundStyle(Theme.critical)
                .accessibilityIdentifier("extract.forceSkip")
            }
            if let e = job.error, job.step == .failed || job.step == .done {
                Text(e).font(Theme.caption).foregroundStyle(Theme.critical).lineLimit(3)
            }
        }
        .padding(.vertical, 2)
    }

    private var fullState: Chip.Mode {
        switch job.step {
        case .done:
            if job.modelSkippedByUser || job.modelSkippedReason != nil || job.error != nil || job.modelDeferred { return .skipped }
            if job.timeouts + job.busyParts > 0 && !(job.stages.modelCallEnds ?? []).contains(.ok) { return .skipped }
            return .done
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
                if (s.modelTimeouts ?? 0) > 0 || (s.modelRetries ?? 0) > 0 || s.modelSkippedByUser == true {
                    row(LF("extract.diag.timeouts", s.modelTimeouts ?? 0, s.modelRetries ?? 0), s.modelSkippedByUser == true ? L("extract.end.skipped") : "")
                }
                if let ends = s.modelCallEnds, !ends.isEmpty {
                    // Each part: how it ended, its time and its limit.
                    let limits = s.modelCallLimits ?? []
                    ForEach(Array(callRows(ends, limits: limits).enumerated()), id: \.offset) { _, r in
                        row(r.0, r.1)
                    }
                }
                if let traces = s.modelTraces, !traces.isEmpty {
                    // b20: per native call — waited for the previous call, conversation creation, cancel → stop, reset.
                    ForEach(Array(traces.enumerated()), id: \.offset) { i, t in
                        Text(ExtractionText.trace(i + 1, t))
                            .font(Theme.caption.monospacedDigit()).foregroundStyle(Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("extract.diag.trace")
                    }
                }
            }
            if let stuck = s.modelStuckAt, !stuck.isEmpty {
                // b22 (P5): where each part that ended without an answer stood (gate / reaper / load / create / send / cancel).
                row(L("extract.diag.stuck"), stuck.joined(separator: " · "))
            }
            if s.modelDeferred == true { row(L("extract.diag.deferred"), "") }
            row(L("extract.diag.total"), ExtractionText.secs(s.totalSeconds))
        }
        .padding(.vertical, 2)
    }

    /// One line per attempt: 第 k 块 · 完成 → "12.3 s / 上限 96 s". A retried part lists its suspended attempt first.
    @MainActor private func callRows(_ ends: [ModelCallEnd], limits: [Double]) -> [(String, String)] {
        let secs = s.modelAttemptSeconds ?? [], parts = s.modelAttemptParts ?? Array(ends.indices)
        return ends.enumerated().map { i, e in
            let part = i < parts.count ? parts[i] : i
            var value = i < secs.count && e != .busy ? ExtractionText.secs(secs[i]) : ""
            if part < limits.count { value += (value.isEmpty ? "" : " / ") + LF("extract.diag.limit", Int(limits[part].rounded())) }
            return (LF("extract.diag.call", part + 1) + " · " + ExtractionText.end(e), value)
        }
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack {
            Text(k).font(Theme.caption).foregroundStyle(Theme.textSecondary).lineLimit(2)
            Spacer(minLength: 8)
            Text(v).font(Theme.caption.monospacedDigit()).foregroundStyle(Theme.textPrimary)
        }
    }
}

/// b18 diagnostics: the part running now — phase, seconds waited, time limit, timeouts and retries so far.
private struct LiveCallRow: View {
    let job: ExtractionJobProgress

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(job.title).font(Theme.caption.weight(.semibold)).lineLimit(1).truncationMode(.middle)
            Text(LF("extract.diag.live", min(job.modelTotal, job.modelDone + 1), max(1, job.modelTotal),
                    job.callPhase.map { ExtractionText.phase($0) } ?? "—",
                    ExtractionText.duration(ModelStall.shownSeconds(startedAt: job.callStartedAt, fallback: job.callWaited, now: Date())),
                    Int(job.callLimit.rounded())))
                .font(Theme.caption.monospacedDigit()).foregroundStyle(Theme.textPrimary)
            Text(LF("extract.diag.timeouts", job.timeouts + job.busyParts, job.retries))
                .font(Theme.caption).foregroundStyle(Theme.textSecondary)
        }
        .padding(.vertical, 2)
    }
}
