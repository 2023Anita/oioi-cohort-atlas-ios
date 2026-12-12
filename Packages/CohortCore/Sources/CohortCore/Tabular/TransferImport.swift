// OiOi Cohort Atlas · import ward stays (MIMIC `transfers`) from spreadsheet columns.
// One row = one stay: record id, bed department, in time, optionally out time, responsible department, care-unit type
// and the admission it belongs to (admission sequence column, or admission / discharge times). Rows without
// admission columns join the patient's existing admission that contains their in time; the rest of a patient's
// unmatched rows become one new admission spanning them. Identifier columns are dropped as in the table import.

import Foundation

public struct TransferImportPlan: Sendable {
    public var table: Table
    public var recordIdColumn: Int
    public var departmentColumn: Int
    public var inColumn: Int
    public var outColumn: Int?
    public var serviceDepartmentColumn: Int?
    public var careUnitColumn: Int?
    public var admissionSeqColumn: Int?
    public var admitColumn: Int?
    public var dischargeColumn: Int?
    public var droppedIdentifierColumns: [String]

    /// Column roles for the mapping review screen (role key → header).
    public var roles: [(role: String, header: String)] {
        let r: [(String, Int?)] = [("recordId", recordIdColumn), ("department", departmentColumn), ("inAt", inColumn), ("outAt", outColumn),
                                   ("serviceDepartment", serviceDepartmentColumn), ("careUnit", careUnitColumn),
                                   ("admissionSeq", admissionSeqColumn), ("admitAt", admitColumn), ("dischargeAt", dischargeColumn)]
        return r.compactMap { role, c in c.map { (role: role, header: table.header[$0]) } }
    }
}

public struct TransferImportIssue: Sendable, Hashable {
    public enum Kind: String, Sendable { case emptyRecordId, notADate, outBeforeIn, duplicate, emptyDepartment }
    public var row: Int
    public var kind: Kind
    public var raw: String
}

public struct TransferImportResult: Sendable {
    public var newPatients: [Patient]
    public var newEncounters: [Encounter]
    public var transfers: [Transfer]
    public var issues: [TransferImportIssue]
    public var rowsRead: Int
}

public enum TransferImporter {
    static let hints: [String: [String]] = [
        "department": ["科室", "病区", "所在科室", "转入科室", "床位科室", "department", "careunit", "care_unit", "ward", "unit"],
        "service": ["负责科室", "主管科室", "治疗科室", "service", "service_department", "curr_service"],
        "careUnit": ["病区类型", "科室类型", "care_unit_type", "unit_type", "careunittype"],
        "in": ["转入时间", "入科时间", "转入日期", "入科日期", "in_at", "intime", "transfer_in", "in_time"],
        "out": ["转出时间", "出科时间", "转出日期", "出科日期", "out_at", "outtime", "transfer_out", "out_time"],
        "seq": ["住院次数", "住院序号", "第几次住院", "入院次序", "admission_seq", "encounter_seq", "hadm_seq"],
        "admit": ["入院时间", "入院日期", "admit_at", "admittime", "admission_time"],
        "discharge": ["出院时间", "出院日期", "discharge_at", "dischtime", "discharge_time"],
    ]

    static func column(_ header: [String], _ role: String, excluding: Set<Int>) -> Int? {
        let keys = (hints[role] ?? []).map(TextNorm.key)
        return header.enumerated().first { i, h in !excluding.contains(i) && keys.contains(TextNorm.key(h)) }?.offset
    }

