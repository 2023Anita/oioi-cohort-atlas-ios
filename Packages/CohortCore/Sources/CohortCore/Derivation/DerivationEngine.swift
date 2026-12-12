// OiOi Cohort Atlas · derived variables from the fact layer (MIMIC-code "concepts" layer).
// A DerivationRule says how one research field is computed from lab results / observations / ward stays, e.g.
//   "serum CEA: nearest to the index thoracentesis within −3…+3 days, prefer the sample before", or
//   "max CRP in [ICU admission − 6 h, + 24 h]" (MIMIC first_day_lab window).
// Rules are versioned (stable `ruleKey` + `version`, definition text and citation); every derived value records the
// rule key and version that produced it, the fact it came from, and which clinical time placed it (sample vs report)
// with that time's precision. The raw facts are never changed here.

import Foundation

public enum TimeAnchor: Codable, Sendable, Hashable {
    /// The patient's index event (ClinicalEvent.isIndexEvent, e.g. first eligible thoracentesis = day 0).
    case indexEvent
    /// Admission time of the first encounter.
    case admission
    /// A date / datetime research field of the same patient.
    case field(String)
    /// In-time of the patient's first ICU episode (merged ICU transfers).
    case icuAdmission
    /// No anchor: the whole record.
    case none
    /// In-time of the first ward stay of this care-unit type (`.icu` = first ICU episode).
    case transferIn(CareUnitType)
    /// Admission time of the patient's n-th admission (1-based, by time).
    case encounterAdmit(Int)
    /// Discharge time of the first admission.
    case encounterDischarge
}

/// Restricts candidate facts to ward stays (by fact time), on top of the anchor window.
public enum StayScope: Codable, Sendable, Hashable {
    /// During any ICU episode.
    case icuStay
    /// Within the first N hours after admission to the first ICU episode ([in, in + N h), MIMIC "first day" style).
    case firstHoursOfICU(Int)
    /// During stays on a bed department whose name matches: width/case-insensitive, "内科" = "科", ward numbers and
    /// "病区" dropped, then one name containing the other ("呼吸科" matches "呼吸内科一病区").
    case department(String)
    /// During stays whose responsible (treating) department matches — MIMIC `services`: a 呼吸科 patient on a borrowed
    /// bed of another ward still counts. Falls back to the bed department when no service department is recorded.
    case serviceDepartment(String)
}

/// A variable computed from the ward stays / admissions themselves rather than from lab results.
public enum StayMeasure: String, Codable, Sendable, CaseIterable {
    /// 1 = at least one ICU episode, 0 = stays recorded but none in an ICU.
    case icuAdmitted
    /// Number of ICU episodes (merged consecutive ICU transfers).
    case icuStayCount
    /// Total ICU length of stay in days (fractional, MIMIC `icustays.los`); NA when never in an ICU.
    case icuLengthOfStayDays
    /// Length of the first ICU episode in days; NA when never in an ICU.
    case firstICULengthOfStayDays
    /// Hospital length of stay of the first admission in scope (days, MIMIC `los_hospital`).
    case hospitalLengthOfStayDays
    /// 1 = died in hospital (MIMIC `hospital_expire_flag`), 0 = discharged alive; no value when unknown.
    case inHospitalDeath
    /// 1 = discharged against medical advice (自动出院), 0 = another known disposition.
    case dischargeAgainstAdvice

    public var needsStays: Bool {
        switch self { case .icuAdmitted, .icuStayCount, .icuLengthOfStayDays, .firstICULengthOfStayDays: true; default: false }
    }
}

public enum Selection: String, Codable, Sendable, CaseIterable {
    case nearest, first, last, max, min, mean, all
}

/// What the value of a censored result ("<0.5") becomes in numeric use.
public enum CensoredHandling: String, Codable, Sendable, CaseIterable {
    /// Keep the text "<0.5" (default — the analyst decides).
    case keep
    /// Use the limit (0.5).
    case limit
    /// Use half the limit for "<" (0.25), the limit for ">".
    case halfLimit
}

public enum WindowUnit: String, Codable, Sendable, CaseIterable {
    /// Calendar days relative to the anchor's day ("±3 days" includes the whole third day).
    case day
    /// Exact hours relative to the anchor time ([anchor − before h, anchor + after h]).
    case hour
}

/// Prediction-style export: only facts that were *known* (report time; end of day when date-only) by
/// anchor + hours are used, so no value leaks information from after the prediction time.
public struct PredictionCutoff: Codable, Sendable, Hashable {
    public var anchor: TimeAnchor
    public var hours: Int
    public init(anchor: TimeAnchor = .admission, hours: Int = 24) { self.anchor = anchor; self.hours = hours }
}

