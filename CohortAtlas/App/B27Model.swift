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
