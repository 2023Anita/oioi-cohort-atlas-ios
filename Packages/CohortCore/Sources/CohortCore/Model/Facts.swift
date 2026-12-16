// OiOi Cohort Atlas · fact layer (MIMIC-IV style).
// Patient (study code only) → Encounter → Specimen / LabResult / Diagnosis / Medication / Procedure /
// Pathology / FollowUp. Every fact carries its provenance: source document + page + box, how it was
// obtained (rule / model / manual / import), a confidence, and who verified it when.
// No names, ID-card numbers or phone numbers exist anywhere in this model by design.

import Foundation

// MARK: - Shared enums

public enum Sex: String, Codable, Sendable, CaseIterable {
    case male, female, other, unknown

    /// Read the spellings found in Chinese and English spreadsheets.
    public static func parse(_ raw: String) -> Sex {
        switch TextNorm.key(raw) {
        case "男", "m", "male", "1", "男性": return .male
        case "女", "f", "female", "2", "女性": return .female
        case "其他", "other": return .other
        default: return .unknown
        }
    }
}

public enum ExtractionMethod: String, Codable, Sendable, CaseIterable {
    case rule, model, manual, `import`, derived
}

public enum ReviewStatus: String, Codable, Sendable, CaseIterable {
    /// Extracted, waiting for a human.
    case pending
    /// Accepted as extracted.
    case accepted
    /// Accepted after the reviewer changed it.
    case edited
    /// Rejected (wrong row, wrong patient, not a result).
    case rejected
}

public enum ValueComparator: String, Codable, Sendable, CaseIterable {
    case eq = "=", lt = "<", le = "≤", gt = ">", ge = "≥"

    public static func parse(_ raw: String) -> ValueComparator? {
        switch TextNorm.halfWidth(raw).trimmingCharacters(in: .whitespaces) {
        case "", "=": return .eq
        case "<", "＜": return .lt
        case "<=", "≤", "≦", "＜＝": return .le
        case ">", "＞": return .gt
        case ">=", "≥", "≧", "＞＝": return .ge
        default: return nil
        }
    }
}

public enum AbnormalFlag: String, Codable, Sendable, CaseIterable {
    case normal = "N", high = "H", low = "L", abnormal = "A", criticalHigh = "HH", criticalLow = "LL"

    /// ↑ ↓ H L 偏高 偏低 阳性 … → flag.
    public static func parse(_ raw: String) -> AbnormalFlag? {
        let s = TextNorm.halfWidth(raw).trimmingCharacters(in: .whitespaces).uppercased()
        switch s {
        case "↑", "H", "HIGH", "偏高", "高", "▲": return .high
        case "↓", "L", "LOW", "偏低", "低", "▼": return .low
        case "↑↑", "HH", "危急高": return .criticalHigh
        case "↓↓", "LL", "危急低": return .criticalLow
        case "N", "正常", "-": return .normal
        case "A", "*", "阳性", "异常", "+": return .abnormal
        default: return nil
        }
    }
}

public enum SpecimenType: String, Codable, Sendable, CaseIterable {
    /// `bodyTemperature` is legacy: temperature moved to the observation dictionary (v3 migration). The case stays
    /// only so rows written by the first release still decode; pickers use `selectable`.
    case serum, plasma, wholeBlood, pleuralFluid, ascites, csf, urine, tissue, bodyTemperature, other, unknown

    public static var selectable: [SpecimenType] { allCases.filter { $0 != .bodyTemperature } }