    /// Detect the columns; nil when a record id, a department or an in-time column is missing.
    public static func plan(_ table: Table) -> TransferImportPlan? {
        let ids = Deidentifier.identifierColumns(table)
        let dropped = Set(ids.map(\.column))
        let header = table.header
        let recordKeys = TableImporter.recordIdHints.map(TextNorm.key)
        guard let rec = header.enumerated().first(where: { i, h in !dropped.contains(i) && recordKeys.contains(TextNorm.key(h)) })?.offset
                ?? header.enumerated().first(where: { i, h in !dropped.contains(i) && TextNorm.key(h).contains("编号") })?.offset else { return nil }
        var used: Set<Int> = dropped.union([rec])
        func take(_ role: String) -> Int? {
            guard let c = column(header, role, excluding: used) else { return nil }
            used.insert(c)
            return c
        }
        // Responsible department first, so "科室" is left for the bed department.
        let service = take("service")
        let unit = take("careUnit")
        guard let dept = take("department"), let inC = take("in") else { return nil }
        let outC = take("out"), seqC = take("seq"), admitC = take("admit"), dischC = take("discharge")
        return TransferImportPlan(table: table, recordIdColumn: rec, departmentColumn: dept, inColumn: inC, outColumn: outC,
                                  serviceDepartmentColumn: service, careUnitColumn: unit, admissionSeqColumn: seqC,
                                  admitColumn: admitC, dischargeColumn: dischC,
                                  droppedIdentifierColumns: ids.map { table.header[$0.column] })
    }

    static func careUnit(_ raw: String) -> CareUnitType? {
        let k = TextNorm.key(raw)
        if let c = CareUnitType(rawValue: k) { return c }
        switch k {
        case "重症", "监护", "重症监护": return .icu
        case "普通", "普通病房", "病房": return .ward
        case "急诊", "er": return .ed
        case "手术室", "pacu": return .or
        case "": return nil
        default: return .other
        }
    }

