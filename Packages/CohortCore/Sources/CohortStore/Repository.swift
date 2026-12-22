// OiOi Cohort Atlas · repository: every write that changes research data goes through here and leaves an
// audit entry (who, when, old → new). Views read with GRDB ValueObservation in the app.

import Foundation
import GRDB
import CohortCore

public struct ProjectSnapshot: Sendable {
    public var project: Project
    public var fields: [FieldDefinition]
    public var patients: [Patient]
    public var values: [FieldValue]
    public var labs: [LabResult]
    public var events: [ClinicalEvent]
    public var encounters: [Encounter]
    /// Ward stays of the project's patients (MIMIC `transfers`).
    public var transfers: [Transfer]
    public var documents: [Document]
    public var rules: [DerivationRule]
    public var versions: [DatasetVersion]
    public var settings: ProjectSettings
    /// Vitals, measurements, scores, drainage (MIMIC chartevents / omr).
    public var observations: [ClinicalObservation] = []
    /// One per lab report (MIMIC specimen_id grouping).
    public var specimens: [Specimen] = []
    /// Reviewers on this device (verifiedBy holds their ids).
    public var reviewers: [Reviewer] = []

    public func reviewerName(_ id: String?) -> String? {
        guard let id else { return nil }
        return reviewers.first { $0.id == id }?.displayName ?? id
    }

    /// Derivation context over the whole fact layer.
    public func derivationContext(dictionary: LabDictionary = .builtIn, cutoff: PredictionCutoff? = nil) -> DerivationContext {
        DerivationContext(patients: patients, labs: labs, events: events, encounters: encounters, values: values,
                          dictionary: dictionary, transfers: transfers, observations: observations, cutoff: cutoff)
    }
}

/// Outcome of saving an extraction run.
public struct ExtractionSaveSummary: Sendable, Hashable {
    public var labsInserted: Int
    public var observationsInserted: Int
    /// Rows skipped because the same report (same de-identified report number, or same patient + specimen + sample
    /// time + item + literal) was already stored from another document.
    public var duplicatesSkipped: Int
    /// Id of the specimen the report was merged into when it had been imported before.
    public var mergedIntoSpecimenId: String?
}

public enum RepositoryError: Error, Equatable {
    case projectNotFound
    case duplicateDocument
    case frozenFieldRename
    case encounterNotFound
    /// The stay's encounter belongs to another patient.
    case transferEncounterMismatch
    /// A stay ends before it starts.
    case invalidStayTimes
    case patientNotFound
    case documentNotFound
    /// A field that holds values, a rule or a frozen release cannot be deleted — deprecate it instead.
    case fieldHasData
    /// Field key is empty, not a valid variable name, or already used in the project.
    case invalidFieldKey
    case duplicateFieldKey
    case fieldNotFound
    /// Synonym term or target is empty, or the target item does not exist.
    case invalidSynonym
    /// b7: this device is a viewer of the department space (or was removed): the project is read-only here.
    case readOnly
    /// b7: a member adds variables with Field IDs from its owner-assigned block; it has none yet (sync with the owner once).
    case fieldBlockPending
    /// b7: the member's block of 1 000 Field IDs is used up.
    case fieldBlockFull
    /// b9: the date-shift policy cannot change once the project holds patients or documents.
    case dateShiftLocked
    /// b9: a project title cannot be empty.
    case emptyProjectName
    /// b11: the reviewed row to undo is gone (deleted or replaced by a re-extraction).
    case reviewItemNotFound
}

/// Counts after placing facts in admissions and ward stays.
public struct StayAssignmentSummary: Sendable, Hashable {
    public var inStay: Int
    public var encounterOnly: Int
    public var unassigned: Int
    public var undated: Int
    public var conflicts: Int
    /// Facts whose admission / stay link changed in this run.
    public var changed: Int
}

public final class CohortRepository: Sendable {
    public let db: AppDatabase
    public init(_ db: AppDatabase) { self.db = db }

    var writer: any DatabaseWriter { db.writer }

    // MARK: projects

    public func projects() throws -> [Project] {
        try writer.read { try Project.order(Column("createdAt").desc).fetchAll($0) }
    }

    @discardableResult
    public func createProject(_ p: Project, fields: [FieldDefinition] = [], rules: [DerivationRule] = [], qc: QCConfig = QCConfig(), actor: String) throws -> Project {
        try writer.write { db in
            try p.insert(db)
            for f in fields {
                var f = f; f.projectId = p.id; f.revision = max(1, f.revision)
                try f.insert(db)
                try FieldRevision(field: f, actor: actor, note: "created").insert(db)
            }
            for r in rules { var r = r; r.projectId = p.id; try r.insert(db) }
            try ProjectSettings(projectId: p.id, qc: qc).insert(db)
            try AuditEntry(projectId: p.id, actor: actor, action: .create, entity: "project", entityId: p.id, newValue: p.name).insert(db)
        }
        return p
    }

    public func updateProject(_ p: Project, actor: String) throws {
        try writer.write { db in
            try self.ensureWritable(db, projectId: p.id)
            let old = try Project.fetchOne(db, key: p.id)
            // b9: the date-shift policy is locked once data was imported (ProjectAdjust), on every write path.
            if let old, old.dateShiftPolicy != p.dateShiftPolicy, try Self.dateShiftLocked(db, projectId: p.id) {
                throw RepositoryError.dateShiftLocked
            }
            var updated = p
            guard let name = ProjectAdjust.normalizedName(p.name) else { throw RepositoryError.emptyProjectName }
            updated.name = name
            try updated.update(db)
            try AuditEntry(projectId: p.id, actor: actor, action: .update, entity: "project", entityId: p.id,
                           oldValue: old?.name ?? "", newValue: updated.name).insert(db)
        }
    }

    public func snapshot(projectId: String) throws -> ProjectSnapshot {
        try writer.read { db in
            guard let p = try Project.fetchOne(db, key: projectId) else { throw RepositoryError.projectNotFound }
            let patients = try Patient.filter(Column("projectId") == projectId).order(Column("studyCode")).fetchAll(db)
            let ids = patients.map(\.id)
            return ProjectSnapshot(
                project: p,
                fields: try FieldDefinition.filter(Column("projectId") == projectId).order(Column("sortOrder"), Column("fieldNumber")).fetchAll(db),
                patients: patients,
                values: try FieldValue.filter(Column("projectId") == projectId).fetchAll(db),
                labs: try LabResult.filter(ids.contains(Column("patientId"))).fetchAll(db),
                events: try ClinicalEvent.filter(ids.contains(Column("patientId"))).fetchAll(db),
                encounters: try Encounter.filter(ids.contains(Column("patientId"))).fetchAll(db),
                transfers: try Transfer.filter(ids.contains(Column("patientId"))).order(Column("inAt")).fetchAll(db),
                documents: try Document.filter(Column("projectId") == projectId).order(Column("importedAt").desc).fetchAll(db),
                rules: try DerivationRule.filter(Column("projectId") == projectId).fetchAll(db),
                versions: try DatasetVersion.filter(Column("projectId") == projectId).order(Column("frozenAt").desc).fetchAll(db),
                settings: try ProjectSettings.fetchOne(db, key: projectId) ?? ProjectSettings(projectId: projectId),
                observations: try ClinicalObservation.filter(ids.contains(Column("patientId"))).fetchAll(db),
                specimens: try Specimen.filter(ids.contains(Column("patientId"))).fetchAll(db),
                reviewers: try Reviewer.order(Column("displayName")).fetchAll(db))
        }
    }

    // MARK: field catalog

