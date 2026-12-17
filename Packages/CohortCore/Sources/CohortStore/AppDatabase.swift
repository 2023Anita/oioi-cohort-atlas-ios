// OiOi Cohort Atlas · SQLite store (GRDB).
// Why GRDB rather than SwiftData: explicit relational schema and migrations (the fact layer is MIMIC-like
// tables with foreign keys and indices), SQL for the missing-data / export queries over tens of thousands of
// values, deterministic tests on Linux, and no implicit CloudKit coupling — PHI must never reach iCloud
// (App Review 5.1.3(ii)). Storage hardening happens in `StorageLocation` (complete file protection +
// excluded from backup); the app's entitlement also sets the default data-protection class to Complete.

import Foundation
import GRDB
import CohortCore

public final class AppDatabase: Sendable {
    public let writer: any DatabaseWriter

    public init(_ writer: any DatabaseWriter) throws {
        self.writer = writer
        try Self.migrator.migrate(writer)
    }

    /// In-memory database (tests, previews).
    public static func inMemory() throws -> AppDatabase {
        try AppDatabase(DatabaseQueue(configuration: configuration()))
    }

    /// On-disk database at `url` (WAL mode, foreign keys on).
    public static func open(at url: URL) throws -> AppDatabase {
        try AppDatabase(DatabasePool(path: url.path, configuration: configuration()))
    }

    static func configuration() -> Configuration {
        var c = Configuration()
        c.foreignKeysEnabled = true
        c.label = "CohortAtlas"
        return c
    }

