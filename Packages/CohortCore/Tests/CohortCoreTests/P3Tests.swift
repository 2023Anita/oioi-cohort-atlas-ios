// b7 · P3 core: cohort search on Field IDs (operators per type, missing codes, any instance vs one, attrition
// funnel, renamed variables, broken conditions never widen a cohort, CSV, query file), patient chronology
// (relative days to the index event, filters, search, places), lab trends, multi-centre mappings (field / code
// maps, unit factor, suggestions, completeness summary). Synthetic data only.

import XCTest
@testable import CohortCore

final class P3Tests: XCTestCase {
    let pid = "proj"
    lazy var fields: [FieldDefinition] = [
        FieldDefinition(projectId: pid, key: "age", fieldNumber: 2001, label: "年龄", type: .integer),
        FieldDefinition(projectId: pid, key: "asa", fieldNumber: 2004, label: "ASA", type: .categorical,
                        codingTable: CodingTable(name: "asa", codes: ["1", "2", "3", "4"].map { Code(code: $0, label: "ASA \($0)") })),
        FieldDefinition(projectId: pid, key: "op_date", fieldNumber: 2005, label: "手术日期", type: .date),
        FieldDefinition(projectId: pid, key: "crp", fieldNumber: 2020, label: "CRP", type: .number),
        FieldDefinition(projectId: pid, key: "icu", fieldNumber: 2025, label: "ICU", type: .boolean),
        FieldDefinition(projectId: pid, key: "note", fieldNumber: 2030, label: "备注", type: .text),
    ]
    lazy var patients: [Patient] = (1...6).map { Patient(id: "p\($0)", projectId: pid, studyCode: "A-000\($0)") }

    func v(_ p: Int, _ k: String, _ value: String?, missing: MissingCode? = nil, instance: Int = 0) -> FieldValue {
        FieldValue(projectId: pid, patientId: "p\(p)", fieldKey: k, instance: instance, value: value, missing: missing)
    }

    lazy var values: [FieldValue] = [
        v(1, "age", "45"), v(2, "age", "67"), v(3, "age", "72"), v(4, "age", "80"), v(5, "age", nil, missing: .notRecorded),
        v(1, "asa", "1"), v(2, "asa", "3"), v(3, "asa", "4"), v(4, "asa", "2"), v(6, "asa", "3"),
        v(1, "op_date", "2026-01-10"), v(2, "op_date", "2026-03-01"), v(3, "op_date", "2026-03-15"),
        v(2, "crp", "12.5"), v(3, "crp", "80"), v(3, "crp", "150", instance: 1), v(4, "crp", "4"),
        v(2, "icu", "1"), v(3, "icu", "true"), v(4, "icu", "0"),
        v(1, "note", "术后恶心呕吐"), v(3, "note", "PONV, 第二天缓解"),
    ]

    func run(_ c: [CohortCondition], _ m: CohortMatch = .all) -> CohortResult {
        CohortEngine.run(CohortQuery(projectId: pid, name: "q", match: m, conditions: c), fields: fields, patients: patients, values: values)
    }
    func ids(_ r: CohortResult) -> [String] { r.patientIds }

    func testOperatorsPerTypeAndMissingCodes() {
        XCTAssertEqual(ids(run([CohortCondition(fieldId: 2001, fieldKey: "age", op: .greaterOrEqual, operands: ["67"])])), ["p2", "p3", "p4"])
        XCTAssertEqual(ids(run([CohortCondition(fieldId: 2001, fieldKey: "age", op: .between, operands: ["75", "60"])])), ["p2", "p3"], "bounds in any order")
        XCTAssertEqual(ids(run([CohortCondition(fieldId: 2001, fieldKey: "age", op: .missing)])), ["p5", "p6"], "a missing code counts as missing")
        XCTAssertEqual(ids(run([CohortCondition(fieldId: 2004, fieldKey: "asa", op: .inCodes, operands: ["3", "4"])])), ["p2", "p3", "p6"])
        XCTAssertEqual(ids(run([CohortCondition(fieldId: 2004, fieldKey: "asa", op: .notInCodes, operands: ["3", "4"])])), ["p1", "p4"], "no value is not 'outside'")
        XCTAssertEqual(ids(run([CohortCondition(fieldId: 2005, fieldKey: "op_date", op: .greaterOrEqual, operands: ["2026-03-01"])])), ["p2", "p3"])
        XCTAssertEqual(ids(run([CohortCondition(fieldId: 2005, fieldKey: "op_date", op: .between, operands: ["2026-01-01", "2026-02-28"])])), ["p1"])
        XCTAssertEqual(ids(run([CohortCondition(fieldId: 2025, fieldKey: "icu", op: .equals, operands: ["1"])])), ["p2", "p3"], "1 / true / 是 are yes")
        XCTAssertEqual(ids(run([CohortCondition(fieldId: 2030, fieldKey: "note", op: .contains, operands: ["ponv"])])), ["p3"])
        XCTAssertEqual(ids(run([CohortCondition(fieldId: 2020, fieldKey: "crp", op: .present)])), ["p2", "p3", "p4"])
    }