    public static func parse(_ raw: String) -> SpecimenType {
        let k = TextNorm.key(raw)
        if k.contains("胸水") || k.contains("胸腔积液") || k.contains("pleural") { return .pleuralFluid }
        if k.contains("腹水") || k.contains("ascit") { return .ascites }
        if k.contains("脑脊液") || k == "csf" { return .csf }
        if k.contains("血清") || k.contains("serum") { return .serum }
        if k.contains("血浆") || k.contains("plasma") { return .plasma }
        if k.contains("全血") || k.contains("血液") || k.contains("blood") || k.contains("血沉") { return .wholeBlood }
        // "动脉血" / "静脉血" / "末梢血" (blood gas, capillary).
        if k.hasSuffix("血") || k.hasPrefix("动脉血") || k.hasPrefix("静脉血") || k.hasPrefix("動脈血") { return .wholeBlood }
        if k.contains("尿") || k.contains("urine") { return .urine }
        if k.contains("组织") || k.contains("tissue") { return .tissue }
        if k.isEmpty || k.contains("未知") || k == "unknown" { return .unknown }
        return .other
    }
}

/// Where a value came from on the original page. `bbox` is normalised to the page (0…1, origin top-left).
public struct SourceBox: Codable, Sendable, Hashable {
    public var x: Double, y: Double, width: Double, height: Double
    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }
    /// "x,y,w,h" with 4 decimals — compact column value.
    public var text: String { [x, y, width, height].map { String(format: "%.4f", $0) }.joined(separator: ",") }
    public init?(text: String) {
        let p = text.split(separator: ",").compactMap { Double($0) }
        guard p.count == 4 else { return nil }
        self.init(x: p[0], y: p[1], width: p[2], height: p[3])
    }
}

// MARK: - Entities

public struct Project: Codable, Sendable, Identifiable, Hashable {
    public var id: String
    public var name: String
    public var summary: String
    /// Institution ethics approval number, as typed by the user (shown in exports' README).
    public var ethicsApprovalRef: String
    public var centerCode: String
    public var templateKey: String?
    public var createdAt: Date
    public var isDemo: Bool
    /// Whether imported dates are moved by each patient's shift (DateShift). Projects created before b3 were
    /// migrated as `alreadyShifted` (their data was stored as read).
    public var dateShiftPolicy: DateShiftPolicy

    public init(id: String = NewID.make(), name: String, summary: String = "", ethicsApprovalRef: String = "",
                centerCode: String = "", templateKey: String? = nil, createdAt: Date = Date(), isDemo: Bool = false,
                dateShiftPolicy: DateShiftPolicy = .applyOnImport) {
        self.id = id; self.name = name; self.summary = summary; self.ethicsApprovalRef = ethicsApprovalRef
        self.centerCode = centerCode; self.templateKey = templateKey; self.createdAt = createdAt; self.isDemo = isDemo
        self.dateShiftPolicy = dateShiftPolicy
    }
}

public struct Patient: Codable, Sendable, Identifiable, Hashable {
    public var id: String
    public var projectId: String
    /// Research code shown everywhere (e.g. C01-0001). Never a name, MRN, ID-card or phone number.
    public var studyCode: String
    public var sex: Sex
    public var birthYear: Int?
    /// MIMIC-style per-patient date shift: every stored date of this patient = real date + shift.
    /// The shift itself is kept only on the device that imported the data and is never exported.
    public var dateShiftDays: Int
    /// Row id in the originating spreadsheet (already de-identified), for refilling templates.
    public var sourceRecordId: String
    public var createdAt: Date
    /// Date of death (MIMIC `patients.dod`), any place — in hospital or after discharge. nil = no death known.
    public var deathDate: Date?
    public var deathSource: DeathSource?
    /// Last date the patient was known to be alive (follow-up cut-off). Survival time is censored here when no
    /// death is recorded — the explicit version of MIMIC's "dod is NULL until one year after the last discharge".
    public var lastKnownAliveDate: Date?