    static var migrator: DatabaseMigrator {
        var m = DatabaseMigrator()
        #if DEBUG
        m.eraseDatabaseOnSchemaChange = false
        #endif
        m.registerMigration("v1") { db in
            try db.create(table: "project") { t in
                t.primaryKey("id", .text)
                t.column("name", .text).notNull()
                t.column("summary", .text).notNull().defaults(to: "")
                t.column("ethicsApprovalRef", .text).notNull().defaults(to: "")
                t.column("centerCode", .text).notNull().defaults(to: "")
                t.column("templateKey", .text)
                t.column("createdAt", .datetime).notNull()
                t.column("isDemo", .boolean).notNull().defaults(to: false)
            }
            try db.create(table: "patient") { t in
                t.primaryKey("id", .text)
                t.column("projectId", .text).notNull().indexed().references("project", onDelete: .cascade)
                t.column("studyCode", .text).notNull()
                t.column("sex", .text).notNull()
                t.column("birthYear", .integer)
                t.column("dateShiftDays", .integer).notNull()
                t.column("sourceRecordId", .text).notNull()
                t.column("createdAt", .datetime).notNull()
                t.uniqueKey(["projectId", "studyCode"])
            }
            try db.create(table: "encounter") { t in
                t.primaryKey("id", .text)
                t.column("patientId", .text).notNull().indexed().references("patient", onDelete: .cascade)
                t.column("kind", .text).notNull()
                t.column("admitAt", .datetime)
                t.column("dischargeAt", .datetime)
                t.column("department", .text).notNull()
            }
            try db.create(table: "document") { t in
                t.primaryKey("id", .text)
                t.column("projectId", .text).notNull().indexed().references("project", onDelete: .cascade)
                t.column("patientId", .text).indexed().references("patient", onDelete: .setNull)
                t.column("encounterId", .text).references("encounter", onDelete: .setNull)
                t.column("fileName", .text).notNull()
                t.column("storedPath", .text).notNull()
                t.column("kind", .text).notNull()
                t.column("pageCount", .integer).notNull()
                t.column("sha256", .text).notNull()
                t.column("ocrText", .text).notNull()
                t.column("textSource", .text).notNull()
                t.column("importedAt", .datetime).notNull()
                t.column("extractedAt", .datetime)
                t.uniqueKey(["projectId", "sha256"])
            }
            try db.create(table: "specimen") { t in
                t.primaryKey("id", .text)
                t.column("patientId", .text).notNull().indexed().references("patient", onDelete: .cascade)
                t.column("encounterId", .text).references("encounter", onDelete: .setNull)
                t.column("type", .text).notNull()
                t.column("collectedAt", .datetime)
                t.column("code", .text).notNull()
            }
            // User-added lab items and learned synonyms (built-ins live in code: LabDictionary.builtIn).
            try db.create(table: "labItem") { t in
                t.primaryKey("id", .integer)
                t.column("name", .text).notNull()
                t.column("nameZh", .text).notNull()
                t.column("abbreviation", .text).notNull()
                t.column("synonyms", .jsonText).notNull()
                t.column("loinc", .text)
                t.column("unit", .text).notNull()
                t.column("specimen", .text).notNull()
                t.column("category", .text).notNull()
                t.column("plausibleLow", .double)
                t.column("plausibleHigh", .double)
            }
            try db.create(table: "labResult") { t in
                t.primaryKey("id", .text)
                t.column("patientId", .text).notNull().indexed().references("patient", onDelete: .cascade)
                t.column("encounterId", .text).references("encounter", onDelete: .setNull)
                t.column("specimenId", .text).references("specimen", onDelete: .setNull)
                t.column("specimen", .text).notNull()
                t.column("itemId", .integer).indexed()
                t.column("rawName", .text).notNull()
                t.column("comparator", .text).notNull()
                t.column("value", .double)
                t.column("valueText", .text).notNull()
                t.column("unit", .text).notNull()
                t.column("refLow", .double)
                t.column("refHigh", .double)
                t.column("refText", .text).notNull()
                t.column("flag", .text)
                t.column("sampledAt", .datetime)
                t.column("reportedAt", .datetime)
                t.column("sourceDocumentId", .text).indexed().references("document", onDelete: .setNull)
                t.column("sourcePage", .integer)
                t.column("sourceBox", .jsonText)
                t.column("method", .text).notNull()
                t.column("modelVersion", .text).notNull()
                t.column("confidence", .double).notNull()
                t.column("reviewStatus", .text).notNull().indexed()
                t.column("verifiedBy", .text)
                t.column("verifiedAt", .datetime)
            }
            try db.create(table: "clinicalEvent") { t in
                t.primaryKey("id", .text)
                t.column("patientId", .text).notNull().indexed().references("patient", onDelete: .cascade)
                t.column("encounterId", .text).references("encounter", onDelete: .setNull)
                t.column("kind", .text).notNull()
                t.column("rawText", .text).notNull()
                t.column("name", .text).notNull()
                t.column("code", .text).notNull()
                t.column("codeSystem", .text).notNull()
                t.column("startAt", .datetime)
                t.column("endAt", .datetime)
                t.column("detail", .jsonText).notNull()
                t.column("isIndexEvent", .boolean).notNull()
                t.column("sourceDocumentId", .text).references("document", onDelete: .setNull)
                t.column("sourcePage", .integer)
                t.column("method", .text).notNull()
                t.column("confidence", .double).notNull()
                t.column("reviewStatus", .text).notNull()
                t.column("verifiedBy", .text)
                t.column("verifiedAt", .datetime)
            }
            try db.create(table: "fieldDefinition") { t in
                t.primaryKey("id", .text)
                t.column("projectId", .text).notNull().indexed().references("project", onDelete: .cascade)
                t.column("key", .text).notNull()
                t.column("fieldNumber", .integer).notNull()
                t.column("group", .text).notNull()
                t.column("label", .text).notNull()
                t.column("labelEn", .text).notNull()
                t.column("type", .text).notNull()
                t.column("unit", .text).notNull()
                t.column("codingTable", .jsonText)
                t.column("requirement", .text).notNull()
                t.column("condition", .text).notNull()
                t.column("definition", .text).notNull()
                t.column("collection", .text).notNull()
                t.column("minValue", .double)
                t.column("maxValue", .double)
                t.column("labItemId", .integer)
                t.column("specimen", .text)
                t.column("repeated", .boolean).notNull()
                t.column("sortOrder", .integer).notNull()
                t.uniqueKey(["projectId", "key"])
                t.uniqueKey(["projectId", "fieldNumber"])
            }
            try db.create(table: "fieldValue") { t in
                t.primaryKey("id", .text)
                t.column("projectId", .text).notNull().references("project", onDelete: .cascade)
                t.column("patientId", .text).notNull().references("patient", onDelete: .cascade)
                t.column("fieldKey", .text).notNull()
                t.column("instance", .integer).notNull()
                t.column("arrayIndex", .integer).notNull()
                t.column("value", .text)
                t.column("missing", .text)
                t.column("origin", .text).notNull()
                t.column("sourceFactId", .text)
                t.column("sourceDocumentId", .text)
                t.column("confidence", .double).notNull()
                t.column("reviewStatus", .text).notNull()
                t.column("updatedAt", .datetime).notNull()
                t.column("updatedBy", .text).notNull()
                // One value per patient × field × instance × slot.
                t.uniqueKey(["patientId", "fieldKey", "instance", "arrayIndex"])
            }
            try db.create(index: "fieldValue_project_field", on: "fieldValue", columns: ["projectId", "fieldKey"])
            try db.create(table: "derivationRule") { t in
                t.primaryKey("id", .text)
                t.column("projectId", .text).notNull().indexed().references("project", onDelete: .cascade)
                t.column("targetFieldKey", .text).notNull()
                t.column("labItemIds", .jsonText).notNull()
                t.column("specimen", .text)
                t.column("anchor", .jsonText).notNull()
                t.column("windowBeforeDays", .integer)
                t.column("windowAfterDays", .integer)
                t.column("selection", .text).notNull()
                t.column("preferBeforeAnchor", .boolean).notNull()
                t.column("instance", .integer).notNull()
                t.column("censored", .text).notNull()
                t.column("decimals", .integer)
            }
            try db.create(table: "auditEntry") { t in
                t.primaryKey("id", .text)
                t.column("projectId", .text).notNull().indexed().references("project", onDelete: .cascade)
                t.column("at", .datetime).notNull()
                t.column("actor", .text).notNull()
                t.column("action", .text).notNull()
                t.column("entity", .text).notNull()
                t.column("entityId", .text).notNull()
                t.column("field", .text).notNull()
                t.column("oldValue", .text).notNull()
                t.column("newValue", .text).notNull()
                t.column("note", .text).notNull()
            }
            try db.create(table: "datasetVersion") { t in
                t.primaryKey("id", .text)
                t.column("projectId", .text).notNull().indexed().references("project", onDelete: .cascade)
                t.column("label", .text).notNull()
                t.column("frozenAt", .datetime).notNull()
                t.column("frozenBy", .text).notNull()
                t.column("contentHash", .text).notNull()
                t.column("patientCount", .integer).notNull()
                t.column("valueCount", .integer).notNull()
                t.column("fieldCount", .integer).notNull()
                t.column("changelog", .text).notNull()
                t.column("snapshotCSV", .text).notNull()
                t.uniqueKey(["projectId", "label"])
            }
            try db.create(table: "exportRecipe") { t in
                t.primaryKey("id", .text)
                t.column("projectId", .text).notNull().indexed().references("project", onDelete: .cascade)
                t.column("name", .text).notNull()
                t.column("fields", .jsonText).notNull()
                t.column("shape", .text).notNull()
                t.column("formats", .jsonText).notNull()
                t.column("missingStyle", .text).notNull()
                t.column("reviewedOnly", .boolean).notNull()
                t.column("labelRow", .boolean).notNull()
                t.column("createdAt", .datetime).notNull()
            }
            try db.create(table: "projectSettings") { t in
                t.primaryKey("projectId", .text).references("project", onDelete: .cascade)
                t.column("qc", .jsonText).notNull()
                t.column("templateFile", .blob)
                t.column("templateFileName", .text)
            }
        }
        // v2 · ward stays (MIMIC-IV `transfers`): one row per department / care-unit stay inside an admission, and
        // every timestamped fact points at the stay its time falls in.
        m.registerMigration("v2_transfers") { db in
            try db.create(table: "transfer") { t in
                t.primaryKey("id", .text)
                t.column("encounterId", .text).notNull().indexed().references("encounter", onDelete: .cascade)
                t.column("patientId", .text).notNull().references("patient", onDelete: .cascade)
                t.column("department", .text).notNull()
                t.column("careUnitType", .text).notNull()
                t.column("inAt", .datetime).notNull()
                t.column("outAt", .datetime)
                t.column("sourceDocumentId", .text).references("document", onDelete: .setNull)
                t.column("method", .text).notNull()
                t.column("createdAt", .datetime).notNull()
            }
            try db.create(index: "transfer_patient_in", on: "transfer", columns: ["patientId", "inAt"])
            for table in ["labResult", "clinicalEvent", "document"] {
                try db.alter(table: table) { t in
                    t.add(column: "transferId", .text).references("transfer", onDelete: .setNull)
                }
                try db.create(index: "\(table)_transfer", on: table, columns: ["transferId"])
            }
            try db.alter(table: "document") { t in t.add(column: "documentDate", .datetime) }
            try db.alter(table: "derivationRule") { t in
                t.add(column: "scope", .jsonText)
                t.add(column: "stayMeasure", .text)
            }
        }
        // v3 · MIMIC-IV alignment (P0): raw value + value kind, time precision, specimen = report grouping, unified item
        // dictionary + observation table, outcomes, item ids moved out of MIMIC's range, versioned derivation rules,
        // release metadata, unified provenance columns on every fact table, reviewer table.
        m.registerMigration("v3_mimic_alignment") { db in try Self.migrateV3(db) }
        // v4 · evaluation + date shift (b3): extraction runs (timings + the engine output frozen before review),
        // gold standard per project, per-project date-shift policy (existing projects keep their stored dates).
        m.registerMigration("v4_evaluation") { db in
            try db.alter(table: "project") { t in
                t.add(column: "dateShiftPolicy", .text).notNull().defaults(to: DateShiftPolicy.alreadyShifted.rawValue)
            }
            try db.create(table: "extractionRun") { t in
                t.primaryKey("id", .text)
                t.column("projectId", .text).notNull().indexed().references("project", onDelete: .cascade)
                t.column("documentId", .text).notNull().indexed().references("document", onDelete: .cascade)
                t.column("startedAt", .datetime).notNull()
                t.column("engine", .text).notNull()
                t.column("pageCount", .integer).notNull()
                t.column("textSource", .text).notNull()
                t.column("characterCount", .integer).notNull()
                t.column("readSeconds", .double).notNull()
                t.column("ruleSeconds", .double).notNull()
                t.column("modelSeconds", .double)
                t.column("totalSeconds", .double).notNull()
                t.column("modelStatus", .text).notNull()
                t.column("items", .jsonText).notNull()
            }
            try db.alter(table: "projectSettings") { t in
                t.add(column: "goldStandard", .blob)
                t.add(column: "goldStandardName", .text)
            }
        }
        // v5 · model metrics (b4): load time, memory and tokens / s of the model part of an extraction run.
        m.registerMigration("v5_model_metrics") { db in
            try db.alter(table: "extractionRun") { t in t.add(column: "modelMetrics", .jsonText) }
        }
        // v6 · catalog (P1, b5): field labels in 5 languages, extraction hint, revisions + history, deprecation;
        // device-wide synonym table (learned synonyms move here from labItem rows of built-in items); saved templates.
        m.registerMigration("v6_catalog") { db in try Self.migrateV6(db) }
        m.registerMigration("v7_sync") { db in try Self.migrateV7(db) }
        // v8 · b7: device binding of spaces (read-only lock, Field ID blocks), saved cohort queries, centre mappings.
        m.registerMigration("v8_b7") { db in try Self.migrateV8(db) }
        // v9 · b13: deletion tombstones (outside any project: who deleted which project when, counts, archived audit).
        m.registerMigration("v9_b13") { db in try Self.migrateV9(db) }
        // v10 · b16: origin of documents cut from a bound multi-admission PDF (segment page ranges, source SHA-256).
        m.registerMigration("v10_b16") { db in try Self.migrateV10(db) }
        // v11 · b17: per-stage extraction timings (read / route / rules / model calls / save) on each run.
        m.registerMigration("v11_b17") { db in
            try db.alter(table: "extractionRun") { t in t.add(column: "stages", .jsonText) }
        }
        // v12 · b19: where a research value is printed in its source document (原图定位 for model values).
        m.registerMigration("v12_b19") { db in
            try db.alter(table: "fieldValue") { t in
                t.add(column: "sourcePage", .integer)
                t.add(column: "sourceBox", .jsonText)
            }
        }
        return m
    }

