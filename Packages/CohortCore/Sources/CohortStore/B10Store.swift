// OiOi Cohort Atlas · b10 store: the 上手清单 counts, the 待归档 inbox (documents without a patient yet) and
// assigning inbox documents to a patient in one go (audited). Nothing here confirms extracted data.

import Foundation
import GRDB
import CohortCore

extension CohortRepository {
    /// Progress of the six getting-started steps for one project. "Reviewed" counts values a person confirmed,
    /// edited or rejected (audit trail: labs, events, observations), each value once.
    public func onboarding(projectId: String) throws -> OnboardingChecklist {
        try writer.read { db in
            let hasProject = try Project.fetchOne(db, key: projectId) != nil
            let patients = try Patient.filter(Column("projectId") == projectId).fetchCount(db)
            let documents = try Document.filter(Column("projectId") == projectId).fetchCount(db)
            let extracted = try Document.filter(Column("projectId") == projectId && Column("extractedAt") != nil).fetchCount(db)
            let reviewed = try Int.fetchOne(db, sql: """
                SELECT COUNT(DISTINCT entityId) FROM auditEntry WHERE projectId = ? AND (
                  action IN ('verify', 'reject') OR (action = 'update' AND entity = 'labResult'))
                """, arguments: [projectId]) ?? 0
            let exports = try AuditEntry.filter(Column("projectId") == projectId && Column("action") == AuditAction.export.rawValue).fetchCount(db)
            return OnboardingChecklist(hasProject: hasProject, patients: patients, documents: documents,
                                       extractedDocuments: extracted, reviewedValues: reviewed, exports: exports)
        }
    }

    /// 待归档: documents of the project that do not belong to a patient yet (oldest first).
    public func inboxDocuments(projectId: String) throws -> [Document] {
        try writer.read { try Document.filter(Column("projectId") == projectId && Column("patientId") == nil).order(Column("importedAt")).fetchAll($0) }
    }

    /// SHA-256 of every stored document of the project (duplicate check before an import).
    public func documentHashes(projectId: String) throws -> Set<String> {
        try writer.read { Set(try String.fetchAll($0, sql: "SELECT lower(sha256) FROM document WHERE projectId = ?", arguments: [projectId])) }
    }

    /// Give inbox documents to a patient of the same project. Documents that already belong to someone are left
    /// alone (moving extracted facts between patients is not done here). Returns how many were assigned.
    @discardableResult
    public func assignDocuments(ids: [String], patientId: String, actor: String) throws -> Int {
        try writer.write { db in
            guard let patient = try Patient.fetchOne(db, key: patientId) else { throw RepositoryError.patientNotFound }
            try self.ensureWritable(db, projectId: patient.projectId)
            var n = 0
            for id in ids {
                guard var d = try Document.fetchOne(db, key: id) else { continue }
                guard d.projectId == patient.projectId, d.patientId == nil else { continue }
                d.patientId = patientId
                try d.update(db)
                try AuditEntry(projectId: d.projectId, actor: actor, action: .update, entity: "document", entityId: d.id,
                               field: "patientId", oldValue: "", newValue: patient.studyCode, note: "inbox → patient").insert(db)
                n += 1
            }
            if n > 0 { try self.reassign(patientIds: [patientId], db: db) }
            return n
        }
    }
}
