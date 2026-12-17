// OiOi Cohort Atlas · research layer (REDCap + UK Biobank style).
// Variable catalog with stable Field IDs, coding tables with standard missing codes, instances
// (0 = baseline, 1… = follow-up), derivation rules, audit log and frozen dataset versions.

import Foundation

// MARK: - Missing codes

/// The four standard reasons a value is absent. Exported as the code (ND/NR/NA/UV) or numeric (−91…−94),
/// never as an empty cell, so analysts can tell "not done" from "not written down".
public enum MissingCode: String, Codable, Sendable, CaseIterable {
    /// 未查 (b15: was 未做) — the test / assessment was not performed.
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
        switch self { case .notDone: "未查"; case .notRecorded: "未记录"; case .notApplicable: "不适用"; case .unverifiable: "无法核实" }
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
    /// Labels in the other UI languages ("ja", "de", "zh-Hant"); zh-Hans is `label`, English is `labelEn`.
    /// A missing language falls back to English, then to `label` (zh-Hant falls back to `label`).
    public var labels: [String: String]
    /// Where / how to find the value in a record — shown to reviewers and added to the model prompt (P1).
    public var extractionHint: String
    /// Definition revision, starting at 1 and bumped whenever the definition changes (FieldRevision keeps each one).
    public var revision: Int
    /// Deprecated fields keep their Field ID, values and history but are hidden from new exports and the missing
    /// dashboard. A field that holds data is never deleted, only deprecated.
    public var deprecatedAt: Date?
    public var deprecationNote: String
    /// Key of the field that replaces this one, when there is one.
    public var replacedByKey: String?

    public init(id: String = NewID.make(), projectId: String, key: String, fieldNumber: Int, group: String = "", label: String,
                labelEn: String = "", type: FieldType = .text, unit: String = "", codingTable: CodingTable? = nil,
                requirement: Requirement = .optional, condition: String = "", definition: String = "",
                collection: CollectionMethod = .manual, minValue: Double? = nil, maxValue: Double? = nil,
                labItemId: Int? = nil, specimen: SpecimenType? = nil, repeated: Bool = false, sortOrder: Int = 0,
                labels: [String: String] = [:], extractionHint: String = "", revision: Int = 1, deprecatedAt: Date? = nil,
                deprecationNote: String = "", replacedByKey: String? = nil) {
        self.id = id; self.projectId = projectId; self.key = key; self.fieldNumber = fieldNumber; self.group = group
        self.label = label; self.labelEn = labelEn; self.type = type; self.unit = unit; self.codingTable = codingTable
        self.requirement = requirement; self.condition = condition; self.definition = definition
        self.collection = collection; self.minValue = minValue; self.maxValue = maxValue; self.labItemId = labItemId
        self.specimen = specimen; self.repeated = repeated; self.sortOrder = sortOrder
        self.labels = labels; self.extractionHint = extractionHint; self.revision = revision; self.deprecatedAt = deprecatedAt
        self.deprecationNote = deprecationNote; self.replacedByKey = replacedByKey
    }

    enum CodingKeys: String, CodingKey {
        case id, projectId, key, fieldNumber, group, label, labelEn, type, unit, codingTable, requirement, condition, definition,
             collection, minValue, maxValue, labItemId, specimen, repeated, sortOrder, labels, extractionHint, revision,
             deprecatedAt, deprecationNote, replacedByKey
    }

