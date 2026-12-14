// OiOi Cohort Atlas · b9 project settings in the store: rename, append a template's missing variables (never
// delete / deprecate / redefine), and the date-shift lock once data was imported (ProjectAdjust).

import Foundation
import GRDB
import CohortCore

extension CohortRepository {
    static func dateShiftLocked(_ db: Database, projectId: String) throws -> Bool {
        let patients = try Patient.filter(Column("projectId") == projectId).fetchCount(db)
        let documents = try Document.filter(Column("projectId") == projectId).fetchCount(db)
        return ProjectAdjust.dateShiftLocked(patientCount: patients, documentCount: documents)
    }

    /// True once the project holds patients or documents: its date-shift policy can no longer change.
    public func isDateShiftLocked(projectId: String) throws -> Bool {
        try writer.read { try Self.dateShiftLocked($0, projectId: projectId) }
    }

    /// New title (trimmed; empty is refused).
    public func renameProject(id: String, name: String, actor: String) throws {
        guard let new = ProjectAdjust.normalizedName(name) else { throw RepositoryError.emptyProjectName }
        try writer.write { db in
            try self.ensureWritable(db, projectId: id)
            guard var p = try Project.fetchOne(db, key: id) else { throw RepositoryError.projectNotFound }
            let old = p.name
            guard old != new else { return }
            p.name = new
            try p.update(db)
            try AuditEntry(projectId: id, actor: actor, action: .update, entity: "project", entityId: id, field: "name",
                           oldValue: old, newValue: new).insert(db)
        }
    }

    /// Change the date-shift policy; refused with `dateShiftLocked` once the project holds data.
    public func setDateShiftPolicy(projectId: String, policy: DateShiftPolicy, actor: String) throws {
        try writer.write { db in
            try self.ensureWritable(db, projectId: projectId)
            guard var p = try Project.fetchOne(db, key: projectId) else { throw RepositoryError.projectNotFound }
            guard p.dateShiftPolicy != policy else { return }
            if try Self.dateShiftLocked(db, projectId: projectId) { throw RepositoryError.dateShiftLocked }
            let old = p.dateShiftPolicy
            p.dateShiftPolicy = policy
            try p.update(db)
            try AuditEntry(projectId: projectId, actor: actor, action: .update, entity: "project", entityId: projectId,
                           field: "dateShiftPolicy", oldValue: old.rawValue, newValue: policy.rawValue).insert(db)
        }
    }

    /// Variables `appendTemplate` would add (for the confirmation).
    public func templateAppendPreview(_ t: ProjectTemplate, projectId: String) throws -> [FieldDefinition] {
        try writer.read { db in
            ProjectAdjust.missingFields(of: t, in: try FieldDefinition.filter(Column("projectId") == projectId).fetchAll(db))
        }
    }

    /// Switch the project's starting template: append only the template's variables that are not present yet
    /// (with their derivation rules, and QC rules whose fields all exist afterwards). Existing variables, their
    /// definitions, Field IDs, deprecation state and every value are left as they are. The project remembers the
    /// new template as its starting template.
    @discardableResult
    public func appendTemplate(_ t: ProjectTemplate, projectId: String, actor: String) throws -> TemplateAppendSummary {
        try writer.write { db in
            try self.ensureWritable(db, projectId: projectId)
            guard var project = try Project.fetchOne(db, key: projectId) else { throw RepositoryError.projectNotFound }
            var existing = try FieldDefinition.filter(Column("projectId") == projectId).fetchAll(db)
            let missing = ProjectAdjust.missingFields(of: t, in: existing)
            var sum = TemplateAppendSummary(fieldsAlreadyPresent: t.fields.count - missing.count)
            var nextOrder = (existing.map(\.sortOrder).max() ?? 0) + 1
            var added = Set<String>()
            for tf in missing {
                var f = tf
                f.id = NewID.make(); f.projectId = projectId; f.revision = 1
                f.deprecatedAt = nil; f.deprecationNote = ""; f.replacedByKey = nil
                if f.fieldNumber <= 0 || existing.contains(where: { $0.fieldNumber == f.fieldNumber }) {
                    f.fieldNumber = try self.allocateFieldNumber(db, projectId: projectId, taken: Set(existing.map(\.fieldNumber)))
                }
                f.sortOrder = nextOrder; nextOrder += 1
                try f.insert(db)
                try FieldRevision(field: f, actor: actor, note: "template \(t.name) (append)").insert(db)
                existing.append(f)
                added.insert(f.key)
                sum.fieldsAdded += 1
            }
            let ruled = Set(try DerivationRule.filter(Column("projectId") == projectId).fetchAll(db).map(\.targetFieldKey))
            for r in t.rules where added.contains(r.targetFieldKey) && !ruled.contains(r.targetFieldKey) {
                var r = r
                r.id = NewID.make(); r.projectId = projectId; r.version = 1; r.createdAt = Date()
                try r.insert(db)
                sum.rulesAdded += 1
            }
            let keys = Set(existing.map(\.key))
            var settings = try ProjectSettings.fetchOne(db, key: projectId) ?? ProjectSettings(projectId: projectId)
            for l in t.qc.logic where keys.contains(l.ifField) && keys.contains(l.thenField) && !settings.qc.logic.contains(l) {
                settings.qc.logic.append(l); sum.qcRulesAdded += 1
            }
            for l in t.qc.temporal where keys.contains(l.earlierField) && keys.contains(l.laterField) && !settings.qc.temporal.contains(l) {
                settings.qc.temporal.append(l); sum.qcRulesAdded += 1
            }
            try settings.save(db)
            let oldKey = project.templateKey ?? ""
            if project.templateKey != t.id {
                project.templateKey = t.id
                try project.update(db)
            }
            try AuditEntry(projectId: projectId, actor: actor, action: .importData, entity: "template", entityId: t.id,
                           field: "templateKey", oldValue: oldKey, newValue: t.id,
                           note: "\(t.name): append fields +\(sum.fieldsAdded) (present \(sum.fieldsAlreadyPresent)), rules +\(sum.rulesAdded), qc +\(sum.qcRulesAdded)").insert(db)
            return sum
        }
    }
}