    /// Name of the newest migration (recorded in frozen releases).
    public static let schemaVersion = "v12_b19"

    static func migrateV6(_ db: Database) throws {
        try db.alter(table: "fieldDefinition") { t in
            t.add(column: "labels", .jsonText).notNull().defaults(to: "{}")
            t.add(column: "extractionHint", .text).notNull().defaults(to: "")
            t.add(column: "revision", .integer).notNull().defaults(to: 1)
            t.add(column: "deprecatedAt", .datetime)
            t.add(column: "deprecationNote", .text).notNull().defaults(to: "")
            t.add(column: "replacedByKey", .text)
        }
        try db.create(table: "fieldRevision") { t in
            t.primaryKey("id", .text)
            t.column("projectId", .text).notNull().references("project", onDelete: .cascade)
            t.column("fieldId", .text).notNull()
            t.column("fieldKey", .text).notNull()
            t.column("revision", .integer).notNull()
            t.column("at", .datetime).notNull()
            t.column("actor", .text).notNull()
            t.column("note", .text).notNull()
            t.column("snapshot", .text).notNull()
        }
        try db.create(index: "fieldRevision_field", on: "fieldRevision", columns: ["projectId", "fieldId", "revision"])
        // Revision 1 of every existing field = its definition as it stands now.
        for f in try FieldDefinition.fetchAll(db) {
            try FieldRevision(field: f, actor: "migration v6", note: "baseline", at: Date()).insert(db)
        }
        try db.create(table: "synonym") { t in
            t.primaryKey("id", .text)
            t.column("kind", .text).notNull()
            t.column("term", .text).notNull()
            t.column("target", .text).notNull()
            t.column("note", .text).notNull()
            t.column("source", .text).notNull()
            t.column("enabled", .boolean).notNull()
            t.column("updatedAt", .datetime).notNull()
        }
        try db.create(index: "synonym_kind", on: "synonym", columns: ["kind"])
        // Learned synonyms of built-in items were stored as labItem rows that carry only synonyms: move them.
        for item in try LabItem.fetchAll(db) where LabDictionary.builtInWithoutSynonymTable.item(id: item.id) != nil {
            let builtIn = Set((LabDictionary.builtInWithoutSynonymTable.item(id: item.id)?.synonyms ?? []).map(TextNorm.key))
            for syn in item.synonyms where !builtIn.contains(TextNorm.key(syn)) {
                try SynonymEntry(kind: .labItem, term: syn, target: String(item.id), note: "learned in review", source: .learned).insert(db)
            }
            _ = try LabItem.deleteOne(db, key: item.id)
        }
        try db.create(table: "projectTemplate") { t in
            t.primaryKey("id", .text)
            t.column("name", .text).notNull()
            t.column("source", .text).notNull()
            t.column("createdAt", .datetime).notNull()
            t.column("json", .blob).notNull()
        }
    }