    /// Merge a dictionary into the project: new keys are added, existing keys keep their Field ID and get the
    /// new label / codes (audit-logged). Keys are never deleted here.
    public func applyDictionary(_ dict: FieldDictionary, projectId: String, actor: String) throws -> (added: Int, updated: Int) {
        try writer.write { db in
            var added = 0, updated = 0
            try self.ensureWritable(db, projectId: projectId)
            let existing = try FieldDefinition.filter(Column("projectId") == projectId).fetchAll(db)
            var taken = Set(existing.map(\.fieldNumber))
            var nextOrder = (existing.map(\.sortOrder).max() ?? 0) + 1
            for var f in dict.fields {
                f.projectId = projectId
                if var old = existing.first(where: { $0.key == f.key }) {
                    let before = "\(old.label)|\(old.type.rawValue)|\(old.codingTable?.codes.map(\.code) ?? [])"
                    old.label = f.label; old.type = f.type; old.unit = f.unit; old.codingTable = f.codingTable
                    old.requirement = f.requirement; old.condition = f.condition; old.group = f.group
                    let changed = old.definitionFingerprint != existing.first(where: { $0.key == f.key })!.definitionFingerprint
                    if changed { old.revision += 1 }
                    try old.update(db)
                    if changed { try FieldRevision(field: old, actor: actor, note: "imported").insert(db) }
                    try AuditEntry(projectId: projectId, actor: actor, action: .update, entity: "field", entityId: old.key,
                                   oldValue: before, newValue: "\(f.label)|\(f.type.rawValue)|\(f.codingTable?.codes.map(\.code) ?? [])").insert(db)
                    updated += 1
                } else {
                    if f.fieldNumber <= 0 || taken.contains(f.fieldNumber) { f.fieldNumber = try self.allocateFieldNumber(db, projectId: projectId, taken: taken) }
                    taken.insert(f.fieldNumber)
                    f.sortOrder = nextOrder; nextOrder += 1
                    try f.insert(db)
                    try FieldRevision(field: f, actor: actor, note: "imported").insert(db)
                    added += 1
                }
            }
            try AuditEntry(projectId: projectId, actor: actor, action: .importData, entity: "fieldDictionary", entityId: dict.source,
                           note: "added \(added), updated \(updated)").insert(db)
            return (added, updated)
        }
    }

    /// Save an edited (or new) field. The Field ID never changes; a changed definition bumps `revision` and keeps
    /// the old one in the field history. The key can be renamed only while nothing refers to it (no values, no
    /// rule, no frozen release); values and rules are never re-keyed silently.
    @discardableResult
    public func saveField(_ f: FieldDefinition, actor: String, note: String = "") throws -> FieldDefinition {
        try writer.write { db in
            var f = f
            try self.ensureWritable(db, projectId: f.projectId)
            let old = try FieldDefinition.fetchOne(db, key: f.id)
            guard FieldDictionaryLoader.sanitizeKey(f.key) == f.key, !f.key.isEmpty else { throw RepositoryError.invalidFieldKey }
            if try FieldDefinition.filter(Column("projectId") == f.projectId && Column("key") == f.key && Column("id") != f.id).fetchCount(db) > 0 {
                throw RepositoryError.duplicateFieldKey
            }
            if let o = old, o.key != f.key {
                if try DatasetVersion.filter(Column("projectId") == f.projectId).fetchCount(db) > 0 { throw RepositoryError.frozenFieldRename }
                if try Self.fieldInUse(o, db) { throw RepositoryError.fieldHasData }
            }
            if let o = old {
                f.fieldNumber = o.fieldNumber
                f.revision = o.definitionFingerprint != f.definitionFingerprint || o.isDeprecated != f.isDeprecated ? o.revision + 1 : o.revision
            } else {
                let existing = try FieldDefinition.filter(Column("projectId") == f.projectId).fetchAll(db)
                let taken = Set(existing.map(\.fieldNumber))
                // b7: in a department space a member's new variables take Field IDs from its own block.
                let a = try self.access(db, projectId: f.projectId)
                let outside = a.shared && a.role != .owner && !(a.fieldRange?.contains(f.fieldNumber) ?? false)
                if f.fieldNumber <= 0 || taken.contains(f.fieldNumber) || outside {
                    f.fieldNumber = try self.allocateFieldNumber(db, projectId: f.projectId, taken: taken)
                }
                if f.sortOrder == 0 { f.sortOrder = (existing.map(\.sortOrder).max() ?? 0) + 1 }
                f.revision = 1
            }
            try f.save(db)
            if old == nil || f.revision != old!.revision {
                try FieldRevision(field: f, actor: actor, note: note.isEmpty ? (old == nil ? "created" : "edited") : note).insert(db)
            }
            try AuditEntry(projectId: f.projectId, actor: actor, action: old == nil ? .create : .update, entity: "field",
                           entityId: f.key, oldValue: old.map { "\($0.label) r\($0.revision)" } ?? "", newValue: "\(f.label) r\(f.revision)").insert(db)
            return f
        }
    }

    static func fieldInUse(_ f: FieldDefinition, _ db: Database) throws -> Bool {
        if try FieldValue.filter(Column("projectId") == f.projectId && Column("fieldKey") == f.key).fetchCount(db) > 0 { return true }
        if try DerivationRule.filter(Column("projectId") == f.projectId && Column("targetFieldKey") == f.key).fetchCount(db) > 0 { return true }
        let frozen = try DatasetVersion.filter(Column("projectId") == f.projectId).fetchAll(db)
        return frozen.contains { v in v.snapshotCSV.contains(",\(f.key),") }
    }

    /// True when the field holds values, has a rule or is in a frozen release (then it can only be deprecated).
    public func fieldHasData(projectId: String, key: String) throws -> Bool {
        try writer.read { db in
            guard let f = try FieldDefinition.filter(Column("projectId") == projectId && Column("key") == key).fetchOne(db) else { return false }
            return try Self.fieldInUse(f, db)
        }
    }

    /// Deprecate a field (kept with its Field ID, values and history; hidden from new exports and the missing dashboard).
    public func deprecateField(projectId: String, key: String, note: String, replacedBy: String?, actor: String) throws {
        var f = try field(projectId: projectId, key: key)
        f.deprecatedAt = Date(); f.deprecationNote = note; f.replacedByKey = replacedBy.flatMap { $0.isEmpty ? nil : $0 }
        try saveField(f, actor: actor, note: "deprecated")
    }

    public func restoreField(projectId: String, key: String, actor: String) throws {
        var f = try field(projectId: projectId, key: key)
        f.deprecatedAt = nil; f.deprecationNote = ""; f.replacedByKey = nil
        try saveField(f, actor: actor, note: "restored")
    }

    /// Delete a field that never held data. Throws `fieldHasData` otherwise (deprecate instead).
    public func deleteField(projectId: String, key: String, actor: String) throws {
        try writer.write { db in
            guard let f = try FieldDefinition.filter(Column("projectId") == projectId && Column("key") == key).fetchOne(db) else {
                throw RepositoryError.fieldNotFound
            }
            try self.ensureWritable(db, projectId: projectId)
            if try Self.fieldInUse(f, db) { throw RepositoryError.fieldHasData }
            _ = try FieldDefinition.deleteOne(db, key: f.id)
            _ = try FieldRevision.filter(Column("fieldId") == f.id).deleteAll(db)
            try AuditEntry(projectId: projectId, actor: actor, action: .delete, entity: "field", entityId: f.key, oldValue: f.label).insert(db)
        }
    }

    public func field(projectId: String, key: String) throws -> FieldDefinition {
        guard let f = try writer.read({ try FieldDefinition.filter(Column("projectId") == projectId && Column("key") == key).fetchOne($0) }) else {
            throw RepositoryError.fieldNotFound
        }
        return f
    }

    /// Field history, newest first.
    public func fieldRevisions(projectId: String, fieldId: String) throws -> [FieldRevision] {
        try writer.read { try FieldRevision.filter(Column("projectId") == projectId && Column("fieldId") == fieldId)
            .order(Column("revision").desc, Column("at").desc).fetchAll($0) }
    }

    /// Next free Field ID in a project.
    public func nextFieldNumber(projectId: String) throws -> Int {
        try writer.read { db in try self.allocateFieldNumber(db, projectId: projectId, taken: try self.takenFieldNumbers(db, projectId: projectId)) }
    }

    // MARK: templates

    /// Templates saved / imported on this device (built-ins come from `TemplateLibrary`).
    public func storedTemplates() throws -> [ProjectTemplate] {
        try writer.read { try StoredTemplate.order(Column("createdAt").desc).fetchAll($0) }.compactMap(\.template)
    }

    public func saveTemplate(_ t: ProjectTemplate) throws {
        try t.validate()
        try writer.write { try StoredTemplate(t).save($0) }
    }

    /// b27: built-in templates are never deleted (they are not stored; an id of theirs is refused). Projects made from a
    /// template hold their own copy of its fields and rules, so they do not change. Returns whether one was deleted.
    @discardableResult
    public func deleteTemplate(id: String) throws -> Bool {
        if id.hasPrefix("builtin.") || TemplateLibrary.builtIn.contains(where: { $0.id == id }) { return false }
        return try writer.write { try StoredTemplate.deleteOne($0, key: id) }
    }

