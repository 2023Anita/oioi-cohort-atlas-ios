// OiOi Cohort Atlas · admission-level and ward-stay-level export rows (MIMIC admissions / transfers grain).
// Row columns describe the admission or stay; field columns are evaluated inside the row's interval when the
// field has a derivation rule, otherwise they carry the patient-level baseline value.

import Foundation

public enum StayExport {
    public static let encounterColumns = ["study_code", "encounter_seq", "encounter_id", "encounter_kind", "admit_at", "discharge_at",
                                          "los_days", "admit_department", "stay_count", "icu_stays", "icu_los_days",
                                          "admit_precision", "discharge_precision", "admit_source", "admit_type", "discharge_disposition",
                                          "death_at", "in_hospital_death", "death_date", "death_source", "last_known_alive_date"]
    public static let stayColumns = ["study_code", "encounter_seq", "encounter_id", "stay_seq", "stay_id", "department", "care_unit",
                                     "in_at", "out_at", "los_hours", "is_icu", "service_department", "in_precision", "out_precision",
                                     "icu_episode_id"]

    public static func table(fields: [FieldDefinition], patients: [Patient], values: [FieldValue], shape: ExportShape,
                             missingStyle: MissingStyle, context: DerivationContext?, rules: [String: DerivationRule]) -> Table {
        let pts = patients.sorted { $0.studyCode < $1.studyCode }
        let base = Dictionary(values.filter { $0.instance == 0 && $0.arrayIndex == 0 }.map { ("\($0.patientId)|\($0.fieldKey)", $0) },
                              uniquingKeysWith: { a, b in a.isPresent ? a : b })
        let resolver = context?.stays ?? StayResolver(encounters: [], transfers: [])
        let fieldCols = fields.map(\.key)

        func cell(_ p: Patient, _ f: FieldDefinition, _ span: TimeSpan?) -> String {
            if let ctx = context, let rule = rules[f.key] {
                guard let span, let d = DerivationEngine.run(rule, ctx, patientId: p.id, within: span) else { return "" }
                return Exporter.cellText(d.value, missingStyle)
            }
            return Exporter.cellText(base["\(p.id)|\(f.key)"], missingStyle)
        }
        func iso(_ d: Date?) -> String { d.map { DayMath.iso($0) } ?? "" }
        func num(_ x: Double?, _ dec: Int) -> String { x.map { DerivationEngine.format($0, dec) } ?? "" }

        var rows: [[String]] = []
        switch shape {
        case .widePerStay:
            for p in pts {
                let episodes = resolver.icuEpisodes(patientId: p.id)
                for e in resolver.encounters(patientId: p.id) {
                    for s in e.stays {
                        let t = s.transfer
                        let episode = episodes.first { $0.transferIds.contains(t.id) }?.id ?? ""
                        var row: [String] = [p.studyCode, String(e.sequence), e.encounter.id, String(s.sequence), t.id, t.department]
                        row += [t.careUnitType.rawValue, iso(s.span.start), iso(s.span.end), num(s.span.hours, 1), t.isICU ? "1" : "0"]
                        row += [t.serviceDepartment, t.inPrecision?.rawValue ?? "", t.outPrecision?.rawValue ?? "", episode]
                        rows.append(row + fields.map { cell(p, $0, s.span) })
                    }
                }
            }
            return Table(name: "data", header: stayColumns + fieldCols, rows: rows)
        default:
            for p in pts {
                for e in resolver.encounters(patientId: p.id) {
                    let span = e.start.map { TimeSpan(start: $0, end: e.end.map { $0.addingTimeInterval(1) }) }
                    let icu = StayStats.icu(e.stays)
                    let enc = e.encounter
                    let los: Double? = e.start.flatMap { s in e.end.map { $0.timeIntervalSince(s) / 86_400 } }
                    let dept: String = enc.department.isEmpty ? (e.stays.first?.transfer.department ?? "") : enc.department
                    var row: [String] = [p.studyCode, String(e.sequence), enc.id, enc.kind.rawValue, iso(e.start), iso(e.end), num(los, 2), dept]
                    row += [String(e.stays.count), String(icu.stayCount), icu.admitted ? num(icu.totalDays, 2) : ""]
                    row += [enc.admitPrecision?.rawValue ?? "", enc.dischargePrecision?.rawValue ?? "", enc.admitSource.rawValue]
                    row += [enc.admitType.rawValue, enc.dischargeDisposition.rawValue, iso(enc.deathAt)]
                    let flag: String = enc.inHospitalDeath.map { $0 ? "1" : "0" } ?? ""
                    let dod: String = p.deathDate.map { DayMath.iso($0, time: false) } ?? ""
                    let alive: String = p.lastKnownAliveDate.map { DayMath.iso($0, time: false) } ?? ""
                    row += [flag, dod, p.deathSource?.rawValue ?? "", alive]
                    rows.append(row + fields.map { cell(p, $0, span) })
                }
            }
            return Table(name: "data", header: encounterColumns + fieldCols, rows: rows)
        }
    }
}