    public init(id: String = NewID.make(), projectId: String, studyCode: String, sex: Sex = .unknown, birthYear: Int? = nil,
                dateShiftDays: Int = 0, sourceRecordId: String = "", createdAt: Date = Date(), deathDate: Date? = nil,
                deathSource: DeathSource? = nil, lastKnownAliveDate: Date? = nil) {
        self.id = id; self.projectId = projectId; self.studyCode = studyCode; self.sex = sex; self.birthYear = birthYear
        self.dateShiftDays = dateShiftDays; self.sourceRecordId = sourceRecordId; self.createdAt = createdAt
        self.deathDate = deathDate; self.deathSource = deathSource; self.lastKnownAliveDate = lastKnownAliveDate
    }
}

public enum EncounterKind: String, Codable, Sendable, CaseIterable { case inpatient, outpatient, emergency, other }

/// Encounter = one hospital admission (MIMIC `admissions`, hadm_id). Ward stays inside it are `Transfer`s.
public struct Encounter: Codable, Sendable, Identifiable, Hashable, Provenanced {
    public var id: String
    public var patientId: String
    public var kind: EncounterKind
    public var admitAt: Date?
    public var dischargeAt: Date?
    /// Admitting (responsible) department of the admission.
    public var department: String
    public var admitPrecision: TimePrecision?
    public var dischargePrecision: TimePrecision?
    public var admitSource: AdmitSource
    public var admitType: AdmitType
    /// MIMIC `discharge_location`; 自动出院 is `.againstAdvice`, kept apart from home.
    public var dischargeDisposition: DischargeDisposition
    /// In-hospital death time (MIMIC `deathtime`).
    public var deathAt: Date?
    public var deathPrecision: TimePrecision?
    /// MIMIC `hospital_expire_flag`: true when the disposition is died or a death time is recorded, false when another
    /// disposition is known, nil when unknown. Kept in sync by `normalized()`.
    public var inHospitalDeath: Bool?
    // provenance
    public var sourceDocumentId: String?
    public var sourcePage: Int?
    public var sourceBox: SourceBox?
    public var method: ExtractionMethod
    public var modelVersion: String
    public var ruleVersion: String
    public var confidence: Double
    public var reviewStatus: ReviewStatus
    public var verifiedBy: String?
    public var verifiedAt: Date?
    public var extractedAt: Date?

    public init(id: String = NewID.make(), patientId: String, kind: EncounterKind = .inpatient, admitAt: Date? = nil,
                dischargeAt: Date? = nil, department: String = "", admitPrecision: TimePrecision? = nil,
                dischargePrecision: TimePrecision? = nil, admitSource: AdmitSource = .unknown, admitType: AdmitType = .unknown,
                dischargeDisposition: DischargeDisposition = .unknown, deathAt: Date? = nil, deathPrecision: TimePrecision? = nil,
                inHospitalDeath: Bool? = nil, sourceDocumentId: String? = nil, sourcePage: Int? = nil, sourceBox: SourceBox? = nil,
                method: ExtractionMethod = .manual, modelVersion: String = "", ruleVersion: String = "", confidence: Double = 1,
                reviewStatus: ReviewStatus = .accepted, verifiedBy: String? = nil, verifiedAt: Date? = nil, extractedAt: Date? = nil) {
        self.id = id; self.patientId = patientId; self.kind = kind; self.admitAt = admitAt
        self.dischargeAt = dischargeAt; self.department = department
        self.admitPrecision = admitPrecision ?? (admitAt == nil ? nil : .minute)
        self.dischargePrecision = dischargePrecision ?? (dischargeAt == nil ? nil : .minute)
        self.admitSource = admitSource; self.admitType = admitType; self.dischargeDisposition = dischargeDisposition
        self.deathAt = deathAt; self.deathPrecision = deathPrecision ?? (deathAt == nil ? nil : .minute)
        self.inHospitalDeath = inHospitalDeath
        self.sourceDocumentId = sourceDocumentId; self.sourcePage = sourcePage; self.sourceBox = sourceBox; self.method = method
        self.modelVersion = modelVersion; self.ruleVersion = ruleVersion; self.confidence = confidence; self.reviewStatus = reviewStatus
        self.verifiedBy = verifiedBy; self.verifiedAt = verifiedAt; self.extractedAt = extractedAt
        self = self.normalized()
    }