public struct DerivationRule: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var projectId: String
    public var targetFieldKey: String
    /// Items of the unified dictionary: lab items are read from lab results, the others from observations.
    public var labItemIds: [Int]
    public var specimen: SpecimenType?
    public var anchor: TimeAnchor
    /// Window relative to the anchor, in days (before = negative side). nil = unbounded. Used when `windowUnit` is day.
    public var windowBeforeDays: Int?
    public var windowAfterDays: Int?
    public var selection: Selection
    /// Tie-break and preference: a sample taken before the anchor wins over one after at equal distance.
    public var preferBeforeAnchor: Bool
    public var instance: Int
    public var censored: CensoredHandling
    /// Number of decimals kept (nil = as converted).
    public var decimals: Int?
    /// Only facts inside these ward stays (nil = no stay restriction).
    public var scope: StayScope?
    /// When set, the value comes from the ward stays / admissions (labItemIds are ignored).
    public var stayMeasure: StayMeasure?
    // Versioning (MIMIC-code concepts are named, versioned, cited SQL).
    /// Stable machine name ("first_day_lab.crp_max"); defaults to the target field key.
    public var ruleKey: String
    /// Bumped by the repository whenever the definition changes; every derived value records it.
    public var version: Int
    /// Human-readable definition (methods text). Empty = the generated summary.
    public var definitionText: String
    /// Literature / source the definition follows ("Light RW 1972", "mimic-code first_day_lab.sql").
    public var reference: String
    public var windowUnit: WindowUnit
    /// Hour window (used when `windowUnit` is hour): [anchor − before h, anchor + after h]; nil = unbounded.
    public var windowBeforeHours: Int?
    public var windowAfterHours: Int?
    /// Drop values outside the item's plausible range before selecting (cleaning happens here, never in the facts).
    public var plausibleFilter: Bool
    /// ICU episodes: merge an ICU return within this many hours into one episode (0 = contiguous transfers only).
    public var icuMergeGapHours: Int
    /// Hour windows: leave out facts whose time is only known to the day (otherwise they count when their day overlaps
    /// the window, and the value is marked day-precise).
    public var excludeImpreciseTimes: Bool
    public var createdAt: Date
    /// Rule id this one replaces, when a rule was re-created rather than edited.
    public var supersedes: String?

    public init(id: String = NewID.make(), projectId: String, targetFieldKey: String, labItemIds: [Int], specimen: SpecimenType? = nil,
                anchor: TimeAnchor = .indexEvent, windowBeforeDays: Int? = 3, windowAfterDays: Int? = 3,
                selection: Selection = .nearest, preferBeforeAnchor: Bool = true, instance: Int = 0,
                censored: CensoredHandling = .keep, decimals: Int? = nil, scope: StayScope? = nil, stayMeasure: StayMeasure? = nil,
                ruleKey: String? = nil, version: Int = 1, definitionText: String = "", reference: String = "",
                windowUnit: WindowUnit = .day, windowBeforeHours: Int? = nil, windowAfterHours: Int? = nil,
                plausibleFilter: Bool = false, icuMergeGapHours: Int = 0, excludeImpreciseTimes: Bool = false,
                createdAt: Date = Date(), supersedes: String? = nil) {
        self.id = id; self.projectId = projectId; self.targetFieldKey = targetFieldKey; self.labItemIds = labItemIds
        self.specimen = specimen; self.anchor = anchor; self.windowBeforeDays = windowBeforeDays
        self.windowAfterDays = windowAfterDays; self.selection = selection; self.preferBeforeAnchor = preferBeforeAnchor
        self.instance = instance; self.censored = censored; self.decimals = decimals
        self.scope = scope; self.stayMeasure = stayMeasure
        self.ruleKey = ruleKey ?? targetFieldKey; self.version = version; self.definitionText = definitionText
        self.reference = reference; self.windowUnit = windowUnit; self.windowBeforeHours = windowBeforeHours
        self.windowAfterHours = windowAfterHours; self.plausibleFilter = plausibleFilter; self.icuMergeGapHours = icuMergeGapHours
        self.excludeImpreciseTimes = excludeImpreciseTimes; self.createdAt = createdAt; self.supersedes = supersedes
    }

    /// Fingerprint of what the rule computes (not its name, text or citation): a change bumps `version`.
    public var definitionHash: String {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        struct Def: Encodable {
            var items: [Int]; var specimen: SpecimenType?; var anchor: TimeAnchor; var bd: Int?; var ad: Int?; var sel: Selection
            var pref: Bool; var inst: Int; var cens: CensoredHandling; var dec: Int?; var scope: StayScope?; var measure: StayMeasure?
            var unit: WindowUnit; var bh: Int?; var ah: Int?; var plaus: Bool; var gap: Int; var impr: Bool
        }
        let d = Def(items: labItemIds.sorted(), specimen: specimen, anchor: anchor, bd: windowBeforeDays, ad: windowAfterDays,
                    sel: selection, pref: preferBeforeAnchor, inst: instance, cens: censored, dec: decimals, scope: scope,
                    measure: stayMeasure, unit: windowUnit, bh: windowBeforeHours, ah: windowAfterHours, plaus: plausibleFilter,
                    gap: icuMergeGapHours, impr: excludeImpreciseTimes)
        return SHA256.hex((try? e.encode(d)) ?? Data())
    }

    /// One-line human description (Chinese; the app localises its own version from the same parts).
    public var summaryZh: String {
        let sel: String = switch selection {
        case .nearest: "最近一次"; case .first: "首次"; case .last: "末次"; case .max: "最高值"; case .min: "最低值"
        case .mean: "平均值"; case .all: "全部"
        }
        let anc: String = switch anchor {
        case .indexEvent: "索引事件"; case .admission: "入院"; case .field(let k): "字段 \(k)"; case .none: "全程"
        case .icuAdmission: "首次入 ICU"; case .transferIn(let c): "首次转入 \(c.rawValue)"
        case .encounterAdmit(let n): "第 \(n) 次入院"; case .encounterDischarge: "首次出院"
        }
        let sc: String = switch scope {
        case .none: ""
        case .icuStay: "（ICU 住院期间）"
        case .firstHoursOfICU(let h): "（入 ICU 后 \(h) 小时内）"
        case .department(let d): "（\(d) 住院期间）"
        case .serviceDepartment(let d): "（\(d) 负责期间）"
        }
        if let m = stayMeasure {
            let name: String = switch m {
            case .icuAdmitted: "是否入 ICU"; case .icuStayCount: "ICU 住院次数"; case .icuLengthOfStayDays: "ICU 住院天数"
            case .firstICULengthOfStayDays: "首次 ICU 住院天数"; case .hospitalLengthOfStayDays: "住院天数"
            case .inHospitalDeath: "院内死亡"; case .dischargeAgainstAdvice: "自动出院"
            }
            if case .none = anchor { return name }
            return "\(anc)\(windowText)内开始的\(name)"
        }
        if case .none = anchor { return "全程\(sel)\(sc)" }
        return "\(anc)\(windowText)内\(sel)\(sc)"
    }

    var windowText: String {
        switch windowUnit {
        case .day:
            let b = windowBeforeDays.map { "前 \($0) 天" } ?? "之前任意"
            let a = windowAfterDays.map { "后 \($0) 天" } ?? "之后任意"
            return "\(b)至\(a)"
        case .hour:
            let b = windowBeforeHours.map { "前 \($0) 小时" } ?? "之前任意"
            let a = windowAfterHours.map { "后 \($0) 小时" } ?? "之后任意"
            return "\(b)至\(a)"
        }
    }
}

