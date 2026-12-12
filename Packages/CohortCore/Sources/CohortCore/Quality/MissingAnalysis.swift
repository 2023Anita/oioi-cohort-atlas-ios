// OiOi Cohort Atlas · missing-data dashboard.
// "Which variables are most worth filling, and which patients lack them?"
//   worth = requirement weight × unexplained-missing rate × fillability
// where *unexplained* missing = empty (a coded ND / NA / … is an answer, not a gap) and *fillability* is the
// share of those patients who have at least one document that has not been extracted yet, or a fact in the
// fact layer the field could be derived from — i.e. how likely a click on "fill" actually finds something.

import Foundation

public struct FieldMissingStat: Sendable, Hashable, Identifiable {
    public var id: String { fieldKey }
    public var fieldKey: String
    public var label: String
    public var fieldNumber: Int
    public var requirement: Requirement
    public var patients: Int
    public var present: Int
    /// Missing with a code, by code.
    public var coded: [MissingCode: Int]
    /// Empty: nobody has answered yet.
    public var unexplained: Int
    /// Patients (ids) with an unexplained gap, in study-code order.
    public var patientsLacking: [String]
    /// Of those, how many have an unprocessed document or a matching fact.
    public var fillable: Int
    public var worthScore: Double

    public var missingRate: Double { patients == 0 ? 0 : Double(patients - present) / Double(patients) }
    public var unexplainedRate: Double { patients == 0 ? 0 : Double(unexplained) / Double(patients) }
}

public enum MissingAnalysis {
    /// - Parameters:
    ///   - fillableHints: patient ids that have unextracted documents (any field may be found there).
    ///   - factHints: field key → patient ids that have a fact the field could be derived from.
    public static func analyze(fields: [FieldDefinition], patients: [Patient], values: [FieldValue],
                               instance: Int = 0, fillableHints: Set<String> = [], factHints: [String: Set<String>] = [:]) -> [FieldMissingStat] {
        let byField = Dictionary(grouping: values.filter { $0.instance == instance }, by: \.fieldKey)
        let order = patients.sorted { $0.studyCode < $1.studyCode }
        return fields.map { f in
            let vals = byField[f.key] ?? []
            let byPatient = Dictionary(grouping: vals, by: \.patientId)
            var present = 0, unexplained = 0, fillable = 0
            var coded: [MissingCode: Int] = [:]
            var lacking: [String] = []
            for p in order {
                let pv = byPatient[p.id] ?? []
                if pv.contains(where: \.isPresent) { present += 1; continue }
                if let code = pv.compactMap(\.missing).first { coded[code, default: 0] += 1; continue }
                unexplained += 1
                lacking.append(p.id)
                if fillableHints.contains(p.id) || factHints[f.key]?.contains(p.id) == true { fillable += 1 }
            }
            let n = order.count
            let fillability = unexplained == 0 ? 0 : 0.35 + 0.65 * Double(fillable) / Double(unexplained)
            let score = n == 0 ? 0 : f.requirement.weight * (Double(unexplained) / Double(n)) * fillability
            return FieldMissingStat(fieldKey: f.key, label: f.label, fieldNumber: f.fieldNumber, requirement: f.requirement,
                                    patients: n, present: present, coded: coded, unexplained: unexplained,
                                    patientsLacking: lacking, fillable: fillable, worthScore: (score * 1000).rounded() / 1000)
        }
        .sorted { $0.worthScore != $1.worthScore ? $0.worthScore > $1.worthScore : $0.fieldNumber < $1.fieldNumber }
    }

    /// Per-patient completeness over the given fields (0…1), worst first — "who to open next".
    public static func patientCompleteness(fields: [FieldDefinition], patients: [Patient], values: [FieldValue], instance: Int = 0) -> [(patientId: String, completeness: Double, missingKeys: [String])] {
        let keys = Set(fields.map(\.key))
        let byPatient = Dictionary(grouping: values.filter { $0.instance == instance && keys.contains($0.fieldKey) }, by: \.patientId)
        return patients.map { p in
            let vals = byPatient[p.id] ?? []
            let answered = Set(vals.filter { $0.isPresent || $0.missing != nil }.map(\.fieldKey))
            let missing = fields.map(\.key).filter { !answered.contains($0) }
            return (p.id, fields.isEmpty ? 1 : Double(answered.count) / Double(fields.count), missing)
        }
        .sorted { $0.1 < $1.1 }
        .map { (patientId: $0.0, completeness: $0.1, missingKeys: $0.2) }
    }

    /// Missing report as CSV rows (exported with every dataset).
    public static func reportRows(_ stats: [FieldMissingStat]) -> [[String]] {
        var rows = [["field_id", "field_key", "label", "requirement", "n_patients", "n_present", "missing_rate",
                     "n_unexplained", "n_ND", "n_NR", "n_NA", "n_UV"]]
        for s in stats.sorted(by: { $0.fieldNumber < $1.fieldNumber }) {
            rows.append(["F\(s.fieldNumber)", s.fieldKey, s.label, s.requirement.rawValue, String(s.patients), String(s.present),
                         String(format: "%.3f", s.missingRate), String(s.unexplained),
                         String(s.coded[.notDone] ?? 0), String(s.coded[.notRecorded] ?? 0),
                         String(s.coded[.notApplicable] ?? 0), String(s.coded[.unverifiable] ?? 0)])
        }
        return rows
    }
}
