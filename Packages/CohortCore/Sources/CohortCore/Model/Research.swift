// OiOi Cohort Atlas · research layer (REDCap + UK Biobank style).
// Variable catalog with stable Field IDs, coding tables with standard missing codes, instances
// (0 = baseline, 1… = follow-up), derivation rules, audit log and frozen dataset versions.

import Foundation

// MARK: - Missing codes

/// The four standard reasons a value is absent. Exported as the code (ND/NR/NA/UV) or numeric (−91…−94),
/// never as an empty cell, so analysts can tell "not done" from "not written down".
public enum MissingCode: String, Codable, Sendable, CaseIterable {
    /// 未做 — the test / assessment was not performed.
    case notDone = "ND"
    /// 未记录 — probably done but not found in the record.
    case notRecorded = "NR"
    /// 不适用 — does not apply to this patient / instance.
    case notApplicable = "NA"
    /// 无法核实 — conflicting or unreadable source.
    case unverifiable = "UV"

    public var numeric: Int {
        switch self { case .notDone: -91; case .notRecorded: -92; case .notApplicable: -93; case .unverifiable: -94 }
    }
    public var labelZh: String {
        switch self { case .notDone: "未做"; case .notRecorded: "未记录"; case .notApplicable: "不适用"; case .unverifiable: "无法核实" }
    }
    public var labelEn: String {
        switch self { case .notDone: "Not done"; case .notRecorded: "Not recorded"; case .notApplicable: "Not applicable"; case .unverifiable: "Unverifiable" }
    }

    /// Recognise missing markers typed in spreadsheets ("未做", "/", "NA", "-91" …). Empty is *not* a code.
    public static func parse(_ raw: String) -> MissingCode? {
        let t = TextNorm.halfWidth(raw).trimmingCharacters(in: .whitespaces)
        if let n = Int(t), let c = allCases.first(where: { $0.numeric == n }) { return c }
        switch TextNorm.key(t) {
        case "未做", "未查", "未测", "未开检或未测", "nd", "notdone": return .notDone
        case "未记录", "未见记录", "nr", "notrecorded": return .notRecorded
        case "不适用", "na", "notapplicable": return .notApplicable
        case "无法核实", "报告不可核实", "uv", "unverifiable": return .unverifiable
        default: return nil
        }
    }
}

// MARK: - Field catalog

public enum FieldType: String, Codable, Sendable, CaseIterable {
    case integer, number, text, categorical, date, datetime, boolean

    public static func parse(_ raw: String) -> FieldType {
        switch raw.lowercased() {
        case "integer", "int": .integer
        case "number", "float", "double", "decimal", "numeric": .number
        case "enum", "categorical", "radio", "dropdown", "select", "coded": .categorical
        case "date": .date
        case "datetime", "timestamp": .datetime
        case "bool", "boolean", "yesno", "truefalse": .boolean
        default: .text
        }
    }
}

public enum Requirement: String, Codable, Sendable, CaseIterable {
    case required, conditional, recommended, optional

    public static func parse(_ raw: String) -> Requirement {
        switch raw.lowercased() {
        case "required", "必填": .required
        case "conditional", "条件必填": .conditional
        case "recommended", "建议": .recommended
        default: .optional
        }
    }

    /// Weight used by "which variables are most worth filling".
    public var weight: Double {
        switch self { case .required: 1.0; case .conditional: 0.7; case .recommended: 0.4; case .optional: 0.2 }
    }
}

public enum CollectionMethod: String, Codable, Sendable, CaseIterable {
    /// From an imported spreadsheet.
    case imported
    /// Typed by a reviewer.
    case manual
    /// Extracted from documents (rule or model), then reviewed.
    case extracted
    /// Computed by a DerivationRule from the fact layer.
    case derived
}

public struct Code: Codable, Sendable, Hashable {
    /// Value stored and exported (e.g. "1", "male", "男").
    public var code: String
    public var label: String
    public var labelEn: String
    public init(code: String, label: String, labelEn: String = "") {
        self.code = code; self.label = label; self.labelEn = labelEn
    }
}

public struct CodingTable: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var codes: [Code]
    public init(id: String = NewID.make(), name: String, codes: [Code]) {
        self.id = id; self.name = name; self.codes = codes
    }

    /// Code for a raw cell value: by code, by label (either language), case/width-insensitive.
    public func match(_ raw: String) -> Code? {
        let k = TextNorm.key(raw)
        guard !k.isEmpty else { return nil }
        return codes.first { TextNorm.key($0.code) == k || TextNorm.key($0.label) == k || (!$0.labelEn.isEmpty && TextNorm.key($0.labelEn) == k) }
    }
}

