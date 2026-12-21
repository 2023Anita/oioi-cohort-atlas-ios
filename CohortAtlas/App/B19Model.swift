// OiOi Cohort Atlas · b19 app glue (proposal-b14-fixes.md A–D, 优化建议 v2 #1–#7).
//  • 核对统一: the 待处理 queue is the one place to review; a patient page / record page opens it narrowed to itself
//    (inboxFilter) or opens the same 核对卡 for one value; confirming keeps the value's provenance and confirms the fact
//    folded into it, with a trace row (saw the original or not) in the audit log;
//  • batch confirm of rule-read, highlighted, agreeing items (ReviewBatch);
//  • who a patient is on an identity-admin device (vault only), privacy mode, and the owner's device becoming the
//    identity admin of a real project by default (once per project; a destroyed table is never re-created by itself);
//  • 恢复 of an excluded observation.

import SwiftUI
import CohortCore
import CohortStore

extension AppModel {
    // MARK: review context

    /// b26: built once per reload (its id indexes too) instead of once per row and per render.
    var reviewContext: ReviewContext {
        // Read the observed sources first, so a view that gets the cached context still updates when they change.
        let s = snapshot
        let dict = labDictionary
        if let c = reviewContextCache, c.rev == dataRevision { return c.ctx }
        let ctx = ReviewContext(fields: s?.fields ?? [], values: s?.values ?? [], labs: s?.labs ?? [],
                                observations: s?.observations ?? [], events: s?.events ?? [], dictionary: dict)
        reviewContextCache = (dataRevision, ctx)
        return ctx
    }

    var reviewThreshold: Double { snapshot?.settings.qc.lowConfidence ?? 0.8 }

    func reviewEvidence(_ item: WorkItem) -> ReviewEvidence? { ReviewEvidence.of(item, in: reviewContext) }

    /// The queue as the 待处理 page shows it (narrowed when opened from a patient / record page).
    var shownQueue: WorkQueue {
        let all = workQueue   // observed first (a cached answer still updates the view when the queue changes)
        guard let f = inboxFilter else { return all }
        // b26: narrowing walks every gap per group; kept until the data or the filter changes.
        if let c = shownQueueCache, c.rev == dataRevision, c.filter == f { return c.queue }
        let q = all.filtered(f)
        shownQueueCache = (dataRevision, f, q)
        return q
    }

    /// Items of the shown review list that may be confirmed together.
    var batchItems: [WorkItem] {
        guard !readOnly else { return [] }
        // b26: checked once per reload and filter (the 待处理 page asked on every render).
        let t = reviewThreshold
        let shown = shownQueue, ctx = reviewContext   // observed sources
        if let c = batchCache, c.rev == dataRevision, c.filter == inboxFilter, c.readOnly == readOnly, c.threshold == t { return c.items }
        let items = ReviewBatch.eligible(shown.review, in: ctx, threshold: t)
        batchCache = (dataRevision, inboxFilter, readOnly, t, items)
        return items
    }

    /// 待处理 narrowed to one patient or one record.
    func openInbox(filter: WorkFilter?) {
        inboxFilter = filter
        openInbox(item: nil, bucket: .review)
    }

    /// Review items (and conflicts) of one patient / record, for its "N 项待核对 →" banner.
    func pendingCount(_ f: WorkFilter) -> Int { workQueue.reviewCount(f) }

    /// A 核对卡 for one research value of a patient (patient page "修改" / tap on a value): the queue's own item when the
    /// value waits for review or is missing, else an ad-hoc item on the stored value (or the empty slot).
    func cardItem(patientId: String, fieldKey: String) -> WorkItem {
        if let i = workQueue.items(nil).first(where: { $0.patientId == patientId && $0.fieldKey == fieldKey }) { return i }
        if let v = currentValue(patientId: patientId, fieldKey: fieldKey) {
            return WorkItem(id: "edit:" + v.id, bucket: .review, subject: .value(v.id), patientId: patientId, fieldKey: fieldKey,
                            documentId: v.sourceDocumentId, confidence: v.confidence)
        }
        return WorkItem(id: "gap:" + patientId + "|" + fieldKey, bucket: .missing, subject: .gap(patientId: patientId, fieldKey: fieldKey),
                        patientId: patientId, fieldKey: fieldKey)
    }

