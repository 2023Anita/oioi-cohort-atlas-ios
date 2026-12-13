// OiOi Cohort Atlas · ward stays (MIMIC-IV `transfers` style).
// Encounter = one hospital admission (hadm). Transfer = one stay in one department / care unit inside it
// (呼吸科 → ICU → 呼吸科 is one Encounter with three Transfers). Every timestamped fact (lab sample time,
// clinical event start, document date) is placed in its admission and ward stay *by time*; facts that fall in no
// stay stay unassigned and are flagged by QC. Across admissions the patient (study code) links everything.

import Foundation

// MARK: - Entities

public enum CareUnitType: String, Codable, Sendable, CaseIterable {
    case ward, icu, ed, or, other

    /// Guess the care-unit type from a department name (Chinese or English). "呼吸与危重症医学科" is a ward
    /// (PCCM department), "RICU" / "重症监护室" / "EICU" are ICUs.
    public static func infer(_ department: String) -> CareUnitType {
        let k = TextNorm.key(department)
        if k.isEmpty { return .other }
        let icuMarks = ["icu", "ccu", "监护", "監護", "加强治疗", "加強治療", "加護", "intensivecare", "criticalcare"]
        if icuMarks.contains(where: k.contains) { return .icu }
        if k.contains("危重症医学科") || k.contains("危重症醫學科") { return .ward }
        if k.contains("重症") { return .icu }
        if k.contains("急诊") || k.contains("急診") || k.contains("emergency") || k == "ed" || k == "er" { return .ed }
        if k.contains("手术室") || k.contains("手術室") || k.contains("麻醉恢复") || k.contains("麻醉恢復") || k.contains("pacu") || k.contains("operating") || k == "or" { return .or }
        return .ward
    }
}

/// One ward / care-unit stay inside an admission.
public struct Transfer: Codable, Sendable, Identifiable, Hashable, Provenanced {
    public var id: String
    public var encounterId: String
    public var patientId: String
    /// Bed department / care unit as written ("呼吸科", "重症医学科 ICU") — MIMIC `transfers.careunit`.
    public var department: String
    public var careUnitType: CareUnitType
    public var inAt: Date
    /// nil = until the next transfer of the same admission, else until discharge, else still open.
    public var outAt: Date?
    /// Responsible (treating) department when it differs from the bed department — MIMIC `services.curr_service`
    /// ("借床": a 呼吸科 patient on a 心内科 ward). Empty = same as `department`.
    public var serviceDepartment: String
    public var inPrecision: TimePrecision?
    public var outPrecision: TimePrecision?
    // provenance
    /// Document the transfer was read from (transfer note, discharge summary), if any.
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
    public var createdAt: Date

    public init(id: String = NewID.make(), encounterId: String, patientId: String, department: String,
                careUnitType: CareUnitType? = nil, inAt: Date, outAt: Date? = nil, sourceDocumentId: String? = nil,
                method: ExtractionMethod = .manual, createdAt: Date = Date(), serviceDepartment: String = "",
                inPrecision: TimePrecision? = nil, outPrecision: TimePrecision? = nil, sourcePage: Int? = nil,
                sourceBox: SourceBox? = nil, modelVersion: String = "", ruleVersion: String = "", confidence: Double = 1,
                reviewStatus: ReviewStatus = .accepted, verifiedBy: String? = nil, verifiedAt: Date? = nil, extractedAt: Date? = nil) {
        self.id = id; self.encounterId = encounterId; self.patientId = patientId; self.department = department
        self.careUnitType = careUnitType ?? CareUnitType.infer(department); self.inAt = inAt; self.outAt = outAt
        self.sourceDocumentId = sourceDocumentId; self.method = method; self.createdAt = createdAt
        self.serviceDepartment = serviceDepartment
        self.inPrecision = inPrecision ?? .minute
        self.outPrecision = outPrecision ?? (outAt == nil ? nil : .minute)
        self.sourcePage = sourcePage; self.sourceBox = sourceBox; self.modelVersion = modelVersion; self.ruleVersion = ruleVersion
        self.confidence = confidence; self.reviewStatus = reviewStatus; self.verifiedBy = verifiedBy; self.verifiedAt = verifiedAt
        self.extractedAt = extractedAt
    }

