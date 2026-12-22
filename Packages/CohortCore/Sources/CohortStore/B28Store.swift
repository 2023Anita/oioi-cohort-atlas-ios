// OiOi Cohort Atlas · b28: delete an uploaded record (病历) together with everything read from it.
//
// Before b28 a record was deleted from its long-press menu only, and only its row went: the lab rows, events and
// observations read from it lost their link (sourceDocumentId → NULL by the foreign key) and stayed, with their
// 待核对 cards; values taken from it stayed too, pointing at nothing. Now a record goes with what was read from it:
//   • facts (lab rows, events, observations) whose source is the record, and specimens left without rows;
//   • research values taken from the record or from one of those facts — pending ones and, after the person agreed
//     on the confirmation (it names how many), confirmed / changed ones as well; each value and decided fact gets an
//     audit entry "source record deleted · 来源病历已删除" with its old value;
//   • open department-space conflicts about the rows that went (they are settled as "source record deleted");
//   • the record's extraction runs and split origin (foreign keys, cascade).
// Ward stays and admissions are structure, not readings: they stay (a stay read from the record keeps its times and
// loses only the link). Values typed by hand without a record and spreadsheet imports are never touched.
// Derived values are recomputed afterwards from the facts that remain. The stored PDF (when no other record uses the
// same file) and the cached redacted copy are returned for the caller to remove from the device.
//
// Sync: every row removed here leaves a tombstone in the space's sync state (version + 1, descending from the last
// version shared), so members delete it on the next exchange and an older copy from a member that has not heard of
// the delete yet is stale here — it does not bring the record back. A member who changed one of those values in the
// meantime gets a conflict card instead (their change against the delete).

import Foundation
import GRDB
import CohortCore

/// What deleting one record takes with it (the confirmation names these numbers).
public struct DocumentDeletionImpact: Sendable, Hashable {
    public var documentId: String
    /// Lab rows, events and observations read from the record.
    public var facts: Int
    /// Research values taken from the record (any state).
    public var values: Int
    /// Values / facts still waiting for review.
    public var pending: Int
    /// Values / facts a person confirmed or changed (counted once: a value and the fact it was taken from are one).
    public var decided: Int
    /// Open department-space conflicts about these rows.
    public var conflicts: Int

    public init(documentId: String, facts: Int = 0, values: Int = 0, pending: Int = 0, decided: Int = 0, conflicts: Int = 0) {
        self.documentId = documentId; self.facts = facts; self.values = values; self.pending = pending
        self.decided = decided; self.conflicts = conflicts
    }
}

/// The outcome of a record delete: the numbers, and the files the caller removes from the device.
public struct DocumentDeletion: Sendable, Hashable {
    public var impact: DocumentDeletionImpact
    /// Stored file paths (relative to the storage root) no other record uses any more.
    public var filePaths: [String]
    /// sha256 of the file when no other record has the same file (its cached redacted copy goes too).
    public var fileHashes: [String]
}

extension CohortRepository {
    /// The audit note written for every value and decided fact removed with its record.
    public static let sourceDeletedNote = "source record deleted · 来源病历已删除"

    private struct DocumentRows {
        var labs: [LabResult] = []
        var events: [ClinicalEvent] = []
        var observations: [ClinicalObservation] = []
        var values: [FieldValue] = []
        var factIds: Set<String> = []
    }

    private func rows(of d: Document, db: Database) throws -> DocumentRows {
        var r = DocumentRows()
        r.labs = try LabResult.filter(Column("sourceDocumentId") == d.id).fetchAll(db)
        r.events = try ClinicalEvent.filter(Column("sourceDocumentId") == d.id).fetchAll(db)
        r.observations = try ClinicalObservation.filter(Column("sourceDocumentId") == d.id).fetchAll(db)
        r.factIds = Set(r.labs.map(\.id) + r.events.map(\.id) + r.observations.map(\.id))
        let all = try FieldValue.filter(Column("projectId") == d.projectId).fetchAll(db)
        r.values = all.filter { v in
            guard v.origin != .imported else { return false }
            if v.sourceDocumentId == d.id { return true }
            if let f = v.sourceFactId, r.factIds.contains(f) { return true }
            return false
        }
        return r
    }

