// OiOi Cohort Atlas · P3 patient timeline (b7): the patient's facts in one chronological list grouped by
// calendar day, each day labelled relative to the index event (D0 = day of the index operation /
// thoracentesis, D−1 before, D+1 after), with filters (labs, events, observations, documents, abnormal only,
// text search), the admission / ward each fact sits in, and per-item lab trends (series for a chart).
// Days are UTC calendar days, like every stored date (date-only facts are stored at 00:00 UTC).

import Foundation

public enum ChronologyFilter: String, Codable, Sendable, CaseIterable {
    case all, labs, events, observations, documents, abnormal

    public func admits(_ f: TimelineFact) -> Bool {
        switch self {
        case .all: true
        case .labs: f.kind == .lab
        case .events: f.kind == .event
        case .observations: f.kind == .observation
        case .documents: f.kind == .document
        case .abnormal: f.abnormal || f.isIndexEvent
        }
    }
}

public struct ChronologyDay: Sendable, Hashable, Identifiable {
    /// yyyy-MM-dd (UTC).
    public var day: String
    public var date: Date
    /// Days from the index event's day (nil when the patient has no index event).
    public var relativeDay: Int?
    public var facts: [TimelineFact]
    public var id: String { day }
    public var label: String { relativeDay.map(PatientChronology.relativeLabel) ?? "" }
}

public struct PatientChronology: Sendable, Hashable {
    public var indexAt: Date?
    public var days: [ChronologyDay]
    public var undated: [TimelineFact]
    /// Facts before filtering (for "n of m shown").
    public var totalFacts: Int
    public var shownFacts: Int { days.reduce(0) { $0 + $1.facts.count } + undated.count }

    /// "D0", "D+3", "D−1" (U+2212 minus, as in clinical charts).
    public static func relativeLabel(_ d: Int) -> String { d == 0 ? "D0" : d > 0 ? "D+\(d)" : "D\u{2212}\(-d)" }

    /// The index event: the earliest dated, not rejected event marked as index.
    public static func indexDate(_ t: PatientTimeline) -> Date? {
        all(t).filter { $0.kind == .event && $0.isIndexEvent && $0.reviewStatus != .rejected }.compactMap(\.at).min()
    }

    /// Every fact of the timeline with the place it sits in (admission number / ward).
    public static func all(_ t: PatientTimeline) -> [TimelineFact] {
        var out: [TimelineFact] = []
        for (n, e) in t.encounters.enumerated() {
            for s in e.stays {
                let ward = s.transfer.department
                out += s.facts.map { var f = $0; f.place = "#\(n + 1) \(ward)".trimmingCharacters(in: .whitespaces); return f }
            }
            out += e.outsideStays.map { var f = $0; f.place = "#\(n + 1)"; return f }
        }
        out += t.unassigned + t.conflicts
        return out
    }

    public static func build(_ t: PatientTimeline, filter: ChronologyFilter = .all, search: String = "",
                             itemName: (Int) -> String? = { _ in nil }) -> PatientChronology {
        let index = indexDate(t)
        let q = search.trimmingCharacters(in: .whitespaces)
        func keep(_ f: TimelineFact) -> Bool {
            guard filter.admits(f) else { return false }
            if q.isEmpty { return true }
            let hay = [f.name, f.detail, f.place, f.labItemId.flatMap(itemName) ?? ""].joined(separator: " ")
            return hay.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
        let everything = all(t)
        let indexDay = index.map { DayMath.utc.startOfDay(for: $0) }
        var byDay: [Date: [TimelineFact]] = [:]
        for f in everything where keep(f) {
            guard let at = f.at else { continue }
            byDay[DayMath.utc.startOfDay(for: at), default: []].append(f)
        }
        let days = byDay.keys.sorted().map { d -> ChronologyDay in
            let rel = indexDay.flatMap { DayMath.utc.dateComponents([.day], from: $0, to: d).day }
            let facts = byDay[d]!.sorted { a, b in
                if a.isIndexEvent != b.isIndexEvent { return a.isIndexEvent }
                return (a.at ?? .distantPast, a.kind.rawValue, a.name) < (b.at ?? .distantPast, b.kind.rawValue, b.name)
            }
            return ChronologyDay(day: DayMath.iso(d, precision: .day), date: d, relativeDay: rel, facts: facts)
        }
        let undated = (everything.filter { $0.at == nil } + t.undated).filter(keep)
        return PatientChronology(indexAt: index, days: days, undated: undated, totalFacts: everything.count + t.undated.count)
    }
}

public struct LabTrendPoint: Sendable, Hashable, Identifiable {
    public var labId: String
    public var at: Date
    public var value: Double
    public var flag: AbnormalFlag?
    public var refLow: Double?
    public var refHigh: Double?
    /// Days from the index event (nil without one).
    public var relativeDay: Int?
    public var id: String { labId }
}

public enum LabTrend {
    /// Numeric results of one item over time (rejected results left out), oldest first, in the item's most
    /// common unit only (rows in another unit are skipped rather than mixed).
    public static func series(labs: [LabResult], itemId: Int, index: Date? = nil) -> (unit: String, points: [LabTrendPoint]) {
        let rows = labs.filter { $0.itemId == itemId && $0.reviewStatus != .rejected && $0.value != nil && $0.timelineAt != nil }
        let unit = Dictionary(grouping: rows, by: { Units.normalize($0.unit) }).max { $0.value.count < $1.value.count }?.key ?? ""
        let indexDay = index.map { DayMath.utc.startOfDay(for: $0) }
        let points = rows.filter { Units.normalize($0.unit) == unit }.map { l -> LabTrendPoint in
            let at = l.timelineAt!
            let rel = indexDay.flatMap { DayMath.utc.dateComponents([.day], from: $0, to: DayMath.utc.startOfDay(for: at)).day }
            return LabTrendPoint(labId: l.id, at: at, value: l.value!, flag: l.flag, refLow: l.refLow, refHigh: l.refHigh, relativeDay: rel)
        }.sorted { ($0.at, $0.labId) < ($1.at, $1.labId) }
        return (unit, points)
    }

    /// Items with at least `minimum` numeric results for a patient (most measured first): what can be charted.
    public static func chartableItems(labs: [LabResult], patientId: String, minimum: Int = 2) -> [(itemId: Int, count: Int)] {
        var n: [Int: Int] = [:]
        for l in labs where l.patientId == patientId && l.reviewStatus != .rejected && l.value != nil && l.timelineAt != nil {
            if let i = l.itemId { n[i, default: 0] += 1 }
        }
        return n.filter { $0.value >= minimum }.map { (itemId: $0.key, count: $0.value) }.sorted { ($1.count, $0.itemId) < ($0.count, $1.itemId) }
    }
}