    /// The project's current design as a template (no data).
    public func template(fromProject projectId: String, name: String, summary: String, appVersion: String = "") throws -> ProjectTemplate {
        let s = try snapshot(projectId: projectId)
        return ProjectTemplate.from(name: name, summary: summary, fields: s.fields, rules: s.rules, qc: s.settings.qc, appVersion: appVersion)
    }

    /// Merge a template into a project: new keys are added with their template Field ID when free (else the next
    /// one); existing keys keep their Field ID and get the template's definition (a new revision) unless they hold
    /// data with a different type; rules are added for fields that have none; QC rules and synonyms are added.
    @discardableResult
    public func applyTemplate(_ t: ProjectTemplate, projectId: String, actor: String) throws -> TemplateApplySummary {
        try t.validate()
        let summary: TemplateApplySummary = try writer.write { db in
            var sum = TemplateApplySummary()
            try self.ensureWritable(db, projectId: projectId)
            var existing = try FieldDefinition.filter(Column("projectId") == projectId).fetchAll(db)
            var nextOrder = (existing.map(\.sortOrder).max() ?? 0) + 1
            for tf in t.fields {
                if let old = existing.first(where: { $0.key == tf.key }) {
                    var merged = tf
                    merged.id = old.id; merged.projectId = projectId; merged.fieldNumber = old.fieldNumber; merged.sortOrder = old.sortOrder
                    merged.deprecatedAt = old.deprecatedAt; merged.deprecationNote = old.deprecationNote; merged.replacedByKey = old.replacedByKey
                    if merged.type != old.type, try Self.fieldInUse(old, db) { merged.type = old.type }
                    if merged.definitionFingerprint == old.definitionFingerprint { sum.fieldsUnchanged += 1; continue }
                    merged.revision = old.revision + 1
                    try merged.update(db)
                    try FieldRevision(field: merged, actor: actor, note: "template \(t.name)").insert(db)
                    sum.fieldsUpdated += 1
                } else {
                    var f = tf
                    f.id = NewID.make(); f.projectId = projectId; f.revision = 1; f.deprecatedAt = nil
                    if f.fieldNumber <= 0 || existing.contains(where: { $0.fieldNumber == f.fieldNumber }) {
                        f.fieldNumber = try self.allocateFieldNumber(db, projectId: projectId, taken: Set(existing.map(\.fieldNumber)))
                    }
                    f.sortOrder = nextOrder; nextOrder += 1
                    try f.insert(db)
                    try FieldRevision(field: f, actor: actor, note: "template \(t.name)").insert(db)
                    existing.append(f)
                    sum.fieldsAdded += 1
                }
            }
            let ruled = Set(try DerivationRule.filter(Column("projectId") == projectId).fetchAll(db).map(\.targetFieldKey))
            for r in t.rules where !ruled.contains(r.targetFieldKey) {
                var r = r
                r.id = NewID.make(); r.projectId = projectId; r.version = 1; r.createdAt = Date()
                try r.insert(db)
                sum.rulesAdded += 1
            }
            var settings = try ProjectSettings.fetchOne(db, key: projectId) ?? ProjectSettings(projectId: projectId)
            for l in t.qc.logic where !settings.qc.logic.contains(l) { settings.qc.logic.append(l); sum.qcRulesAdded += 1 }
            for l in t.qc.temporal where !settings.qc.temporal.contains(l) { settings.qc.temporal.append(l); sum.qcRulesAdded += 1 }
            try settings.save(db)
            let stored = try SynonymEntry.fetchAll(db)
            let table = SynonymTable.merged(stored: stored)
            let keys = Set(table.entries.map(\.mergeKey))
            for var e in t.synonyms where !keys.contains(e.mergeKey) {
                e.id = NewID.make(); e.source = .user; e.updatedAt = Date()
                try e.insert(db)
                sum.synonymsAdded += 1
            }
            try AuditEntry(projectId: projectId, actor: actor, action: .importData, entity: "template", entityId: t.id,
                           note: "\(t.name): fields +\(sum.fieldsAdded) ~\(sum.fieldsUpdated), rules +\(sum.rulesAdded), qc +\(sum.qcRulesAdded)").insert(db)
            return sum
        }
        return summary
    }

    // MARK: import

    /// Values of date / datetime fields are moved by each patient's shift when the project's policy is
    /// `applyOnImport` (DateShift).
    public func importTable(_ result: ImportResult, projectId: String, source: String, actor: String) throws {
        try writer.write { db in
            try self.ensureWritable(db, projectId: projectId)
            var result = result
            if let p = try Project.fetchOne(db, key: projectId), p.dateShiftPolicy == .applyOnImport {
                let fields = try FieldDefinition.filter(Column("projectId") == projectId).fetchAll(db)
                let shifts = Dictionary(try Patient.filter(Column("projectId") == projectId).fetchAll(db).map { ($0.id, $0.dateShiftDays) },
                                        uniquingKeysWith: { a, _ in a })
                DateShift.apply(to: &result, fields: fields, shiftOf: { shifts[$0] })
            }
            for p in result.newPatients { try p.insert(db) }
            for v in result.values { try upsert(v, db: db, actor: actor, audit: false) }
            try AuditEntry(projectId: projectId, actor: actor, action: .importData, entity: "table", entityId: source,
                           note: "rows \(result.rowsRead), new patients \(result.newPatients.count), values \(result.values.count), issues \(result.issues.count)").insert(db)
        }
    }

    // MARK: values

    /// Insert or replace the value at (patient, field, instance, slot). Manual and reviewed values are never
    /// overwritten by derived / extracted ones.
    @discardableResult
    func upsert(_ v: FieldValue, db: Database, actor: String, audit: Bool) throws -> Bool {
        let existing = try FieldValue
            .filter(Column("patientId") == v.patientId && Column("fieldKey") == v.fieldKey
                    && Column("instance") == v.instance && Column("arrayIndex") == v.arrayIndex)
            .fetchOne(db)
        if let e = existing {
            let protected = (e.origin == .manual || e.reviewStatus == .edited) && (v.origin == .derived || v.origin == .extracted)
            if protected { return false }
            // b27: an extracted value never replaces one a person decided (confirmed, changed, rejected or typed in) —
            // 全部重新抽取 keeps those variables out of the run; this is the store's own guard. A different reading is
            // logged (the decided value stays).
            if v.origin == .extracted && ReextractTargets.isDecided(e) {
                if audit && (e.value != v.value || e.missing != v.missing) {
                    try AuditEntry(projectId: v.projectId, actor: actor, action: .extract, entity: "fieldValue", entityId: e.id, field: v.fieldKey,
                                   oldValue: e.value ?? e.missing?.rawValue ?? "", newValue: v.value ?? v.missing?.rawValue ?? "",
                                   note: "re-extraction read a different value; the reviewed value is kept").insert(db)
                }
                return false
            }
            if e.value == v.value && e.missing == v.missing && e.reviewStatus == v.reviewStatus
                && e.derivedByRuleKey == v.derivedByRuleKey && e.derivedByRuleVersion == v.derivedByRuleVersion
                && e.factTime == v.factTime && e.timeBasis == v.timeBasis && e.timePrecision == v.timePrecision {
                // b27: the same value read again from a re-extracted record points at the record's new fact rows (the
                // old pending rows were replaced): the link and the place on the page follow, quietly (no value change,
                // no audit). Before, the value kept pointing at a deleted row, so its lab row showed up as a second
                // 待核对 item (one card per patient more after 全部重新抽取).
                if e.sourceFactId != v.sourceFactId || e.sourceDocumentId != v.sourceDocumentId
                    || e.sourcePage != v.sourcePage || e.sourceBox != v.sourceBox {
                    var n = e
                    n.sourceFactId = v.sourceFactId; n.sourceDocumentId = v.sourceDocumentId
                    n.sourcePage = v.sourcePage; n.sourceBox = v.sourceBox
                    try n.update(db)
                }
                return false
            }
            var n = v; n.id = e.id
            try n.update(db)
            if audit {
                try AuditEntry(projectId: v.projectId, actor: actor, action: v.origin == .derived ? .derive : .update, entity: "fieldValue",
                               entityId: e.id, field: v.fieldKey, oldValue: e.value ?? e.missing?.rawValue ?? "",
                               newValue: v.value ?? v.missing?.rawValue ?? "").insert(db)
            }
        } else {
            try v.insert(db)
            if audit {
                try AuditEntry(projectId: v.projectId, actor: actor, action: v.origin == .derived ? .derive : .create, entity: "fieldValue",
                               entityId: v.id, field: v.fieldKey, newValue: v.value ?? v.missing?.rawValue ?? "").insert(db)
            }
        }
        return true
    }