    /// A 核对卡 for one fact on a record page (its queue item when it waits, else an ad-hoc item).
    func cardItem(fact subject: WorkSubject, patientId: String?, documentId: String?) -> WorkItem {
        let all = workQueue.items(nil) + workQueue.otherLabs + workQueue.unusedObservations
        if let i = all.first(where: { $0.subject == subject || $0.linked == subject }) { return i }
        let id: String = switch subject {
        case .lab(let x): "lab:" + x
        case .observation(let x): "obs:" + x
        case .event(let x): "event:" + x
        case .value(let x): "value:" + x
        default: "x:" + NewID.make()
        }
        return WorkItem(id: id, bucket: .review, subject: subject, patientId: patientId, documentId: documentId)
    }

    // MARK: confirming

    /// What a confirmation of an item acts on: its subject and the fact folded into it.
    func reviewTargets(_ item: WorkItem) -> [ReviewTarget] {
        func t(_ s: WorkSubject?) -> ReviewTarget? {
            switch s {
            case .value(let id)?: return .value(id)
            case .lab(let id)?: return .lab(id)
            case .observation(let id)?: return .observation(id)
            case .event(let id)?: return .event(id)
            default: return nil
            }
        }
        return [t(item.subject), t(item.linked)].compactMap { $0 }
    }

    /// The state to put back on 撤销.
    func undoSnapshot(_ targets: [ReviewTarget]) -> [ReviewUndo] {
        targets.compactMap { t in
            switch t {
            case .value(let id): return value(id).map(ReviewUndo.value)
            case .lab(let id): return lab(id).map(ReviewUndo.lab)
            case .observation(let id): return observation(id).map(ReviewUndo.observation)
            case .event(let id): return event(id).map(ReviewUndo.event)
            }
        }
    }

    /// Confirm one item as extracted (value + folded fact), with the 已确认 · 撤销 bar.
    /// `undoable: false` for a 抽检 card: no 已确认 · 撤销 bar — the bar closing a few seconds later moved the card's
    /// buttons under the finger (CI 50069404962: the tap meant for 确认并下一条 landed on 未查), and a spot check is
    /// undone as a whole (the batch's undo), not card by card.
    @discardableResult
    func confirm(_ item: WorkItem, sawOriginal: Bool, batch: Bool = false, undoable: Bool = true,
                 onUndo: (@MainActor () -> Void)? = nil) -> Bool {
        guard let pid = project?.id else { return false }
        let targets = reviewTargets(item)
        guard !targets.isEmpty else { return false }
        let ok = decide(undoSnapshot(targets), message: L("undo.accepted"), seconds: AppModel.fixUndoSeconds, onUndo: onUndo,
                        undoable: undoable) { repo in
            try repo.confirmReview(targets, projectId: pid, actor: self.reviewer, sawOriginal: sawOriginal, batch: batch)
        }
        if ok, let p = item.patientId { recordLastWork(patientId: p, fieldKey: item.fieldKey) }
        return ok
    }

    /// Confirm the rest of a batch together once its spot check passed (trace 批量+抽检). One undo for the whole batch:
    /// `alsoUndo` holds the spot-check cards as they were before (they offer no undo of their own), `total` the count
    /// the bar names.
    @discardableResult
    /// b20 (A27): one bar — "已确认 N 项（抽检 n/n 无误）· 撤销" — kept 30 s (a toast and a separate 10 s undo bar before).
    func confirmBatch(_ items: [WorkItem], alsoUndo: [ReviewUndo] = [], total: Int? = nil, samples: Int? = nil) -> Bool {
        guard let pid = project?.id else { return false }
        let targets = items.flatMap(reviewTargets)
        let previous = undoSnapshot(targets) + alsoUndo
        if previous.isEmpty { return true }
        let n = total ?? items.count
        let message = samples.map { LF("batch.doneAudited", n, $0, $0) } ?? LF("batch.done", n)
        return decide(previous, message: message, seconds: AppModel.batchUndoSeconds) { repo in
            // Confirmed after a spot check of its cards with the original shown.
            if !targets.isEmpty {
                try repo.confirmReview(targets, projectId: pid, actor: self.reviewer, sawOriginal: true, batch: true)
            }
        }
    }