    static func columns(_ db: Database, _ table: String) throws -> Set<String> { Set(try db.columns(in: table).map(\.name)) }

    /// Add the unified provenance columns a fact table does not have yet.
    static func addProvenance(_ db: Database, _ table: String, reviewDefault: String) throws {
        let have = try columns(db, table)
        try db.alter(table: table) { t in
            if !have.contains("sourceDocumentId") { t.add(column: "sourceDocumentId", .text).references("document", onDelete: .setNull) }
            if !have.contains("sourcePage") { t.add(column: "sourcePage", .integer) }
            if !have.contains("sourceBox") { t.add(column: "sourceBox", .jsonText) }
            if !have.contains("method") { t.add(column: "method", .text).notNull().defaults(to: ExtractionMethod.manual.rawValue) }
            if !have.contains("modelVersion") { t.add(column: "modelVersion", .text).notNull().defaults(to: "") }
            if !have.contains("ruleVersion") { t.add(column: "ruleVersion", .text).notNull().defaults(to: "") }
            if !have.contains("confidence") { t.add(column: "confidence", .double).notNull().defaults(to: 1) }
            if !have.contains("reviewStatus") { t.add(column: "reviewStatus", .text).notNull().defaults(to: reviewDefault) }
            if !have.contains("verifiedBy") { t.add(column: "verifiedBy", .text) }
            if !have.contains("verifiedAt") { t.add(column: "verifiedAt", .datetime) }
            if !have.contains("extractedAt") { t.add(column: "extractedAt", .datetime) }
        }
    }