    /// A reviewer sets a value (or a missing code) by hand.
    public func setValue(projectId: String, patientId: String, fieldKey: String, instance: Int = 0, arrayIndex: Int = 0,
                         value: String?, missing: MissingCode?, actor: String) throws {
        try writer.write { db in
            try self.ensureWritable(db, projectId: projectId)
            var v = FieldValue(projectId: projectId, patientId: patientId, fieldKey: fieldKey, instance: instance, arrayIndex: arrayIndex,
                               value: missing == nil ? value : nil, missing: missing, origin: .manual, confidence: 1,
                               reviewStatus: .edited, updatedAt: Date(), updatedBy: actor)
            // b28: a value read from a record and changed here keeps that record as its source (it is deleted with it).
            if let e = try FieldValue.filter(Column("patientId") == patientId && Column("fieldKey") == fieldKey
                                             && Column("instance") == instance && Column("arrayIndex") == arrayIndex).fetchOne(db),
               e.origin != .imported, let doc = try sourceDocument(of: e, db: db),
               try Document.fetchOne(db, key: doc) != nil {
                v.sourceDocumentId = doc
            }
            try upsert(v, db: db, actor: actor, audit: true)
        }
    }

    // MARK: documents & extraction

    public func addDocument(_ d: Document, actor: String) throws {
        try writer.write { db in
            try self.ensureWritable(db, projectId: d.projectId)
            if try Document.filter(Column("projectId") == d.projectId && Column("sha256") == d.sha256).fetchCount(db) > 0 {
                throw RepositoryError.duplicateDocument
            }
            try d.insert(db)
            if let pid = d.patientId { try reassign(patientIds: [pid], db: db) }
            try AuditEntry(projectId: d.projectId, actor: actor, action: .create, entity: "document", entityId: d.id,
                           note: "\(d.kind.rawValue), \(d.pageCount) pages, sha256 \(d.sha256.prefix(12))").insert(db)
        }
    }

    public func updateDocument(_ d: Document) throws {
        try writer.write { db in
            try self.ensureWritable(db, projectId: d.projectId)
            try d.update(db)
            if let pid = d.patientId { try reassign(patientIds: [pid], db: db) }
        }
    }

    public func deleteDocument(id: String) throws {
        try writer.write { db in
            guard let d = try Document.fetchOne(db, key: id) else { return }
            try self.ensureWritable(db, projectId: d.projectId)
            _ = try d.delete(db)
        }
    }

    /// Store an extraction run's facts (pending review). Re-running replaces earlier *pending* facts from the
    /// same document; reviewed facts are kept. A report that was already stored from another document (same
    /// de-identified report number, or same patient / specimen / sample time / item / literal) is not duplicated: its
    /// rows join the existing specimen.
    @discardableResult
    public func saveExtraction(_ out: ExtractionOutput, document: Document, actor: String, run: ExtractionRun? = nil) throws -> ExtractionSaveSummary {
        try writer.write { db in
            try self.ensureWritable(db, projectId: document.projectId)
            // Date shift on import: the document's dates move by its patient's shift (project policy).
            var out = out
            if let p = try Project.fetchOne(db, key: document.projectId), p.dateShiftPolicy == .applyOnImport,
               let pid = document.patientId, let patient = try Patient.fetchOne(db, key: pid), patient.dateShiftDays != 0 {
                let fields = try FieldDefinition.filter(Column("projectId") == document.projectId).fetchAll(db)
                DateShift.apply(patient.dateShiftDays, to: &out, fields: fields)
            }
            if let run { try run.insert(db) }
            // b27: a pending row the new run no longer reads goes into the audit trail before it is replaced.
            let newLines = Set(out.labs.map { "\($0.sourcePage ?? 0)|\($0.rawName)|\($0.displayValue)" })
            for old in try LabResult.filter(Column("sourceDocumentId") == document.id && Column("reviewStatus") == ReviewStatus.pending.rawValue).fetchAll(db)
            where !newLines.contains("\(old.sourcePage ?? 0)|\(old.rawName)|\(old.displayValue)") {
                try AuditEntry(projectId: document.projectId, actor: actor, action: .extract, entity: "labResult", entityId: old.id, field: old.rawName,
                               oldValue: old.displayValue + (old.unit.isEmpty ? "" : " " + old.unit), newValue: "",
                               note: "re-extraction: pending row replaced").insert(db)
            }
            try LabResult.filter(Column("sourceDocumentId") == document.id && Column("reviewStatus") == ReviewStatus.pending.rawValue).deleteAll(db)
            try ClinicalEvent.filter(Column("sourceDocumentId") == document.id && Column("reviewStatus") == ReviewStatus.pending.rawValue).deleteAll(db)
            try ClinicalObservation.filter(Column("sourceDocumentId") == document.id && Column("reviewStatus") == ReviewStatus.pending.rawValue).deleteAll(db)
            // Specimens of this document that lost all their rows are dropped (re-created below).
            try db.execute(sql: "DELETE FROM specimen WHERE sourceDocumentId = ? AND id NOT IN (SELECT specimenId FROM labResult WHERE specimenId IS NOT NULL)",
                           arguments: [document.id])
            var summary = ExtractionSaveSummary(labsInserted: 0, observationsInserted: 0, duplicatesSkipped: 0, mergedIntoSpecimenId: nil)

            // Specimen: reuse an existing one with the same report number (re-import of the same report).
            var specimenMap: [String: String] = [:]
            for sp in out.specimens {
                if !sp.reportNo.isEmpty,
                   let existing = try Specimen.filter(Column("patientId") == sp.patientId && Column("reportNo") == sp.reportNo).fetchOne(db) {
                    specimenMap[sp.id] = existing.id
                    if existing.sourceDocumentId != document.id { summary.mergedIntoSpecimenId = existing.id }
                } else if let existing = try Specimen.filter(Column("sourceDocumentId") == document.id && Column("patientId") == sp.patientId).fetchOne(db) {
                    specimenMap[sp.id] = existing.id
                } else {
                    try sp.insert(db)
                    specimenMap[sp.id] = sp.id
                }
            }
            // Reviewed facts from an earlier run stay; the same row extracted again is not duplicated.
            let kept = try LabResult.filter(Column("sourceDocumentId") == document.id).fetchAll(db)
            var keptKeys = Set(kept.map { "\($0.sourcePage ?? 0)|\($0.rawName)|\($0.displayValue)" })
            // b27: a row the reviewer changed keeps its printed line too — the value it was extracted with is the old
            // value of its first edit in the audit trail ("12.3 mg/L" → "12.3"), so re-extraction does not add the
            // line again as a new pending row.
            for k in kept where k.reviewStatus == .edited {
                if let first = try AuditEntry.filter(Column("entity") == "labResult" && Column("entityId") == k.id
                                                     && Column("action") == AuditAction.update.rawValue)
                    .order(Column("at")).fetchOne(db) {
                    var lit = first.oldValue.trimmingCharacters(in: .whitespaces)
                    if !k.unit.isEmpty, lit.hasSuffix(" " + k.unit) { lit = String(lit.dropLast(k.unit.count + 1)) }
                    else if let sp = lit.lastIndex(of: " ") { lit = String(lit[..<sp]) }
                    keptKeys.insert("\(k.sourcePage ?? 0)|\(k.rawName)|\(lit.trimmingCharacters(in: .whitespaces))")
                }
            }
            func dedupeKey(_ l: LabResult) -> String {
                let t = l.sampledAt.map { String(Int($0.timeIntervalSince1970 / 60)) } ?? "-"
                return "\(l.patientId)|\(l.specimen.rawValue)|\(t)|\(l.itemId.map(String.init) ?? TextNorm.key(l.rawName))|\(TextNorm.key(l.valueRaw))"
            }
            let pids = Array(Set(out.labs.map(\.patientId) + out.observations.map(\.patientId)))
            let others = try LabResult.filter(pids.contains(Column("patientId")) && Column("sourceDocumentId") != document.id).fetchAll(db)
            let otherKeys = Set(others.filter(\.isUsable).map(dedupeKey))
            // A reviewed row that had no dictionary item takes the item the new run found for the same line (a synonym
            // added since): the reviewer's decision and value stay, only the mapping is filled in.
            var remapped = 0
            for l in out.labs {
                guard let item = l.itemId,
                      var k = kept.first(where: { $0.itemId == nil && "\($0.sourcePage ?? 0)|\($0.rawName)|\($0.displayValue)" == "\(l.sourcePage ?? 0)|\(l.rawName)|\(l.displayValue)" })
                else { continue }
                k.itemId = item
                if k.unit.isEmpty { k.unit = l.unit }
                try k.update(db)
                remapped += 1
            }
            for var l in out.labs where !keptKeys.contains("\(l.sourcePage ?? 0)|\(l.rawName)|\(l.displayValue)") {
                if otherKeys.contains(dedupeKey(l)) { summary.duplicatesSkipped += 1; continue }
                if let sid = l.specimenId { l.specimenId = specimenMap[sid] ?? sid }
                try l.insert(db)
                summary.labsInserted += 1
            }
            let keptEvents = Set(try ClinicalEvent.filter(Column("sourceDocumentId") == document.id).fetchAll(db).map { "\($0.kind.rawValue)|\($0.rawText)" })
            for e in out.events where !keptEvents.contains("\(e.kind.rawValue)|\(e.rawText)") { try e.insert(db) }
            func obsKey(_ o: ClinicalObservation) -> String {
                "\(o.patientId)|\(o.itemId)|\(o.observedAt.map { String(Int($0.timeIntervalSince1970 / 60)) } ?? "-")|\(TextNorm.key(o.valueRaw))"
            }
            let keptObs = Set(try ClinicalObservation.filter(Column("sourceDocumentId") == document.id).fetchAll(db).map { "\($0.itemId)|\($0.valueRaw)" })
            let otherObs = Set(try ClinicalObservation.filter(pids.contains(Column("patientId")) && Column("sourceDocumentId") != document.id).fetchAll(db).map(obsKey))
            for o in out.observations where !keptObs.contains("\(o.itemId)|\(o.valueRaw)") {
                if otherObs.contains(obsKey(o)) { summary.duplicatesSkipped += 1; continue }
                try o.insert(db)
                summary.observationsInserted += 1
            }
            for v in out.fieldValues { try upsert(v, db: db, actor: actor, audit: true) }
            var d = document
            d.extractedAt = Date()
            // A lab report's clinical date is its earliest sample time (places the document in its ward stay).
            if d.documentDate == nil {
                let first = out.labs.filter { $0.timelineAt != nil }.min { $0.timelineAt! < $1.timelineAt! }
                if let f = first {
                    d.documentDate = f.timelineAt; d.documentDatePrecision = f.timelinePrecision
                } else if let e = out.events.filter({ $0.startAt != nil }).min(by: { $0.startAt! < $1.startAt! }) {
                    d.documentDate = e.startAt; d.documentDatePrecision = e.startPrecision
                }
            }
            if d.signedAt == nil { d.signedAt = out.specimens.compactMap(\.reportedAt).max() }
            if d.kind == .other, let k = out.detectedKind { d.kind = k }
            try d.update(db)
            try reassign(patientIds: Set(out.labs.map(\.patientId) + out.events.map(\.patientId) + out.observations.map(\.patientId)
                                         + [document.patientId].compactMap { $0 }), db: db)
            try AuditEntry(projectId: document.projectId, actor: actor, action: .extract, entity: "document", entityId: document.id,
                           note: "\(out.engine): \(summary.labsInserted) labs\(remapped > 0 ? " (\(remapped) reviewed rows mapped to an item)" : ""), \(summary.observationsInserted) observations, \(out.events.count) events, \(out.fieldValues.count) values, \(summary.duplicatesSkipped) duplicates skipped").insert(db)
            return summary
        }
    }

