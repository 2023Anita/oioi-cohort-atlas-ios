// OiOi Cohort Atlas · MIMIC-IV alignment (P0): value semantics, time semantics, unified provenance, outcomes,
// observations and reviewers.
//   • value vs valuenum  → `valueRaw` (the report's literal) + `valueKind` + parsed comparator / number / text.
//   • charttime vs storetime + chartdate → explicit time precision on every clinical time and an explicit
//     "which time was used" (`TimeBasis`) on every derived value.
//   • one provenance vocabulary for every fact table (`Provenanced`), reviewers in their own table.
//   • admissions.discharge_location / deathtime / hospital_expire_flag and patients.dod → outcome columns.
//   • chartevents / omr → `Observation` (vitals, height / weight, ECOG, daily pleural drainage) with its own items.

import Foundation

// MARK: - Time precision

/// How precise a stored time is (MIMIC: `*time` columns are to the minute, `*date` columns to the day and their
/// 00:00:00 means "time unknown", not midnight). Every clinical time in the fact layer carries one.
public enum TimePrecision: String, Codable, Sendable, CaseIterable, Comparable {
    case minute, hour, day, month, unknown

    var rank: Int { switch self { case .minute: 0; case .hour: 1; case .day: 2; case .month: 3; case .unknown: 4 } }
    public static func < (a: TimePrecision, b: TimePrecision) -> Bool { a.rank < b.rank }

    /// The least precise of several (a value derived from a day-precision sample is only day-precise).
    public static func coarsest(_ xs: [TimePrecision]) -> TimePrecision { xs.max() ?? .unknown }

    /// Precision guessed for legacy times without a recorded precision: 00:00 on the dot reads as "date only".
    public static func guess(_ d: Date?) -> TimePrecision? {
        guard let d else { return nil }
        let c = DayMath.utc.dateComponents([.hour, .minute, .second], from: d)
        return (c.hour ?? 0) == 0 && (c.minute ?? 0) == 0 && (c.second ?? 0) == 0 ? .day : .minute
    }

    /// Earliest and latest instant the stored time can stand for ([start, end) of its period).
    public func period(_ d: Date) -> TimeSpan {
        let cal = DayMath.utc
        switch self {
        case .minute: return TimeSpan(start: d, end: d.addingTimeInterval(60))
        case .hour:
            let s = cal.dateInterval(of: .hour, for: d)?.start ?? d
            return TimeSpan(start: s, end: s.addingTimeInterval(3600))
        case .day:
            let s = cal.startOfDay(for: d)
            return TimeSpan(start: s, end: s.addingTimeInterval(86_400))
        case .month:
            let i = cal.dateInterval(of: .month, for: d)
            return TimeSpan(start: i?.start ?? d, end: i?.end ?? d.addingTimeInterval(86_400 * 31))
        case .unknown: return TimeSpan(start: d, end: d.addingTimeInterval(60))
        }
    }

    /// Latest moment the time can mean (end of its day for a date-only time) — the conservative "known by".
    public func latest(_ d: Date) -> Date { (period(d).end ?? d).addingTimeInterval(-1) }
}

/// Which clinical time a derived value (or an exported row) was placed by.
public enum TimeBasis: String, Codable, Sendable, CaseIterable {
    /// Sample / collection time (MIMIC charttime of labevents).
    case sample
    /// Report / verification time (MIMIC storetime) — used when there is no sample time, or by a prediction cutoff.
    case report
    /// Observation time (vitals, drainage, ECOG).
    case observation
    /// Clinical event start (procedure, diagnosis, medication).
    case event
    /// Ward stay / admission times (ICU measures, outcomes).
    case stay
    /// No time involved.
    case none
}

// MARK: - Value semantics

/// What kind of result a report printed (MIMIC keeps `value` text + `valuenum`; Chinese reports add titres and
/// semi-quantitative grades that neither a number nor a comparator can express).
public enum ValueKind: String, Codable, Sendable, CaseIterable {
    /// Plain number ("12.3", "12.3↑").
    case numeric
    /// Below / above a limit ("<0.5", ">1000"): comparator + limit; not a plain number in analysis.
    case censored
    /// Dilution titre ("1:320"): `value` holds the denominator (320).
    case titer
    /// Graded "-", "±", "+", "++", "+++", "2+": `value` holds the grade (0, 0.5, 1, 2, 3).
    case semiQuantitative
    /// Negative / positive / detected style result: `valueText` holds the normalised word.
    case qualitative
    /// Anything else (free text).
    case text
}