    /// SQL for "date-only when the stored time is 00:00:00" (MIMIC chartdate convention) on legacy rows.
    static func precisionSQL(_ col: String) -> String {
        "CASE WHEN \(col) IS NULL THEN NULL WHEN time(\(col)) = '00:00:00' THEN 'day' ELSE 'minute' END"
    }

    static func migrateV3(_ db: Database) throws {
        // Reviewers.
        try db.create(table: "reviewer") { t in
            t.primaryKey("id", .text)
            t.column("displayName", .text).notNull()
            t.column("role", .text).notNull().defaults(to: ReviewerRole.reviewer.rawValue)
            t.column("createdAt", .datetime).notNull()
        }
        // Value + time semantics on lab results.
        try db.alter(table: "labResult") { t in
            t.add(column: "valueRaw", .text).notNull().defaults(to: "")
            t.add(column: "valueKind", .text).notNull().defaults(to: ValueKind.numeric.rawValue)
            t.add(column: "sampledPrecision", .text)
            t.add(column: "reportedPrecision", .text)
            t.add(column: "receivedAt", .datetime)
        }
        try db.alter(table: "clinicalEvent") { t in
            t.add(column: "startPrecision", .text)
            t.add(column: "endPrecision", .text)
        }
        try db.alter(table: "document") { t in
            t.add(column: "documentDatePrecision", .text)
            t.add(column: "signedAt", .datetime)
        }
        try db.alter(table: "encounter") { t in
            t.add(column: "admitPrecision", .text)
            t.add(column: "dischargePrecision", .text)
            t.add(column: "admitSource", .text).notNull().defaults(to: AdmitSource.unknown.rawValue)
            t.add(column: "admitType", .text).notNull().defaults(to: AdmitType.unknown.rawValue)
            t.add(column: "dischargeDisposition", .text).notNull().defaults(to: DischargeDisposition.unknown.rawValue)
            t.add(column: "deathAt", .datetime)
            t.add(column: "deathPrecision", .text)
            t.add(column: "inHospitalDeath", .boolean)
        }
        try db.alter(table: "transfer") { t in
            t.add(column: "serviceDepartment", .text).notNull().defaults(to: "")
            t.add(column: "inPrecision", .text)
            t.add(column: "outPrecision", .text)
        }
        try db.alter(table: "specimen") { t in
            t.add(column: "reportNo", .text).notNull().defaults(to: "")
            t.add(column: "collectedPrecision", .text)
            t.add(column: "receivedAt", .datetime)
            t.add(column: "reportedAt", .datetime)
            t.add(column: "reportedPrecision", .text)
            t.add(column: "orderDept", .text).notNull().defaults(to: "")
            t.add(column: "priority", .text).notNull().defaults(to: LabPriority.unknown.rawValue)
        }
        try db.create(index: "specimen_report", on: "specimen", columns: ["patientId", "reportNo"])
        try db.alter(table: "patient") { t in
            t.add(column: "deathDate", .datetime)
            t.add(column: "deathSource", .text)
            t.add(column: "lastKnownAliveDate", .datetime)
        }
        try db.alter(table: "labItem") { t in
            t.add(column: "domain", .text).notNull().defaults(to: ItemDomain.lab.rawValue)
            t.add(column: "valueType", .text).notNull().defaults(to: ItemValueType.numeric.rawValue)
            t.add(column: "mimicItemId", .integer)
            t.add(column: "deprecatedBy", .integer)
            t.add(column: "mappingSource", .text).notNull().defaults(to: "")
        }
        try db.alter(table: "derivationRule") { t in
            t.add(column: "ruleKey", .text).notNull().defaults(to: "")
            t.add(column: "version", .integer).notNull().defaults(to: 1)
            t.add(column: "definitionText", .text).notNull().defaults(to: "")
            t.add(column: "reference", .text).notNull().defaults(to: "")
            t.add(column: "windowUnit", .text).notNull().defaults(to: WindowUnit.day.rawValue)
            t.add(column: "windowBeforeHours", .integer)
            t.add(column: "windowAfterHours", .integer)
            t.add(column: "plausibleFilter", .boolean).notNull().defaults(to: false)
            t.add(column: "icuMergeGapHours", .integer).notNull().defaults(to: 0)
            t.add(column: "excludeImpreciseTimes", .boolean).notNull().defaults(to: false)
            t.add(column: "createdAt", .datetime)
            t.add(column: "supersedes", .text)
        }
        try db.alter(table: "fieldValue") { t in
            t.add(column: "factTime", .datetime)
            t.add(column: "timeBasis", .text)
            t.add(column: "timePrecision", .text)
            t.add(column: "derivedByRuleKey", .text)
            t.add(column: "derivedByRuleVersion", .integer)
        }
        try db.alter(table: "datasetVersion") { t in t.add(column: "metadataJSON", .text).notNull().defaults(to: "{}") }
        try db.alter(table: "exportRecipe") { t in t.add(column: "predictionCutoff", .jsonText) }

        // Observation table (vitals, measurements, scores, drainage).
        try db.create(table: "observation") { t in
            t.primaryKey("id", .text)
            t.column("patientId", .text).notNull().indexed().references("patient", onDelete: .cascade)
            t.column("encounterId", .text).references("encounter", onDelete: .setNull)
            t.column("transferId", .text).indexed().references("transfer", onDelete: .setNull)
            t.column("itemId", .integer).notNull().indexed()
            t.column("observedAt", .datetime)
            t.column("timePrecision", .text).notNull()
            t.column("valueRaw", .text).notNull()
            t.column("valueKind", .text).notNull()
            t.column("comparator", .text).notNull()
            t.column("value", .double)
            t.column("valueText", .text).notNull()
            t.column("unit", .text).notNull()
        }
        // Unified provenance on every fact table.
        try addProvenance(db, "observation", reviewDefault: ReviewStatus.pending.rawValue)
        try addProvenance(db, "labResult", reviewDefault: ReviewStatus.pending.rawValue)
        try addProvenance(db, "clinicalEvent", reviewDefault: ReviewStatus.pending.rawValue)
        try addProvenance(db, "specimen", reviewDefault: ReviewStatus.accepted.rawValue)
        try addProvenance(db, "encounter", reviewDefault: ReviewStatus.accepted.rawValue)
        try addProvenance(db, "transfer", reviewDefault: ReviewStatus.accepted.rawValue)

        // Backfill: precisions of legacy times (00:00:00 = date only).
        let precisionColumns: [(String, String, String)] = [
            ("labResult", "sampledPrecision", "sampledAt"), ("labResult", "reportedPrecision", "reportedAt"),
            ("clinicalEvent", "startPrecision", "startAt"), ("clinicalEvent", "endPrecision", "endAt"),
            ("document", "documentDatePrecision", "documentDate"), ("encounter", "admitPrecision", "admitAt"),
            ("encounter", "dischargePrecision", "dischargeAt"), ("transfer", "inPrecision", "inAt"), ("transfer", "outPrecision", "outAt"),
            ("specimen", "collectedPrecision", "collectedAt"),
        ]
        for (table, col, time) in precisionColumns {
            try db.execute(sql: "UPDATE \(table) SET \(col) = \(precisionSQL(time))")
        }
        // Backfill: raw literal + kind of legacy lab results.
        for row in try Row.fetchAll(db, sql: "SELECT id, comparator, value, valueText FROM labResult") {
            let id: String = row["id"]
            let cmp = ValueComparator(rawValue: (row["comparator"] as String?) ?? "=") ?? .eq
            let value: Double? = row["value"]
            let text: String = (row["valueText"] as String?) ?? ""
            let kind = ResultValueParser.kind(comparator: cmp, value: value, valueText: text)
            let raw = ResultValueParser.literal(comparator: cmp, value: value, valueText: text, kind: kind)
            try db.execute(sql: "UPDATE labResult SET valueKind = ?, valueRaw = ? WHERE id = ?", arguments: [kind.rawValue, raw, id])
        }
        // Rule keys default to the target field.
        try db.execute(sql: "UPDATE derivationRule SET ruleKey = targetFieldKey WHERE ruleKey = ''")
        try db.execute(sql: "UPDATE derivationRule SET createdAt = CURRENT_TIMESTAMP WHERE createdAt IS NULL")

        // Reviewers from the free-text verifiedBy of the first release; verifiedBy now holds the reviewer id.
        var names = Set<String>()
        for table in ["labResult", "clinicalEvent"] {
            names.formUnion(try String.fetchAll(db, sql: "SELECT DISTINCT verifiedBy FROM \(table) WHERE verifiedBy IS NOT NULL AND verifiedBy <> ''"))
        }
        for name in names.sorted() {
            let r = Reviewer(id: Reviewer.legacyId(name), displayName: name)
            try db.execute(sql: "INSERT OR IGNORE INTO reviewer (id, displayName, role, createdAt) VALUES (?, ?, ?, ?)",
                           arguments: [r.id, r.displayName, r.role.rawValue, r.createdAt])
            for table in ["labResult", "clinicalEvent"] {
                try db.execute(sql: "UPDATE \(table) SET verifiedBy = ? WHERE verifiedBy = ?", arguments: [r.id, name])
            }
        }

        // Temperature leaves the lab table: legacy item 50050 rows become observations of item 910001.
        try db.execute(sql: """
            INSERT INTO observation (id, patientId, encounterId, transferId, itemId, observedAt, timePrecision, valueRaw, valueKind,
                                     comparator, value, valueText, unit, sourceDocumentId, sourcePage, sourceBox, method, modelVersion,
                                     ruleVersion, confidence, reviewStatus, verifiedBy, verifiedAt, extractedAt)
            SELECT id, patientId, encounterId, transferId, ?, COALESCE(sampledAt, reportedAt),
                   COALESCE(CASE WHEN sampledAt IS NOT NULL THEN sampledPrecision ELSE reportedPrecision END, 'unknown'),
                   valueRaw, valueKind, comparator, value, valueText, unit, sourceDocumentId, sourcePage, sourceBox, method,
                   modelVersion, ruleVersion, confidence, reviewStatus, verifiedBy, verifiedAt, extractedAt
            FROM labResult WHERE itemId = ?
            """, arguments: [ItemIDs.temperature, ItemIDs.legacyTemperature])
        try db.execute(sql: "DELETE FROM labResult WHERE itemId = ?", arguments: [ItemIDs.legacyTemperature])
        try db.execute(sql: "UPDATE labResult SET specimen = 'unknown' WHERE specimen = 'bodyTemperature'")

        // Item ids move out of MIMIC's d_labitems range (50001… → 900001…; user 90000… → 990001…).
        try db.execute(sql: "UPDATE labResult SET itemId = itemId + 850000 WHERE itemId BETWEEN 50000 AND 50999")
        try db.execute(sql: "UPDATE labResult SET itemId = itemId - 90000 + ? WHERE itemId BETWEEN 90000 AND 99999", arguments: [ItemIDs.userStart])
        try db.execute(sql: "UPDATE fieldDefinition SET labItemId = ? WHERE labItemId = ?", arguments: [ItemIDs.temperature, ItemIDs.legacyTemperature])
        try db.execute(sql: "UPDATE fieldDefinition SET labItemId = labItemId + 850000 WHERE labItemId BETWEEN 50000 AND 50999")
        try db.execute(sql: "UPDATE fieldDefinition SET labItemId = labItemId - 90000 + ? WHERE labItemId BETWEEN 90000 AND 99999", arguments: [ItemIDs.userStart])
        try db.execute(sql: "UPDATE fieldDefinition SET specimen = NULL WHERE specimen = 'bodyTemperature'")
        // Learned-synonym rows of built-ins and user items (their primary key changes).
        for row in try Row.fetchAll(db, sql: "SELECT id FROM labItem") {
            let old: Int = row["id"]
            let new = ItemIDs.migrate(old)
            guard new != old else { continue }
            if old == ItemIDs.legacyTemperature {
                try db.execute(sql: "UPDATE labItem SET id = ?, domain = 'vital', specimen = 'unknown', category = 'vital_sign' WHERE id = ?",
                               arguments: [new, old])
            } else {
                try db.execute(sql: "UPDATE labItem SET id = ? WHERE id = ?", arguments: [new, old])
            }
        }
        // Rules (labItemIds JSON array) and saved recipes (rules embedded in the fields JSON).
        for row in try Row.fetchAll(db, sql: "SELECT id, labItemIds, specimen FROM derivationRule") {
            let id: String = row["id"]
            let text: String = (row["labItemIds"] as String?) ?? "[]"
            let ids = (try? JSONDecoder().decode([Int].self, from: Data(text.utf8))) ?? []
            let json = String(data: try JSONEncoder().encode(ids.map(ItemIDs.migrate)), encoding: .utf8) ?? "[]"
            let specimen: String? = row["specimen"]
            try db.execute(sql: "UPDATE derivationRule SET labItemIds = ?, specimen = ? WHERE id = ?",
                           arguments: [json, specimen == "bodyTemperature" ? nil : specimen, id])
        }
        for row in try Row.fetchAll(db, sql: "SELECT id, fields FROM exportRecipe") {
            let id: String = row["id"]
            guard let text: String = row["fields"],
                  var arr = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [[String: Any]] else { continue }
            for i in arr.indices {
                guard var rule = arr[i]["rule"] as? [String: Any] else { continue }
                if let ids = rule["labItemIds"] as? [Int] { rule["labItemIds"] = ids.map(ItemIDs.migrate) }
                if (rule["specimen"] as? String) == "bodyTemperature" { rule.removeValue(forKey: "specimen") }
                arr[i]["rule"] = rule
            }
            let data = try JSONSerialization.data(withJSONObject: arr, options: [.sortedKeys])
            try db.execute(sql: "UPDATE exportRecipe SET fields = ? WHERE id = ?", arguments: [String(data: data, encoding: .utf8) ?? text, id])
        }
    }
}