    /// Set (or clear) a document's clinical date by hand; its facts' placement follows.
    public func setDocumentDate(documentId: String, date: Date?, precision: TimePrecision?, actor: String) throws {
        try writer.write { db in
            guard var d = try Document.fetchOne(db, key: documentId) else { throw RepositoryError.documentNotFound }
            try self.ensureWritable(db, projectId: d.projectId)
            let old = d.documentDate.map { DayMath.iso($0, precision: d.documentDatePrecision) } ?? ""
            d.documentDate = date
            d.documentDatePrecision = date == nil ? nil : (precision ?? .minute)
            try d.update(db)
            if let pid = d.patientId { try reassign(patientIds: [pid], db: db) }
            try AuditEntry(projectId: d.projectId, actor: actor, action: .update, entity: "document", entityId: d.id, field: "documentDate",
                           oldValue: old, newValue: date.map { DayMath.iso($0, precision: d.documentDatePrecision) } ?? "").insert(db)
        }
    }

    // MARK: reviewers

    public func reviewers() throws -> [Reviewer] { try writer.read { try Reviewer.order(Column("displayName")).fetchAll($0) } }

    public func saveReviewer(_ r: Reviewer) throws { try writer.write { try r.save($0) } }

    /// Reviewer id for a display name (created on first use) — `verifiedBy` stores it.
    func reviewerId(_ name: String, db: Database) throws -> String {
        if let r = try Reviewer.filter(Column("displayName") == name).fetchOne(db) { return r.id }
        let r = Reviewer(id: Reviewer.legacyId(name), displayName: name)
        try r.save(db)
        return r.id
    }

    public enum ReviewDecision: Sendable { case accept, reject, edit(LabResult) }

    public func review(labId: String, decision: ReviewDecision, actor: String, projectId: String) throws {
        try writer.write { db in
            try self.ensureWritable(db, projectId: projectId)
            guard var r = try LabResult.fetchOne(db, key: labId) else { return }
            let old = r.displayValue + " " + r.unit
            switch decision {
            case .accept: r.reviewStatus = .accepted
            case .reject: r.reviewStatus = .rejected
            case .edit(let new): r = new; r.reviewStatus = .edited
            }
            r.verifiedBy = try reviewerId(actor, db: db)
            r.verifiedAt = Date()
            // A hand edit keeps the literal in step with the edited parts (the extracted literal is in the audit log).
            if case .edit = decision {
                let kind = ResultValueParser.kind(comparator: r.comparator, value: r.value, valueText: r.valueText)
                if r.valueKind == .numeric || r.valueKind == .censored || kind == .numeric || kind == .censored { r.valueKind = kind }
                r.valueRaw = ResultValueParser.literal(comparator: r.comparator, value: r.value, valueText: r.valueText, kind: r.valueKind)
            }
            try r.update(db)
            if case .edit = decision { try reassign(patientIds: [r.patientId], db: db) }
            let action: AuditAction = switch decision { case .accept: .verify; case .reject: .reject; case .edit: .update }
            try AuditEntry(projectId: projectId, actor: actor, action: action, entity: "labResult", entityId: r.id,
                           field: r.rawName, oldValue: old, newValue: r.displayValue + " " + r.unit).insert(db)
        }
    }

    public func reviewEvent(id: String, accept: Bool, isIndex: Bool? = nil, startAt: Date? = nil, actor: String, projectId: String) throws {
        try writer.write { db in
            try self.ensureWritable(db, projectId: projectId)
            guard var e = try ClinicalEvent.fetchOne(db, key: id) else { return }
            e.reviewStatus = accept ? (startAt != nil ? .edited : .accepted) : .rejected
            if let i = isIndex { e.isIndexEvent = i }
            if let s = startAt { e.startAt = s }
            e.verifiedBy = try reviewerId(actor, db: db); e.verifiedAt = Date()
            try e.update(db)
            if startAt != nil { try reassign(patientIds: [e.patientId], db: db) }
            try AuditEntry(projectId: projectId, actor: actor, action: accept ? .verify : .reject, entity: "clinicalEvent",
                           entityId: id, field: e.kind.rawValue, newValue: e.name).insert(db)
        }
    }

    public func addEvent(_ e: ClinicalEvent, projectId: String, actor: String) throws {
        try writer.write { db in
            try self.ensureWritable(db, projectId: projectId)
            try e.insert(db)
            try reassign(patientIds: [e.patientId], db: db)
            try AuditEntry(projectId: projectId, actor: actor, action: .create, entity: "clinicalEvent", entityId: e.id, newValue: e.name).insert(db)
        }
    }