public struct ParsedResultValue: Sendable, Hashable {
    public var kind: ValueKind
    public var comparator: ValueComparator
    public var value: Double?
    public var valueText: String
    public var flag: AbnormalFlag?
    public var raw: String
}

/// Parse a result string exactly as printed. The literal is always kept by the caller in `valueRaw`.
public enum ResultValueParser {
    static let negatives: Set<String> = ["阴性", "陰性", "negative", "neg", "未检出", "未檢出", "notdetected", "nondetected", "(-)", "-", "阴性(-)", "阴性-"]
    static let positives: Set<String> = ["阳性", "陽性", "positive", "pos", "检出", "檢出", "detected", "(+)", "阳性(+)", "弱阳性", "弱陽性", "weaklypositive"]

    public static func parse(_ raw: String) -> ParsedResultValue {
        let t = TextNorm.halfWidth(raw).trimmingCharacters(in: .whitespaces)
        var out = ParsedResultValue(kind: .text, comparator: .eq, value: nil, valueText: t, flag: nil, raw: raw)
        guard !t.isEmpty else { return out }
        // Trailing flag ("12.3↑", "45H", "8.0*") — only after a digit, so "HbA" / "+" are not cut.
        var body = t
        for f in ["↑↑", "↓↓", "↑", "↓", "HH", "LL", "H", "L", "*", "▲", "▼"] where body.hasSuffix(f) && body.count > f.count {
            let before = body.dropLast(f.count)
            if let last = before.last, last.isNumber || last == " " {
                out.flag = AbnormalFlag.parse(f)
                body = String(before).trimmingCharacters(in: .whitespaces)
                break
            }
        }
        // Titre "1:320" / "1：320".
        if let m = body.range(of: #"^1\s*[:：]\s*(\d+)$"#, options: .regularExpression) {
            let den = body[m].split(whereSeparator: { $0 == ":" || $0 == "：" }).last.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            if let v = Double(den) {
                out.kind = .titer; out.value = v; out.valueText = "1:\(Num.text(v))"; return out
            }
        }
        // Censored "<0.5" / "≤35" / ">1000".
        for c in ["<=", ">=", "≤", "≥", "≦", "≧", "<", ">", "＜", "＞"] where body.hasPrefix(c) {
            let rest = String(body.dropFirst(c.count)).trimmingCharacters(in: .whitespaces)
            if let v = plainNumber(rest) {
                out.kind = .censored; out.comparator = ValueComparator.parse(c) ?? .eq; out.value = v; out.valueText = ""
                return out
            }
        }
        if let v = plainNumber(body) { out.kind = .numeric; out.value = v; out.valueText = ""; return out }
        // Semi-quantitative grades: "++", "+++", "±", "2+", "(++)". A lone "+" / "-" reads as qualitative below.
        let g = body.trimmingCharacters(in: CharacterSet(charactersIn: "()（） "))
        if g.count >= 2, g.allSatisfy({ $0 == "+" }) {
            out.kind = .semiQuantitative; out.value = Double(g.count); out.valueText = g; return out
        }
        if g == "±" || g == "+-" || g == "+/-" { out.kind = .semiQuantitative; out.value = 0.5; out.valueText = "±"; return out }
        if g.range(of: #"^[1-4]\+$"#, options: .regularExpression) != nil, let v = Double(String(g.dropLast())) {
            out.kind = .semiQuantitative; out.value = v; out.valueText = String(repeating: "+", count: Int(v)); return out
        }
        let k = TextNorm.key(body)
        if negatives.contains(k) || negatives.contains(body) { out.kind = .qualitative; out.valueText = "阴性"; return out }
        if g == "+" || positives.contains(k) || positives.contains(body) {
            out.kind = .qualitative
            out.valueText = k.contains("弱") || k.contains("weak") ? "弱阳性" : "阳性"
            return out
        }
        return out
    }