    private static func isDecided(_ s: ReviewStatus) -> Bool { s == .accepted || s == .edited }

    private func impact(_ d: Document, _ r: DocumentRows, db: Database) throws -> DocumentDeletionImpact {
        var out = DocumentDeletionImpact(documentId: d.id, facts: r.factIds.count, values: r.values.count)
        // A value and the fact it was taken from are one item (one card in 待处理, one decision).
        var decidedFacts = Set(r.labs.filter { Self.isDecided($0.reviewStatus) }.map(\.id))
            .union(r.events.filter { Self.isDecided($0.reviewStatus) }.map(\.id))
            .union(r.observations.filter { Self.isDecided($0.reviewStatus) }.map(\.id))
        var pendingFacts = Set(r.labs.filter { $0.reviewStatus == .pending }.map(\.id))
            .union(r.events.filter { $0.reviewStatus == .pending }.map(\.id))
            .union(r.observations.filter { $0.reviewStatus == .pending }.map(\.id))
        for v in r.values {
            let decided = Self.isDecided(v.reviewStatus) || (v.origin == .manual && v.reviewStatus != .rejected)
            if decided { out.decided += 1 } else if v.reviewStatus == .pending { out.pending += 1 }
            if let f = v.sourceFactId { decidedFacts.remove(f); pendingFacts.remove(f) }
        }
        out.decided += decidedFacts.count
        out.pending += pendingFacts.count
        out.conflicts = try openConflicts(d, r, db: db).count
        return out
    }

    private func openConflicts(_ d: Document, _ r: DocumentRows, db: Database) throws -> [SyncConflict] {
        guard let space = try SyncSpace.filter(Column("projectId") == d.projectId).fetchOne(db) else { return [] }
        let open = try SyncConflict.filter(Column("spaceId") == space.id && Column("resolvedAt") == nil).fetchAll(db)
        let valueKeys = Set(r.values.map { "\($0.patientId)|\($0.fieldKey)|\($0.instance)|\($0.arrayIndex)" })
        return open.filter { c in
            switch c.entity {
            case "document": return c.key == d.id
            case "labResult", "clinicalEvent", "observation": return r.factIds.contains(c.key)
            case "fieldValue": return valueKeys.contains(c.key)
            default: return false
            }
        }
    }

    /// What deleting the record would take with it (for the confirmation). nil when the record is gone.
    public func documentDeletionImpact(id: String) throws -> DocumentDeletionImpact? {
        try writer.read { db in
            guard let d = try Document.fetchOne(db, key: id) else { return nil }
            return try impact(d, try rows(of: d, db: db), db: db)
        }
    }

    /// Delete a record and everything read from it (see the top of this file). Read-only members cannot. Derived
    /// values are recomputed afterwards. Returns nil when the record was already gone.
    @discardableResult
    public func deleteDocumentWithData(id: String, actor: String, now: Date = Date()) throws -> DocumentDeletion? {
        let result: (DocumentDeletion, String)? = try writer.write { db in
            guard let d = try Document.fetchOne(db, key: id) else { return nil }
            try self.ensureWritable(db, projectId: d.projectId)
            let impact = try removeDocumentWithData(d, db: db, actor: actor, now: now, note: "record deleted with its data · 病历及其数据已删除")
            // The file goes only when no other record (any project) uses it.
            let samePath = try Document.filter(Column("storedPath") == d.storedPath).fetchCount(db)
            let sameHash = try Document.filter(Column("sha256") == d.sha256).fetchCount(db)
            let deletion = DocumentDeletion(impact: impact, filePaths: samePath == 0 && !d.storedPath.isEmpty ? [d.storedPath] : [],
                                            fileHashes: sameHash == 0 && !d.sha256.isEmpty ? [d.sha256] : [])
            return (deletion, d.projectId)
        }
        guard let (deletion, pid) = result else { return nil }
        // Derived values follow the facts that remain (one from another record may take the place of the one that went).
        _ = try runDerivations(projectId: pid, actor: "rule")
        return deletion
    }