    public func addPatient(_ p: Patient, actor: String) throws {
        try writer.write { db in
            try self.ensureWritable(db, projectId: p.projectId)
            try p.insert(db)
            try AuditEntry(projectId: p.projectId, actor: actor, action: .create, entity: "patient", entityId: p.id, newValue: p.studyCode).insert(db)
        }
    }

    // MARK: derivation

    /// Run all derivation rules of a project and upsert the results. Returns how many values changed.
    @discardableResult
    public func runDerivations(projectId: String, actor: String) throws -> Int {
        let s = try snapshot(projectId: projectId)
        let ctx = s.derivationContext(dictionary: try labDictionary())
        let derived = s.rules.flatMap { DerivationEngine.run($0, ctx, actor: actor) }
        return try writer.write { db in
            var n = 0
            for d in derived where try upsert(d.value, db: db, actor: actor, audit: true) { n += 1 }
            // A derived value the current rule no longer produces (window changed, fact rejected) is removed, so no
            // value survives with an older rule version. Manual / edited values are never touched.
            let produced = Set(derived.map { "\($0.value.patientId)|\($0.value.fieldKey)|\($0.value.instance)|\($0.value.arrayIndex)" })
            for r in s.rules {
                let stale = s.values.filter { v in
                    v.fieldKey == r.targetFieldKey && v.instance == r.instance && v.origin == .derived && v.reviewStatus != .edited
                        && !produced.contains("\(v.patientId)|\(v.fieldKey)|\(v.instance)|\(v.arrayIndex)")
                }
                for v in stale {
                    try FieldValue.deleteOne(db, key: v.id)
                    try AuditEntry(projectId: projectId, actor: actor, action: .derive, entity: "fieldValue", entityId: v.id, field: v.fieldKey,
                                   oldValue: v.value ?? v.missing?.rawValue ?? "", note: "no longer derived by \(r.ruleKey) v\(r.version)").insert(db)
                    n += 1
                }
            }
            return n
        }
    }

    /// Save a rule. When what it computes changed, its version goes up by one (values derived by the old version keep
    /// their old version stamp until derivations run again).
    @discardableResult
    public func saveRule(_ r: DerivationRule, actor: String) throws -> DerivationRule {
        try writer.write { db in
            var r = r
            try self.ensureWritable(db, projectId: r.projectId)
            if r.ruleKey.isEmpty { r.ruleKey = r.targetFieldKey }
            let old = try DerivationRule.fetchOne(db, key: r.id)
            if let o = old { r.version = o.definitionHash == r.definitionHash ? max(o.version, r.version) : max(o.version, r.version) + 1 }
            try r.save(db)
            try AuditEntry(projectId: r.projectId, actor: actor, action: .update, entity: "derivationRule", entityId: r.id,
                           field: r.targetFieldKey, oldValue: old.map { "\($0.ruleKey) v\($0.version): \($0.summaryZh)" } ?? "",
                           newValue: "\(r.ruleKey) v\(r.version): \(r.summaryZh)").insert(db)
            return r
        }
    }

    // MARK: lab dictionary

    public func labDictionary() throws -> LabDictionary {
        var dict = LabDictionary.builtInWithoutSynonymTable
        let custom = try writer.read { try LabItem.fetchAll($0) }
        for item in custom {
            // A stored row of a built-in item only carries learned synonyms (rows from before v6); the built-in
            // metadata (domain, LOINC, MIMIC mapping, plausible range) stays authoritative.
            if dict.item(id: item.id) != nil, LabDictionary.builtInWithoutSynonymTable.item(id: item.id) != nil {
                for syn in item.synonyms { dict.addSynonym(syn, to: item.id) }
            } else {
                dict.add(item)
            }
        }
        return dict.applying(try synonymTable())
    }

    /// Built-in synonyms overlaid with this device's rows (user-added, learned, switched off).
    public func synonymTable() throws -> SynonymTable {
        SynonymTable.merged(stored: try writer.read { try SynonymEntry.order(Column("updatedAt")).fetchAll($0) })
    }

    /// Add or change a synonym. Editing a built-in row stores a user row with the same term (the built-in stays in
    /// the bundled set, the stored row wins).
    public func saveSynonym(_ e: SynonymEntry) throws {
        var e = e
        e.term = e.term.trimmingCharacters(in: .whitespacesAndNewlines)
        e.target = e.target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !e.term.isEmpty, !e.target.isEmpty else { throw RepositoryError.invalidSynonym }
        if e.kind == .labItem {
            guard let id = Int(e.target), try labDictionary().item(id: id) != nil else { throw RepositoryError.invalidSynonym }
        }
        if e.source == .builtIn { e.source = .user; e.id = NewID.make() }
        e.updatedAt = Date()
        let toSave = e
        try writer.write { db in
            // One stored row per term.
            let k = toSave.mergeKey
            for old in try SynonymEntry.filter(Column("kind") == toSave.kind.rawValue).fetchAll(db) where old.mergeKey == k && old.id != toSave.id {
                _ = try SynonymEntry.deleteOne(db, key: old.id)
            }
            try toSave.save(db)
        }
    }

    /// Switch a synonym on or off (built-ins get a stored override row).
    public func setSynonymEnabled(_ e: SynonymEntry, enabled: Bool) throws {
        var e = e
        e.enabled = enabled
        try saveSynonym(e)
    }

    /// Delete a stored row (a built-in term comes back with its bundled target).
    public func deleteSynonym(id: String) throws { _ = try writer.write { try SynonymEntry.deleteOne($0, key: id) } }

    /// Remember a raw name the reviewer mapped to an item (synonym table grows with use).
    public func learnSynonym(_ raw: String, itemId: Int) throws {
        let dict = try labDictionary()
        guard dict.item(id: itemId) != nil else { return }
        if let m = dict.match(raw), m.item.id == itemId, m.confidence >= 0.98 { return }   // already an exact synonym
        try saveSynonym(SynonymEntry(kind: .labItem, term: raw, target: String(itemId), note: "learned in review", source: .learned))
    }

    // MARK: versions, recipes, audit

    /// b13 (P0-5): the release records how many values were still waiting for review and how many QC issues were open
    /// (`openQCIssues` from the app's QC run), and the person confirmed freezing with those numbers on screen.
    public func freeze(projectId: String, major: Bool, note: String, actor: String, appVersion: String = "",
                       openQCIssues: Int? = nil) throws -> DatasetVersion {
        let s = try snapshot(projectId: projectId)
        let prev = s.versions.first
        var meta = metadata(s, appVersion: appVersion)
        meta.pendingReviewValues = Self.pendingReviewCount(s.values, fieldKeys: Set(s.fields.filter { !$0.isDeprecated }.map(\.key)))
        meta.openQCIssues = openQCIssues
        let v = Versioning.freeze(projectId: projectId, label: Versioning.nextLabel(after: prev?.label, major: major), previous: prev,
                                  fields: s.fields, patients: s.patients, values: s.values, actor: actor, note: note,
                                  metadata: meta)
        try writer.write { db in
            try v.insert(db)
            try AuditEntry(projectId: projectId, actor: actor, action: .freeze, entity: "datasetVersion", entityId: v.id,
                           newValue: v.versionId).insert(db)
        }
        return v
    }

    /// Release provenance (MIMIC-code `_metadata`): app / dictionary / schema / rule / model versions and fact counts.
    public func metadata(_ s: ProjectSnapshot, appVersion: String) -> DatasetMetadata {
        let current = Dictionary(s.rules.map { ($0.targetFieldKey, $0) }, uniquingKeysWith: { a, _ in a })
        let stale = s.values.filter { v in
            guard v.origin == .derived, let r = current[v.fieldKey] else { return false }
            return v.derivedByRuleVersion.map { $0 < r.version } ?? true
        }.count
        let models = Set(s.labs.map(\.modelVersion) + s.events.map(\.modelVersion) + s.observations.map(\.modelVersion)
                         + s.specimens.map(\.modelVersion)).filter { !$0.isEmpty }
        let counts: [String: Int] = ["patient": s.patients.count, "encounter": s.encounters.count, "transfer": s.transfers.count,
                                     "labResult": s.labs.count, "observation": s.observations.count, "specimen": s.specimens.count,
                                     "clinicalEvent": s.events.count, "document": s.documents.count]
        return DatasetMetadata(appVersion: appVersion, dictionaryVersion: LabDictionary.version, schemaVersion: AppDatabase.schemaVersion,
                               rules: s.rules.map { .init(ruleKey: $0.ruleKey, version: $0.version, targetFieldKey: $0.targetFieldKey) }
                                   .sorted { $0.ruleKey < $1.ruleKey },
                               modelVersions: models.sorted(), factCounts: counts, staleDerivedValues: stale)
    }