    /// Outcome columns made consistent: a death time implies disposition died; the expire flag follows.
    public func normalized() -> Encounter {
        var e = self
        if e.deathAt != nil, e.dischargeDisposition == .unknown { e.dischargeDisposition = .died }
        switch e.dischargeDisposition {
        case .died: e.inHospitalDeath = true
        case .unknown: e.inHospitalDeath = e.deathAt != nil ? true : nil
        default: e.inHospitalDeath = e.deathAt != nil
        }
        if e.deathAt == nil { e.deathPrecision = nil }
        return e
    }
}

public enum DocumentKind: String, Codable, Sendable, CaseIterable {
    case labReport, admissionNote, progressNote, dischargeSummary, operativeNote, pathologyReport, imagingReport, other
    /// b16: a whole admission's chart (病案首页 / 入院记录 / 病程 / 检验 / 出院小结 in one file, or one admission cut
    /// out of a bound multi-admission PDF).
    case inpatientRecord

    /// b16: a kind written by a newer app version (sync package, backup) reads as `.other` instead of failing.
    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = DocumentKind(rawValue: raw) ?? .other
    }
}

public enum TextSource: String, Codable, Sendable { case pdfText, ocr, mixed, none }

public struct Document: Codable, Sendable, Identifiable, Hashable {
    public var id: String
    public var projectId: String
    public var patientId: String?
    public var encounterId: String?
    public var fileName: String
    /// Path relative to the app's protected Documents/Files directory.
    public var storedPath: String
    public var kind: DocumentKind
    public var pageCount: Int
    public var sha256: String
    public var ocrText: String
    public var textSource: TextSource
    public var importedAt: Date
    public var extractedAt: Date?
    /// Clinical date of the document (report / note time), not the import time. Used to place the document in
    /// its admission and ward stay.
    public var documentDate: Date?
    /// Ward stay (Transfer) the document falls in — set by StayAssignment from `documentDate`.
    public var transferId: String?
    /// Precision of `documentDate` (a discharge summary often has a date only).
    public var documentDatePrecision: TimePrecision?
    /// Signed / printed / report time (≈ MIMIC note `storetime`), when the document states it.
    public var signedAt: Date?

    public init(id: String = NewID.make(), projectId: String, patientId: String? = nil, encounterId: String? = nil,
                fileName: String, storedPath: String, kind: DocumentKind = .other, pageCount: Int = 0, sha256: String,
                ocrText: String = "", textSource: TextSource = .none, importedAt: Date = Date(), extractedAt: Date? = nil,
                documentDate: Date? = nil, transferId: String? = nil, documentDatePrecision: TimePrecision? = nil, signedAt: Date? = nil) {
        self.id = id; self.projectId = projectId; self.patientId = patientId; self.encounterId = encounterId
        self.fileName = fileName; self.storedPath = storedPath; self.kind = kind; self.pageCount = pageCount
        self.sha256 = sha256; self.ocrText = ocrText; self.textSource = textSource; self.importedAt = importedAt
        self.extractedAt = extractedAt; self.documentDate = documentDate; self.transferId = transferId
        self.documentDatePrecision = documentDatePrecision ?? (documentDate == nil ? nil : .minute); self.signedAt = signedAt
    }
}