    public var isICU: Bool { careUnitType == .icu }
    /// Responsible department: the service department when recorded, else the bed department.
    public var responsibleDepartment: String { serviceDepartment.trimmingCharacters(in: .whitespaces).isEmpty ? department : serviceDepartment }
}

/// One ICU episode derived from ward stays (MIMIC `icustays` is derived from `transfers` the same way): consecutive
/// ICU transfers of one admission are merged; its id is the first transfer's id. Whether a return to the ICU within
/// N hours still counts as the same episode is a rule parameter (`mergeGapHours`, 0 = only contiguous transfers —
/// the PhysioNet v3.1 wording; 24 = the older concepts page wording).
public struct ICUEpisode: Sendable, Hashable, Identifiable {
    public var id: String
    public var encounterId: String
    public var transferIds: [String]
    public var span: TimeSpan
    public var firstCareUnit: String
    public var lastCareUnit: String
    /// 1-based order among the patient's ICU episodes.
    public var sequence: Int

    public static func build(_ stays: [StayInterval], mergeGapHours: Int = 0) -> [ICUEpisode] {
        let icu = stays.filter(\.transfer.isICU).sorted { ($0.span.start, $0.id) < ($1.span.start, $1.id) }
        var out: [ICUEpisode] = []
        let gap = Double(max(0, mergeGapHours)) * 3600 + 60   // one minute tolerance for "contiguous"
        for s in icu {
            if var last = out.last, last.encounterId == s.transfer.encounterId, let end = last.span.end,
               s.span.start.timeIntervalSince(end) <= gap {
                last.transferIds.append(s.transfer.id)
                last.span.end = s.span.end.map { max($0, end) }
                last.lastCareUnit = s.transfer.department
                out[out.count - 1] = last
            } else {
                out.append(ICUEpisode(id: s.transfer.id, encounterId: s.transfer.encounterId, transferIds: [s.transfer.id], span: s.span,
                                      firstCareUnit: s.transfer.department, lastCareUnit: s.transfer.department, sequence: out.count + 1))
            }
        }
        return out
    }
}

// MARK: - Time spans

/// [start, end) — `end == nil` means open (still ongoing / unknown).
public struct TimeSpan: Sendable, Hashable, Codable {
    public var start: Date
    public var end: Date?
    public init(start: Date, end: Date?) { self.start = start; self.end = end }

    public func contains(_ t: Date) -> Bool { t >= start && (end.map { t < $0 } ?? true) }
    public var hours: Double? { end.map { $0.timeIntervalSince(start) / 3600 } }
    public var days: Double? { hours.map { $0 / 24 } }
}

public struct StayInterval: Sendable, Hashable, Identifiable {
    public var transfer: Transfer
    /// Effective span: outAt, else the next stay's inAt, else discharge, else open.
    public var span: TimeSpan
    /// 1-based order within its admission.
    public var sequence: Int
    public var id: String { transfer.id }
}

public struct EncounterInterval: Sendable, Hashable, Identifiable {
    public var encounter: Encounter
    /// admitAt, else the first stay's inAt; nil when neither is known (cannot be placed in time).
    public var start: Date?
    /// dischargeAt, else the end of the last stay.
    public var end: Date?
    public var stays: [StayInterval]
    /// 1-based order among the patient's admissions (by start).
    public var sequence: Int
    public var id: String { encounter.id }

    /// Closed at discharge: a lab drawn at the discharge minute still belongs to the admission.
    public func contains(_ t: Date) -> Bool {
        guard let s = start, t >= s else { return false }
        return end.map { t <= $0 } ?? true
    }
}

// MARK: - Resolver

/// Places a time of one patient in an admission and a ward stay.
public struct StayResolver: Sendable {
    public struct Resolution: Sendable, Hashable {
        public var encounterId: String?
        public var transferId: String?
    }