public struct FieldDefinition: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var projectId: String
    /// Stable machine key used in exports and recipes ("serum_cea"). Unique within a project; never renamed
    /// after a version is frozen (rename = new field + changelog entry).
    public var key: String
    /// UK-Biobank-style numeric Field ID, unique within a project (1001, 1002, …).
    public var fieldNumber: Int
    /// Group / form / original sheet ("评分检验").
    public var group: String
    public var label: String
    public var labelEn: String
    public var type: FieldType
    public var unit: String
    public var codingTable: CodingTable?
    public var requirement: Requirement
    /// When the field has to be filled and how (from the template's 字段字典).
    public var condition: String
    /// Definition paragraph shown on the field page.
    public var definition: String
    public var collection: CollectionMethod
    public var minValue: Double?
    public var maxValue: Double?
    /// Fact-layer link: lab item this field is read from (derived / extracted fields).
    public var labItemId: Int?
    public var specimen: SpecimenType?
    /// True when the field may have several instances (baseline, follow-up 1, 2 …).
    public var repeated: Bool
    public var sortOrder: Int

    public init(id: String = NewID.make(), projectId: String, key: String, fieldNumber: Int, group: String = "", label: String,
                labelEn: String = "", type: FieldType = .text, unit: String = "", codingTable: CodingTable? = nil,
                requirement: Requirement = .optional, condition: String = "", definition: String = "",
                collection: CollectionMethod = .manual, minValue: Double? = nil, maxValue: Double? = nil,
                labItemId: Int? = nil, specimen: SpecimenType? = nil, repeated: Bool = false, sortOrder: Int = 0) {
        self.id = id; self.projectId = projectId; self.key = key; self.fieldNumber = fieldNumber; self.group = group
        self.label = label; self.labelEn = labelEn; self.type = type; self.unit = unit; self.codingTable = codingTable
        self.requirement = requirement; self.condition = condition; self.definition = definition
        self.collection = collection; self.minValue = minValue; self.maxValue = maxValue; self.labItemId = labItemId
        self.specimen = specimen; self.repeated = repeated; self.sortOrder = sortOrder
    }

    /// Field ID as shown on the field page and in the codebook ("F1001").
    public var displayId: String { "F\(fieldNumber)" }
}

// MARK: - Values

public struct FieldValue: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var projectId: String
    public var patientId: String
    public var fieldKey: String
    /// 0 = baseline, 1… = follow-up visits.
    public var instance: Int
    /// For repeated measurements within one instance (UK Biobank "array").
    public var arrayIndex: Int
    /// Canonical text value (numbers in canonical unit, codes as codes, dates ISO yyyy-MM-dd[ HH:mm]).
    public var value: String?
    public var missing: MissingCode?
    public var origin: CollectionMethod
    /// Fact this value was taken from (lab result / clinical event), for traceability.
    public var sourceFactId: String?
    public var sourceDocumentId: String?
    public var confidence: Double
    public var reviewStatus: ReviewStatus
    public var updatedAt: Date
    public var updatedBy: String
    /// Clinical time of the fact the value came from, and which time that is (sample vs report vs observation …)
    /// with its precision — exported in `value_times.csv` and the long table.
    public var factTime: Date?
    public var timeBasis: TimeBasis?
    public var timePrecision: TimePrecision?
    /// Derivation rule (stable key + version) that produced the value; nil for imported / manual / extracted values.
    public var derivedByRuleKey: String?
    public var derivedByRuleVersion: Int?

    public init(id: String = NewID.make(), projectId: String, patientId: String, fieldKey: String, instance: Int = 0,
                arrayIndex: Int = 0, value: String? = nil, missing: MissingCode? = nil, origin: CollectionMethod = .manual,
                sourceFactId: String? = nil, sourceDocumentId: String? = nil, confidence: Double = 1,
                reviewStatus: ReviewStatus = .accepted, updatedAt: Date = Date(), updatedBy: String = "",
                factTime: Date? = nil, timeBasis: TimeBasis? = nil, timePrecision: TimePrecision? = nil,
                derivedByRuleKey: String? = nil, derivedByRuleVersion: Int? = nil) {
        self.id = id; self.projectId = projectId; self.patientId = patientId; self.fieldKey = fieldKey; self.instance = instance
        self.arrayIndex = arrayIndex; self.value = value; self.missing = missing; self.origin = origin
        self.sourceFactId = sourceFactId; self.sourceDocumentId = sourceDocumentId; self.confidence = confidence
        self.reviewStatus = reviewStatus; self.updatedAt = updatedAt; self.updatedBy = updatedBy
        self.factTime = factTime; self.timeBasis = timeBasis; self.timePrecision = timePrecision
        self.derivedByRuleKey = derivedByRuleKey; self.derivedByRuleVersion = derivedByRuleVersion
    }

    /// Has a real value (not empty, not a missing code).
    public var isPresent: Bool { missing == nil && !(value ?? "").trimmingCharacters(in: .whitespaces).isEmpty }
    /// Missing in any way (empty cell or a missing code).
    public var isMissing: Bool { !isPresent }
}

