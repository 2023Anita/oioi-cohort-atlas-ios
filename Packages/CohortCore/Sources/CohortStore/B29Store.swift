// OiOi Cohort Atlas · b29: delete a patient together with everything stored for them.
//
// Before b29 a patient could not be deleted at all (no swipe, no menu, no store call): a patient added by mistake —
// e.g. one typed in with a name and no 住院号, 0 %, no records — stayed in the list for good. Now a patient goes with:
//   • every record (病历) filed to them, each exactly as a b28 record delete (facts and values read from it, audited
//     "来源病历已删除"; the stored PDF and its redacted copy are returned for the caller to remove);
//   • the rest of their rows: admissions, ward stays, specimens, lab rows, events, observations and research values
//     (typed by hand, imported from a spreadsheet, derived) — through the patient's foreign keys (cascade). Values a
//     person confirmed, changed or typed, and decided facts, get an audit line each "patient deleted · 患者已删除"
//     with their old value; one summary line names the numbers (never a name or a 住院号: the audit is shared);
//   • open department-space conflicts about any of these rows (settled as "patientDeleted").
// The identity row (name, 住院号 fingerprints, original file names) lives in the encrypted vault on the
// identity-admin device, not here: the app drops it with `IdentityLinker.forgetDeleted()` right after the delete,
// and members' admin devices do the same when the delete reaches them by sync.
//
// Sync: every row removed leaves a tombstone (SyncStore.scan), so members delete the patient on the next exchange.
// A copy of the patient or of one of their rows from a member who has not heard of the delete yet is stale here
// (the patient does not come back), and a member's own change to a row of the patient gives way to the delete
// without a conflict card — the same rules as b28 for records.

import Foundation
import GRDB
import CohortCore

/// What deleting one patient takes with it (the confirmation names these numbers).
public struct PatientDeletionImpact: Sendable, Hashable {
    public var patientId: String
    public var studyCode: String
    /// Records (病历) filed to the patient.
    public var documents: Int
    /// Lab rows, events and observations of the patient.
    public var facts: Int
    /// Research values of the patient (any state; derived values are not counted — they are recomputed).
    public var values: Int
    /// Values / facts still waiting for review.
    public var pending: Int
    /// Values / facts a person confirmed, changed or typed, and spreadsheet imports (a value and the fact it was
    /// taken from count once).
    public var decided: Int
    /// Open department-space conflicts about the patient's rows.
    public var conflicts: Int

    public init(patientId: String, studyCode: String = "", documents: Int = 0, facts: Int = 0, values: Int = 0, pending: Int = 0,
                decided: Int = 0, conflicts: Int = 0) {
        self.patientId = patientId; self.studyCode = studyCode; self.documents = documents; self.facts = facts; self.values = values
        self.pending = pending; self.decided = decided; self.conflicts = conflicts
    }
}

/// The outcome of a patient delete: the numbers, the records that went, and the files the caller removes.
public struct PatientDeletion: Sendable, Hashable {
    public var impact: PatientDeletionImpact
    public var documentIds: [String]
    /// Stored file paths no other record uses any more.
    public var filePaths: [String]
    /// sha256 of files no other record has (their cached redacted copies go too).
    public var fileHashes: [String]
}

extension CohortRepository {
    /// The audit note written for every decided value / fact removed with its patient.
    public static let patientDeletedNote = "patient deleted · 患者已删除"

    private struct PatientRows {
        var documents: [Document] = []
        var labs: [LabResult] = []
        var events: [ClinicalEvent] = []
        var observations: [ClinicalObservation] = []
        var values: [FieldValue] = []
        var rowIds: Set<String> = []
    }

    private func patientRows(_ p: Patient, db: Database) throws -> PatientRows {
        var r = PatientRows()
        r.documents = try Document.filter(Column("patientId") == p.id).fetchAll(db)
        r.labs = try LabResult.filter(Column("patientId") == p.id).fetchAll(db)
        r.events = try ClinicalEvent.filter(Column("patientId") == p.id).fetchAll(db)
        r.observations = try ClinicalObservation.filter(Column("patientId") == p.id).fetchAll(db)
        r.values = try FieldValue.filter(Column("patientId") == p.id && Column("origin") != CollectionMethod.derived.rawValue).fetchAll(db)
        var ids = Set([p.id])
        ids.formUnion(r.documents.map(\.id)); ids.formUnion(r.labs.map(\.id)); ids.formUnion(r.events.map(\.id))
        ids.formUnion(r.observations.map(\.id))
        for table in ["encounter", "transfer", "specimen"] {
            ids.formUnion(try String.fetchAll(db, sql: "SELECT id FROM \(table) WHERE patientId = ?", arguments: [p.id]))
        }
        r.rowIds = ids
        return r
    }

    private static func decided(_ s: ReviewStatus) -> Bool { s == .accepted || s == .edited }