extension DerivationRule {
    enum Keys: String, CodingKey {
        case id, projectId, targetFieldKey, labItemIds, specimen, anchor, windowBeforeDays, windowAfterDays, selection,
             preferBeforeAnchor, instance, censored, decimals, scope, stayMeasure, ruleKey, version, definitionText, reference,
             windowUnit, windowBeforeHours, windowAfterHours, plausibleFilter, icuMergeGapHours, excludeImpreciseTimes,
             createdAt, supersedes
    }

    /// Tolerant decoding: rules stored by the first release (database rows or recipe JSON) lack the versioning keys.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        let target = try c.decode(String.self, forKey: .targetFieldKey)
        self.init(id: try c.decode(String.self, forKey: .id), projectId: try c.decode(String.self, forKey: .projectId),
                  targetFieldKey: target, labItemIds: try c.decodeIfPresent([Int].self, forKey: .labItemIds) ?? [],
                  specimen: try c.decodeIfPresent(SpecimenType.self, forKey: .specimen),
                  anchor: try c.decodeIfPresent(TimeAnchor.self, forKey: .anchor) ?? .none,
                  windowBeforeDays: try c.decodeIfPresent(Int.self, forKey: .windowBeforeDays),
                  windowAfterDays: try c.decodeIfPresent(Int.self, forKey: .windowAfterDays),
                  selection: try c.decodeIfPresent(Selection.self, forKey: .selection) ?? .nearest,
                  preferBeforeAnchor: try c.decodeIfPresent(Bool.self, forKey: .preferBeforeAnchor) ?? true,
                  instance: try c.decodeIfPresent(Int.self, forKey: .instance) ?? 0,
                  censored: try c.decodeIfPresent(CensoredHandling.self, forKey: .censored) ?? .keep,
                  decimals: try c.decodeIfPresent(Int.self, forKey: .decimals),
                  scope: try c.decodeIfPresent(StayScope.self, forKey: .scope),
                  stayMeasure: try c.decodeIfPresent(StayMeasure.self, forKey: .stayMeasure),
                  ruleKey: (try c.decodeIfPresent(String.self, forKey: .ruleKey)).flatMap { $0.isEmpty ? nil : $0 } ?? target,
                  version: try c.decodeIfPresent(Int.self, forKey: .version) ?? 1,
                  definitionText: try c.decodeIfPresent(String.self, forKey: .definitionText) ?? "",
                  reference: try c.decodeIfPresent(String.self, forKey: .reference) ?? "",
                  windowUnit: try c.decodeIfPresent(WindowUnit.self, forKey: .windowUnit) ?? .day,
                  windowBeforeHours: try c.decodeIfPresent(Int.self, forKey: .windowBeforeHours),
                  windowAfterHours: try c.decodeIfPresent(Int.self, forKey: .windowAfterHours),
                  plausibleFilter: try c.decodeIfPresent(Bool.self, forKey: .plausibleFilter) ?? false,
                  icuMergeGapHours: try c.decodeIfPresent(Int.self, forKey: .icuMergeGapHours) ?? 0,
                  excludeImpreciseTimes: try c.decodeIfPresent(Bool.self, forKey: .excludeImpreciseTimes) ?? false,
                  createdAt: try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date(timeIntervalSince1970: 0),
                  supersedes: try c.decodeIfPresent(String.self, forKey: .supersedes))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(id, forKey: .id); try c.encode(projectId, forKey: .projectId); try c.encode(targetFieldKey, forKey: .targetFieldKey)
        try c.encode(labItemIds, forKey: .labItemIds); try c.encodeIfPresent(specimen, forKey: .specimen)
        try c.encode(anchor, forKey: .anchor); try c.encodeIfPresent(windowBeforeDays, forKey: .windowBeforeDays)
        try c.encodeIfPresent(windowAfterDays, forKey: .windowAfterDays); try c.encode(selection, forKey: .selection)
        try c.encode(preferBeforeAnchor, forKey: .preferBeforeAnchor); try c.encode(instance, forKey: .instance)
        try c.encode(censored, forKey: .censored); try c.encodeIfPresent(decimals, forKey: .decimals)
        try c.encodeIfPresent(scope, forKey: .scope); try c.encodeIfPresent(stayMeasure, forKey: .stayMeasure)
        try c.encode(ruleKey, forKey: .ruleKey); try c.encode(version, forKey: .version)
        try c.encode(definitionText, forKey: .definitionText); try c.encode(reference, forKey: .reference)
        try c.encode(windowUnit, forKey: .windowUnit); try c.encodeIfPresent(windowBeforeHours, forKey: .windowBeforeHours)
        try c.encodeIfPresent(windowAfterHours, forKey: .windowAfterHours); try c.encode(plausibleFilter, forKey: .plausibleFilter)
        try c.encode(icuMergeGapHours, forKey: .icuMergeGapHours); try c.encode(excludeImpreciseTimes, forKey: .excludeImpreciseTimes)
        try c.encode(createdAt, forKey: .createdAt); try c.encodeIfPresent(supersedes, forKey: .supersedes)
    }
}