    func testInstancesFunnelAndAny() {
        XCTAssertEqual(ids(run([CohortCondition(fieldId: 2020, fieldKey: "crp", op: .greater, operands: ["100"])])), ["p3"], "any instance")
        XCTAssertEqual(ids(run([CohortCondition(fieldId: 2020, fieldKey: "crp", op: .greater, operands: ["100"], instance: 0)])), [], "baseline only")
        let r = run([CohortCondition(fieldId: 2001, fieldKey: "age", op: .greaterOrEqual, operands: ["65"]),
                     CohortCondition(fieldId: 2004, fieldKey: "asa", op: .inCodes, operands: ["3", "4"]),
                     CohortCondition(fieldId: 2025, fieldKey: "icu", op: .equals, operands: ["1"])])
        XCTAssertEqual(r.steps.map(\.remaining), [3, 2, 2]); XCTAssertEqual(r.steps.map(\.matched), [3, 3, 2])
        XCTAssertEqual(r.total, 6); XCTAssertEqual(ids(r), ["p2", "p3"])
        let any = run([CohortCondition(fieldId: 2001, fieldKey: "age", op: .less, operands: ["50"]),
                       CohortCondition(fieldId: 2025, fieldKey: "icu", op: .equals, operands: ["0"])], .any)
        XCTAssertEqual(ids(any), ["p1", "p4"]); XCTAssertEqual(any.steps.map(\.remaining), [1, 2])
        XCTAssertEqual(run([]).count, 6, "no condition = everyone")
    }

    func testFieldIdIsTheAddressAndBrokenConditionsNeverWiden() {
        // Renamed variable: the condition still finds it by Field ID and says the key changed.
        var renamed = fields; renamed[0].key = "age_years"
        let vals = values.map { x -> FieldValue in var y = x; if y.fieldKey == "age" { y.fieldKey = "age_years" }; return y }
        let q = CohortQuery(projectId: pid, name: "q", conditions: [CohortCondition(fieldId: 2001, fieldKey: "age", op: .greater, operands: ["70"])])
        let r = CohortEngine.run(q, fields: renamed, patients: patients, values: vals)
        XCTAssertEqual(r.patientIds, ["p3", "p4"])
        XCTAssertTrue(r.issues.contains(.keyChanged(conditionId: q.conditions[0].id, fieldId: 2001, oldKey: "age", newKey: "age_years")))
        // Unknown Field ID, wrong operand count, text where a number is needed → match nobody (in "any" too).
        for c in [CohortCondition(fieldId: 9999, fieldKey: "gone", op: .present),
                  CohortCondition(fieldId: 2001, fieldKey: "age", op: .between, operands: ["1"]),
                  CohortCondition(fieldId: 2001, fieldKey: "age", op: .greater, operands: ["old"]),
                  CohortCondition(fieldId: 2004, fieldKey: "asa", op: .greater, operands: ["2"])] {
            XCTAssertEqual(run([c], .any).count, 0, "\(c.op) \(c.operands)")
            XCTAssertFalse(CohortEngine.validate(CohortQuery(projectId: pid, name: "x", conditions: [c]), fields: fields).isEmpty)
        }
        XCTAssertTrue(CohortEngine.validate(CohortQuery(projectId: pid, name: "x", conditions: [CohortCondition(fieldId: 2004, fieldKey: "asa", op: .inCodes, operands: ["9"])]), fields: fields)
            .contains { if case .unknownCode = $0 { true } else { false } })
        XCTAssertEqual(CohortEngine.describe(CohortCondition(fieldId: 2004, fieldKey: "asa", op: .inCodes, operands: ["3", "4"]), fields: fields), "F2004 asa ∈ 3, 4")
    }