// MARK: - Record conformances

extension Sex: DatabaseValueConvertible {}
extension ExtractionMethod: DatabaseValueConvertible {}
extension ReviewStatus: DatabaseValueConvertible {}
extension ValueComparator: DatabaseValueConvertible {}
extension AbnormalFlag: DatabaseValueConvertible {}
extension SpecimenType: DatabaseValueConvertible {}
extension EncounterKind: DatabaseValueConvertible {}
extension DocumentKind: DatabaseValueConvertible {}
extension TextSource: DatabaseValueConvertible {}
extension ClinicalEventKind: DatabaseValueConvertible {}
extension MissingCode: DatabaseValueConvertible {}
extension FieldType: DatabaseValueConvertible {}
extension Requirement: DatabaseValueConvertible {}
extension CollectionMethod: DatabaseValueConvertible {}
extension AuditAction: DatabaseValueConvertible {}
extension Selection: DatabaseValueConvertible {}
extension CensoredHandling: DatabaseValueConvertible {}
extension ExportShape: DatabaseValueConvertible {}
extension MissingStyle: DatabaseValueConvertible {}
extension CareUnitType: DatabaseValueConvertible {}
extension StayMeasure: DatabaseValueConvertible {}
extension TimePrecision: DatabaseValueConvertible {}
extension ValueKind: DatabaseValueConvertible {}
extension TimeBasis: DatabaseValueConvertible {}
extension LabPriority: DatabaseValueConvertible {}
extension ItemDomain: DatabaseValueConvertible {}
extension ItemValueType: DatabaseValueConvertible {}
extension AdmitSource: DatabaseValueConvertible {}
extension AdmitType: DatabaseValueConvertible {}
extension DischargeDisposition: DatabaseValueConvertible {}
extension DeathSource: DatabaseValueConvertible {}
extension ReviewerRole: DatabaseValueConvertible {}
extension WindowUnit: DatabaseValueConvertible {}