public struct DerivationContext: Sendable {
    public var patients: [Patient]
    public var labs: [LabResult]
    public var events: [ClinicalEvent]
    public var encounters: [Encounter]
    public var values: [FieldValue]
    public var dictionary: LabDictionary
    public var observations: [ClinicalObservation]
    /// Prediction export: only facts known by the cutoff count (nil = no cutoff).
    public var cutoff: PredictionCutoff?
    /// Ward stays (set at init; the resolver below is built from them and `encounters`).
    public let transfers: [Transfer]
    public let stays: StayResolver
    public init(patients: [Patient], labs: [LabResult], events: [ClinicalEvent], encounters: [Encounter],
                values: [FieldValue], dictionary: LabDictionary = .builtIn, transfers: [Transfer] = [],
                observations: [ClinicalObservation] = [], cutoff: PredictionCutoff? = nil) {
        self.patients = patients; self.labs = labs; self.events = events; self.encounters = encounters
        self.values = values; self.dictionary = dictionary; self.transfers = transfers
        self.observations = observations; self.cutoff = cutoff
        self.stays = StayResolver(encounters: encounters, transfers: transfers)
    }
}

public struct DerivedValue: Sendable, Hashable {
    public var value: FieldValue
    /// Facts that were candidates in the window (for the explanation sheet).
    public var candidateIds: [String]
    /// Days from anchor to the chosen sample (nil when no anchor).
    public var offsetDays: Double?
}

/// A lab result or an observation, as the engine sees it.
struct Measurement: Sendable {
    var id: String
    var patientId: String
    var itemId: Int
    var specimen: SpecimenType
    var kind: ValueKind
    var comparator: ValueComparator
    var value: Double?
    var valueText: String
    var unit: String
    var time: Date?
    var precision: TimePrecision
    var basis: TimeBasis
    var knownBy: Date?
    var confidence: Double
    var reviewStatus: ReviewStatus
    var sourceDocumentId: String?

    init(_ r: LabResult) {
        id = r.id; patientId = r.patientId; itemId = r.itemId ?? -1; specimen = r.specimen; kind = r.valueKind
        comparator = r.comparator; value = r.value; valueText = r.valueText; unit = r.unit; time = r.timelineAt
        precision = r.timelinePrecision; basis = r.timeBasis; knownBy = r.knownBy; confidence = r.confidence
        reviewStatus = r.reviewStatus; sourceDocumentId = r.sourceDocumentId
    }