/// One specimen = one lab report (MIMIC `specimen_id`): every result parsed from one report shares it, so
/// panels (pleural fluid routine + chemistry + ADA from one tube) can be paired by time, and a re-imported copy of
/// the same report is recognised by its de-identified report number.
public struct Specimen: Codable, Sendable, Identifiable, Hashable, Provenanced {
    public var id: String
    public var patientId: String
    public var encounterId: String?
    /// Authoritative specimen type of the report (`LabResult.specimen` is a per-row copy).
    public var type: SpecimenType
    public var collectedAt: Date?
    /// De-identified sample code (never the hospital barcode).
    public var code: String
    /// De-identified report / barcode number (`ReportNumber.deidentify`) — the re-import dedupe key.
    public var reportNo: String
    public var collectedPrecision: TimePrecision?
    public var receivedAt: Date?
    public var reportedAt: Date?
    public var reportedPrecision: TimePrecision?
    /// Ordering department as printed ("呼吸科") — department text only, never a clinician.
    public var orderDept: String
    /// MIMIC `priority`: routine / stat (急诊).
    public var priority: LabPriority
    // provenance
    public var sourceDocumentId: String?
    public var sourcePage: Int?
    public var sourceBox: SourceBox?
    public var method: ExtractionMethod
    public var modelVersion: String
    public var ruleVersion: String
    public var confidence: Double
    public var reviewStatus: ReviewStatus
    public var verifiedBy: String?
    public var verifiedAt: Date?
    public var extractedAt: Date?

    public init(id: String = NewID.make(), patientId: String, encounterId: String? = nil, type: SpecimenType,
                collectedAt: Date? = nil, code: String = "", reportNo: String = "", collectedPrecision: TimePrecision? = nil,
                receivedAt: Date? = nil, reportedAt: Date? = nil, reportedPrecision: TimePrecision? = nil, orderDept: String = "",
                priority: LabPriority = .unknown, sourceDocumentId: String? = nil, sourcePage: Int? = nil, sourceBox: SourceBox? = nil,
                method: ExtractionMethod = .manual, modelVersion: String = "", ruleVersion: String = "", confidence: Double = 1,
                reviewStatus: ReviewStatus = .pending, verifiedBy: String? = nil, verifiedAt: Date? = nil, extractedAt: Date? = nil) {
        self.id = id; self.patientId = patientId; self.encounterId = encounterId; self.type = type
        self.collectedAt = collectedAt; self.code = code; self.reportNo = reportNo
        self.collectedPrecision = collectedPrecision ?? (collectedAt == nil ? nil : .minute)
        self.receivedAt = receivedAt; self.reportedAt = reportedAt
        self.reportedPrecision = reportedPrecision ?? (reportedAt == nil ? nil : .minute)
        self.orderDept = orderDept; self.priority = priority
        self.sourceDocumentId = sourceDocumentId; self.sourcePage = sourcePage; self.sourceBox = sourceBox; self.method = method
        self.modelVersion = modelVersion; self.ruleVersion = ruleVersion; self.confidence = confidence; self.reviewStatus = reviewStatus
        self.verifiedBy = verifiedBy; self.verifiedAt = verifiedAt; self.extractedAt = extractedAt
    }
}

/// Unified item dictionary row (MIMIC `d_labitems` + `d_items`). `domain` says which fact table its values live in:
/// lab → `labResult`, vital / measurement / score / drainage → `observation`.
public struct LabItem: Codable, Sendable, Identifiable, Hashable {
    /// Stable numeric item id: 900001+ built-in labs, 910001+ built-in observations, 990001+ user-added
    /// (outside MIMIC's d_labitems 508xx–53xxx and d_items 220000+ ranges, so exports never collide).
    public var id: Int
    /// Standard name in English, e.g. "Carcinoembryonic antigen".
    public var name: String
    public var nameZh: String
    public var abbreviation: String
    /// Raw spellings seen on reports (any language). Matching is by TextNorm.key.
    public var synonyms: [String]
    public var loinc: String?
    /// Canonical unit results are converted to.
    public var unit: String
    public var specimen: SpecimenType
    public var category: String
    /// Physiologically plausible bounds in the canonical unit (QC), not reference ranges.
    public var plausibleLow: Double?
    public var plausibleHigh: Double?
    public var domain: ItemDomain
    public var valueType: ItemValueType
    /// Optional MIMIC-IV itemid of the same concept (d_labitems for labs, d_items for observations), for external
    /// validation. Source: mimic-code `mapping/d_labitems_to_loinc.csv` / `concepts/measurement/vitalsign.sql`.
    public var mimicItemId: Int?
    /// Item that replaces this one (kept for old data, hidden from pickers).
    public var deprecatedBy: Int?
    /// Where the LOINC / MIMIC mapping came from ("mimic-code d_labitems_to_loinc.csv", "manual").
    public var mappingSource: String