    static func plainNumber(_ s: String) -> Double? {
        guard s.range(of: #"^[-+]?\d+(\.\d+)?$"#, options: .regularExpression) != nil else { return nil }
        return Num.parse(s)
    }

    /// Literal for facts that only have parsed parts (legacy rows, hand-entered values).
    public static func literal(comparator: ValueComparator, value: Double?, valueText: String, kind: ValueKind) -> String {
        switch kind {
        case .titer: return value.map { "1:\(Num.text($0))" } ?? valueText
        case .semiQuantitative, .qualitative, .text: return valueText.isEmpty ? (value.map(Num.text) ?? "") : valueText
        case .numeric, .censored:
            guard let v = value else { return valueText }
            return (comparator == .eq ? "" : comparator.rawValue) + Num.text(v)
        }
    }

    /// Kind for facts that only have parsed parts.
    public static func kind(comparator: ValueComparator, value: Double?, valueText: String) -> ValueKind {
        if value != nil { return comparator == .eq ? .numeric : .censored }
        if valueText.isEmpty { return .text }
        return parse(valueText).kind
    }
}

// MARK: - Unified provenance

/// The provenance columns every fact table carries (labResult, observation, clinicalEvent, specimen, encounter,
/// transfer): where on which page it came from, how it was obtained, with which model / rule version, how sure,
/// and who checked it when. `verifiedBy` holds a `Reviewer.id`.
public protocol Provenanced {
    var sourceDocumentId: String? { get set }
    var sourcePage: Int? { get set }
    var sourceBox: SourceBox? { get set }
    var method: ExtractionMethod { get set }
    var modelVersion: String { get set }
    var ruleVersion: String { get set }
    var confidence: Double { get set }
    var reviewStatus: ReviewStatus { get set }
    var verifiedBy: String? { get set }
    var verifiedAt: Date? { get set }
    var extractedAt: Date? { get set }
}

public enum ProvenanceColumns {
    public static let names = ["sourceDocumentId", "sourcePage", "sourceBox", "method", "modelVersion", "ruleVersion",
                               "confidence", "reviewStatus", "verifiedBy", "verifiedAt", "extractedAt"]
    public static let factTables = ["labResult", "observation", "clinicalEvent", "specimen", "encounter", "transfer"]
}

public enum ReviewerRole: String, Codable, Sendable, CaseIterable { case reviewer, adjudicator, dataManager, other }

/// A person who checks data on this device (MIMIC `provider` is the ordering clinician; ours is the data reviewer —
/// a methods variable of a curated dataset). Never exported with a name unless the project owner chooses to.
public struct Reviewer: Codable, Sendable, Identifiable, Hashable {
    public var id: String
    public var displayName: String
    public var role: ReviewerRole
    public var createdAt: Date
    public init(id: String = NewID.make(), displayName: String, role: ReviewerRole = .reviewer, createdAt: Date = Date()) {
        self.id = id; self.displayName = displayName; self.role = role; self.createdAt = createdAt
    }
    /// Deterministic id for a name (migration of legacy free-text `verifiedBy`, first use of a name).
    public static func legacyId(_ name: String) -> String { "rv-" + SHA256.hex(name).prefix(12) }
}

// MARK: - Specimen / report grouping

/// MIMIC `labevents.priority`.
public enum LabPriority: String, Codable, Sendable, CaseIterable { case routine, stat, unknown }

public enum ReportNumber {
    /// De-identified report / barcode number: a salted hash, stable for re-import dedupe, useless outside the project.
    public static func deidentify(_ raw: String, salt: String = "") -> String {
        let k = TextNorm.key(raw)
        guard !k.isEmpty else { return "" }
        return "RPT-" + SHA256.hex(salt + "|" + k).prefix(12).uppercased()
    }
}

// MARK: - Outcomes (admissions / patients)

public enum AdmitSource: String, Codable, Sendable, CaseIterable { case outpatient, emergency, transferIn, other, unknown }
public enum AdmitType: String, Codable, Sendable, CaseIterable { case elective, emergency, unknown }

/// Discharge disposition. 自动出院 (discharge against medical advice) is its own value: in China it is often a
/// terminal discharge, and folding it into "home" under-counts 30-day mortality.
public enum DischargeDisposition: String, Codable, Sendable, CaseIterable {
    case home, transferHospital, communityFacility, againstAdvice, died, other, unknown
}

public enum DeathSource: String, Codable, Sendable, CaseIterable { case hospitalRecord, followUpCall, registry, other, unknown }

// MARK: - Item domains (unified dictionary, MIMIC d_labitems + d_items)

/// Which fact table an item's values live in (MIMIC `d_items.linksto`): lab items → `labResult`, every other
/// domain → `observation`. One concept lives in exactly one table.
public enum ItemDomain: String, Codable, Sendable, CaseIterable {
    case lab, vital, measurement, score, drainage
    public var isLab: Bool { self == .lab }
}

public enum ItemValueType: String, Codable, Sendable, CaseIterable { case numeric, text, coded }

/// Item id ranges (kept clear of MIMIC: d_labitems 50801–53xxx, d_items 220000–230000).
public enum ItemIDs {
    /// Built-in lab items: 900001…909999.
    public static let builtInLab = 900_001...909_999
    /// Built-in observation items (vitals, measurements, scores, drainage): 910001…949999.
    public static let builtInObservation = 910_001...949_999
    /// Items a user adds: 990001…
    public static let userStart = 990_001
    /// Ids of the first release (50001…50099), before the renumbering.
    public static let legacyRange = 50_000...50_999
    public static let legacyTemperature = 50_050
    public static let temperature = 910_001