    init(_ o: ClinicalObservation) {
        id = o.id; patientId = o.patientId; itemId = o.itemId; specimen = .unknown; kind = o.valueKind
        comparator = o.comparator; value = o.value; valueText = o.valueText; unit = o.unit; time = o.observedAt
        precision = o.observedAt == nil ? .unknown : o.timePrecision; basis = o.observedAt == nil ? .none : .observation
        knownBy = o.observedAt.map { o.timePrecision.latest($0) }; confidence = o.confidence
        reviewStatus = o.reviewStatus; sourceDocumentId = o.sourceDocumentId
    }

    var hasResult: Bool { value != nil || !valueText.isEmpty }
}

public enum DerivationEngine {
    public static func anchorDate(for patient: Patient, _ anchor: TimeAnchor, _ ctx: DerivationContext, mergeGapHours: Int = 0) -> Date? {
        switch anchor {
        case .indexEvent:
            return ctx.events.filter { $0.patientId == patient.id && $0.isIndexEvent && $0.reviewStatus != .rejected }
                .compactMap(\.startAt).min()
        case .admission:
            return ctx.encounters.filter { $0.patientId == patient.id }.compactMap(\.admitAt).min()
        case .field(let key):
            return ctx.values.first { $0.patientId == patient.id && $0.fieldKey == key && $0.isPresent }
                .flatMap { $0.value.flatMap(DayMath.parse) }
        case .icuAdmission, .transferIn(.icu):
            return ctx.stays.icuEpisodes(patientId: patient.id, mergeGapHours: mergeGapHours).first?.span.start
        case .transferIn(let unit):
            return ctx.stays.stays(patientId: patient.id).filter { $0.transfer.careUnitType == unit }.map(\.span.start).min()
        case .encounterAdmit(let n):
            let encs = ctx.stays.encounters(patientId: patient.id)
            guard n >= 1, n <= encs.count else { return nil }
            return encs[n - 1].start
        case .encounterDischarge:
            return ctx.stays.encounters(patientId: patient.id).first?.end
        case .none:
            return nil
        }
    }

    /// Time spans a scope allows for one patient (empty = nothing qualifies).
    public static func scopeSpans(for patient: Patient, _ scope: StayScope, _ ctx: DerivationContext, mergeGapHours: Int = 0) -> [TimeSpan] {
        switch scope {
        case .icuStay:
            return ctx.stays.icuEpisodes(patientId: patient.id, mergeGapHours: mergeGapHours).map(\.span)
        case .firstHoursOfICU(let h):
            guard let first = ctx.stays.icuEpisodes(patientId: patient.id, mergeGapHours: mergeGapHours).first else { return [] }
            return [TimeSpan(start: first.span.start, end: first.span.start.addingTimeInterval(Double(h) * 3600))]
        case .department(let name):
            return departmentSpans(patient, name, ctx) { $0.department }
        case .serviceDepartment(let name):
            return departmentSpans(patient, name, ctx) { $0.responsibleDepartment }
        }
    }

    static func departmentSpans(_ p: Patient, _ name: String, _ ctx: DerivationContext, _ dept: (Transfer) -> String) -> [TimeSpan] {
        let k = departmentKey(name)
        guard !k.isEmpty else { return [] }
        return ctx.stays.stays(patientId: p.id).filter {
            let d = departmentKey(dept($0.transfer))
            return d == k || d.contains(k) || (!d.isEmpty && k.contains(d))
        }.map(\.span)
    }

    /// Department name for matching: width/case-folded, "内科" → "科", ward suffixes dropped
    /// ("呼吸内科一病区" → "呼吸科").
    public static func departmentKey(_ name: String) -> String {
        var k = TextNorm.key(name)
        for suffix in ["病区", "病區", "病房", "ward"] {
            if let r = k.range(of: suffix) { k = String(k[..<r.lowerBound]) }
        }
        while let last = k.last, last.isNumber || "一二三四五六七八九十".contains(last) { k.removeLast() }
        return k.replacingOccurrences(of: "内科", with: "科").replacingOccurrences(of: "內科", with: "科")
    }

    /// Prediction cutoff instant for one patient (nil = no cutoff; a missing cutoff anchor → `.distantPast`, nothing known).
    static func cutoffDate(for p: Patient, _ ctx: DerivationContext) -> Date? {
        guard let c = ctx.cutoff else { return nil }
        guard let a = anchorDate(for: p, c.anchor, ctx) else { return .distantPast }
        return a.addingTimeInterval(Double(c.hours) * 3600)
    }

    /// Same rule evaluated inside one row interval of an export (an admission or a ward stay): the anchor and its
    /// window are dropped, "nearest" becomes "first in the interval", the stay scope still applies.
    public static func run(_ rule: DerivationRule, _ ctx: DerivationContext, patientId: String, within span: TimeSpan) -> DerivedValue? {
        guard let p = ctx.patients.first(where: { $0.id == patientId }) else { return nil }
        var r = rule
        r.anchor = .none; r.windowBeforeDays = nil; r.windowAfterDays = nil; r.windowBeforeHours = nil; r.windowAfterHours = nil
        if r.selection == .nearest { r.selection = .first }
        if r.selection == .all { r.selection = .first }
        var c = ctx
        c.patients = [p]
        return run(r, c, within: span).first
    }