    /// A value a person stands behind: confirmed, changed, typed by hand, or imported from their spreadsheet.
    private static func decided(_ v: FieldValue) -> Bool {
        decided(v.reviewStatus) || ((v.origin == .manual || v.origin == .imported) && v.reviewStatus != .rejected)
    }

    private func patientImpact(_ p: Patient, _ r: PatientRows, db: Database) throws -> PatientDeletionImpact {
        var out = PatientDeletionImpact(patientId: p.id, studyCode: p.studyCode, documents: r.documents.count,
                                        facts: r.labs.count + r.events.count + r.observations.count, values: r.values.count)
        var decidedFacts = Set(r.labs.filter { Self.decided($0.reviewStatus) }.map(\.id))
            .union(r.events.filter { Self.decided($0.reviewStatus) }.map(\.id))
            .union(r.observations.filter { Self.decided($0.reviewStatus) }.map(\.id))
        var pendingFacts = Set(r.labs.filter { $0.reviewStatus == .pending }.map(\.id))
            .union(r.events.filter { $0.reviewStatus == .pending }.map(\.id))
            .union(r.observations.filter { $0.reviewStatus == .pending }.map(\.id))
        for v in r.values {
            if Self.decided(v) { out.decided += 1 } else if v.reviewStatus == .pending { out.pending += 1 }
            if let f = v.sourceFactId { decidedFacts.remove(f); pendingFacts.remove(f) }
        }
        out.decided += decidedFacts.count
        out.pending += pendingFacts.count
        out.conflicts = try patientConflicts(p, r, db: db).count
        return out
    }

    private func patientConflicts(_ p: Patient, _ r: PatientRows, db: Database) throws -> [SyncConflict] {
        guard let space = try SyncSpace.filter(Column("projectId") == p.projectId).fetchOne(db) else { return [] }
        let open = try SyncConflict.filter(Column("spaceId") == space.id && Column("resolvedAt") == nil).fetchAll(db)
        return open.filter { c in
            if c.entity == "fieldValue" { return c.key.hasPrefix(p.id + "|") }
            return r.rowIds.contains(c.key)
        }
    }

    /// What deleting the patient would take with it (for the confirmation). nil when the patient is gone.
    public func patientDeletionImpact(id: String) throws -> PatientDeletionImpact? {
        try writer.read { db in
            guard let p = try Patient.fetchOne(db, key: id) else { return nil }
            return try patientImpact(p, try patientRows(p, db: db), db: db)
        }
    }

    /// Records filed to the patient (the app checks none of them is being extracted before the delete).
    public func documentIds(patientId: String) throws -> [String] {
        try writer.read { try String.fetchAll($0, sql: "SELECT id FROM document WHERE patientId = ?", arguments: [patientId]) }
    }

    /// Delete a patient and everything stored for them (see the top of this file). Read-only members cannot.
    /// Derived values are recomputed afterwards. Returns nil when the patient was already gone.
    @discardableResult
    public func deletePatientWithData(id: String, actor: String, now: Date = Date()) throws -> PatientDeletion? {
        let result: (PatientDeletion, String)? = try writer.write { db in
            guard let p = try Patient.fetchOne(db, key: id) else { return nil }
            try self.ensureWritable(db, projectId: p.projectId)
            let docs = try Document.filter(Column("patientId") == p.id).fetchAll(db)
            let impact = try removePatientWithData(p, db: db, actor: actor, now: now, note: "patient deleted with their data · 患者及其数据已删除")
            var paths: [String] = [], hashes: [String] = []
            for d in docs {
                if !d.storedPath.isEmpty, !paths.contains(d.storedPath),
                   try Document.filter(Column("storedPath") == d.storedPath).fetchCount(db) == 0 { paths.append(d.storedPath) }
                if !d.sha256.isEmpty, !hashes.contains(d.sha256),
                   try Document.filter(Column("sha256") == d.sha256).fetchCount(db) == 0 { hashes.append(d.sha256) }
            }
            return (PatientDeletion(impact: impact, documentIds: docs.map(\.id), filePaths: paths, fileHashes: hashes), p.projectId)
        }
        guard let (deletion, pid) = result else { return nil }
        _ = try runDerivations(projectId: pid, actor: "rule")
        return deletion
    }