    /// Map a legacy id to the current one (temperature moved to the observation dictionary).
    public static func migrate(_ old: Int) -> Int {
        if old == legacyTemperature { return temperature }
        if legacyRange.contains(old) { return old + 850_000 }
        if (90_000...99_999).contains(old) { return old - 90_000 + userStart }
        return old
    }
}

// MARK: - Observation (chartevents / omr / vitalsign)

/// One observed measurement that is not a lab result: temperature, heart rate, blood pressure (systolic and diastolic
/// are separate items, never "120/70" text), SpO₂, height, weight, BMI, ECOG / KPS, daily pleural drainage volume.
public struct ClinicalObservation: Codable, Sendable, Identifiable, Hashable, Provenanced {
    public var id: String
    public var patientId: String
    public var encounterId: String?
    public var transferId: String?
    public var itemId: Int
    public var observedAt: Date?
    public var timePrecision: TimePrecision
    /// As written ("38.4", "38.4℃", "ECOG 2").
    public var valueRaw: String
    public var valueKind: ValueKind
    public var comparator: ValueComparator
    public var value: Double?
    public var valueText: String
    public var unit: String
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

    public init(id: String = NewID.make(), patientId: String, encounterId: String? = nil, transferId: String? = nil, itemId: Int,
                observedAt: Date? = nil, timePrecision: TimePrecision? = nil, valueRaw: String? = nil, valueKind: ValueKind? = nil,
                comparator: ValueComparator = .eq, value: Double? = nil, valueText: String = "", unit: String = "",
                sourceDocumentId: String? = nil, sourcePage: Int? = nil, sourceBox: SourceBox? = nil,
                method: ExtractionMethod = .manual, modelVersion: String = "", ruleVersion: String = "", confidence: Double = 1,
                reviewStatus: ReviewStatus = .pending, verifiedBy: String? = nil, verifiedAt: Date? = nil, extractedAt: Date? = nil) {
        self.id = id; self.patientId = patientId; self.encounterId = encounterId; self.transferId = transferId; self.itemId = itemId
        self.observedAt = observedAt
        self.timePrecision = timePrecision ?? (observedAt == nil ? .unknown : .minute)
        let kind = valueKind ?? ResultValueParser.kind(comparator: comparator, value: value, valueText: valueText)
        self.valueKind = kind
        self.valueRaw = valueRaw ?? ResultValueParser.literal(comparator: comparator, value: value, valueText: valueText, kind: kind)
        self.comparator = comparator; self.value = value; self.valueText = valueText; self.unit = unit
        self.sourceDocumentId = sourceDocumentId; self.sourcePage = sourcePage; self.sourceBox = sourceBox; self.method = method
        self.modelVersion = modelVersion; self.ruleVersion = ruleVersion; self.confidence = confidence; self.reviewStatus = reviewStatus
        self.verifiedBy = verifiedBy; self.verifiedAt = verifiedAt; self.extractedAt = extractedAt
    }

    public var isUsable: Bool { reviewStatus != .rejected }
    public var displayValue: String {
        guard let v = value, valueKind == .numeric || valueKind == .censored else { return valueText.isEmpty ? valueRaw : valueText }
        return (comparator == .eq ? "" : comparator.rawValue) + Num.text(v)
    }
}