    func testCohortCSVAndQueryFile() throws {
        let r = run([CohortCondition(fieldId: 2020, fieldKey: "crp", op: .present)])
        let grid = CSV.parse(CohortEngine.cohortCSV(r, fields: fields, patients: patients, values: values), delimiter: ",")
        XCTAssertEqual(grid[0].prefix(3), ["study_code", "age", "asa"]); XCTAssertTrue(grid[0].contains("crp__i1"))
        XCTAssertEqual(grid[1][1], "F2001", "second row = Field IDs")
        XCTAssertEqual(grid.count, 2 + 3)
        XCTAssertEqual(grid[3][grid[0].firstIndex(of: "crp__i1")!], "150")
        let q = CohortQuery(projectId: pid, name: "ICU", conditions: [CohortCondition(fieldId: 2025, fieldKey: "icu", op: .equals, operands: ["1"])])
        let back = try CohortEngine.importJSON(try CohortEngine.exportJSON(q), projectId: "other")
        XCTAssertEqual(back.conditions, q.conditions); XCTAssertEqual(back.projectId, "other"); XCTAssertNotEqual(back.id, q.id)
        XCTAssertThrowsError(try CohortEngine.importJSON(Data("{}".utf8), projectId: "x"))
        XCTAssertEqual(CohortOperator.allowed(for: .categorical), [.present, .missing, .inCodes, .notInCodes])
    }

    // MARK: chronology

    func testChronologyRelativeDaysFiltersAndTrend() {
        func day(_ d: Int, _ h: Int = 8) -> Date { Date(timeIntervalSince1970: 1_893_456_000 + Double(d) * 86_400 + Double(h) * 3600) }   // 2030-01-01
        let enc = Encounter(id: "e1", patientId: "p1", admitAt: day(0), dischargeAt: day(8))
        let ward = Transfer(id: "t1", encounterId: "e1", patientId: "p1", department: "胸外科", inAt: day(0, 0))
        let op = ClinicalEvent(id: "op", patientId: "p1", kind: .procedure, rawText: "肺叶切除", name: "肺叶切除术", startAt: day(2, 9), isIndexEvent: true, reviewStatus: .accepted)
        let labs = [
            LabResult(id: "l1", patientId: "p1", itemId: 900060, rawName: "ALT", value: 30, unit: "U/L", flag: .normal, sampledAt: day(1)),
            LabResult(id: "l2", patientId: "p1", itemId: 900060, rawName: "ALT", value: 88, unit: "U/L", flag: .high, sampledAt: day(3)),
            LabResult(id: "l3", patientId: "p1", itemId: 900060, rawName: "ALT", value: 60, unit: "U/L", flag: .high, sampledAt: day(5)),
            LabResult(id: "l4", patientId: "p1", itemId: 900060, rawName: "ALT", value: 1, unit: "μkat/L", sampledAt: day(6)),
            LabResult(id: "l5", patientId: "p1", itemId: 900061, rawName: "AST", value: 20, unit: "U/L", sampledAt: day(3), reviewStatus: .rejected),
            LabResult(id: "l6", patientId: "p1", itemId: 900061, rawName: "AST", value: 21, unit: "U/L"),
        ]
        let t = PatientTimeline.build(patientId: "p1", encounters: [enc], transfers: [ward], labs: labs, events: [op], documents: [])
        let c = PatientChronology.build(t)
        XCTAssertEqual(PatientChronology.indexDate(t), day(2, 9))
        XCTAssertEqual(c.days.map(\.label), ["D\u{2212}1", "D0", "D+1", "D+3", "D+4"])
        XCTAssertEqual(c.days[1].facts.first?.factId, "op", "the index event leads its day")
        XCTAssertEqual(c.days[0].facts.first?.place, "#1 胸外科")
        XCTAssertEqual(c.undated.map(\.factId), ["l6"])
        XCTAssertEqual(c.totalFacts, 7)
        let abnormal = PatientChronology.build(t, filter: .abnormal)
        XCTAssertEqual(abnormal.days.flatMap(\.facts).map(\.factId), ["op", "l2", "l3"])
        XCTAssertEqual(PatientChronology.build(t, filter: .events).shownFacts, 1)
        XCTAssertEqual(PatientChronology.build(t, search: "谷丙", itemName: { $0 == 900060 ? "谷丙转氨酶" : nil }).shownFacts, 4)
        let trend = LabTrend.series(labs: labs, itemId: 900060, index: day(2, 9))
        XCTAssertEqual(trend.unit, "U/L"); XCTAssertEqual(trend.points.map(\.value), [30, 88, 60], "other unit left out, not mixed")
        XCTAssertEqual(trend.points.map(\.relativeDay), [-1, 1, 3])
        XCTAssertEqual(LabTrend.chartableItems(labs: labs, patientId: "p1").map(\.itemId), [900060], "AST: one usable result")
        // No index event → no relative labels.
        let t2 = PatientTimeline.build(patientId: "p1", encounters: [enc], transfers: [ward], labs: labs, events: [], documents: [])
        XCTAssertTrue(PatientChronology.build(t2).days.allSatisfy { $0.relativeDay == nil })
    }

