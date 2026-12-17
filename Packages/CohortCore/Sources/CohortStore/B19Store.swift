// OiOi Cohort Atlas · b19 store (proposal-b14-fixes.md A / C / D, 优化建议 v2 #1 #3 #5 #7):
//  • confirming from the 核对卡 (one item, or a batch of rule-read items): a research value keeps its provenance (origin,
//    source fact, page / box) and becomes accepted; the fact it was taken from is accepted with it; every confirmation
//    leaves a trace row in the audit log (who, when, whether the original page was on screen, batch or single);
//  • 恢复: an excluded (rejected) observation goes back to waiting for review;
//  • the review trace for the export README;
//  • the identity-admin device's display of who a patient is (vault only).

import Foundation
import GRDB
import CohortCore

/// What a confirmation acts on (the subject of a queue item and the fact folded into it).
public enum ReviewTarget: Sendable, Hashable {
    case value(String), lab(String), observation(String), event(String)
}

extension CohortRepository {
    /// Confirm items as extracted. A value is accepted with its provenance kept; a derived value is accepted through
    /// the fact it was derived from (derivations run afterwards). Writes one trace row per target.
    public func confirmReview(_ targets: [ReviewTarget], projectId: String, actor: String, sawOriginal: Bool, batch: Bool) throws {
        var labIds: [String] = [], obsIds: [String] = [], eventIds: [String] = [], valueIds: [String] = []
        for t in targets {
            switch t {
            case .value(let id): valueIds.append(id)
            case .lab(let id): labIds.append(id)
            case .observation(let id): obsIds.append(id)
            case .event(let id): eventIds.append(id)
            }
        }
        for id in labIds { try review(labId: id, decision: .accept, actor: actor, projectId: projectId) }
        for id in obsIds { try reviewObservation(id: id, accept: true, actor: actor) }
        for id in eventIds { try reviewEvent(id: id, accept: true, actor: actor, projectId: projectId) }
        try writer.write { db in
            try self.ensureWritable(db, projectId: projectId)
            for id in valueIds {
                guard var v = try FieldValue.fetchOne(db, key: id), v.reviewStatus == .pending else { continue }
                v.reviewStatus = .accepted
                v.updatedAt = Date()
                try v.update(db)
                try AuditEntry(projectId: projectId, actor: actor, action: .verify, entity: "fieldValue", entityId: v.id, field: v.fieldKey,
                               newValue: v.value ?? v.missing?.rawValue ?? "").insert(db)
            }
            for t in targets {
                let (entity, id): (String, String) = switch t {
                case .value(let i): ("fieldValue", i)
                case .lab(let i): ("labResult", i)
                case .observation(let i): ("observation", i)
                case .event(let i): ("clinicalEvent", i)
                }
                try AuditEntry(projectId: projectId, actor: actor, action: .verify, entity: entity, entityId: id,
                               note: ReviewTrace.note(sawOriginal: sawOriginal, batch: batch)).insert(db)
            }
        }
        if !labIds.isEmpty || !obsIds.isEmpty { try runDerivations(projectId: projectId, actor: "rule") }
    }

    /// A trace row for a value a person typed or changed on the 核对卡 (the save itself is `setValue`).
    public func logReviewTrace(entity: String, entityId: String, projectId: String, actor: String, sawOriginal: Bool) throws {
        try writer.write { db in
            try AuditEntry(projectId: projectId, actor: actor, action: .verify, entity: entity, entityId: entityId,
                           note: ReviewTrace.note(sawOriginal: sawOriginal, batch: false)).insert(db)
        }
    }

    /// One spot check of a batch (抽检): how many cards were checked, how many were changed / not taken, the batch size.
    public func logReviewAudit(projectId: String, actor: String, samples: Int, errors: Int, batch: Int) throws {
        try writer.write { db in
            try AuditEntry(projectId: projectId, actor: actor, action: .verify, entity: "reviewBatch", entityId: NewID.make(),
                           note: ReviewTrace.auditNote(samples: samples, errors: errors, batch: batch)).insert(db)
        }
    }

    /// The review trace of a project (export README, 核对留痕).
    public func reviewTrace(projectId: String) throws -> ReviewTrace {
        let rows = try writer.read { db in
            try AuditEntry.filter(Column("projectId") == projectId && Column("action") == AuditAction.verify.rawValue
                                  && (Column("note").like("b19 review%") || Column("note").like("b19 audit%"))).fetchAll(db)
        }
        return ReviewTrace.from(rows)
    }

    /// 恢复: an excluded observation waits for review again.
    public func restoreObservation(id: String, actor: String) throws {
        try writer.write { db in
            guard var o = try ClinicalObservation.fetchOne(db, key: id), o.reviewStatus == .rejected else { return }
            try self.ensureWritable(db, patientId: o.patientId)
            o.reviewStatus = .pending
            o.verifiedBy = nil; o.verifiedAt = nil
            try o.update(db)
            if let pid = try projectId(patientId: o.patientId, db: db) {
                try AuditEntry(projectId: pid, actor: actor, action: .update, entity: "observation", entityId: id,
                               field: "reviewStatus", oldValue: "rejected", newValue: "pending", note: "b19 restore").insert(db)
            }
        }
    }

    /// Who excluded an observation and when (from the audit log), for "已排除 · 张医生 · 12-17 10:20".
    public func exclusion(observationId: String) throws -> AuditEntry? {
        try writer.read { db in
            try AuditEntry.filter(Column("entity") == "observation" && Column("entityId") == observationId
                                  && Column("action") == AuditAction.reject.rawValue).order(Column("at").desc).fetchOne(db)
        }
    }
}

extension IdentityLinker {
    /// Who a patient is on this identity-admin device (nil elsewhere, or when nothing was read for them).
    public func display(patientId: String) -> IdentityDisplay? { (try? vault())?.display(patientId: patientId) }

    /// The 住院号 read for one admission of a patient.
    public func admissionNumber(patientId: String, encounterId: String) -> String? {
        (try? vault())?.admissionNumber(patientId: patientId, encounterId: encounterId)
    }

    /// Patients whose name / 住院号 / 病案号 match (identity-admin search).
    public func search(_ query: String) -> Set<String> { Set((try? vault())?.search(query) ?? []) }

    /// Every display of the table at once (patient list).
    public func displays() -> [String: IdentityDisplay] {
        guard let v = try? vault() else { return [:] }
        var out: [String: IdentityDisplay] = [:]
        for (k, row) in v.patients { if let d = row.display { out[k] = d } }
        return out
    }

    /// The display a pending record would bring (the inbox / 再上传 note: 已归到 DEMO-004（张**）).
    public func pendingDisplay(documentId: String) -> IdentityDisplay? { (try? vault())?.pending[documentId]?.probe.display }
}