extension Project: FetchableRecord, PersistableRecord { public static let databaseTableName = "project" }
extension Patient: FetchableRecord, PersistableRecord { public static let databaseTableName = "patient" }
extension Encounter: FetchableRecord, PersistableRecord { public static let databaseTableName = "encounter" }
extension Transfer: FetchableRecord, PersistableRecord { public static let databaseTableName = "transfer" }
extension Document: FetchableRecord, PersistableRecord { public static let databaseTableName = "document" }
extension Specimen: FetchableRecord, PersistableRecord { public static let databaseTableName = "specimen" }
extension LabItem: FetchableRecord, PersistableRecord { public static let databaseTableName = "labItem" }
extension LabResult: FetchableRecord, PersistableRecord { public static let databaseTableName = "labResult" }
extension ClinicalEvent: FetchableRecord, PersistableRecord { public static let databaseTableName = "clinicalEvent" }
extension FieldDefinition: FetchableRecord, PersistableRecord { public static let databaseTableName = "fieldDefinition" }
extension FieldValue: FetchableRecord, PersistableRecord { public static let databaseTableName = "fieldValue" }
extension DerivationRule: FetchableRecord, PersistableRecord { public static let databaseTableName = "derivationRule" }
extension AuditEntry: FetchableRecord, PersistableRecord { public static let databaseTableName = "auditEntry" }
extension DatasetVersion: FetchableRecord, PersistableRecord { public static let databaseTableName = "datasetVersion" }
extension ExportRecipe: FetchableRecord, PersistableRecord { public static let databaseTableName = "exportRecipe" }
extension ClinicalObservation: FetchableRecord, PersistableRecord { public static let databaseTableName = "observation" }
extension Reviewer: FetchableRecord, PersistableRecord { public static let databaseTableName = "reviewer" }
extension ExtractionRun: FetchableRecord, PersistableRecord { public static let databaseTableName = "extractionRun" }
extension FieldRevision: FetchableRecord, PersistableRecord { public static let databaseTableName = "fieldRevision" }
extension SynonymEntry: FetchableRecord, PersistableRecord { public static let databaseTableName = "synonym" }
extension SynonymKind: DatabaseValueConvertible {}
extension SynonymSource: DatabaseValueConvertible {}