    public init(id: Int, name: String, nameZh: String, abbreviation: String, synonyms: [String], loinc: String? = nil,
                unit: String, specimen: SpecimenType, category: String, plausibleLow: Double? = nil, plausibleHigh: Double? = nil,
                domain: ItemDomain = .lab, valueType: ItemValueType = .numeric, mimicItemId: Int? = nil, deprecatedBy: Int? = nil,
                mappingSource: String = "") {
        self.id = id; self.name = name; self.nameZh = nameZh; self.abbreviation = abbreviation; self.synonyms = synonyms
        self.loinc = loinc; self.unit = unit; self.specimen = specimen; self.category = category
        self.plausibleLow = plausibleLow; self.plausibleHigh = plausibleHigh
        self.domain = domain; self.valueType = valueType; self.mimicItemId = mimicItemId; self.deprecatedBy = deprecatedBy
        self.mappingSource = mappingSource
    }
}

/// The same row seen as a concept of the unified dictionary.
public typealias ConceptItem = LabItem

public struct LabResult: Codable, Sendable, Identifiable, Hashable, Provenanced {
    public var id: String
    public var patientId: String
    public var encounterId: String?
    /// The report this row came from (all rows of one report share it — MIMIC `specimen_id`).
    public var specimenId: String?
    public var specimen: SpecimenType
    public var itemId: Int?
    /// Item name exactly as printed.
    public var rawName: String
    /// The result exactly as printed ("12.3↑", "<0.5", "1:320", "++", "阴性(-)") — MIMIC `value`. Never rewritten
    /// by parsing; the parsed parts below can be rebuilt from it when the parser improves.
    public var valueRaw: String
    public var valueKind: ValueKind
    public var comparator: ValueComparator
    /// Parsed number (MIMIC `valuenum`): the number, the censoring limit, the titre denominator or the grade.
    public var value: Double?
    /// Qualitative result ("阴性", "+", "未检出") when there is no number.
    public var valueText: String
    public var unit: String
    public var refLow: Double?
    public var refHigh: Double?
    public var refText: String
    public var flag: AbnormalFlag?
    /// Sample / collection time (≈ MIMIC charttime) — when it happened.
    public var sampledAt: Date?
    /// Report / verification time (≈ MIMIC storetime) — when it could be known.
    public var reportedAt: Date?
    public var sampledPrecision: TimePrecision?
    public var reportedPrecision: TimePrecision?
    /// Lab receipt time, when printed.
    public var receivedAt: Date?
    // provenance
    public var sourceDocumentId: String?
    public var sourcePage: Int?
    public var sourceBox: SourceBox?
    public var method: ExtractionMethod
    public var modelVersion: String
    public var ruleVersion: String
    public var confidence: Double
    public var reviewStatus: ReviewStatus
    public var verifiedBy: String?
    public var verifiedAt: Date?
    public var extractedAt: Date?
    /// Ward stay (Transfer) the sample was taken in — set by StayAssignment from `sampledAt` (or `reportedAt`).
    public var transferId: String?

