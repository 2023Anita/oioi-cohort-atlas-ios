// OiOi Cohort Atlas · quality control.
// Range (field min/max and lab plausibility), coding (value not in the coding table), type, logic
// ("if A = x then B must be filled / empty"), temporal ("A must not be after B"), lab-level conflicts
// (sample after report, same item same time with different values) and low-confidence unreviewed values.

import Foundation

public enum QCSeverity: String, Codable, Sendable, CaseIterable { case error, warning, info }

public enum QCKind: String, Codable, Sendable, CaseIterable {
    case outOfRange, implausibleLab, notInCodingTable, wrongType, logic, temporal, duplicateConflict, unreviewedLowConfidence, unitNotConvertible
    /// A dated fact of a patient with ward stays falls in no stay (outside every admission, or in a gap).
    case outsideStay
    /// A hand-entered fact names another admission than its time points to.
    case stayConflict
    /// Ward stays that overlap, end before they start, or lie outside their admission.
    case stayTiming
    /// Death / discharge outcome inconsistent (death time outside the admission, alive after death, admission after
    /// death, in-hospital death without a patient death date).
    case outcomeConsistency
}

public struct QCIssue: Sendable, Hashable, Identifiable {
    public var id: String { [kind.rawValue, patientId, fieldKey ?? "", factId ?? "", detail].joined(separator: "|") }
    public var kind: QCKind
    public var severity: QCSeverity
    public var patientId: String
    public var fieldKey: String?
    public var factId: String?
    /// Machine-readable detail ("value=812;max=200") — the app renders a localised sentence from kind + detail.
    public var detail: String
    public init(kind: QCKind, severity: QCSeverity, patientId: String, fieldKey: String? = nil, factId: String? = nil, detail: String) {
        self.kind = kind; self.severity = severity; self.patientId = patientId; self.fieldKey = fieldKey; self.factId = factId; self.detail = detail
    }
}

public struct LogicRule: Codable, Sendable, Hashable {
    public enum Expect: String, Codable, Sendable { case present, absent }
    public var ifField: String
    /// Condition value (code). nil = "if A is present".
    public var equals: String?
    public var thenField: String
    public var expect: Expect
    public init(ifField: String, equals: String?, thenField: String, expect: Expect) {
        self.ifField = ifField; self.equals = equals; self.thenField = thenField; self.expect = expect
    }
}

public struct TemporalRule: Codable, Sendable, Hashable {
    /// Both fields are dates/datetimes, or relative-day integers on the same axis.
    public var earlierField: String
    public var laterField: String
    public init(earlierField: String, laterField: String) { self.earlierField = earlierField; self.laterField = laterField }
}

public struct QCConfig: Codable, Sendable, Hashable {
    public var logic: [LogicRule]
    public var temporal: [TemporalRule]
    public var lowConfidence: Double
    public init(logic: [LogicRule] = [], temporal: [TemporalRule] = [], lowConfidence: Double = 0.8) {
        self.logic = logic; self.temporal = temporal; self.lowConfidence = lowConfidence
    }
}

public enum QCEngine {
    public static func run(fields: [FieldDefinition], values: [FieldValue], labs: [LabResult], config: QCConfig,
                           dictionary: LabDictionary = .builtIn, events: [ClinicalEvent] = [], documents: [Document] = [],
                           encounters: [Encounter] = [], transfers: [Transfer] = [], observations: [ClinicalObservation] = [],
                           patients: [Patient] = []) -> [QCIssue] {
        var issues: [QCIssue] = stayIssues(labs: labs.filter(\.isUsable), events: events.filter { $0.reviewStatus != .rejected },
                                           documents: documents, encounters: encounters, transfers: transfers,
                                           observations: observations.filter(\.isUsable))
        issues += outcomeIssues(patients: patients, encounters: encounters)
        // Observation plausibility (raw facts are never changed; QC only reports).
        for o in observations where o.isUsable {
            guard let item = dictionary.item(id: o.itemId), let v = o.value, o.valueKind == .numeric else { continue }
            guard let c = Units.canonical(v, unit: o.unit, item: item) else {
                issues.append(QCIssue(kind: .unitNotConvertible, severity: .warning, patientId: o.patientId, factId: o.id, detail: "unit=\(o.unit);canonical=\(item.unit)"))
                continue
            }
            if let lo = item.plausibleLow, c < lo { issues.append(QCIssue(kind: .implausibleLab, severity: .warning, patientId: o.patientId, factId: o.id, detail: "value=\(Num.text(c));min=\(Num.text(lo))")) }
            if let hi = item.plausibleHigh, c > hi { issues.append(QCIssue(kind: .implausibleLab, severity: .warning, patientId: o.patientId, factId: o.id, detail: "value=\(Num.text(c));max=\(Num.text(hi))")) }
        }
        let fieldByKey = Dictionary(fields.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })

        // Value-level checks.
        for v in values where v.isPresent {
            guard let f = fieldByKey[v.fieldKey], let raw = v.value else { continue }
            switch f.type {
            case .integer, .number:
                let digits = raw.drop { "<>≤≥=".contains($0) }
                guard let x = Num.parse(String(digits)) else {
                    issues.append(QCIssue(kind: .wrongType, severity: .error, patientId: v.patientId, fieldKey: f.key, detail: "value=\(raw)"))
                    continue
                }
                if let mn = f.minValue, x < mn { issues.append(QCIssue(kind: .outOfRange, severity: .error, patientId: v.patientId, fieldKey: f.key, detail: "value=\(Num.text(x));min=\(Num.text(mn))")) }
                if let mx = f.maxValue, x > mx { issues.append(QCIssue(kind: .outOfRange, severity: .error, patientId: v.patientId, fieldKey: f.key, detail: "value=\(Num.text(x));max=\(Num.text(mx))")) }
                if f.minValue == nil, f.maxValue == nil, let id = f.labItemId, let item = dictionary.item(id: id) {
                    if let lo = item.plausibleLow, x < lo { issues.append(QCIssue(kind: .implausibleLab, severity: .warning, patientId: v.patientId, fieldKey: f.key, detail: "value=\(Num.text(x));min=\(Num.text(lo))")) }
                    if let hi = item.plausibleHigh, x > hi { issues.append(QCIssue(kind: .implausibleLab, severity: .warning, patientId: v.patientId, fieldKey: f.key, detail: "value=\(Num.text(x));max=\(Num.text(hi))")) }
                }
            case .categorical:
                if let t = f.codingTable, !t.codes.contains(where: { $0.code == raw }) {
                    issues.append(QCIssue(kind: .notInCodingTable, severity: .error, patientId: v.patientId, fieldKey: f.key, detail: "value=\(raw)"))
                }
            case .date, .datetime:
                if DayMath.parse(raw) == nil { issues.append(QCIssue(kind: .wrongType, severity: .error, patientId: v.patientId, fieldKey: f.key, detail: "value=\(raw)")) }
            case .boolean, .text:
                break
            }
            if v.reviewStatus == .pending, v.confidence < config.lowConfidence {
                issues.append(QCIssue(kind: .unreviewedLowConfidence, severity: .warning, patientId: v.patientId, fieldKey: f.key,
                                      detail: "confidence=\(String(format: "%.2f", v.confidence))"))
            }
        }

        // Logic and temporal checks per patient (instance 0, slot 0).
        let base = values.filter { $0.instance == 0 && $0.arrayIndex == 0 }
        let byPatient = Dictionary(grouping: base, by: \.patientId)
        for (pid, vals) in byPatient {
            let map = Dictionary(vals.map { ($0.fieldKey, $0) }, uniquingKeysWith: { a, b in a.isPresent ? a : b })
            for rule in config.logic {
                guard let a = map[rule.ifField], a.isPresent else { continue }
                if let eq = rule.equals, a.value != eq { continue }
                let b = map[rule.thenField]
                let ok = rule.expect == .present ? (b?.isPresent == true || b?.missing != nil) : (b?.isPresent != true)
                if !ok {
                    issues.append(QCIssue(kind: .logic, severity: .error, patientId: pid, fieldKey: rule.thenField,
                                          detail: "if=\(rule.ifField);equals=\(rule.equals ?? "*");expect=\(rule.expect.rawValue)"))
                }
            }
            for rule in config.temporal {
                guard let a = map[rule.earlierField]?.value, let b = map[rule.laterField]?.value,
                      let x = sortable(a), let y = sortable(b) else { continue }
                if x > y {
                    issues.append(QCIssue(kind: .temporal, severity: .error, patientId: pid, fieldKey: rule.laterField,
                                          detail: "earlier=\(rule.earlierField):\(a);later=\(rule.laterField):\(b)"))
                }
            }
        }