    /// The patient row and everything of theirs, inside one transaction (also used when a member's delete arrives
    /// by sync: rows this device changed meanwhile go too — delete wins).
    @discardableResult
    func removePatientWithData(_ p: Patient, db: Database, actor: String, now: Date, note summaryNote: String) throws -> PatientDeletionImpact {
        let r = try patientRows(p, db: db)
        let impact = try patientImpact(p, r, db: db)
        let conflicts = try patientConflicts(p, r, db: db)
        // Records first, each as a b28 record delete (its facts and values, audited "来源病历已删除").
        for d in r.documents {
            try removeDocumentWithData(d, db: db, actor: actor, now: now, note: "record deleted with its patient · 随患者删除")
        }
        // What is left of the patient: decided values (typed, imported, confirmed, changed) and decided facts are
        // audited one by one with their old value; pending ones are counted in the summary line.
        let note = Self.patientDeletedNote
        for v in try FieldValue.filter(Column("patientId") == p.id && Column("origin") != CollectionMethod.derived.rawValue).fetchAll(db)
        where Self.decided(v) {
            try AuditEntry(projectId: p.projectId, at: now, actor: actor, action: .delete, entity: "fieldValue", entityId: v.id, field: v.fieldKey,
                           oldValue: v.value ?? v.missing?.rawValue ?? "", note: note + " · \(v.origin.rawValue) · \(v.reviewStatus.rawValue)").insert(db)
        }
        for l in try LabResult.filter(Column("patientId") == p.id).fetchAll(db) where Self.decided(l.reviewStatus) {
            try AuditEntry(projectId: p.projectId, at: now, actor: actor, action: .delete, entity: "labResult", entityId: l.id, field: l.rawName,
                           oldValue: l.displayValue + (l.unit.isEmpty ? "" : " " + l.unit), note: note + " · \(l.reviewStatus.rawValue)").insert(db)
        }
        for e in try ClinicalEvent.filter(Column("patientId") == p.id).fetchAll(db) where Self.decided(e.reviewStatus) {
            try AuditEntry(projectId: p.projectId, at: now, actor: actor, action: .delete, entity: "clinicalEvent", entityId: e.id, field: e.kind.rawValue,
                           oldValue: e.name, note: note + " · \(e.reviewStatus.rawValue)").insert(db)
        }
        for o in try ClinicalObservation.filter(Column("patientId") == p.id).fetchAll(db) where Self.decided(o.reviewStatus) {
            try AuditEntry(projectId: p.projectId, at: now, actor: actor, action: .delete, entity: "observation", entityId: o.id, field: "\(o.itemId)",
                           oldValue: o.valueRaw, note: note + " · \(o.reviewStatus.rawValue)").insert(db)
        }
        for var c in conflicts where c.resolvedAt == nil {
            // A record's own conflicts were settled above as sourceDeleted.
            if let fresh = try SyncConflict.fetchOne(db, key: c.id), fresh.resolvedAt != nil { continue }
            c.resolvedAt = now; c.resolution = "patientDeleted"; try c.update(db)
        }
        // The patient row: admissions, stays, specimens, facts and values follow by their foreign keys (cascade).
        _ = try Patient.deleteOne(db, key: p.id)
        // Never a name or a 住院号 here: the audit is shared with the department space.
        try AuditEntry(projectId: p.projectId, at: now, actor: actor, action: .delete, entity: "patient", entityId: p.id, field: p.studyCode,
                       oldValue: "\(p.sex.rawValue)\(p.birthYear.map { ", \($0)" } ?? "")",
                       note: summaryNote + ": records \(impact.documents), facts \(impact.facts), values \(impact.values), pending \(impact.pending), confirmed/changed \(impact.decided), conflicts \(impact.conflicts)").insert(db)
        return impact
    }

    /// Patients of the project known to be deleted: by this device or a member (the shared audit line, or the
    /// space's tombstone) and no longer here. Used to drop their identity rows on identity-admin devices — never
    /// "every patient not here yet" (a table restored on a new device before its first sync must keep its rows).
    public func deletedPatientIds(projectId: String) throws -> Set<String> {
        try writer.read { db in
            var ids = Set(try String.fetchAll(db, sql: "SELECT entityId FROM auditEntry WHERE projectId = ? AND entity = 'patient' AND action = ? AND note NOT LIKE 'confirmed; undo window%'",
                                              arguments: [projectId, AuditAction.delete.rawValue]))
            ids.formUnion(try String.fetchAll(db, sql: "SELECT key FROM syncState WHERE projectId = ? AND entity = 'patient' AND deleted = 1",
                                              arguments: [projectId]))
            let here = Set(try String.fetchAll(db, sql: "SELECT id FROM patient WHERE projectId = ?", arguments: [projectId]))
            return ids.subtracting(here)
        }
    }

    /// Records of the project known to be deleted (audit / tombstone) and no longer here.
    public func deletedDocumentIds(projectId: String) throws -> Set<String> {
        try writer.read { db in
            var ids = Set(try String.fetchAll(db, sql: "SELECT entityId FROM auditEntry WHERE projectId = ? AND entity = 'document' AND action = ? AND note NOT LIKE 'confirmed; undo window%'",
                                              arguments: [projectId, AuditAction.delete.rawValue]))
            ids.formUnion(try String.fetchAll(db, sql: "SELECT key FROM syncState WHERE projectId = ? AND entity = 'document' AND deleted = 1 AND fileOrigin != 'dup'",
                                              arguments: [projectId]))
            let here = Set(try String.fetchAll(db, sql: "SELECT id FROM document WHERE projectId = ?", arguments: [projectId]))
            return ids.subtracting(here)
        }
    }