    public static func run(_ plan: TransferImportPlan, projectId: String, patients: [Patient], encounters: [Encounter],
                           transfers: [Transfer], studyCodePrefix: String, actor: String,
                           shiftSeed: (() -> UInt64)? = nil, shiftPolicy: DateShiftPolicy = .alreadyShifted) -> TransferImportResult {
        var byRecord: [String: Patient] = [:]
        for p in patients {
            if !p.studyCode.isEmpty { byRecord[p.studyCode] = p }
            if !p.sourceRecordId.isEmpty { byRecord[p.sourceRecordId] = p }
        }
        var newPatients: [Patient] = [], newEncounters: [Encounter] = [], out: [Transfer] = [], issues: [TransferImportIssue] = []
        var nextIndex = patients.count + 1
        var allEncounters = encounters
        var encBySeq: [String: Encounter] = [:]
        var pending: [(patient: Patient, transfer: Transfer)] = []
        var seenKeys = Set(transfers.map { "\($0.patientId)|\(DerivationEngine.departmentKey($0.department))|\(Int($0.inAt.timeIntervalSince1970 / 60))" })

        func cell(_ row: [String], _ c: Int?) -> String {
            guard let c, c < row.count else { return "" }
            return row[c].trimmingCharacters(in: .whitespacesAndNewlines)
        }

        for (r, row) in plan.table.rows.enumerated() {
            let rec = cell(row, plan.recordIdColumn)
            guard !rec.isEmpty else { issues.append(.init(row: r + 1, kind: .emptyRecordId, raw: "")); continue }
            let dept = cell(row, plan.departmentColumn)
            guard !dept.isEmpty else { issues.append(.init(row: r + 1, kind: .emptyDepartment, raw: "")); continue }
            let inRaw = cell(row, plan.inColumn)
            guard var inP = DayMath.parseWithPrecision(inRaw) else { issues.append(.init(row: r + 1, kind: .notADate, raw: inRaw)); continue }
            let outRaw = cell(row, plan.outColumn)
            var outP = outRaw.isEmpty ? nil : DayMath.parseWithPrecision(outRaw)
            if !outRaw.isEmpty, outP == nil { issues.append(.init(row: r + 1, kind: .notADate, raw: outRaw)); continue }
            if let o = outP, o.date < inP.date { issues.append(.init(row: r + 1, kind: .outBeforeIn, raw: "\(inRaw) → \(outRaw)")); continue }

            let patient: Patient
            if let p = byRecord[rec] { patient = p } else {
                let p = Patient(projectId: projectId, studyCode: Deidentifier.studyCode(prefix: studyCodePrefix, index: nextIndex),
                                dateShiftDays: Deidentifier.dateShift(seed: shiftSeed?() ?? Deidentifier.randomSeed()), sourceRecordId: rec)
                nextIndex += 1
                byRecord[rec] = p
                newPatients.append(p)
                patient = p
            }
            // Date shift on import (DateShift): every time of this row moves by the patient's private shift.
            let shiftDays = shiftPolicy == .applyOnImport ? patient.dateShiftDays : 0
            inP.date = DateShift.shift(inP.date, shiftDays)
            if let o = outP { outP = (DateShift.shift(o.date, shiftDays), o.precision) }
            let key = "\(patient.id)|\(DerivationEngine.departmentKey(dept))|\(Int(inP.date.timeIntervalSince1970 / 60))"
            if seenKeys.contains(key) { issues.append(.init(row: r + 1, kind: .duplicate, raw: "\(dept) \(inRaw)")); continue }
            seenKeys.insert(key)

            var t = Transfer(encounterId: "", patientId: patient.id, department: dept,
                             careUnitType: careUnit(cell(row, plan.careUnitColumn)), inAt: inP.date, outAt: outP?.date,
                             method: .import, serviceDepartment: cell(row, plan.serviceDepartmentColumn),
                             inPrecision: inP.precision, outPrecision: outP?.precision, reviewStatus: .accepted, extractedAt: Date())

            // Admission: sequence column, else admission times, else the existing admission containing the in time.
            var admitP = DayMath.parseWithPrecision(cell(row, plan.admitColumn))
            var dischP = DayMath.parseWithPrecision(cell(row, plan.dischargeColumn))
            if let a = admitP { admitP = (DateShift.shift(a.date, shiftDays), a.precision) }
            if let x = dischP { dischP = (DateShift.shift(x.date, shiftDays), x.precision) }
            let seq = cell(row, plan.admissionSeqColumn)
            func sameDayAdmission() -> Encounter? {
                guard let a = admitP else { return nil }
                return allEncounters.first { $0.patientId == patient.id && $0.admitAt.map { DayMath.days(from: $0, to: a.date) == 0 } == true }
            }
            func newEncounter() -> Encounter {
                let e = Encounter(patientId: patient.id, admitAt: admitP?.date ?? inP.date, dischargeAt: dischP?.date,
                                  admitPrecision: admitP?.precision ?? inP.precision, dischargePrecision: dischP?.precision,
                                  method: .import, extractedAt: Date())
                newEncounters.append(e); allEncounters.append(e)
                return e
            }
            if !seq.isEmpty {
                let k = "\(patient.id)|\(seq)"
                if let e = encBySeq[k] { t.encounterId = e.id } else {
                    let e = sameDayAdmission() ?? newEncounter()
                    encBySeq[k] = e; t.encounterId = e.id
                }
            } else if admitP != nil {
                t.encounterId = (sameDayAdmission() ?? newEncounter()).id
            } else {
                let resolver = StayResolver(encounters: allEncounters.filter { $0.patientId == patient.id }, transfers: [])
                if let id = resolver.resolve(patientId: patient.id, at: inP.date).encounterId { t.encounterId = id }
                else { pending.append((patient, t)); continue }
            }
            out.append(t)
        }
        // Unmatched rows of a patient: one new admission spanning them.
        for (_, group) in Dictionary(grouping: pending, by: \.patient.id).sorted(by: { $0.key < $1.key }) {
            let sorted = group.sorted { $0.transfer.inAt < $1.transfer.inAt }
            let first = sorted[0]
            let ends = sorted.map(\.transfer.outAt)
            let e = Encounter(patientId: first.patient.id, admitAt: first.transfer.inAt,
                              dischargeAt: ends.contains { $0 == nil } ? nil : ends.compactMap { $0 }.max(),
                              admitPrecision: first.transfer.inPrecision, method: .import, extractedAt: Date())
            newEncounters.append(e)
            for g in sorted { var t = g.transfer; t.encounterId = e.id; out.append(t) }
        }
        return TransferImportResult(newPatients: newPatients, newEncounters: newEncounters, transfers: out, issues: issues,
                                    rowsRead: plan.table.rows.count)
    }
}