    /// Tolerant decoding: templates / dictionaries written before P1 have no labels, hint, revision or deprecation.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? NewID.make()
        projectId = try c.decodeIfPresent(String.self, forKey: .projectId) ?? ""
        key = try c.decode(String.self, forKey: .key)
        fieldNumber = try c.decodeIfPresent(Int.self, forKey: .fieldNumber) ?? 0
        group = try c.decodeIfPresent(String.self, forKey: .group) ?? ""
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? key
        labelEn = try c.decodeIfPresent(String.self, forKey: .labelEn) ?? ""
        type = try c.decodeIfPresent(FieldType.self, forKey: .type) ?? .text
        unit = try c.decodeIfPresent(String.self, forKey: .unit) ?? ""
        codingTable = try c.decodeIfPresent(CodingTable.self, forKey: .codingTable)
        requirement = try c.decodeIfPresent(Requirement.self, forKey: .requirement) ?? .optional
        condition = try c.decodeIfPresent(String.self, forKey: .condition) ?? ""
        definition = try c.decodeIfPresent(String.self, forKey: .definition) ?? ""
        collection = try c.decodeIfPresent(CollectionMethod.self, forKey: .collection) ?? .manual
        minValue = try c.decodeIfPresent(Double.self, forKey: .minValue)
        maxValue = try c.decodeIfPresent(Double.self, forKey: .maxValue)
        labItemId = try c.decodeIfPresent(Int.self, forKey: .labItemId)
        specimen = try c.decodeIfPresent(SpecimenType.self, forKey: .specimen)
        repeated = try c.decodeIfPresent(Bool.self, forKey: .repeated) ?? false
        sortOrder = try c.decodeIfPresent(Int.self, forKey: .sortOrder) ?? 0
        labels = try c.decodeIfPresent([String: String].self, forKey: .labels) ?? [:]
        extractionHint = try c.decodeIfPresent(String.self, forKey: .extractionHint) ?? ""
        revision = try c.decodeIfPresent(Int.self, forKey: .revision) ?? 1
        deprecatedAt = try c.decodeIfPresent(Date.self, forKey: .deprecatedAt)
        deprecationNote = try c.decodeIfPresent(String.self, forKey: .deprecationNote) ?? ""
        replacedByKey = try c.decodeIfPresent(String.self, forKey: .replacedByKey)
    }

    /// Field ID as shown on the field page and in the codebook ("F1001").
    public var displayId: String { "F\(fieldNumber)" }

    public var isDeprecated: Bool { deprecatedAt != nil }

    /// Label for a UI language code (zh-Hans, en, ja, de, zh-Hant), with fallbacks.
    public func label(for language: String) -> String {
        if language.hasPrefix("zh-Hant") || language == "zh-TW" || language == "zh-HK" {
            return labels["zh-Hant"].flatMap { $0.isEmpty ? nil : $0 } ?? label
        }
        if language.hasPrefix("zh") { return label }
        if language.hasPrefix("en") { return labelEn.isEmpty ? label : labelEn }
        let short = String(language.prefix(2))
        if let l = labels[short], !l.isEmpty { return l }
        return labelEn.isEmpty ? label : labelEn
    }

    /// The parts of the definition whose change makes a new revision (not order, not deprecation, not the revision).
    public var definitionFingerprint: String {
        struct Def: Encodable {
            var key: String; var group: String; var label: String; var labelEn: String; var labels: [String: String]
            var type: FieldType; var unit: String; var codes: [Code]; var requirement: Requirement; var condition: String
            var definition: String; var collection: CollectionMethod; var min: Double?; var max: Double?; var item: Int?
            var specimen: SpecimenType?; var repeated: Bool; var hint: String
        }
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        let d = Def(key: key, group: group, label: label, labelEn: labelEn, labels: labels, type: type, unit: unit,
                    codes: codingTable?.codes ?? [], requirement: requirement, condition: condition, definition: definition,
                    collection: collection, min: minValue, max: maxValue, item: labItemId, specimen: specimen, repeated: repeated,
                    hint: extractionHint)
        return SHA256.hex((try? e.encode(d)) ?? Data())
    }
}