    /// A 抽检 card as it is before it is taken (for the batch's one undo).
    func auditUndoSnapshot(_ item: WorkItem) -> [ReviewUndo] { undoSnapshot(reviewTargets(item)) }

    // MARK: 抽检 (2026-12-17 18:15)

    /// The spot-check cards of a batch: 10 % at random, 3–5 cards (all of a smaller batch).
    func batchAuditRequest() -> FixCardRequest? {
        let all = batchItems
        guard !all.isEmpty else { return nil }
        let sample = ReviewAudit.sample(all)
        return FixCardRequest(items: sample, start: sample.first?.id, context: LF("audit.context", all.count), bucket: .review,
                              audit: BatchAudit(all: all, sample: sample))
    }

    /// Record one spot check in the audit log (export README: 抽检数 / 抽检错误率).
    func logBatchAudit(samples: Int, errors: Int, batch: Int) {
        guard let pid = project?.id else { return }
        try? repository?.logReviewAudit(projectId: pid, actor: reviewer, samples: samples, errors: errors, batch: batch)
    }

    /// A trace row for a value typed / changed on the card.
    func traceSave(patientId: String, fieldKey: String, sawOriginal: Bool) {
        guard let pid = project?.id, let v = currentValue(patientId: patientId, fieldKey: fieldKey) else { return }
        try? repository?.logReviewTrace(entity: "fieldValue", entityId: v.id, projectId: pid, actor: reviewer, sawOriginal: sawOriginal)
    }

    // MARK: observations

    func restoreObservation(_ id: String) {
        perform({ try $0.restoreObservation(id: id, actor: self.reviewer) }, toast: L("obs.restored"))
    }

    /// "已排除 · 王医生 · 12-17 10:20" (from the audit log), or the generic line.
    func exclusionText(_ o: ClinicalObservation) -> String {
        if let a = try? repository?.exclusion(observationId: o.id) {
            return LF("obs.excluded.by", a.actor, a.at.formatted(.dateTime.month().day().hour().minute().locale(AppLanguage.shared.locale)))
        }
        return L("obs.excluded.unknown")
    }

    // MARK: identity

    /// Privacy mode: names and admission numbers masked everywhere (screenshots, screen sharing, demos).
    var privacyMode: Bool {
        get { _ = privacyRevision; return UserDefaults.standard.bool(forKey: "ca.privacyMode") }
        set { UserDefaults.standard.set(newValue, forKey: "ca.privacyMode"); privacyRevision += 1 }
    }

    /// Who each patient is on this identity-admin device (empty elsewhere).
    var identityDisplays: [String: IdentityDisplay] {
        _ = identityRevision
        guard isIdentityAdmin else { return [:] }
        return linker?.displays() ?? [:]
    }

    func identityDisplay(_ patientId: String) -> IdentityDisplay? {
        _ = identityRevision
        guard isIdentityAdmin else { return nil }
        return linker?.display(patientId: patientId)
    }

    /// "张三 · 住院号 SY9000777" (full by default on the admin device; masked in privacy mode); nil when nothing to show.
    func identityLine(_ patientId: String, display: IdentityDisplay? = nil) -> String? {
        guard let d = display ?? identityDisplay(patientId), let name = d.name ?? d.admissionNumbers.last else { return nil }
        let shownName = privacyMode ? IdentityDisplay.maskName(name) : name
        if d.name != nil, let adm = d.admissionNumbers.last {
            return LF("identity.header.full", shownName, privacyMode ? IdentityDisplay.maskNumber(adm) : adm)
        }
        return d.name != nil ? shownName : LF("admission.number", privacyMode ? IdentityDisplay.maskNumber(name) : name)
    }