    public func recipes(projectId: String) throws -> [ExportRecipe] {
        try writer.read { try ExportRecipe.filter(Column("projectId") == projectId).order(Column("createdAt").desc).fetchAll($0) }
    }

    public func saveRecipe(_ r: ExportRecipe) throws { try writer.write { try r.save($0) } }

    public func deleteRecipe(id: String) throws { _ = try writer.write { try ExportRecipe.deleteOne($0, key: id) } }

    public func logExport(projectId: String, recipe: ExportRecipe, versionId: String, actor: String) throws {
        try writer.write { db in
            try AuditEntry(projectId: projectId, actor: actor, action: .export, entity: "exportRecipe", entityId: recipe.id,
                           newValue: versionId, note: "\(recipe.shape.rawValue) \(recipe.formats.map(\.rawValue).joined(separator: "+"))").insert(db)
        }
    }

    public func audit(projectId: String, limit: Int = 500) throws -> [AuditEntry] {
        try writer.read { try AuditEntry.filter(Column("projectId") == projectId).order(Column("at").desc).limit(limit).fetchAll($0) }
    }

    public func saveSettings(_ s: ProjectSettings) throws {
        try writer.write { db in
            try self.ensureWritable(db, projectId: s.projectId)
            try s.save(db)
        }
    }

    // MARK: admissions & ward stays

    public func encounters(patientId: String) throws -> [Encounter] {
        try writer.read { try Encounter.filter(Column("patientId") == patientId).order(Column("admitAt")).fetchAll($0) }
    }

    public func transfers(patientId: String) throws -> [Transfer] {
        try writer.read { try Transfer.filter(Column("patientId") == patientId).order(Column("inAt")).fetchAll($0) }
    }

    /// Add or change an admission; the patient's facts are placed again.
    public func saveEncounter(_ e: Encounter, actor: String) throws {
        let e = e.normalized()
        try writer.write { db in
            try self.ensureWritable(db, patientId: e.patientId)
            let old = try Encounter.fetchOne(db, key: e.id)
            try e.save(db)
            try reassign(patientIds: [e.patientId], db: db)
            if let pid = try projectId(patientId: e.patientId, db: db) {
                try AuditEntry(projectId: pid, actor: actor, action: old == nil ? .create : .update, entity: "encounter", entityId: e.id,
                               oldValue: old.map(Self.describe) ?? "", newValue: Self.describe(e)).insert(db)
            }
        }
    }

    public func deleteEncounter(id: String, actor: String) throws {
        try writer.write { db in
            guard let e = try Encounter.fetchOne(db, key: id) else { return }
            try self.ensureWritable(db, patientId: e.patientId)
            try e.delete(db)
            try reassign(patientIds: [e.patientId], db: db)
            if let pid = try projectId(patientId: e.patientId, db: db) {
                try AuditEntry(projectId: pid, actor: actor, action: .delete, entity: "encounter", entityId: id, oldValue: Self.describe(e)).insert(db)
            }
        }
    }

    /// Add or change a ward stay. The encounter must belong to the same patient and the stay must not end before
    /// it starts; the patient's facts are placed again in the same transaction.
    public func saveTransfer(_ t: Transfer, actor: String) throws {
        try writer.write { db in
            try self.ensureWritable(db, patientId: t.patientId)
            guard let e = try Encounter.fetchOne(db, key: t.encounterId) else { throw RepositoryError.encounterNotFound }
            guard e.patientId == t.patientId else { throw RepositoryError.transferEncounterMismatch }
            if let o = t.outAt, o < t.inAt { throw RepositoryError.invalidStayTimes }
            let old = try Transfer.fetchOne(db, key: t.id)
            try t.save(db)
            try reassign(patientIds: [t.patientId], db: db)
            if let pid = try projectId(patientId: t.patientId, db: db) {
                try AuditEntry(projectId: pid, actor: actor, action: old == nil ? .create : .update, entity: "transfer", entityId: t.id,
                               oldValue: old.map(Self.describe) ?? "", newValue: Self.describe(t)).insert(db)
            }
        }
    }

    public func deleteTransfer(id: String, actor: String) throws {
        try writer.write { db in
            guard let t = try Transfer.fetchOne(db, key: id) else { return }
            try self.ensureWritable(db, patientId: t.patientId)
            try t.delete(db)
            try reassign(patientIds: [t.patientId], db: db)
            if let pid = try projectId(patientId: t.patientId, db: db) {
                try AuditEntry(projectId: pid, actor: actor, action: .delete, entity: "transfer", entityId: id, oldValue: Self.describe(t)).insert(db)
            }
        }
    }

    /// Place every timestamped fact of the project in its admission and ward stay by time (see StayAssignment).
    @discardableResult
    public func assignFactsToStays(projectId: String, actor: String) throws -> StayAssignmentSummary {
        try writer.write { db in
            let ids = try String.fetchAll(db, sql: "SELECT id FROM patient WHERE projectId = ?", arguments: [projectId])
            let r = try reassign(patientIds: Set(ids), db: db)
            let summary = StayAssignmentSummary(inStay: r.count(.stay), encounterOnly: r.count(.encounterOnly), unassigned: r.count(.unassigned),
                                                undated: r.count(.undated) + r.count(.unresolvable), conflicts: r.count(.conflict),
                                                changed: r.changedCount)
            try AuditEntry(projectId: projectId, actor: actor, action: .update, entity: "stayAssignment", entityId: projectId,
                           note: "in stay \(summary.inStay), admission only \(summary.encounterOnly), unassigned \(summary.unassigned), conflicts \(summary.conflicts), changed \(summary.changed)").insert(db)
            return summary
        }
    }

    /// One patient's admissions → ward stays → facts.
    public func patientTimeline(patientId: String) throws -> PatientTimeline {
        try writer.read { db in
            PatientTimeline.build(patientId: patientId,
                                  encounters: try Encounter.filter(Column("patientId") == patientId).fetchAll(db),
                                  transfers: try Transfer.filter(Column("patientId") == patientId).fetchAll(db),
                                  labs: try LabResult.filter(Column("patientId") == patientId).fetchAll(db),
                                  events: try ClinicalEvent.filter(Column("patientId") == patientId).fetchAll(db),
                                  documents: try Document.filter(Column("patientId") == patientId).fetchAll(db),
                                  observations: try ClinicalObservation.filter(Column("patientId") == patientId).fetchAll(db))
        }
    }

    /// Facts linked to one ward stay (queryable by stay id).
    public func facts(transferId: String) throws -> (labs: [LabResult], events: [ClinicalEvent], documents: [Document], observations: [ClinicalObservation]) {
        try writer.read { db in
            (try LabResult.filter(Column("transferId") == transferId).order(Column("sampledAt")).fetchAll(db),
             try ClinicalEvent.filter(Column("transferId") == transferId).order(Column("startAt")).fetchAll(db),
             try Document.filter(Column("transferId") == transferId).fetchAll(db),
             try ClinicalObservation.filter(Column("transferId") == transferId).order(Column("observedAt")).fetchAll(db))
        }
    }

    /// Re-place the facts of these patients and write back only the rows whose links changed.
    @discardableResult
    func reassign(patientIds: Set<String>, db: Database) throws -> StayAssignmentResult {
        let ids = Array(patientIds)
        let result = StayAssignment.assign(
            labs: try LabResult.filter(ids.contains(Column("patientId"))).fetchAll(db),
            events: try ClinicalEvent.filter(ids.contains(Column("patientId"))).fetchAll(db),
            documents: try Document.filter(ids.contains(Column("patientId"))).fetchAll(db),
            observations: try ClinicalObservation.filter(ids.contains(Column("patientId"))).fetchAll(db),
            resolver: StayResolver(encounters: try Encounter.filter(ids.contains(Column("patientId"))).fetchAll(db),
                                   transfers: try Transfer.filter(ids.contains(Column("patientId"))).fetchAll(db)))
        for l in result.labs where result.changedLabIds.contains(l.id) { try l.update(db) }
        for e in result.events where result.changedEventIds.contains(e.id) { try e.update(db) }
        for d in result.documents where result.changedDocumentIds.contains(d.id) { try d.update(db) }
        for o in result.observations where result.changedObservationIds.contains(o.id) { try o.update(db) }
        return result
    }