/// One saved revision of a field definition (UK Biobank style "field history"): the full definition as JSON,
/// who changed it, when and why.
public struct FieldRevision: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var projectId: String
    public var fieldId: String
    public var fieldKey: String
    public var revision: Int
    public var at: Date
    public var actor: String
    /// "created", "edited", "deprecated", "restored", "imported", or a note typed by the user.
    public var note: String
    /// JSON of the FieldDefinition as it was saved.
    public var snapshot: String

    public init(id: String = NewID.make(), projectId: String, fieldId: String, fieldKey: String, revision: Int, at: Date = Date(),
                actor: String, note: String, snapshot: String) {
        self.id = id; self.projectId = projectId; self.fieldId = fieldId; self.fieldKey = fieldKey; self.revision = revision
        self.at = at; self.actor = actor; self.note = note; self.snapshot = snapshot
    }

    public init(field f: FieldDefinition, actor: String, note: String, at: Date = Date()) {
        self.init(projectId: f.projectId, fieldId: f.id, fieldKey: f.key, revision: f.revision, at: at, actor: actor, note: note,
                  snapshot: FieldRevision.json(f))
    }

    public var field: FieldDefinition? {
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        return try? d.decode(FieldDefinition.self, from: Data(snapshot.utf8))
    }

    public static func json(_ f: FieldDefinition) -> String {
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]; e.dateEncodingStrategy = .iso8601
        return (try? e.encode(f)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    /// Names of the definition parts that differ between two revisions (for the history list).
    public static func changes(from a: FieldDefinition, to b: FieldDefinition) -> [String] {
        var out: [String] = []
        if a.key != b.key { out.append("key") }
        if a.label != b.label || a.labelEn != b.labelEn || a.labels != b.labels { out.append("labels") }
        if a.type != b.type { out.append("type") }
        if a.unit != b.unit { out.append("unit") }
        if (a.codingTable?.codes ?? []) != (b.codingTable?.codes ?? []) { out.append("codes") }
        if a.minValue != b.minValue || a.maxValue != b.maxValue { out.append("range") }
        if a.definition != b.definition || a.condition != b.condition { out.append("definition") }
        if a.extractionHint != b.extractionHint { out.append("hint") }
        if a.requirement != b.requirement { out.append("requirement") }
        if a.group != b.group { out.append("group") }
        if a.collection != b.collection || a.labItemId != b.labItemId || a.specimen != b.specimen { out.append("source") }
        if a.repeated != b.repeated { out.append("instances") }
        if a.isDeprecated != b.isDeprecated { out.append("status") }
        return out
    }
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
    /// b19: where the value is printed in its source document (page, box normalised to the page), found after extraction
    /// by SourceLocator for a model or rule value without a fact, or copied from the source fact. nil = not located.
    public var sourcePage: Int?
    public var sourceBox: SourceBox?

    public init(id: String = NewID.make(), projectId: String, patientId: String, fieldKey: String, instance: Int = 0,
                arrayIndex: Int = 0, value: String? = nil, missing: MissingCode? = nil, origin: CollectionMethod = .manual,
                sourceFactId: String? = nil, sourceDocumentId: String? = nil, confidence: Double = 1,
                reviewStatus: ReviewStatus = .accepted, updatedAt: Date = Date(), updatedBy: String = "",
                factTime: Date? = nil, timeBasis: TimeBasis? = nil, timePrecision: TimePrecision? = nil,
                derivedByRuleKey: String? = nil, derivedByRuleVersion: Int? = nil, sourcePage: Int? = nil, sourceBox: SourceBox? = nil) {
        self.id = id; self.projectId = projectId; self.patientId = patientId; self.fieldKey = fieldKey; self.instance = instance
        self.arrayIndex = arrayIndex; self.value = value; self.missing = missing; self.origin = origin
        self.sourceFactId = sourceFactId; self.sourceDocumentId = sourceDocumentId; self.confidence = confidence
        self.reviewStatus = reviewStatus; self.updatedAt = updatedAt; self.updatedBy = updatedBy
        self.factTime = factTime; self.timeBasis = timeBasis; self.timePrecision = timePrecision
        self.derivedByRuleKey = derivedByRuleKey; self.derivedByRuleVersion = derivedByRuleVersion
        self.sourcePage = sourcePage; self.sourceBox = sourceBox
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
    /// b13 (P0-5): values still waiting for review when the release was frozen (nil on releases before b13).
    public var pendingReviewValues: Int?
    /// b13 (P0-5): QC issues open when the release was frozen (nil on releases before b13).
    public var openQCIssues: Int?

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