    public init(id: String = NewID.make(), patientId: String, encounterId: String? = nil, specimenId: String? = nil,
                specimen: SpecimenType = .unknown, itemId: Int? = nil, rawName: String, comparator: ValueComparator = .eq,
                value: Double? = nil, valueText: String = "", unit: String = "", refLow: Double? = nil, refHigh: Double? = nil,
                refText: String = "", flag: AbnormalFlag? = nil, sampledAt: Date? = nil, reportedAt: Date? = nil,
                sourceDocumentId: String? = nil, sourcePage: Int? = nil, sourceBox: SourceBox? = nil,
                method: ExtractionMethod = .manual, modelVersion: String = "", confidence: Double = 1,
                reviewStatus: ReviewStatus = .pending, verifiedBy: String? = nil, verifiedAt: Date? = nil, transferId: String? = nil,
                valueRaw: String? = nil, valueKind: ValueKind? = nil, sampledPrecision: TimePrecision? = nil,
                reportedPrecision: TimePrecision? = nil, receivedAt: Date? = nil, ruleVersion: String = "", extractedAt: Date? = nil) {
        self.id = id; self.patientId = patientId; self.encounterId = encounterId; self.specimenId = specimenId
        self.specimen = specimen; self.itemId = itemId; self.rawName = rawName; self.comparator = comparator
        self.value = value; self.valueText = valueText; self.unit = unit; self.refLow = refLow; self.refHigh = refHigh
        self.refText = refText; self.flag = flag; self.sampledAt = sampledAt; self.reportedAt = reportedAt
        self.sourceDocumentId = sourceDocumentId; self.sourcePage = sourcePage; self.sourceBox = sourceBox
        self.method = method; self.modelVersion = modelVersion; self.confidence = confidence
        self.reviewStatus = reviewStatus; self.verifiedBy = verifiedBy; self.verifiedAt = verifiedAt
        self.transferId = transferId
        let kind = valueKind ?? ResultValueParser.kind(comparator: comparator, value: value, valueText: valueText)
        self.valueKind = kind
        self.valueRaw = valueRaw ?? ResultValueParser.literal(comparator: comparator, value: value, valueText: valueText, kind: kind)
        self.sampledPrecision = sampledPrecision ?? (sampledAt == nil ? nil : .minute)
        self.reportedPrecision = reportedPrecision ?? (reportedAt == nil ? nil : .minute)
        self.receivedAt = receivedAt; self.ruleVersion = ruleVersion; self.extractedAt = extractedAt
    }

    /// Time that places the result on the patient's timeline (sample time, else report time).
    public var timelineAt: Date? { sampledAt ?? reportedAt }
    /// Which of the two `timelineAt` is.
    public var timeBasis: TimeBasis { sampledAt != nil ? .sample : reportedAt != nil ? .report : .none }
    /// Precision of `timelineAt`.
    public var timelinePrecision: TimePrecision {
        sampledAt != nil ? (sampledPrecision ?? .minute) : reportedAt != nil ? (reportedPrecision ?? .minute) : .unknown
    }
    /// Latest moment the result could have been known (report time, else sample time; end of day when date-only).
    public var knownBy: Date? {
        if let r = reportedAt { return (reportedPrecision ?? .minute).latest(r) }
        if let s = sampledAt { return (sampledPrecision ?? .minute).latest(s) }
        return nil
    }

    /// Result as written for export: "<0.5", "12.3", "阴性", "1:320".
    public var displayValue: String {
        switch valueKind {
        case .titer: return value.map { "1:\(Num.text($0))" } ?? valueText
        case .semiQuantitative, .qualitative, .text: return valueText.isEmpty ? (value.map(Num.text) ?? valueRaw) : valueText
        case .numeric, .censored:
            guard let v = value else { return valueText }
            return (comparator == .eq ? "" : comparator.rawValue) + Num.text(v)
        }
    }

    /// Usable for analysis: not rejected.
    public var isUsable: Bool { reviewStatus != .rejected }
    /// A plain number usable in numeric selection (max / min / mean): not censored, titre or grade.
    public var isPlainNumber: Bool { value != nil && valueKind == .numeric }
}