    private var byPatient: [String: [EncounterInterval]] = [:]

    public init(encounters: [Encounter], transfers: [Transfer]) {
        let staysByEncounter = Dictionary(grouping: transfers, by: \.encounterId)
        for (pid, encs) in Dictionary(grouping: encounters, by: \.patientId) {
            var out: [EncounterInterval] = []
            for e in encs {
                let ts = (staysByEncounter[e.id] ?? []).sorted { ($0.inAt, $0.id) < ($1.inAt, $1.id) }
                var stays: [StayInterval] = []
                for (i, t) in ts.enumerated() {
                    let next = ts.dropFirst(i + 1).first { $0.inAt > t.inAt }?.inAt
                    let end = t.outAt ?? next ?? e.dischargeAt
                    stays.append(StayInterval(transfer: t, span: TimeSpan(start: t.inAt, end: end), sequence: i + 1))
                }
                let start = e.admitAt ?? stays.first?.span.start
                var end = e.dischargeAt
                if end == nil, !stays.isEmpty, stays.allSatisfy({ $0.span.end != nil }) { end = stays.compactMap(\.span.end).max() }
                out.append(EncounterInterval(encounter: e, start: start, end: end, stays: stays, sequence: 0))
            }
            out.sort { ($0.start ?? .distantFuture, $0.encounter.id) < ($1.start ?? .distantFuture, $1.encounter.id) }
            for i in out.indices { out[i].sequence = i + 1 }
            byPatient[pid] = out
        }
    }

    public func encounters(patientId: String) -> [EncounterInterval] { byPatient[patientId] ?? [] }

    public func stays(patientId: String) -> [StayInterval] { encounters(patientId: patientId).flatMap(\.stays) }

    public func icuStays(patientId: String) -> [StayInterval] {
        stays(patientId: patientId).filter(\.transfer.isICU).sorted { $0.span.start < $1.span.start }
    }

    /// ICU episodes (merged ICU transfers, see `ICUEpisode`).
    public func icuEpisodes(patientId: String, mergeGapHours: Int = 0) -> [ICUEpisode] {
        ICUEpisode.build(stays(patientId: patientId), mergeGapHours: mergeGapHours)
    }

    /// The patient has at least one admission with a known start, so times can be placed.
    public func canResolve(patientId: String) -> Bool { encounters(patientId: patientId).contains { $0.start != nil } }

    public func hasStays(patientId: String) -> Bool { encounters(patientId: patientId).contains { !$0.stays.isEmpty } }

    /// Place a fact time. `precision` is the fact's time precision: `.day` (a date recorded without a clock time,
    /// stored at 00:00) is placed by **calendar day** (see `resolveDay`); every other precision is compared by
    /// timestamp as before.
    public func resolve(patientId: String, at t: Date, precision: TimePrecision?) -> Resolution {
        precision == .day ? resolveDay(patientId: patientId, at: t) : resolve(patientId: patientId, at: t)
    }

