// OiOi Cohort Atlas · b27 一键抽取: what the button reads (records not extracted yet, those waiting for a patient) and
// what it does (queue them; 全部重新抽取 queues every record with a patient in re-extraction mode). Both go through the
// one ExtractionQueue, so a run that is already going (an import's automatic extraction, a record's own 抽取) is never
// started twice: records still in work are skipped by the scheduler, and the button is greyed out while it runs.

import Foundation
import CohortCore

extension AppModel {
    var oneTapPlan: OneTapExtractPlan {
        OneTapExtractPlan(documents: snapshot?.documents ?? [], hidden: pendingDeleteIds)
    }

    /// 一键抽取: every record with a patient that has not been extracted yet.
    func oneTapExtract() {
        guard !readOnly, !extraction.isActive, let docs = snapshot?.documents else { return }
        let ids = Set(oneTapPlan.toExtract)
        let todo = docs.filter { ids.contains($0.id) }
        guard !todo.isEmpty else { return }
        DocumentActions.extract(todo, model: self)
    }

    /// 全部重新抽取 (after the person confirmed): every record with a patient, values a person decided left alone.
    func reextractAll() {
        guard !readOnly, !extraction.isActive, let docs = snapshot?.documents else { return }
        let ids = Set(oneTapPlan.all)
        let todo = docs.filter { ids.contains($0.id) }
        guard !todo.isEmpty else { return }
        extraction.enqueue(todo, model: self, reextract: true)
    }
}

// MARK: UI tests (-CA_UITEST_FIXTURE b27 only): what 待处理 holds, read by B27UITests before / after 全部重新抽取.

extension AppModel {
    nonisolated static var b27Probe: Bool { isUITest && launchValue("-CA_UITEST_FIXTURE") == "b27" }

    var b27QueueProbe: String {
        let q = workQueue
        func key(_ i: WorkItem) -> String {
            let who = i.patientId.flatMap { patient($0)?.studyCode } ?? "-"
            let doc = document(i.documentId)?.fileName.prefix(7) ?? "-"
            let what: String
            switch i.subject {
            case .value(let id): what = "v:" + (i.fieldKey ?? "?") + "=" + (value(id)?.value ?? "")
            case .lab(let id): what = "l:" + (lab(id)?.rawName ?? "?") + "=" + (lab(id)?.displayValue ?? "")
            case .event(let id): what = "e:" + (event(id).map { "\($0.kind)" } ?? "?")
            case .observation(let id): what = "o:" + id.prefix(4)
            case .qc(let id): what = "q:" + (qcIssues.first { $0.id == id }.map { "\($0.kind)" } ?? "?")
            case .gap(_, let k): what = "g:" + k
            case .syncConflict: what = "s"
            case .qcGroup(let ids): what = "qg:\(ids.count)"
            }
            return "\(what)@\(who)/\(doc)"
        }
        let docs = (snapshot?.documents ?? []).map { "\($0.fileName.prefix(7)):\($0.extractedAt == nil ? "n" : "y")" }.sorted()
        return "review=\(q.review.count) conflicts=\(q.conflicts.count) labs=\(snapshot?.labs.count ?? 0) events=\(snapshot?.events.count ?? 0) "
            + "values=\(snapshot?.values.count ?? 0) docs=[\(docs.joined(separator: ","))] items=[\(q.review.map(key).sorted().joined(separator: ","))]"
    }
}