    // MARK: multi-centre mappings

    func centre(_ code: String, fields: [FieldDefinition], values: [FieldValue]) throws -> CenterTable {
        try CenterExchange.export(project: Project(name: "x", centerCode: code), fields: fields, patients: patients, values: values).table
    }

    func testCentreMappingsSuggestionsAndSummary() throws {
        // Centre B names ASA "asa_grade", codes it I–IV, and records CRP in mg/dL (×10 → mg/L).
        var bf = fields
        bf[1] = FieldDefinition(projectId: pid, key: "asa_grade", fieldNumber: 3004, label: "ASA", type: .categorical,
                                codingTable: CodingTable(name: "asa", codes: ["I", "II", "III", "IV"].enumerated().map { Code(code: $1, label: "ASA \($0 + 1)") }))
        let bv: [FieldValue] = [v(1, "asa_grade", "III"), v(2, "asa_grade", "IV"), v(1, "crp", "1.2"), v(2, "crp", "15"), v(3, "crp", nil, missing: .notDone)]
        let b = try centre("B02", fields: bf, values: bv)
        let plain = CenterExchange.match(b, local: fields)
        XCTAssertTrue(plain.mismatches.contains { $0.kind == .extraInRemote && $0.remoteKey == "asa_grade" })
        let s = CenterExchange.suggestMapping(b, local: fields)
        XCTAssertEqual(s.fieldMap, ["asa_grade": "asa"], "same label + type")
        XCTAssertEqual(s.codeMap["asa"], ["I": "1", "II": "2", "III": "3", "IV": "4"], "codes matched by label")
        XCTAssertTrue(s.unitFactor.isEmpty, "units are never guessed")
        var m = s; m.unitFactor["crp"] = 10
        let mapped = CenterExchange.match(b, local: fields, mapping: m)
        XCTAssertFalse(mapped.mismatches.contains { $0.kind == .extraInRemote || $0.kind == .unknownCode || $0.kind == .codesDiffer })
        XCTAssertEqual(mapped.columnMap["asa_grade"], "asa")
        let local = try centre("A01", fields: fields, values: values)
        let grid = CenterExchange.mergedGrid(local: local, others: [(b, mapped)], mappings: ["B02": m])
        let h = grid[0]
        let rowsB = grid.filter { $0.first == "B02" }
        XCTAssertEqual(rowsB.count, 6)
        let b1 = try XCTUnwrap(rowsB.first { $0[1] == "B02-A-0001" }), b3 = try XCTUnwrap(rowsB.first { $0[1] == "B02-A-0003" })
        XCTAssertEqual(b1[h.firstIndex(of: "asa")!], "3"); XCTAssertEqual(b1[h.firstIndex(of: "crp")!], "12")
        XCTAssertEqual(b3[h.firstIndex(of: "crp")!], "-91", "missing codes are never rescaled")
        XCTAssertEqual(m.apply("2.55", localColumn: "crp__i1"), "25.5")
        let sum = CenterExchange.summary(merged: grid)
        XCTAssertEqual(sum.centres.map(\.code), ["A01", "B02"])
        let ageCol = try XCTUnwrap(sum.columns.firstIndex(of: "age"))
        XCTAssertEqual(sum.centres[0].completeness[ageCol], 4.0 / 6, accuracy: 0.001)
        XCTAssertEqual(sum.centres[1].completeness[ageCol], 0)
        XCTAssertTrue(sum.flags.contains { $0.centre == "B02" && $0.column == "age" })
        XCTAssertTrue(sum.csv.hasPrefix("centre,rows,"))
    }
}