    /// The record row and everything read from it, inside one transaction (also used when a member's delete arrives
    /// by sync: the rows read from the record go here too, even those this device changed meanwhile — delete wins).
    @discardableResult
    func removeDocumentWithData(_ d: Document, db: Database, actor: String, now: Date, note summaryNote: String) throws -> DocumentDeletionImpact {
        let r = try rows(of: d, db: db)
        let impact = try impact(d, r, db: db)
        let note = Self.sourceDeletedNote
        let pid = d.projectId
        // Values first (an audit line each, with the value they had).
        for v in r.values {
            try FieldValue.deleteOne(db, key: v.id)
            try AuditEntry(projectId: pid, at: now, actor: actor, action: .delete, entity: "fieldValue", entityId: v.id, field: v.fieldKey,
                           oldValue: v.value ?? v.missing?.rawValue ?? "", note: note + " · \(v.reviewStatus.rawValue)").insert(db)
        }
        // Facts: decided ones are audited one by one, pending / rejected ones in the record's summary line.
        for l in r.labs {
            _ = try LabResult.deleteOne(db, key: l.id)
            if Self.isDecided(l.reviewStatus) {
                try AuditEntry(projectId: pid, at: now, actor: actor, action: .delete, entity: "labResult", entityId: l.id, field: l.rawName,
                               oldValue: l.displayValue + (l.unit.isEmpty ? "" : " " + l.unit), note: note + " · \(l.reviewStatus.rawValue)").insert(db)
            }
        }
        for e in r.events {
            _ = try ClinicalEvent.deleteOne(db, key: e.id)
            if Self.isDecided(e.reviewStatus) {
                try AuditEntry(projectId: pid, at: now, actor: actor, action: .delete, entity: "clinicalEvent", entityId: e.id, field: e.kind.rawValue,
                               oldValue: e.name, note: note + " · \(e.reviewStatus.rawValue)").insert(db)
            }
        }
        for o in r.observations {
            _ = try ClinicalObservation.deleteOne(db, key: o.id)
            if Self.isDecided(o.reviewStatus) {
                try AuditEntry(projectId: pid, at: now, actor: actor, action: .delete, entity: "observation", entityId: o.id, field: "\(o.itemId)",
                               oldValue: o.valueRaw, note: note + " · \(o.reviewStatus.rawValue)").insert(db)
            }
        }
        try db.execute(sql: "DELETE FROM specimen WHERE sourceDocumentId = ? AND id NOT IN (SELECT specimenId FROM labResult WHERE specimenId IS NOT NULL)",
                       arguments: [d.id])
        // Open conflicts about these rows are settled: the rows are gone here.
        for var c in try openConflicts(d, r, db: db) {
            c.resolvedAt = now; c.resolution = "sourceDeleted"; try c.update(db)
        }
        _ = try Document.deleteOne(db, key: d.id)
        if let p = d.patientId { try reassign(patientIds: [p], db: db) }
        try AuditEntry(projectId: pid, at: now, actor: actor, action: .delete, entity: "document", entityId: d.id, field: d.fileName,
                       oldValue: "\(d.kind.rawValue), \(d.pageCount) pages, sha256 \(d.sha256.prefix(12))",
                       note: summaryNote + ": facts \(impact.facts), values \(impact.values), pending \(impact.pending), confirmed/changed \(impact.decided), conflicts \(impact.conflicts)").insert(db)
        return impact
    }