/// A template saved or imported on this device (the JSON is the template file itself).
public struct StoredTemplate: Codable, Sendable, FetchableRecord, PersistableRecord, Identifiable {
    public static let databaseTableName = "projectTemplate"
    public var id: String
    public var name: String
    public var source: String
    public var createdAt: Date
    public var json: Data
    public init(_ t: ProjectTemplate) {
        id = t.id; name = t.name; source = t.source.rawValue; createdAt = t.createdAt; json = t.json()
    }
    public var template: ProjectTemplate? { try? ProjectTemplate.decode(json) }
}

/// Per-project settings that are not part of the data (QC rules, the original Excel template for refill).
public struct ProjectSettings: Codable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "projectSettings"
    public var projectId: String
    public var qc: QCConfig
    public var templateFile: Data?
    public var templateFileName: String?
    /// Imported gold-standard JSON (GoldStandard) for evaluation, kept as imported.
    public var goldStandard: Data?
    public var goldStandardName: String?
    public init(projectId: String, qc: QCConfig = QCConfig(), templateFile: Data? = nil, templateFileName: String? = nil,
                goldStandard: Data? = nil, goldStandardName: String? = nil) {
        self.projectId = projectId; self.qc = qc; self.templateFile = templateFile; self.templateFileName = templateFileName
        self.goldStandard = goldStandard; self.goldStandardName = goldStandardName
    }
}