        // Lab-level checks.
        for r in labs where r.isUsable {
            if let s = r.sampledAt, let rep = r.reportedAt, s > rep.addingTimeInterval(60) {
                issues.append(QCIssue(kind: .temporal, severity: .warning, patientId: r.patientId, factId: r.id, detail: "sampled_after_report"))
            }
            if let id = r.itemId, let item = dictionary.item(id: id), let v = r.value {
                if !r.unit.isEmpty, Units.convert(v, from: r.unit, to: item.unit, itemId: id) == nil {
                    issues.append(QCIssue(kind: .unitNotConvertible, severity: .warning, patientId: r.patientId, factId: r.id, detail: "unit=\(r.unit);canonical=\(item.unit)"))
                } else if let c = Units.canonical(v, unit: r.unit, item: item) {
                    if let lo = item.plausibleLow, c < lo { issues.append(QCIssue(kind: .implausibleLab, severity: .warning, patientId: r.patientId, factId: r.id, detail: "value=\(Num.text(c));min=\(Num.text(lo))")) }
                    if let hi = item.plausibleHigh, c > hi { issues.append(QCIssue(kind: .implausibleLab, severity: .warning, patientId: r.patientId, factId: r.id, detail: "value=\(Num.text(c));max=\(Num.text(hi))")) }
                }
            }
            if r.reviewStatus == .pending, r.confidence < config.lowConfidence {
                issues.append(QCIssue(kind: .unreviewedLowConfidence, severity: .info, patientId: r.patientId, factId: r.id,
                                      detail: "confidence=\(String(format: "%.2f", r.confidence))"))
            }
        }
        // Same item, same patient, same sample time, different value → conflict.
        let keyed = Dictionary(grouping: labs.filter { $0.isUsable && $0.itemId != nil && $0.sampledAt != nil }) {
            "\($0.patientId)|\($0.itemId!)|\(Int($0.sampledAt!.timeIntervalSince1970 / 60))"
        }
        for (_, group) in keyed where Set(group.map(\.displayValue)).count > 1 {
            // b20 (A19): which item, its unit and where the two results come from (report days), not only the numbers.
            let head = group[0]
            let item = (head.itemId.flatMap { dictionary.item(id: $0) }.map { $0.nameZh.isEmpty ? $0.name : $0.nameZh }) ?? head.rawName
            let days = group.map { r in (r.reportedAt ?? r.sampledAt).map { DayMath.iso($0, time: false) } ?? "—" }
            let clean = { (s: String) in s.replacingOccurrences(of: ";", with: ",").replacingOccurrences(of: "=", with: ":") }
            for r in group {
                issues.append(QCIssue(kind: .duplicateConflict, severity: .error, patientId: r.patientId, factId: r.id,
                                      detail: "values=\(group.map(\.displayValue).joined(separator: "/"));item=\(clean(item));unit=\(clean(head.unit));src=\(days.joined(separator: "/"))"))
            }
        }
        return issues.sorted { ($0.severity.order, $0.patientId, $0.fieldKey ?? "") < ($1.severity.order, $1.patientId, $1.fieldKey ?? "") }
    }

    /// Ward-stay checks. Only patients with at least one ward stay are checked for facts outside stays, so data
    /// without transfers raises nothing.
    public static func stayIssues(labs: [LabResult], events: [ClinicalEvent], documents: [Document], encounters: [Encounter],
                                  transfers: [Transfer], observations: [ClinicalObservation] = []) -> [QCIssue] {
        guard !transfers.isEmpty else { return [] }
        var issues: [QCIssue] = []
        let resolver = StayResolver(encounters: encounters, transfers: transfers)
        let withStays = Set(transfers.map(\.patientId))
        let result = StayAssignment.assign(labs: labs.filter { withStays.contains($0.patientId) },
                                           events: events.filter { withStays.contains($0.patientId) },
                                           documents: documents.filter { $0.patientId.map(withStays.contains) == true },
                                           observations: observations.filter { withStays.contains($0.patientId) }, resolver: resolver)
        for a in result.assignments {
            let at = a.at.map { DayMath.iso($0) } ?? ""
            switch a.status {
            case .unassigned:
                issues.append(QCIssue(kind: .outsideStay, severity: .warning, patientId: a.patientId, factId: a.factId,
                                      detail: "\(a.kind.rawValue);at=\(at);admission=none"))
            case .encounterOnly where resolver.encounter(id: a.encounterId ?? "")?.stays.isEmpty == false:
                let seq = resolver.encounter(id: a.encounterId!)?.sequence ?? 0
                issues.append(QCIssue(kind: .outsideStay, severity: .warning, patientId: a.patientId, factId: a.factId,
                                      detail: "\(a.kind.rawValue);at=\(at);admission=#\(seq);stay=none"))
            case .conflict:
                issues.append(QCIssue(kind: .stayConflict, severity: .warning, patientId: a.patientId, factId: a.factId,
                                      detail: "\(a.kind.rawValue);at=\(at)"))
            default: break
            }
        }
        let byId = Dictionary(encounters.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for t in transfers {
            if let o = t.outAt, o < t.inAt {
                issues.append(QCIssue(kind: .stayTiming, severity: .error, patientId: t.patientId, factId: t.id,
                                      detail: "\(t.department);out_before_in"))
            }
            guard let e = byId[t.encounterId] else { continue }
            if e.patientId != t.patientId {
                issues.append(QCIssue(kind: .stayTiming, severity: .error, patientId: t.patientId, factId: t.id, detail: "\(t.department);other_patient"))
            }
            if let a = e.admitAt, t.inAt < a {
                issues.append(QCIssue(kind: .stayTiming, severity: .warning, patientId: t.patientId, factId: t.id,
                                      detail: "\(t.department);in=\(DayMath.iso(t.inAt));admit=\(DayMath.iso(a))"))
            }
            if let d = e.dischargeAt, (t.outAt ?? t.inAt) > d {
                issues.append(QCIssue(kind: .stayTiming, severity: .warning, patientId: t.patientId, factId: t.id,
                                      detail: "\(t.department);out=\(DayMath.iso(t.outAt ?? t.inAt));discharge=\(DayMath.iso(d))"))
            }
        }
        // Overlapping explicit stays within one admission.
        for (_, group) in Dictionary(grouping: transfers, by: \.encounterId) {
            let g = group.sorted { $0.inAt < $1.inAt }
            for (a, b) in zip(g, g.dropFirst()) {
                if let o = a.outAt, o > b.inAt {
                    issues.append(QCIssue(kind: .stayTiming, severity: .error, patientId: b.patientId, factId: b.id,
                                          detail: "\(a.department)→\(b.department);overlap"))
                }
            }
        }
        return issues
    }

    /// Outcome checks (admissions.deathtime / patients.dod style).
    public static func outcomeIssues(patients: [Patient], encounters: [Encounter]) -> [QCIssue] {
        var issues: [QCIssue] = []
        let byPatient = Dictionary(grouping: encounters, by: \.patientId)
        let patientById = Dictionary(patients.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for (pid, encs) in byPatient {
            let sorted = encs.sorted { ($0.admitAt ?? .distantFuture) < ($1.admitAt ?? .distantFuture) }
            for e in sorted {
                if let d = e.deathAt {
                    if let a = e.admitAt, d < a { issues.append(QCIssue(kind: .outcomeConsistency, severity: .error, patientId: pid, factId: e.id, detail: "death_before_admission;death=\(DayMath.iso(d))")) }
                    if let x = e.dischargeAt, d > x.addingTimeInterval(86_400) { issues.append(QCIssue(kind: .outcomeConsistency, severity: .warning, patientId: pid, factId: e.id, detail: "death_after_discharge;death=\(DayMath.iso(d))")) }
                }
                if e.dischargeDisposition == .died, e.deathAt == nil {
                    issues.append(QCIssue(kind: .outcomeConsistency, severity: .info, patientId: pid, factId: e.id, detail: "died_without_time"))
                }
                if e.inHospitalDeath == true {
                    if let p = patientById[pid], p.deathDate == nil {
                        issues.append(QCIssue(kind: .outcomeConsistency, severity: .warning, patientId: pid, factId: e.id, detail: "patient_death_missing"))
                    }
                    let deathTime = e.deathAt ?? e.dischargeAt ?? e.admitAt ?? .distantFuture
                    for later in sorted where (later.admitAt ?? .distantPast) > deathTime {
                        issues.append(QCIssue(kind: .outcomeConsistency, severity: .error, patientId: pid, factId: later.id, detail: "admission_after_death"))
                    }
                }
            }
            if let p = patientById[pid], let dod = p.deathDate {
                let lastDischarge = sorted.compactMap(\.dischargeAt).max()
                if let ld = lastDischarge, DayMath.days(from: ld, to: dod) < 0 {
                    issues.append(QCIssue(kind: .outcomeConsistency, severity: .error, patientId: pid, detail: "death_before_discharge;death=\(DayMath.iso(dod, time: false))"))
                }
            }
        }
        for p in patients {
            if let dod = p.deathDate, let alive = p.lastKnownAliveDate, DayMath.days(from: dod, to: alive) > 0 {
                issues.append(QCIssue(kind: .outcomeConsistency, severity: .error, patientId: p.id, detail: "alive_after_death;alive=\(DayMath.iso(alive, time: false))"))
            }
        }
        return issues
    }

    /// Dates and relative days on one comparable axis (days).
    static func sortable(_ s: String) -> Double? {
        if let d = DayMath.parse(s) { return d.timeIntervalSince1970 / 86_400 }
        return Num.parse(s)
    }
}

extension QCSeverity {
    var order: Int { switch self { case .error: 0; case .warning: 1; case .info: 2 } }
}