    /// Does a fact time (with its precision) fall in a span? Minute times are exact; imprecise times count when their
    /// period overlaps the span (`exact` false unless the whole period lies inside).
    static func overlaps(_ t: Date, _ precision: TimePrecision, _ span: TimeSpan) -> (hit: Bool, exact: Bool) {
        if precision == .minute || precision == .unknown { let c = span.contains(t); return (c, c) }
        let per = precision.period(t)
        let startsBeforeEnd = span.end.map { per.start < $0 } ?? true
        let endsAfterStart = (per.end ?? .distantFuture) > span.start
        let hit = startsBeforeEnd && endsAfterStart
        let exact = hit && span.contains(per.start) && (per.end.map { e in span.end.map { e <= $0 } ?? true } ?? false)
        return (hit, exact)
    }

    /// Derive one rule for every patient. Patients without an anchor (when one is required) or without a
    /// result in the window get no value — the missing dashboard then lists them as "not found".
    public static func run(_ rule: DerivationRule, _ ctx: DerivationContext, actor: String = "rule", within: TimeSpan? = nil) -> [DerivedValue] {
        if let m = rule.stayMeasure { return runStayMeasure(rule, m, ctx, actor: actor, within: within) }
        var out: [DerivedValue] = []
        let wanted = Set(rule.labItemIds)
        let measurements = ctx.labs.filter { r in
            r.isUsable && r.itemId.map(wanted.contains) == true
                && (rule.specimen == nil || r.specimen == rule.specimen || r.specimen == .unknown)
        }.map(Measurement.init) + ctx.observations.filter { $0.isUsable && wanted.contains($0.itemId) }.map(Measurement.init)
        let byPatient = Dictionary(grouping: measurements, by: \.patientId)

        func numeric(_ m: Measurement) -> Double? {
            guard let v = m.value else { return nil }
            switch m.kind {
            case .titer, .semiQuantitative: return v
            case .qualitative, .text: return nil
            case .numeric, .censored:
                guard let item = ctx.dictionary.item(id: m.itemId) else { return v }
                return Units.canonical(v, unit: m.unit, item: item)
            }
        }
        func plausible(_ m: Measurement) -> Bool {
            guard rule.plausibleFilter, let item = ctx.dictionary.item(id: m.itemId), m.kind == .numeric, let v = numeric(m) else { return true }
            if let lo = item.plausibleLow, v < lo { return false }
            if let hi = item.plausibleHigh, v > hi { return false }
            return true
        }

        for p in ctx.patients {
            let anchor = anchorDate(for: p, rule.anchor, ctx, mergeGapHours: rule.icuMergeGapHours)
            if case .none = rule.anchor {} else if anchor == nil { continue }
            let spans: [TimeSpan]? = rule.scope.map { scopeSpans(for: p, $0, ctx, mergeGapHours: rule.icuMergeGapHours) }
            if let s = spans, s.isEmpty { continue }
            let cutoff = cutoffDate(for: p, ctx)
            // Window span for hour windows (closed at +N h).
            var hourSpan: TimeSpan?
            if rule.windowUnit == .hour, let a = anchor {
                let start = rule.windowBeforeHours.map { a.addingTimeInterval(-Double($0) * 3600) } ?? .distantPast
                let end = rule.windowAfterHours.map { a.addingTimeInterval(Double($0) * 3600 + 1) }
                hourSpan = TimeSpan(start: start, end: end)
            }
            var imprecise: Set<String> = []
            var candidates: [(Measurement, Double?)] = (byPatient[p.id] ?? []).compactMap { m in
                guard m.hasResult, plausible(m) else { return nil }
                if let c = cutoff { guard let k = m.knownBy, k <= c else { return nil } }
                guard let t = m.time else { return anchor == nil && spans == nil && within == nil ? (m, nil) : nil }
                if let s = spans {
                    let hits = s.map { overlaps(t, m.precision, $0) }
                    guard hits.contains(where: \.hit) else { return nil }
                    if !hits.contains(where: \.exact) { imprecise.insert(m.id) }
                }
                if let w = within {
                    let h = overlaps(t, m.precision, w)
                    guard h.hit else { return nil }
                    if !h.exact { imprecise.insert(m.id) }
                }
                guard let a = anchor else { return (m, nil) }
                let d = t.timeIntervalSince(a) / 86_400
                switch rule.windowUnit {
                case .day:
                    // The window is by calendar day ("±3 days" includes the whole third day).
                    let days = Double(DayMath.days(from: a, to: t))
                    if let b = rule.windowBeforeDays, days < -Double(b) { return nil }
                    if let f = rule.windowAfterDays, days > Double(f) { return nil }
                case .hour:
                    guard let hs = hourSpan else { return nil }
                    let h = overlaps(t, m.precision, hs)
                    guard h.hit else { return nil }
                    if !h.exact {
                        if rule.excludeImpreciseTimes { return nil }
                        imprecise.insert(m.id)
                    }
                }
                return (m, d)
            }
            candidates = candidates.filter { $0.0.hasResult }
            guard !candidates.isEmpty else { continue }

            func time(_ m: Measurement) -> Date { m.time ?? .distantPast }

            var chosen: [(Measurement, Double?)] = []
            switch rule.selection {
            case .nearest:
                // Distance in the window's unit; ties go to the pre-anchor sample when preferred, then to the closer time.
                func key(_ c: (Measurement, Double?)) -> (Double, Int, Double) {
                    let dist: Double
                    if rule.windowUnit == .hour { dist = abs((c.1 ?? 0) * 24).rounded(.down) }
                    else { dist = Double(anchor.map { abs(DayMath.days(from: $0, to: time(c.0))) } ?? 0) }
                    let after = (c.1 ?? 0) > 0 ? 1 : 0
                    return (dist, rule.preferBeforeAnchor ? after : 0, abs(c.1 ?? 0))
                }
                chosen = [candidates.min { key($0) < key($1) }!]
            case .first: chosen = [candidates.min { (time($0.0), $0.0.id) < (time($1.0), $1.0.id) }!]
            case .last: chosen = [candidates.max { (time($0.0), $0.0.id) < (time($1.0), $1.0.id) }!]
            case .max:
                let n = candidates.filter { numeric($0.0) != nil }
                if let m = n.max(by: { numeric($0.0)! < numeric($1.0)! }) { chosen = [m] }
            case .min:
                let n = candidates.filter { numeric($0.0) != nil }
                if let m = n.min(by: { numeric($0.0)! < numeric($1.0)! }) { chosen = [m] }
            case .mean, .all:
                chosen = candidates.sorted { time($0.0) < time($1.0) }
            }
            guard !chosen.isEmpty else { continue }

            func precision(_ m: Measurement) -> TimePrecision {
                imprecise.contains(m.id) ? max(m.precision, .day) : m.precision
            }
            if rule.selection == .mean {
                let used = chosen.filter { numeric($0.0) != nil }
                let nums = used.compactMap { numeric($0.0) }
                guard !nums.isEmpty else { continue }
                let mean = nums.reduce(0, +) / Double(nums.count)
                let bases = Set(used.map(\.0.basis))
                out.append(DerivedValue(value: FieldValue(projectId: rule.projectId, patientId: p.id, fieldKey: rule.targetFieldKey,
                                                          instance: rule.instance, value: format(mean, rule.decimals), origin: .derived,
                                                          confidence: used.map(\.0.confidence).min() ?? 1,
                                                          reviewStatus: used.allSatisfy { $0.0.reviewStatus != .pending } ? .accepted : .pending,
                                                          updatedBy: actor, factTime: used.compactMap(\.0.time).max(),
                                                          timeBasis: bases.count == 1 ? bases.first : .sample,
                                                          timePrecision: TimePrecision.coarsest(used.map { precision($0.0) }),
                                                          derivedByRuleKey: rule.ruleKey, derivedByRuleVersion: rule.version),
                                        candidateIds: candidates.map(\.0.id), offsetDays: nil))
                continue
            }
            for (i, (m, d)) in chosen.enumerated() {
                let text = valueText(m, numeric: numeric(m), rule: rule)
                out.append(DerivedValue(value: FieldValue(projectId: rule.projectId, patientId: p.id, fieldKey: rule.targetFieldKey,
                                                          instance: rule.instance, arrayIndex: rule.selection == .all ? i : 0,
                                                          value: text, origin: .derived, sourceFactId: m.id,
                                                          sourceDocumentId: m.sourceDocumentId, confidence: m.confidence,
                                                          reviewStatus: m.reviewStatus == .pending ? .pending : .accepted,
                                                          updatedBy: actor, factTime: m.time, timeBasis: m.basis,
                                                          timePrecision: precision(m),
                                                          derivedByRuleKey: rule.ruleKey, derivedByRuleVersion: rule.version),
                                        candidateIds: candidates.map(\.0.id), offsetDays: d))
            }
        }
        return out
    }