    func projectId(patientId: String, db: Database) throws -> String? {
        try String.fetchOne(db, sql: "SELECT projectId FROM patient WHERE id = ?", arguments: [patientId])
    }

    static func describe(_ e: Encounter) -> String {
        "\(e.kind.rawValue) \(e.department) \(e.admitAt.map { DayMath.iso($0) } ?? "?")–\(e.dischargeAt.map { DayMath.iso($0) } ?? "")"
    }

    static func describe(_ t: Transfer) -> String {
        "\(t.department) [\(t.careUnitType.rawValue)] \(DayMath.iso(t.inAt))–\(t.outAt.map { DayMath.iso($0) } ?? "")"
    }

    // MARK: outcomes, observations, transfer import

    /// Patient-level death and follow-up (MIMIC `patients.dod`, with an explicit follow-up cut-off).
    public func savePatientOutcome(patientId: String, deathDate: Date?, deathSource: DeathSource?, lastKnownAliveDate: Date?,
                                   actor: String) throws {
        try writer.write { db in
            guard var p = try Patient.fetchOne(db, key: patientId) else { throw RepositoryError.patientNotFound }
            try self.ensureWritable(db, projectId: p.projectId)
            func day(_ d: Date?) -> String { d.map { DayMath.iso($0, time: false) } ?? "-" }
            let old = "\(day(p.deathDate))|\(day(p.lastKnownAliveDate))"
            p.deathDate = deathDate; p.deathSource = deathDate == nil ? nil : (deathSource ?? .unknown); p.lastKnownAliveDate = lastKnownAliveDate
            try p.update(db)
            try AuditEntry(projectId: p.projectId, actor: actor, action: .update, entity: "patient", entityId: p.id, field: "outcome",
                           oldValue: old, newValue: "\(day(deathDate))|\(day(lastKnownAliveDate))").insert(db)
        }
    }

    public func saveObservation(_ o: ClinicalObservation, actor: String) throws {
        try writer.write { db in
            try self.ensureWritable(db, patientId: o.patientId)
            let old = try ClinicalObservation.fetchOne(db, key: o.id)
            var o = o
            if o.method == .manual { o.verifiedBy = try reviewerId(actor, db: db); o.verifiedAt = Date() }
            try o.save(db)
            try reassign(patientIds: [o.patientId], db: db)
            if let pid = try projectId(patientId: o.patientId, db: db) {
                try AuditEntry(projectId: pid, actor: actor, action: old == nil ? .create : .update, entity: "observation", entityId: o.id,
                               field: String(o.itemId), oldValue: old?.valueRaw ?? "", newValue: o.valueRaw).insert(db)
            }
        }
    }

    public func reviewObservation(id: String, accept: Bool, actor: String) throws {
        try writer.write { db in
            guard var o = try ClinicalObservation.fetchOne(db, key: id) else { return }
            try self.ensureWritable(db, patientId: o.patientId)
            o.reviewStatus = accept ? .accepted : .rejected
            o.verifiedBy = try reviewerId(actor, db: db); o.verifiedAt = Date()
            try o.update(db)
            if let pid = try projectId(patientId: o.patientId, db: db) {
                try AuditEntry(projectId: pid, actor: actor, action: accept ? .verify : .reject, entity: "observation", entityId: id,
                               newValue: o.valueRaw).insert(db)
            }
        }
    }

    public func deleteObservation(id: String, actor: String) throws {
        try writer.write { db in
            guard let o = try ClinicalObservation.fetchOne(db, key: id) else { return }
            try self.ensureWritable(db, patientId: o.patientId)
            try o.delete(db)
            if let pid = try projectId(patientId: o.patientId, db: db) {
                try AuditEntry(projectId: pid, actor: actor, action: .delete, entity: "observation", entityId: id, oldValue: o.valueRaw).insert(db)
            }
        }
    }

    /// Store ward stays read from a spreadsheet (new patients and admissions included) and place the facts.
    public func importTransfers(_ r: TransferImportResult, projectId: String, source: String, actor: String) throws {
        try writer.write { db in
            try self.ensureWritable(db, projectId: projectId)
            for p in r.newPatients { try p.insert(db) }
            for e in r.newEncounters { try e.insert(db) }
            for t in r.transfers { try t.insert(db) }
            try reassign(patientIds: Set(r.transfers.map(\.patientId)), db: db)
            try AuditEntry(projectId: projectId, actor: actor, action: .importData, entity: "transfers", entityId: source,
                           note: "rows \(r.rowsRead), stays \(r.transfers.count), new admissions \(r.newEncounters.count), new patients \(r.newPatients.count), issues \(r.issues.count)").insert(db)
        }
    }

    // MARK: evaluation

    public func extractionRuns(projectId: String) throws -> [ExtractionRun] {
        try writer.read { try ExtractionRun.filter(Column("projectId") == projectId).order(Column("startedAt")).fetchAll($0) }
    }

    public func saveExtractionRun(_ r: ExtractionRun) throws { try writer.write { try r.save($0) } }

    /// Store (or clear, with nil) the project's gold standard. Validated before it is stored.
    public func setGoldStandard(projectId: String, data: Data?, name: String?) throws {
        if let d = data { _ = try GoldStandard.parse(d) }
        try writer.write { db in
            var s = try ProjectSettings.fetchOne(db, key: projectId) ?? ProjectSettings(projectId: projectId)
            s.goldStandard = data; s.goldStandardName = data == nil ? nil : name
            try s.save(db)
            try AuditEntry(projectId: projectId, actor: "", action: .importData, entity: "goldStandard", entityId: name ?? "",
                           note: data == nil ? "removed" : "\(data!.count) bytes").insert(db)
        }
    }

    /// Accuracy + latency of extraction for a project against the review or the imported gold standard.
    public func evaluation(projectId: String, useGold: Bool, dictionary: LabDictionary = .builtIn) throws -> EvaluationReport {
        let s = try snapshot(projectId: projectId)
        let runs = try extractionRuns(projectId: projectId)
        var reference = EvalReference.confirmed
        if useGold, let d = s.settings.goldStandard { reference = .gold(try GoldStandard.parse(d)) }
        return ExtractionEvaluator.evaluate(runs: runs, documents: s.documents, labs: s.labs, events: s.events,
                                            observations: s.observations, values: s.values, reference: reference, dictionary: dictionary)
    }

    /// A fact the extraction missed, added by the reviewer for a document (counts as "missed" in the evaluation).
    public func addMissedLab(_ l: LabResult, projectId: String, actor: String) throws {
        try writer.write { db in
            try self.ensureWritable(db, projectId: projectId)
            var l = l
            l.method = .manual; l.reviewStatus = .accepted
            l.verifiedBy = try reviewerId(actor, db: db); l.verifiedAt = Date()
            try l.insert(db)
            try reassign(patientIds: [l.patientId], db: db)
            try AuditEntry(projectId: projectId, actor: actor, action: .create, entity: "labResult", entityId: l.id,
                           field: l.rawName, newValue: l.displayValue + " " + l.unit, note: "missed by extraction").insert(db)
        }
    }

    // MARK: demo

    /// Install the synthetic demo project (replacing an earlier demo).
    @discardableResult
    public func installDemo(actor: String) throws -> Project {
        let demo = DemoData.make()
        try writer.write { db in
            try Project.filter(Column("isDemo") == true).deleteAll(db)
            try demo.project.insert(db)
            try ProjectSettings(projectId: demo.project.id, qc: StudyTemplates.pleuralWangQC).insert(db)
            for f in demo.fields { try f.insert(db) }
            for r in demo.rules { try r.insert(db) }
            for p in demo.patients { try p.insert(db) }
            for e in demo.encounters { try e.insert(db) }
            for t in demo.transfers { try t.insert(db) }
            for e in demo.events { try e.insert(db) }
            for sp in demo.specimens { try sp.insert(db) }
            for l in demo.labs { try l.insert(db) }
            for o in demo.observations { try o.insert(db) }
            for v in demo.values { try upsert(v, db: db, actor: actor, audit: false) }
            try AuditEntry(projectId: demo.project.id, actor: actor, action: .create, entity: "project", entityId: demo.project.id,
                           note: "synthetic demo").insert(db)
        }
        return demo.project
    }
}