/// Common shape of the clinical-event facts that are mostly free text plus a code and a date.
public enum ClinicalEventKind: String, Codable, Sendable, CaseIterable {
    case diagnosis, medication, procedure, pathology, followUp
    /// Drug / food / other allergy as documented ("青霉素过敏"); added 2026-12-13 for model extraction.
    case allergy
}

public struct ClinicalEvent: Codable, Sendable, Identifiable, Hashable, Provenanced {
    public var id: String
    public var patientId: String
    public var encounterId: String?
    public var kind: ClinicalEventKind
    /// Text as written in the source.
    public var rawText: String
    /// Normalised name (diagnosis term, drug, procedure, pathology category, follow-up status).
    public var name: String
    /// ICD-10 (diagnosis), ICD-9-CM-3 (procedure), ATC (medication) — optional.
    public var code: String
    public var codeSystem: String
    public var startAt: Date?
    public var endAt: Date?
    public var startPrecision: TimePrecision?
    public var endPrecision: TimePrecision?
    /// Medication: dose / unit / route / frequency; procedure: side; pathology: specimen type.
    public var detail: [String: String]
    /// Marks the index event of the study (e.g. the first eligible thoracentesis = day 0).
    public var isIndexEvent: Bool
    // provenance
    public var sourceDocumentId: String?
    public var sourcePage: Int?
    public var sourceBox: SourceBox?
    public var method: ExtractionMethod
    public var modelVersion: String
    public var ruleVersion: String
    public var confidence: Double
    public var reviewStatus: ReviewStatus
    public var verifiedBy: String?
    public var verifiedAt: Date?
    public var extractedAt: Date?
    /// Ward stay (Transfer) the event started in — set by StayAssignment from `startAt`.
    public var transferId: String?

    public init(id: String = NewID.make(), patientId: String, encounterId: String? = nil, kind: ClinicalEventKind,
                rawText: String, name: String = "", code: String = "", codeSystem: String = "", startAt: Date? = nil,
                endAt: Date? = nil, detail: [String: String] = [:], isIndexEvent: Bool = false,
                sourceDocumentId: String? = nil, sourcePage: Int? = nil, method: ExtractionMethod = .manual,
                confidence: Double = 1, reviewStatus: ReviewStatus = .pending, verifiedBy: String? = nil, verifiedAt: Date? = nil,
                transferId: String? = nil, startPrecision: TimePrecision? = nil, endPrecision: TimePrecision? = nil,
                sourceBox: SourceBox? = nil, modelVersion: String = "", ruleVersion: String = "", extractedAt: Date? = nil) {
        self.id = id; self.patientId = patientId; self.encounterId = encounterId; self.kind = kind; self.rawText = rawText
        self.name = name.isEmpty ? rawText : name; self.code = code; self.codeSystem = codeSystem
        self.startAt = startAt; self.endAt = endAt; self.detail = detail; self.isIndexEvent = isIndexEvent
        self.sourceDocumentId = sourceDocumentId; self.sourcePage = sourcePage; self.method = method
        self.confidence = confidence; self.reviewStatus = reviewStatus; self.verifiedBy = verifiedBy; self.verifiedAt = verifiedAt
        self.transferId = transferId
        self.startPrecision = startPrecision ?? (startAt == nil ? nil : .minute)
        self.endPrecision = endPrecision ?? (endAt == nil ? nil : .minute)
        self.sourceBox = sourceBox; self.modelVersion = modelVersion; self.ruleVersion = ruleVersion; self.extractedAt = extractedAt
    }
}

public enum ICD10 {
    /// Shape check only (letter + 2 digits, optional .x…); the national clinical edition adds suffixes like "x001".
    public static func isPlausible(_ code: String) -> Bool {
        let c = code.trimmingCharacters(in: .whitespaces).uppercased()
        guard c.count >= 3, let first = c.unicodeScalars.first, CharacterSet.uppercaseLetters.contains(first) else { return false }
        let digits = c.dropFirst().prefix(2)
        return digits.allSatisfy(\.isNumber)
    }
}