    // MARK: sync (b29)

    /// The patient a row belongs to (its payload's patientId, or the patient itself).
    static func patientOf(entity: String, key: String, object o: [String: Any]?) -> String? {
        if entity == "patient" { return key }
        return o?["patientId"] as? String
    }

    /// A patient deleted on this device stays deleted: an older or concurrent copy of the patient, or of one of
    /// their rows, from a member who has not heard of the delete yet is not taken again.
    func fromDeletedPatient(_ r: SyncRecord, db: Database, space: SyncSpace) throws -> Bool {
        guard !r.deleted else { return false }
        let o = (try? JSONSerialization.jsonObject(with: r.payload)) as? [String: Any]
        guard let pid = Self.patientOf(entity: r.entity, key: r.key, object: o), !pid.isEmpty,
              let ps = try SyncStateRow.fetchOne(db, key: ["spaceId": space.id, "entity": "patient", "key": pid]), ps.deleted else { return false }
        return try Patient.fetchOne(db, key: pid) == nil
    }

    /// The local row (any entity) belongs to one of `patients`.
    func belongsTo(_ patients: Set<String>, entity: String, key: String, def: SyncEntityDef, db: Database, space: SyncSpace) throws -> Bool {
        if entity == "patient" { return patients.contains(key) }
        guard let rid = try def.localId(db, space.projectId, key), let o = try def.localJSON(db, rid),
              let pid = o["patientId"] as? String else { return false }
        return patients.contains(pid)
    }

    /// The audit line for a decided value / fact removed because a member deleted its patient.
    func auditRemovedWithPatient(entity: String, id: String, projectId: String, db: Database, now: Date) throws {
        let note = Self.patientDeletedNote + " · sync"
        switch entity {
        case "fieldValue":
            guard let v = try FieldValue.fetchOne(db, key: id), Self.decided(v) else { return }
            try AuditEntry(projectId: projectId, at: now, actor: "sync", action: .delete, entity: "fieldValue", entityId: v.id, field: v.fieldKey,
                           oldValue: v.value ?? v.missing?.rawValue ?? "", note: note + " · \(v.origin.rawValue) · \(v.reviewStatus.rawValue)").insert(db)
        case "labResult":
            guard let l = try LabResult.fetchOne(db, key: id), Self.decided(l.reviewStatus) else { return }
            try AuditEntry(projectId: projectId, at: now, actor: "sync", action: .delete, entity: "labResult", entityId: l.id, field: l.rawName,
                           oldValue: l.displayValue + (l.unit.isEmpty ? "" : " " + l.unit), note: note + " · \(l.reviewStatus.rawValue)").insert(db)
        default: return
        }
    }
}

extension ProjectSnapshot {
    /// b29: the snapshot without these patients and anything of theirs (a patient delete waiting in its 10-second
    /// undo window: lists, 待处理, the badge, 一键抽取 and the analyses leave them out at once).
    public func hidingPatients(_ ids: Set<String>) -> ProjectSnapshot {
        let hide = ids.intersection(patients.map(\.id))
        guard !hide.isEmpty else { return self }
        var s = self
        s.patients.removeAll { hide.contains($0.id) }
        s.values.removeAll { hide.contains($0.patientId) }
        s.labs.removeAll { hide.contains($0.patientId) }
        s.events.removeAll { hide.contains($0.patientId) }
        s.encounters.removeAll { hide.contains($0.patientId) }
        s.transfers.removeAll { hide.contains($0.patientId) }
        s.observations.removeAll { hide.contains($0.patientId) }
        s.specimens.removeAll { hide.contains($0.patientId) }
        s.documents.removeAll { $0.patientId.map(hide.contains) ?? false }
        return s
    }
}

extension IdentityLinker {
    /// b29: drop the identity rows of deleted patients (name, 住院号 and ID fingerprints) and what the table kept
    /// for deleted records (original file name, pending suggestion, processed mark). Only ids known to be deleted
    /// (`deletedPatientIds` / `deletedDocumentIds`). Returns how many patients and records were forgotten.
    @discardableResult
    public func forgetDeleted() throws -> (patients: Int, documents: Int) {
        guard isActive else { return (0, 0) }
        let goneP = try repository.deletedPatientIds(projectId: projectId)
        let goneD = try repository.deletedDocumentIds(projectId: projectId)
        var v = try vault()
        let p = v.forgetPatients(goneP)
        let d = v.forgetDocuments(goneD)
        if p + d > 0 { try vaults.save(v) }
        return (p, d)
    }
}
