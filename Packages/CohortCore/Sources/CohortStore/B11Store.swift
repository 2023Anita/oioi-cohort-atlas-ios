// OiOi Cohort Atlas · b11 store: undo of a review decision (the row is put back exactly as it was before the
// decision; the decision and the undo both stay in the audit trail), audit entries for a delete that was confirmed
// and then undone within 10 s, and the last export for the 下一步 board. Nothing here confirms data by itself.

import Foundation
import GRDB
import CohortCore

/// The state of a reviewed row just before the decision, kept by the app for the 10-second undo.
public enum ReviewUndo: Sendable, Hashable {
    case lab(LabResult)
    case event(ClinicalEvent)
    case observation(ClinicalObservation)
    case value(FieldValue)

    public var entity: String {
        switch self {
        case .lab: "labResult"
        case .event: "clinicalEvent"
        case .observation: "observation"
        case .value: "fieldValue"
        }
    }
    public var entityId: String {
        switch self {
        case .lab(let x): x.id
        case .event(let x): x.id
        case .observation(let x): x.id
        case .value(let x): x.id
        }
    }
}

extension CohortRepository {
    /// Undo a review decision: write the row back as it was before (status, value, reviewer and time), re-run the
    /// stay assignment for that patient, and record the undo in the audit trail next to the decision it reverses.
    /// The audit entry of the decision itself is never removed.
    public func undoReview(_ previous: ReviewUndo, projectId: String, actor: String) throws {
        try writer.write { db in
            try self.ensureWritable(db, projectId: projectId)
            let current: String
            let restored: String
            let patientId: String
            switch previous {
            case .lab(let old):
                guard let now = try LabResult.fetchOne(db, key: old.id) else { throw RepositoryError.reviewItemNotFound }
                current = now.reviewStatus.rawValue + " " + now.displayValue + " " + now.unit
                restored = old.reviewStatus.rawValue + " " + old.displayValue + " " + old.unit
                patientId = old.patientId
                try old.update(db)
            case .event(let old):
                guard let now = try ClinicalEvent.fetchOne(db, key: old.id) else { throw RepositoryError.reviewItemNotFound }
                current = now.reviewStatus.rawValue + (now.isIndexEvent ? " index" : "")
                restored = old.reviewStatus.rawValue + (old.isIndexEvent ? " index" : "")
                patientId = old.patientId
                try old.update(db)
            case .observation(let old):
                guard let now = try ClinicalObservation.fetchOne(db, key: old.id) else { throw RepositoryError.reviewItemNotFound }
                current = now.reviewStatus.rawValue
                restored = old.reviewStatus.rawValue
                patientId = old.patientId
                try old.update(db)
            case .value(let old):
                guard let now = try FieldValue.fetchOne(db, key: old.id) else { throw RepositoryError.reviewItemNotFound }
                current = now.reviewStatus.rawValue + " " + (now.value ?? now.missing?.rawValue ?? "")
                restored = old.reviewStatus.rawValue + " " + (old.value ?? old.missing?.rawValue ?? "")
                patientId = old.patientId
                try old.update(db)
            }
            _ = try self.reassign(patientIds: [patientId], db: db)
            try AuditEntry(projectId: projectId, actor: actor, action: .update, entity: previous.entity, entityId: previous.entityId,
                           field: "undo", oldValue: current, newValue: restored, note: "review undone").insert(db)
        }
    }

    /// A delete the person confirmed. It is carried out after the 10-second undo window (or when the app leaves the
    /// foreground); this entry records the request at the moment of confirmation.
    public func logDeleteRequested(projectId: String, entity: String, entityId: String, label: String, actor: String) throws {
        try writer.write { db in
            guard try Project.fetchOne(db, key: projectId) != nil else { return }
            try AuditEntry(projectId: projectId, actor: actor, action: .delete, entity: entity, entityId: entityId,
                           oldValue: label, note: "confirmed; undo window \(Int(UndoWindow.seconds)) s").insert(db)
        }
    }

    /// The same delete, undone inside the window: nothing was removed.
    public func logDeleteUndone(projectId: String, entity: String, entityId: String, label: String, actor: String) throws {
        try writer.write { db in
            guard try Project.fetchOne(db, key: projectId) != nil else { return }
            try AuditEntry(projectId: projectId, actor: actor, action: .update, entity: entity, entityId: entityId,
                           field: "undo", newValue: label, note: "delete undone").insert(db)
        }
    }

    /// Last export of the project and whether anything was recorded after it (for the 下一步 board).
    public func lastExport(projectId: String) throws -> (at: Date, changedSince: Bool)? {
        try writer.read { db in
            guard let e = try AuditEntry.filter(Column("projectId") == projectId && Column("action") == AuditAction.export.rawValue)
                .order(Column("at").desc).fetchOne(db) else { return nil }
            let later = try AuditEntry.filter(Column("projectId") == projectId && Column("at") > e.at
                                              && Column("action") != AuditAction.export.rawValue
                                              && Column("entity") != "syncPackage").fetchCount(db)
            return (e.at, later > 0)
        }
    }
}