    /// Sync (b28): the local row (a fact, a specimen or a value) was read from one of `documents`.
    func readFrom(_ documents: Set<String>, entity: String, key: String, def: SyncEntityDef, db: Database, space: SyncSpace) throws -> Bool {
        guard ["labResult", "clinicalEvent", "observation", "specimen", "fieldValue"].contains(entity),
              let rid = try def.localId(db, space.projectId, key), let o = try def.localJSON(db, rid) else { return false }
        if let src = o["sourceDocumentId"] as? String, documents.contains(src) { return true }
        if entity == "fieldValue", let fact = o["sourceFactId"] as? String {
            for table in ["labResult", "clinicalEvent", "observation"] {
                if let d = try String.fetchOne(db, sql: "SELECT sourceDocumentId FROM \(table) WHERE id = ?", arguments: [fact]), documents.contains(d) { return true }
            }
        }
        return false
    }

    /// Sync (b28): the audit line for a value or decided fact removed because a member deleted its record.
    func auditRemovedWithRecord(entity: String, id: String, projectId: String, db: Database, now: Date) throws {
        let note = Self.sourceDeletedNote + " · sync"
        switch entity {
        case "fieldValue":
            guard let v = try FieldValue.fetchOne(db, key: id) else { return }
            try AuditEntry(projectId: projectId, at: now, actor: "sync", action: .delete, entity: "fieldValue", entityId: v.id, field: v.fieldKey,
                           oldValue: v.value ?? v.missing?.rawValue ?? "", note: note + " · \(v.reviewStatus.rawValue)").insert(db)
        case "labResult":
            guard let l = try LabResult.fetchOne(db, key: id), Self.isDecided(l.reviewStatus) else { return }
            try AuditEntry(projectId: projectId, at: now, actor: "sync", action: .delete, entity: "labResult", entityId: l.id, field: l.rawName,
                           oldValue: l.displayValue + (l.unit.isEmpty ? "" : " " + l.unit), note: note + " · \(l.reviewStatus.rawValue)").insert(db)
        case "clinicalEvent":
            guard let e = try ClinicalEvent.fetchOne(db, key: id), Self.isDecided(e.reviewStatus) else { return }
            try AuditEntry(projectId: projectId, at: now, actor: "sync", action: .delete, entity: "clinicalEvent", entityId: e.id, field: e.kind.rawValue,
                           oldValue: e.name, note: note + " · \(e.reviewStatus.rawValue)").insert(db)
        case "observation":
            guard let o = try ClinicalObservation.fetchOne(db, key: id), Self.isDecided(o.reviewStatus) else { return }
            try AuditEntry(projectId: projectId, at: now, actor: "sync", action: .delete, entity: "observation", entityId: o.id, field: "\(o.itemId)",
                           oldValue: o.valueRaw, note: note + " · \(o.reviewStatus.rawValue)").insert(db)
        default: return
        }
    }

    /// Sync (b28): a row read from a record that was deleted on this device is not taken again, and neither is an
    /// older or concurrent copy of the record itself — the record does not come back through a member who has not
    /// heard of the delete yet.
    func readFromDeletedRecord(_ r: SyncRecord, state st: SyncStateRow?, db: Database, space: SyncSpace) throws -> Bool {
        guard !r.deleted else { return false }
        if r.entity == "document" { return st?.deleted == true }
        guard ["labResult", "clinicalEvent", "observation", "specimen", "fieldValue"].contains(r.entity),
              let o = (try? JSONSerialization.jsonObject(with: r.payload)) as? [String: Any] else { return false }
        if let src = o["sourceDocumentId"] as? String,
           let ds = try SyncStateRow.fetchOne(db, key: ["spaceId": space.id, "entity": "document", "key": src]), ds.deleted {
            return try Document.fetchOne(db, key: src) == nil
        }
        return false
    }

    /// b28: a value changed by hand on the 核对卡 keeps the record it was read from (so it goes with that record).
    func sourceDocument(of v: FieldValue, db: Database) throws -> String? {
        if let d = v.sourceDocumentId { return d }
        guard let f = v.sourceFactId else { return nil }
        for table in ["labResult", "clinicalEvent", "observation"] {
            if let d = try String.fetchOne(db, sql: "SELECT sourceDocumentId FROM \(table) WHERE id = ?", arguments: [f]) { return d }
        }
        return nil
    }
}