    /// Short name for one-line notes ("张三" / "张*").
    func identityName(_ patientId: String) -> String? {
        guard let n = identityDisplay(patientId)?.name else { return nil }
        return privacyMode ? IdentityDisplay.maskName(n) : n
    }

    /// The 住院号 of one admission (admin device).
    func admissionNumber(patientId: String, encounterId: String) -> String? {
        _ = identityRevision
        guard isIdentityAdmin, let n = linker?.admissionNumber(patientId: patientId, encounterId: encounterId) else { return nil }
        return privacyMode ? IdentityDisplay.maskNumber(n) : n
    }

    /// Patients matching a name / number search on the admin device.
    func identitySearch(_ query: String) -> Set<String> {
        guard isIdentityAdmin, !query.isEmpty else { return [] }
        return linker?.search(query) ?? []
    }

    /// proposal C: the project owner's device is the identity admin of a real project by default. Done once per project
    /// on this device (destroying the table later is respected); never for demo projects, members or read-only devices,
    /// and never in UI tests unless asked for (-CA_B19_AUTOID).
    func autoEnableIdentityIfOwner() {
        guard let p = project, !p.isDemo, canEnableIdentity, !isIdentityAdmin else { return }
        if AppModel.isUITest && !ProcessInfo.processInfo.arguments.contains("-CA_B19_AUTOID") { return }
        // Hosted unit tests build their own identity tables.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return }
        let key = "ca.identity.autoEnabled.\(p.id)"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        do {
            _ = try IdentityVaults.store.create(projectId: p.id, owner: myAdminRecord)
            identityRevision += 1
            toast = L("identity.autoEnabled")
        } catch {
            // Not fatal: the owner can still turn it on in 项目设置 → 身份对照表.
        }
    }

    /// Turn the identity table on from the patient page (owner, not yet on).
    func enableIdentityHere() {
        guard let p = project, canEnableIdentity, !isIdentityAdmin else { return }
        do {
            _ = try IdentityVaults.store.create(projectId: p.id, owner: myAdminRecord)
            UserDefaults.standard.set(true, forKey: "ca.identity.autoEnabled.\(p.id)")
            identityRevision += 1
            if isIdentityAdmin { LinkageService.resolveInbox(model: self) }
            toast = L("identity.enabled")
        } catch {
            errorMessage = IdentityText.error(error)
        }
    }

    // MARK: designer timing

    var designTiming: DesignTiming {
        get {
            guard let d = UserDefaults.standard.data(forKey: "ca.designer.timing"),
                  let t = try? JSONDecoder().decode(DesignTiming.self, from: d) else { return DesignTiming() }
            return t
        }
        set { if let d = try? JSONEncoder().encode(newValue) { UserDefaults.standard.set(d, forKey: "ca.designer.timing") } }
    }

    /// b20: the designer's own measured reading / writing speeds (its estimate; the extraction speed reads a lot and
    /// writes little, so it under-estimated a design call).
    var designSpeed: DesignSpeed {
        get {
            guard let d = UserDefaults.standard.data(forKey: "ca.designer.speed"),
                  let t = try? JSONDecoder().decode(DesignSpeed.self, from: d) else { return DesignSpeed() }
            return t
        }
        set { if let d = try? JSONEncoder().encode(newValue) { UserDefaults.standard.set(d, forKey: "ca.designer.speed") } }
    }
}

/// One line of a source tag: 规则 / 大模型 · 78% / 导入 / 手动 / 派生.
@MainActor
enum SourceTagText {
    static func text(_ t: SourceTag, confidence: Double?) -> String {
        switch t {
        case .rule: return L("review.tag.rule")
        case .model: return LF("review.tag.model", Int(((confidence ?? 0) * 100).rounded()))
        case .imported: return L("review.tag.imported")
        case .manual: return L("review.tag.manual")
        case .derived: return L("review.tag.derived")
        }
    }

    static func tint(_ t: SourceTag) -> Color {
        switch t {
        case .model: return Theme.suggestion
        case .rule, .derived: return Theme.accent
        case .imported, .manual: return Theme.textSecondary
        }
    }
}