    /// Date-only rule (rule key `stay.dateOnly`, v1). A date-only fact (height / weight / score written as a date)
    /// belongs to an admission when its UTC calendar day falls on any day of the admission, admit day through
    /// discharge day inclusive (an admission at 00:40 no longer excludes a weight dated that day); within the
    /// admission it goes to the ward stay whose days include it.
    /// Tie-break when the day is shared — discharge day = next admit day, or a transfer day — the admission / stay
    /// that **begins latest** (i.e. the one starting that day) wins: date-only entries on such a day are typically
    /// admission or transfer-in assessments (入院 / 转入 height, weight, scores), and the same rule already resolves
    /// overlapping stays to the most recent transfer. Equal starts fall back to the id (deterministic).
    /// An open admission / stay covers every day from its start. When no admission covers the day, a stay that does
    /// (a stay outside its admission — QC reports it) is used with its admission.
    public func resolveDay(patientId: String, at t: Date) -> Resolution {
        let cal = DayMath.utc
        let day = cal.startOfDay(for: t)
        func covers(_ start: Date?, _ end: Date?) -> Bool {
            guard let s = start, cal.startOfDay(for: s) <= day else { return false }
            return end.map { day <= cal.startOfDay(for: $0) } ?? true
        }
        func later(_ a: (Date, String), _ b: (Date, String)) -> Bool { a > b }   // true when a starts later
        func pickStay(_ stays: [StayInterval]) -> StayInterval? {
            stays.filter { covers($0.span.start, $0.span.end) }
                .max { later(($1.span.start, $1.id), ($0.span.start, $0.id)) }
        }
        let encs = encounters(patientId: patientId)
        if let e = encs.filter({ covers($0.start, $0.end) })
            .max(by: { later((($1.start ?? .distantPast), $1.id), (($0.start ?? .distantPast), $0.id)) }) {
            return Resolution(encounterId: e.encounter.id, transferId: pickStay(e.stays)?.transfer.id)
        }
        var best: (StayInterval, EncounterInterval)?
        for e in encs {
            if let s = pickStay(e.stays), best.map({ later((s.span.start, s.id), ($0.0.span.start, $0.0.id)) }) ?? true { best = (s, e) }
        }
        if let (s, e) = best { return Resolution(encounterId: e.encounter.id, transferId: s.transfer.id) }
        return Resolution(encounterId: nil, transferId: nil)
    }

    /// Timestamp rule: half-open stays, admissions closed at discharge.
    public func resolve(patientId: String, at t: Date) -> Resolution {
        let encs = encounters(patientId: patientId)
        // Ward stay first (half-open; the last stay of an admission is closed at discharge). Overlapping stays
        // (a data error QC reports) resolve to the most recent transfer.
        var best: (StayInterval, EncounterInterval)?
        for e in encs {
            for (i, s) in e.stays.enumerated() {
                let isLast = i == e.stays.count - 1
                let hit = s.span.contains(t) || (isLast && s.span.end == t)
                if hit, best.map({ s.span.start >= $0.0.span.start }) ?? true { best = (s, e) }
            }
        }
        if let (s, e) = best { return Resolution(encounterId: e.encounter.id, transferId: s.transfer.id) }
        let e = encs.filter { $0.contains(t) }.max { ($0.start ?? .distantPast) < ($1.start ?? .distantPast) }
        return Resolution(encounterId: e?.encounter.id, transferId: nil)
    }

    public func encounter(id: String) -> EncounterInterval? {
        for list in byPatient.values { if let e = list.first(where: { $0.encounter.id == id }) { return e } }
        return nil
    }

    public func stay(id: String) -> StayInterval? {
        for list in byPatient.values { for e in list { if let s = e.stays.first(where: { $0.transfer.id == id }) { return s } } }
        return nil
    }
}

// MARK: - Assignment of facts to admissions and stays

public enum TimelineFactKind: String, Codable, Sendable, CaseIterable { case lab, event, document, observation }

public enum StayAssignmentStatus: String, Codable, Sendable, CaseIterable {
    /// In an admission and a ward stay.
    case stay
    /// In an admission, but in no ward stay (the admission has no stays recorded, or the time falls in a gap).
    case encounterOnly
    /// Dated, but outside every admission of the patient.
    case unassigned
    /// No time on the fact.
    case undated
    /// The patient has no admission with a known start: nothing to place the fact in.
    case unresolvable
    /// A hand-entered fact is linked to another admission than its time says (kept as entered; QC flags it).
    case conflict
}

public struct FactAssignment: Sendable, Hashable, Identifiable {
    public var kind: TimelineFactKind
    public var factId: String
    public var patientId: String
    public var at: Date?
    public var encounterId: String?
    public var transferId: String?
    public var status: StayAssignmentStatus
    public var id: String { kind.rawValue + ":" + factId }
}