    /// ICU / admission measures. ICU measures need ward stays (no stays → no value); outcome measures need admissions.
    /// With an anchor, only stays / admissions that start in the anchor window (or contain the anchor) count. A
    /// prediction cutoff keeps only what started before it and clips open lengths at it.
    static func runStayMeasure(_ rule: DerivationRule, _ m: StayMeasure, _ ctx: DerivationContext, actor: String,
                               within: TimeSpan?) -> [DerivedValue] {
        var out: [DerivedValue] = []
        for p in ctx.patients {
            let anchor: Date?
            if case .none = rule.anchor { anchor = nil } else {
                guard let a = anchorDate(for: p, rule.anchor, ctx, mergeGapHours: rule.icuMergeGapHours) else { continue }
                anchor = a
            }
            let cutoff = cutoffDate(for: p, ctx)
            func inWindow(_ start: Date, _ contains: Bool) -> Bool {
                if let w = within, !w.contains(start) { return false }
                if let c = cutoff, start > c { return false }
                guard let a = anchor else { return true }
                if contains { return true }
                switch rule.windowUnit {
                case .day:
                    let d = DayMath.days(from: a, to: start)
                    if let b = rule.windowBeforeDays, d < -b { return false }
                    if let f = rule.windowAfterDays, d > f { return false }
                case .hour:
                    let h = start.timeIntervalSince(a) / 3600
                    if let b = rule.windowBeforeHours, h < -Double(b) { return false }
                    if let f = rule.windowAfterHours, h > Double(f) { return false }
                }
                return true
            }
            var value: String?, missing: MissingCode?, ids: [String] = [], at: Date?
            if m.needsStays {
                var stays = ctx.stays.stays(patientId: p.id)
                guard !stays.isEmpty else { continue }
                stays = stays.filter { inWindow($0.span.start, anchor.map($0.span.contains) ?? false) }
                if let c = cutoff {
                    stays = stays.map { s in
                        var s = s
                        if (s.span.end ?? .distantFuture) > c { s.span.end = c }
                        return s
                    }
                }
                let icu = StayStats.icu(stays, mergeGapHours: rule.icuMergeGapHours)
                let eps = ICUEpisode.build(stays, mergeGapHours: rule.icuMergeGapHours)
                ids = eps.map(\.id); at = eps.first?.span.start
                switch m {
                case .icuAdmitted: value = icu.admitted ? "1" : "0"
                case .icuStayCount: value = String(icu.stayCount)
                case .icuLengthOfStayDays:
                    if !icu.admitted { missing = .notApplicable }
                    else if let d = icu.totalDays { value = format(d, rule.decimals ?? 2) }
                    else { continue }   // an ICU episode is still open: length unknown
                case .firstICULengthOfStayDays:
                    if !icu.admitted { missing = .notApplicable }
                    else if let d = icu.firstDays { value = format(d, rule.decimals ?? 2) }
                    else { continue }
                default: continue
                }
            } else {
                let encs = ctx.stays.encounters(patientId: p.id).filter { e in
                    guard let s = e.start else { return false }
                    return inWindow(s, anchor.map(e.contains) ?? false)
                }
                guard !encs.isEmpty else { continue }
                ids = encs.map(\.encounter.id); at = encs.first?.start
                switch m {
                case .hospitalLengthOfStayDays:
                    guard let e = encs.first, let s = e.start, var end = e.end else { continue }
                    if let c = cutoff, end > c { end = c }
                    value = format(end.timeIntervalSince(s) / 86_400, rule.decimals ?? 2)
                    ids = [e.encounter.id]
                case .inHospitalDeath:
                    let flags = encs.map { e -> Bool? in
                        if let c = cutoff, let d = e.encounter.deathAt, d > c { return false }
                        return e.encounter.inHospitalDeath
                    }
                    if flags.contains(true) { value = "1" } else if flags.allSatisfy({ $0 == false }) { value = "0" } else { continue }
                case .dischargeAgainstAdvice:
                    let d = encs.map(\.encounter.dischargeDisposition)
                    if d.contains(.againstAdvice) { value = "1" } else if d.allSatisfy({ $0 != .unknown }) { value = "0" } else { continue }
                default: continue
                }
            }
            out.append(DerivedValue(value: FieldValue(projectId: rule.projectId, patientId: p.id, fieldKey: rule.targetFieldKey,
                                                      instance: rule.instance, value: value, missing: missing, origin: .derived,
                                                      sourceFactId: ids.first, confidence: 1, reviewStatus: .accepted,
                                                      updatedBy: actor, factTime: at, timeBasis: .stay, timePrecision: at == nil ? nil : .minute,
                                                      derivedByRuleKey: rule.ruleKey, derivedByRuleVersion: rule.version),
                                    candidateIds: ids, offsetDays: nil))
        }
        return out
    }

    static func format(_ v: Double, _ decimals: Int?) -> String {
        guard let d = decimals else { return Num.text(v) }
        return Num.text((v * pow(10, Double(d))).rounded() / pow(10, Double(d)))
    }

    static func valueText(_ m: Measurement, numeric: Double?, rule: DerivationRule) -> String {
        switch m.kind {
        case .titer: return numeric.map { "1:" + Num.text($0) } ?? m.valueText
        case .semiQuantitative, .qualitative, .text: return m.valueText.isEmpty ? (numeric.map(Num.text) ?? "") : m.valueText
        case .numeric, .censored: break
        }
        guard let v = numeric else { return m.valueText }
        switch (m.comparator, rule.censored) {
        case (.eq, _): return format(v, rule.decimals)
        case (_, .keep): return m.comparator.rawValue + format(v, rule.decimals)
        case (_, .limit): return format(v, rule.decimals)
        case (.lt, .halfLimit), (.le, .halfLimit): return format(v / 2, rule.decimals)
        case (_, .halfLimit): return format(v, rule.decimals)
        }
    }
}