// MARK: - Audit & versions

public enum AuditAction: String, Codable, Sendable, CaseIterable {
    case create, update, delete, verify, reject, importData, extract, derive, freeze, export
}

public struct AuditEntry: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var projectId: String
    public var at: Date
    public var actor: String
    public var action: AuditAction
    public var entity: String
    public var entityId: String
    public var field: String
    public var oldValue: String
    public var newValue: String
    public var note: String

    public init(id: String = NewID.make(), projectId: String, at: Date = Date(), actor: String, action: AuditAction,
                entity: String, entityId: String, field: String = "", oldValue: String = "", newValue: String = "", note: String = "") {
        self.id = id; self.projectId = projectId; self.at = at; self.actor = actor; self.action = action; self.entity = entity
        self.entityId = entityId; self.field = field; self.oldValue = oldValue; self.newValue = newValue; self.note = note
    }
}

/// A frozen, citable dataset release (MIMIC-style versioning). `contentHash` is the SHA-256 of the canonical
/// long table, so two exports with the same version id are byte-identical in content.
public struct DatasetVersion: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var projectId: String
    /// "v1.0", "v1.1" …
    public var label: String
    public var frozenAt: Date
    public var frozenBy: String
    public var contentHash: String
    public var patientCount: Int
    public var valueCount: Int
    public var fieldCount: Int
    /// Human-readable changes since the previous version (Markdown).
    public var changelog: String
    /// Canonical long table (CSV) of the frozen values — the release itself.
    public var snapshotCSV: String
    /// What produced the release (MIMIC-code `_metadata`): app, dictionary, rule and model versions, schema and
    /// fact-layer row counts — JSON of `DatasetMetadata`.
    public var metadataJSON: String

    public init(id: String = NewID.make(), projectId: String, label: String, frozenAt: Date = Date(), frozenBy: String,
                contentHash: String, patientCount: Int, valueCount: Int, fieldCount: Int, changelog: String, snapshotCSV: String,
                metadataJSON: String = "{}") {
        self.id = id; self.projectId = projectId; self.label = label; self.frozenAt = frozenAt; self.frozenBy = frozenBy
        self.contentHash = contentHash; self.patientCount = patientCount; self.valueCount = valueCount
        self.fieldCount = fieldCount; self.changelog = changelog; self.snapshotCSV = snapshotCSV; self.metadataJSON = metadataJSON
    }

    public var metadata: DatasetMetadata? { DatasetMetadata.decode(metadataJSON) }

    /// Short id printed on every export ("v1.0-3f9a2c1d").
    public var versionId: String { "\(label)-\(contentHash.prefix(8))" }
}

/// Provenance of a frozen release (stored as JSON in `DatasetVersion.metadataJSON`).
public struct DatasetMetadata: Codable, Sendable, Hashable {
    public struct RuleStamp: Codable, Sendable, Hashable {
        public var ruleKey: String
        public var version: Int
        public var targetFieldKey: String
        public init(ruleKey: String, version: Int, targetFieldKey: String) {
            self.ruleKey = ruleKey; self.version = version; self.targetFieldKey = targetFieldKey
        }
    }
    public var appVersion: String
    public var dictionaryVersion: String
    /// Last database migration applied (schema version).
    public var schemaVersion: String
    public var rules: [RuleStamp]
    /// Extraction engines / models seen on the facts (`modelVersion` values), sorted.
    public var modelVersions: [String]
    /// Fact-layer row counts by table at freeze time.
    public var factCounts: [String: Int]
    /// Number of derived values whose rule version is older than the current rule (stale until re-derived).
    public var staleDerivedValues: Int

    public init(appVersion: String, dictionaryVersion: String, schemaVersion: String, rules: [RuleStamp], modelVersions: [String],
                factCounts: [String: Int], staleDerivedValues: Int = 0) {
        self.appVersion = appVersion; self.dictionaryVersion = dictionaryVersion; self.schemaVersion = schemaVersion
        self.rules = rules; self.modelVersions = modelVersions; self.factCounts = factCounts; self.staleDerivedValues = staleDerivedValues
    }

    public var json: String {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return (try? e.encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    public static func decode(_ s: String) -> DatasetMetadata? {
        try? JSONDecoder().decode(DatasetMetadata.self, from: Data(s.utf8))
    }
}