public struct StayAssignmentResult: Sendable {
    public var labs: [LabResult]
    public var events: [ClinicalEvent]
    public var documents: [Document]
    public var observations: [ClinicalObservation] = []
    public var assignments: [FactAssignment]
    /// Ids of facts whose encounterId / transferId changed.
    public var changedLabIds: Set<String>
    public var changedEventIds: Set<String>
    public var changedDocumentIds: Set<String>
    public var changedObservationIds: Set<String> = []
    public var changedCount: Int { changedLabIds.count + changedEventIds.count + changedDocumentIds.count + changedObservationIds.count }

    public func count(_ s: StayAssignmentStatus) -> Int { assignments.filter { $0.status == s }.count }
}

public enum StayAssignment {
    /// Place every fact by time. Rules:
    ///  • undated facts and patients without a dated admission are left as they are;
    ///  • a hand-entered fact (method manual) that already names an admission keeps it; when its time points to
    ///    another admission it is reported as `conflict`;
    ///  • everything else takes the admission and stay its time resolves to — nil when outside (unassigned);
    ///  • date-only facts (precision `.day`) resolve by calendar day (`StayResolver.resolveDay`), all others by timestamp.
    public static func assign(labs: [LabResult], events: [ClinicalEvent], documents: [Document], observations: [ClinicalObservation] = [],
                              resolver: StayResolver) -> StayAssignmentResult {
        var result = StayAssignmentResult(labs: labs, events: events, documents: documents, observations: observations, assignments: [],
                                          changedLabIds: [], changedEventIds: [], changedDocumentIds: [], changedObservationIds: [])

        func place(kind: TimelineFactKind, id: String, patientId: String?, at: Date?, precision: TimePrecision?,
                   encounterId: inout String?, transferId: inout String?, manual: Bool) -> Bool {
            guard let pid = patientId else { return false }
            guard let t = at else {
                result.assignments.append(FactAssignment(kind: kind, factId: id, patientId: pid, at: nil, encounterId: encounterId,
                                                         transferId: transferId, status: .undated))
                return false
            }
            guard resolver.canResolve(patientId: pid) else {
                result.assignments.append(FactAssignment(kind: kind, factId: id, patientId: pid, at: t, encounterId: encounterId,
                                                         transferId: transferId, status: .unresolvable))
                return false
            }
            let r = resolver.resolve(patientId: pid, at: t, precision: precision)
            if manual, let stored = encounterId, stored != r.encounterId {
                result.assignments.append(FactAssignment(kind: kind, factId: id, patientId: pid, at: t, encounterId: stored,
                                                         transferId: transferId, status: .conflict))
                return false
            }
            let status: StayAssignmentStatus = r.transferId != nil ? .stay : r.encounterId != nil ? .encounterOnly : .unassigned
            result.assignments.append(FactAssignment(kind: kind, factId: id, patientId: pid, at: t, encounterId: r.encounterId,
                                                     transferId: r.transferId, status: status))
            let changed = encounterId != r.encounterId || transferId != r.transferId
            encounterId = r.encounterId
            transferId = r.transferId
            return changed
        }

        for i in result.labs.indices {
            var l = result.labs[i]
            if place(kind: .lab, id: l.id, patientId: l.patientId, at: l.timelineAt, precision: l.timelinePrecision, encounterId: &l.encounterId,
                     transferId: &l.transferId, manual: l.method == .manual) {
                result.labs[i] = l; result.changedLabIds.insert(l.id)
            }
        }
        for i in result.events.indices {
            var e = result.events[i]
            if place(kind: .event, id: e.id, patientId: e.patientId, at: e.startAt, precision: e.startPrecision, encounterId: &e.encounterId,
                     transferId: &e.transferId, manual: e.method == .manual) {
                result.events[i] = e; result.changedEventIds.insert(e.id)
            }
        }
        for i in result.observations.indices {
            var o = result.observations[i]
            if place(kind: .observation, id: o.id, patientId: o.patientId, at: o.observedAt, precision: o.timePrecision, encounterId: &o.encounterId,
                     transferId: &o.transferId, manual: o.method == .manual) {
                result.observations[i] = o; result.changedObservationIds.insert(o.id)
            }
        }
        for i in result.documents.indices {
            var d = result.documents[i]
            if place(kind: .document, id: d.id, patientId: d.patientId, at: d.documentDate, precision: d.documentDatePrecision, encounterId: &d.encounterId,
                     transferId: &d.transferId, manual: false) {
                result.documents[i] = d; result.changedDocumentIds.insert(d.id)
            }
        }
        return result
    }
}

