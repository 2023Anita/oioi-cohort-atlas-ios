// OiOi Cohort Atlas · per-patient date shifting on import (MIMIC-IV style; ../mimic-alignment.md §1.4 / §4).
//
// Every patient has a private `dateShiftDays` (±30…365, never exported). With the project policy
// `applyOnImport`, every date that enters the database from a source document or spreadsheet is moved by that
// patient's shift at import time: lab sample / receipt / report times, specimen times, observation times, event
// start / end, document clinical date, date and datetime research fields, admissions, ward stays, outcomes.
// Intervals inside one patient stay exact; dates of different patients can no longer be compared — as in MIMIC.
// Unlike MIMIC we do not move years to 2100–2200: shifted dates stay plausible so reviewers can read them.
// Time of day and precision are untouched (whole days in UTC wall-clock time, which is how the app stores times).
// `alreadyShifted`: the data went through an external de-identification pipeline that shifted it; nothing is moved.

import Foundation

public enum DateShiftPolicy: String, Codable, Sendable, CaseIterable {
    /// Move imported dates by the patient's shift (default for new projects since b3).
    case applyOnImport
    /// Imported dates are already shifted (external pipeline) or are synthetic — store as read.
    case alreadyShifted
}

public enum DateShift {
    public static func shift(_ d: Date, _ days: Int) -> Date { d.addingTimeInterval(Double(days) * 86_400) }
    public static func shift(_ d: Date?, _ days: Int) -> Date? { d.map { shift($0, days) } }

    /// Shift an ISO date / datetime text of a research field ("2024-03-02", "2024-03-02 10:15"); other text unchanged.
    public static func shiftText(_ s: String, type: FieldType, days: Int) -> String {
        guard days != 0, type == .date || type == .datetime, let d = DayMath.parse(s) else { return s }
        let hasTime = s.contains(":")
        return DayMath.iso(shift(d, days), time: hasTime)
    }

    /// Shift everything an extraction produced for one patient's document.
    public static func apply(_ days: Int, to out: inout ExtractionOutput, fields: [FieldDefinition] = []) {
        guard days != 0 else { return }
        for i in out.labs.indices {
            out.labs[i].sampledAt = shift(out.labs[i].sampledAt, days)
            out.labs[i].reportedAt = shift(out.labs[i].reportedAt, days)
            out.labs[i].receivedAt = shift(out.labs[i].receivedAt, days)
        }
        for i in out.specimens.indices {
            out.specimens[i].collectedAt = shift(out.specimens[i].collectedAt, days)
            out.specimens[i].receivedAt = shift(out.specimens[i].receivedAt, days)
            out.specimens[i].reportedAt = shift(out.specimens[i].reportedAt, days)
        }
        for i in out.observations.indices { out.observations[i].observedAt = shift(out.observations[i].observedAt, days) }
        for i in out.events.indices {
            out.events[i].startAt = shift(out.events[i].startAt, days)
            out.events[i].endAt = shift(out.events[i].endAt, days)
        }
        let types = Dictionary(fields.map { ($0.key, $0.type) }, uniquingKeysWith: { a, _ in a })
        for i in out.fieldValues.indices {
            if let v = out.fieldValues[i].value, let t = types[out.fieldValues[i].fieldKey] {
                out.fieldValues[i].value = shiftText(v, type: t, days: days)
            }
            out.fieldValues[i].factTime = shift(out.fieldValues[i].factTime, days)
        }
    }

    /// Spreadsheet import: date / datetime values of each patient move by that patient's shift.
    /// `shiftOf` returns the shift of an existing patient; new patients carry their own.
    public static func apply(to result: inout ImportResult, fields: [FieldDefinition], shiftOf: (String) -> Int?) {
        let types = Dictionary(fields.map { ($0.key, $0.type) }, uniquingKeysWith: { a, _ in a })
        let newShift = Dictionary(result.newPatients.map { ($0.id, $0.dateShiftDays) }, uniquingKeysWith: { a, _ in a })
        for i in result.values.indices {
            let v = result.values[i]
            guard let raw = v.value, let t = types[v.fieldKey], t == .date || t == .datetime,
                  let days = newShift[v.patientId] ?? shiftOf(v.patientId) else { continue }
            result.values[i].value = shiftText(raw, type: t, days: days)
        }
    }

    // Admissions / ward stays: TransferImporter.run(shiftPolicy:) shifts each row as it is read, so rows match
    // admissions already stored (shifted).

    /// Original (report) date of a stored, shifted date — shown next to the page in review only.
    public static func original(_ stored: Date, days: Int) -> Date { shift(stored, -days) }
}