// MARK: - ICU summaries (derived stay variables)

public struct ICUSummary: Sendable, Hashable {
    /// Number of ICU episodes (merged consecutive ICU transfers).
    public var stayCount: Int
    /// Sum of ICU episode lengths in days; nil when a counted episode is still open.
    public var totalDays: Double?
    /// Length of the first ICU episode in days (MIMIC `first_icu_stay` LOS); nil when none or open.
    public var firstDays: Double?
    public var admitted: Bool { stayCount > 0 }
}

public enum StayStats {
    /// ICU episodes of a patient, optionally only those that start inside `span`. Consecutive ICU transfers are merged
    /// first (`mergeGapHours`, see `ICUEpisode`).
    public static func icu(_ stays: [StayInterval], within span: TimeSpan? = nil, mergeGapHours: Int = 0) -> ICUSummary {
        let eps = ICUEpisode.build(stays, mergeGapHours: mergeGapHours).filter { span?.contains($0.span.start) ?? true }
        let days = eps.map(\.span.days)
        let total: Double? = days.contains { $0 == nil } ? nil : days.compactMap { $0 }.reduce(0, +)
        return ICUSummary(stayCount: eps.count, totalDays: total, firstDays: eps.first?.span.days)
    }
}

// MARK: - Patient timeline (encounters → stays → facts)

public struct TimelineFact: Sendable, Hashable, Identifiable {
    public var kind: TimelineFactKind
    public var factId: String
    public var at: Date?
    public var status: StayAssignmentStatus
    /// Lab: dictionary item (the app shows its localised name), else the raw name.
    public var labItemId: Int?
    public var name: String
    /// Lab: "12.3 ng/mL H"; event: code; document: file name.
    public var detail: String
    public var reviewStatus: ReviewStatus?
    public var eventKind: ClinicalEventKind?
    public var documentKind: DocumentKind?
    public var isIndexEvent: Bool
    /// b7: lab / observation flagged outside its reference range (H, L, A, HH, LL).
    public var abnormal: Bool = false
    /// b7: ward / admission label of where the fact sits (filled by `PatientChronology`).
    public var place: String = ""
    public var id: String { kind.rawValue + ":" + factId }
}

public struct StayNode: Sendable, Hashable, Identifiable {
    public var stay: StayInterval
    public var facts: [TimelineFact]
    public var id: String { stay.id }
    public var transfer: Transfer { stay.transfer }
}

public struct EncounterNode: Sendable, Hashable, Identifiable {
    public var interval: EncounterInterval
    public var stays: [StayNode]
    /// Facts in the admission but in no ward stay.
    public var outsideStays: [TimelineFact]
    public var icu: ICUSummary
    public var id: String { interval.id }
    public var encounter: Encounter { interval.encounter }
    public var lengthOfStayDays: Double? {
        guard let s = interval.start, let e = interval.end else { return nil }
        return e.timeIntervalSince(s) / 86_400
    }
}

public struct PatientTimeline: Sendable, Hashable {
    public var patientId: String
    public var encounters: [EncounterNode]
    /// Dated facts outside every admission (flagged by QC when the patient has ward stays).
    public var unassigned: [TimelineFact]
    /// Facts without a time, and facts of a patient whose admissions have no dates.
    public var undated: [TimelineFact]
    /// Hand-entered facts whose admission disagrees with their time.
    public var conflicts: [TimelineFact]
    public var icu: ICUSummary

    public var isEmpty: Bool { encounters.isEmpty && unassigned.isEmpty && undated.isEmpty && conflicts.isEmpty }

    public static func build(patientId: String, encounters: [Encounter], transfers: [Transfer], labs: [LabResult],
                             events: [ClinicalEvent], documents: [Document], observations: [ClinicalObservation] = []) -> PatientTimeline {
        let encs = encounters.filter { $0.patientId == patientId }
        let resolver = StayResolver(encounters: encs, transfers: transfers.filter { $0.patientId == patientId })
        let labs = labs.filter { $0.patientId == patientId }
        let events = events.filter { $0.patientId == patientId }
        let docs = documents.filter { $0.patientId == patientId }
        let obs = observations.filter { $0.patientId == patientId }
        let result = StayAssignment.assign(labs: labs, events: events, documents: docs, observations: obs, resolver: resolver)

        var facts: [String: TimelineFact] = [:]
        for l in labs {
            facts["lab:" + l.id] = TimelineFact(kind: .lab, factId: l.id, at: l.timelineAt, status: .undated, labItemId: l.itemId,
                                                name: l.rawName, detail: ([l.displayValue, l.unit] + [l.flag?.rawValue].compactMap { $0 })
                                                    .filter { !$0.isEmpty }.joined(separator: " "),
                                                reviewStatus: l.reviewStatus, eventKind: nil, documentKind: nil, isIndexEvent: false,
                                                abnormal: l.flag.map { $0 != .normal } ?? false)
        }
        for e in events {
            facts["event:" + e.id] = TimelineFact(kind: .event, factId: e.id, at: e.startAt, status: .undated, labItemId: nil,
                                                  name: e.name, detail: e.code, reviewStatus: e.reviewStatus, eventKind: e.kind,
                                                  documentKind: nil, isIndexEvent: e.isIndexEvent)
        }
        for o in obs {
            facts["observation:" + o.id] = TimelineFact(kind: .observation, factId: o.id, at: o.observedAt, status: .undated, labItemId: o.itemId,
                                                        name: o.valueRaw, detail: [o.displayValue, o.unit].filter { !$0.isEmpty }.joined(separator: " "),
                                                        reviewStatus: o.reviewStatus, eventKind: nil, documentKind: nil, isIndexEvent: false)
        }
        for d in docs {
            facts["document:" + d.id] = TimelineFact(kind: .document, factId: d.id, at: d.documentDate, status: .undated, labItemId: nil,
                                                     name: d.fileName, detail: "", reviewStatus: nil, eventKind: nil,
                                                     documentKind: d.kind, isIndexEvent: false)
        }
        var inStay: [String: [TimelineFact]] = [:], inEncounter: [String: [TimelineFact]] = [:]
        var unassigned: [TimelineFact] = [], undated: [TimelineFact] = [], conflicts: [TimelineFact] = []
        for a in result.assignments {
            guard var f = facts[a.id] else { continue }
            f.status = a.status
            switch a.status {
            case .stay: inStay[a.transferId!, default: []].append(f)
            case .encounterOnly: inEncounter[a.encounterId!, default: []].append(f)
            case .unassigned: unassigned.append(f)
            case .undated, .unresolvable: undated.append(f)
            case .conflict: conflicts.append(f)
            }
        }
        func sorted(_ xs: [TimelineFact]) -> [TimelineFact] {
            xs.sorted { ($0.at ?? .distantFuture, $0.kind.rawValue, $0.name) < ($1.at ?? .distantFuture, $1.kind.rawValue, $1.name) }
        }
        let nodes = resolver.encounters(patientId: patientId).map { e in
            EncounterNode(interval: e, stays: e.stays.map { StayNode(stay: $0, facts: sorted(inStay[$0.id] ?? [])) },
                          outsideStays: sorted(inEncounter[e.id] ?? []), icu: StayStats.icu(e.stays))
        }
        return PatientTimeline(patientId: patientId, encounters: nodes, unassigned: sorted(unassigned), undated: sorted(undated),
                               conflicts: sorted(conflicts), icu: StayStats.icu(resolver.stays(patientId: patientId)))
    }
}
