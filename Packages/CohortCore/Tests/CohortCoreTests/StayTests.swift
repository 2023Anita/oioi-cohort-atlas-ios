import XCTest
@testable import CohortCore

/// Ward stays (MIMIC-IV transfers): resolution by time, assignment, timeline, scoped derivation, stay variables,
/// QC flags and admission- / stay-level export rows.
final class StayTests: XCTestCase {
    let d0 = DayMath.parse("2025-01-10 08:00")!
    func t(_ days: Double, _ hours: Double = 0) -> Date { d0.addingTimeInterval(days * 86_400 + hours * 3600) }

    /// Patient P: admission A1 day 0–10 with 呼吸科 [0, 3) → ICU [3, 5) (outAt open → next) → 呼吸科 [5, discharge];
    /// a later admission A2 (day 40–45) without stays. Patient Q: one admission, one 呼吸科 stay, no ICU.
    /// Patient R: no admissions at all.
    struct World {
        var p: Patient, q: Patient, r: Patient
        var a1: Encounter, a2: Encounter, qa: Encounter
        var resp1: Transfer, icu: Transfer, resp2: Transfer, qStay: Transfer
        var encounters: [Encounter] { [a1, a2, qa] }
        var transfers: [Transfer] { [resp1, icu, resp2, qStay] }
    }

    func world() -> World {
        let p = Patient(projectId: "x", studyCode: "P"), q = Patient(projectId: "x", studyCode: "Q"), r = Patient(projectId: "x", studyCode: "R")
        let a1 = Encounter(patientId: p.id, admitAt: t(0), dischargeAt: t(10), department: "呼吸科")
        let a2 = Encounter(patientId: p.id, admitAt: t(40), dischargeAt: t(45), department: "呼吸科")
        let qa = Encounter(patientId: q.id, admitAt: t(0), dischargeAt: t(6), department: "呼吸科")
        return World(p: p, q: q, r: r, a1: a1, a2: a2, qa: qa,
                     resp1: Transfer(encounterId: a1.id, patientId: p.id, department: "呼吸科", inAt: t(0), outAt: t(3)),
                     icu: Transfer(encounterId: a1.id, patientId: p.id, department: "重症医学科 ICU", inAt: t(3)),
                     resp2: Transfer(encounterId: a1.id, patientId: p.id, department: "呼吸科", inAt: t(5)),
                     qStay: Transfer(encounterId: qa.id, patientId: q.id, department: "呼吸内科", inAt: t(0)))
    }

    func lab(_ pid: String, _ item: Int, _ v: Double, _ at: Date?, method: ExtractionMethod = .rule, encounterId: String? = nil) -> LabResult {
        LabResult(patientId: pid, encounterId: encounterId, specimen: .serum, itemId: item, rawName: "x", value: v, unit: "mg/L",
                  sampledAt: at, method: method, reviewStatus: .accepted)
    }

    func testCareUnitInference() {
        XCTAssertEqual(CareUnitType.infer("重症医学科 ICU"), .icu)
        XCTAssertEqual(CareUnitType.infer("RICU"), .icu)
        XCTAssertEqual(CareUnitType.infer("综合重症监护室"), .icu)
        XCTAssertEqual(CareUnitType.infer("呼吸与危重症医学科"), .ward)
        XCTAssertEqual(CareUnitType.infer("呼吸科"), .ward)
        XCTAssertEqual(CareUnitType.infer("急诊科"), .ed)
        XCTAssertEqual(CareUnitType.infer("手术室"), .or)
        XCTAssertEqual(CareUnitType.infer("內科加護病房"), .icu)
        XCTAssertEqual(CareUnitType.infer("綜合監護室"), .icu)
        XCTAssertEqual(CareUnitType.infer("急診科"), .ed)
        XCTAssertEqual(CareUnitType.infer(""), .other)
        XCTAssertEqual(DerivationEngine.departmentKey("呼吸内科一病区"), "呼吸科")
        XCTAssertEqual(DerivationEngine.departmentKey("呼吸內科"), "呼吸科")
    }

    func testResolverBoundariesAndAssignment() {
        let w = world()
        let res = StayResolver(encounters: w.encounters, transfers: w.transfers)
        XCTAssertEqual(res.encounters(patientId: w.p.id).map(\.sequence), [1, 2])
        XCTAssertEqual(res.stay(id: w.icu.id)?.span.end, t(5), "open outAt ends at the next transfer")
        XCTAssertEqual(res.stay(id: w.resp2.id)?.span.end, t(10), "last stay ends at discharge")
        XCTAssertEqual(res.resolve(patientId: w.p.id, at: t(3)).transferId, w.icu.id, "in-time belongs to the new stay")
        XCTAssertEqual(res.resolve(patientId: w.p.id, at: t(10)).transferId, w.resp2.id, "discharge minute closes the last stay")
        XCTAssertNil(res.resolve(patientId: w.p.id, at: t(20)).encounterId)

        let labs = [
            lab(w.p.id, 900042, 1, t(1)),                                         // 呼吸科 #1
            lab(w.p.id, 900042, 2, t(4)),                                         // ICU
            lab(w.p.id, 900042, 3, t(20), encounterId: w.a1.id),                  // between admissions → unassigned, link cleared
            lab(w.p.id, 900042, 4, t(41)),                                        // A2, no stays → admission only
            lab(w.p.id, 900042, 5, nil),                                          // undated
            lab(w.p.id, 900042, 6, t(42), method: .manual, encounterId: w.a1.id), // hand-entered, other admission → conflict
            lab(w.r.id, 900042, 7, t(1)),                                         // patient without admissions
        ]
        let doc = Document(projectId: "x", patientId: w.p.id, fileName: "icu.pdf", storedPath: "", sha256: "h", documentDate: t(4, 2))
        let ev = ClinicalEvent(patientId: w.p.id, kind: .procedure, rawText: "胸穿", startAt: t(5), method: .rule)
        let r = StayAssignment.assign(labs: labs, events: [ev], documents: [doc], resolver: res)
        func status(_ i: Int) -> StayAssignmentStatus? { r.assignments.first { $0.factId == labs[i].id }?.status }
        XCTAssertEqual(r.labs[0].transferId, w.resp1.id); XCTAssertEqual(r.labs[0].encounterId, w.a1.id)
        XCTAssertEqual(r.labs[1].transferId, w.icu.id)
        XCTAssertEqual(status(2), .unassigned); XCTAssertNil(r.labs[2].encounterId); XCTAssertNil(r.labs[2].transferId)
        XCTAssertEqual(status(3), .encounterOnly); XCTAssertEqual(r.labs[3].encounterId, w.a2.id)
        XCTAssertEqual(status(4), .undated)
        XCTAssertEqual(status(5), .conflict); XCTAssertEqual(r.labs[5].encounterId, w.a1.id, "hand-entered link kept")
        XCTAssertEqual(status(6), .unresolvable)
        XCTAssertEqual(r.documents[0].transferId, w.icu.id)
        XCTAssertEqual(r.events[0].transferId, w.resp2.id)
        // Running again changes nothing.
        let again = StayAssignment.assign(labs: r.labs, events: r.events, documents: r.documents, resolver: res)
        XCTAssertEqual(again.changedCount, 0)
    }

    func testPatientTimelineGroupsEncountersStaysFacts() {
        let w = world()
        let labs = [lab(w.p.id, 900042, 1, t(1)), lab(w.p.id, 900042, 2, t(4)), lab(w.p.id, 900042, 3, t(4, 6)),
                    lab(w.p.id, 900042, 4, t(41)), lab(w.p.id, 900042, 5, t(30)), lab(w.q.id, 900042, 9, t(1))]
        let tl = PatientTimeline.build(patientId: w.p.id, encounters: w.encounters, transfers: w.transfers, labs: labs, events: [], documents: [])
        XCTAssertEqual(tl.encounters.count, 2)
        XCTAssertEqual(tl.encounters[0].stays.map(\.transfer.department), ["呼吸科", "重症医学科 ICU", "呼吸科"])
        XCTAssertEqual(tl.encounters[0].stays[1].facts.map(\.detail), ["2 mg/L", "3 mg/L"])
        XCTAssertEqual(tl.encounters[0].icu.stayCount, 1)
        XCTAssertEqual(try XCTUnwrap(tl.encounters[0].icu.totalDays), 2, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(tl.encounters[0].lengthOfStayDays), 10, accuracy: 1e-9)
        XCTAssertEqual(tl.encounters[1].outsideStays.count, 1)
        XCTAssertEqual(tl.unassigned.count, 1)
        XCTAssertEqual(tl.icu.stayCount, 1)
    }

    func ctx(_ w: World, labs: [LabResult]) -> DerivationContext {
        DerivationContext(patients: [w.p, w.q, w.r], labs: labs, events: [], encounters: w.encounters, values: [], transfers: w.transfers)
    }

    func testStayScopedLabDerivation() {
        let w = world()
        let labs = [
            lab(w.p.id, 900042, 50, t(2, 20)),   // 呼吸科, 4 h before ICU
            lab(w.p.id, 900042, 120, t(3, 2)),   // ICU +2 h
            lab(w.p.id, 900042, 180, t(3, 23)),  // ICU +23 h
            lab(w.p.id, 900042, 300, t(4, 1)),   // ICU +25 h (outside first 24 h, still in ICU)
            lab(w.p.id, 900042, 20, t(6)),       // back on 呼吸科
            lab(w.q.id, 900042, 70, t(1)),
        ]
        let c = ctx(w, labs: labs)
        func one(_ r: DerivationRule) -> [String: String] {
            Dictionary(uniqueKeysWithValues: DerivationEngine.run(r, c).map { ($0.value.patientId, $0.value.value ?? $0.value.missing!.rawValue) })
        }
        var r = DerivationRule(projectId: "x", targetFieldKey: "crp", labItemIds: [900042], anchor: .none, windowBeforeDays: nil,
                               windowAfterDays: nil, selection: .max, scope: .firstHoursOfICU(24))
        XCTAssertEqual(one(r), [w.p.id: "180"])
        r.scope = .icuStay
        XCTAssertEqual(one(r), [w.p.id: "300"])
        r.scope = .department("呼吸科"); r.selection = .last
        XCTAssertEqual(one(r), [w.p.id: "20", w.q.id: "70"], "呼吸科 matches 呼吸内科 by containment")
        r.scope = nil; r.anchor = .icuAdmission; r.windowBeforeDays = 0; r.windowAfterDays = 0; r.selection = .nearest
        XCTAssertEqual(one(r), [w.p.id: "50"], "same calendar day as ICU in-time; the pre-anchor sample wins the tie")
        r.preferBeforeAnchor = false
        XCTAssertEqual(one(r), [w.p.id: "120"], "anchor = ICU in-time, closest in time")
        XCTAssertEqual(DerivationEngine.anchorDate(for: w.p, .icuAdmission, c), t(3))
        XCTAssertNil(DerivationEngine.anchorDate(for: w.q, .icuAdmission, c))
        // Row-level evaluation inside one stay.
        let icuSpan = c.stays.stay(id: w.icu.id)!.span
        r = DerivationRule(projectId: "x", targetFieldKey: "crp", labItemIds: [900042], selection: .nearest)
        XCTAssertEqual(DerivationEngine.run(r, c, patientId: w.p.id, within: icuSpan)?.value.value, "120", "nearest → first in the interval")
        XCTAssertTrue(r.summaryZh.contains("索引事件"))
        XCTAssertTrue(DerivationRule(projectId: "x", targetFieldKey: "k", labItemIds: [], anchor: .none, scope: .firstHoursOfICU(24)).summaryZh.contains("24 小时"))
    }

    func testStayMeasures() {
        var w = world()
        w.resp2.outAt = t(9)
        let c = ctx(w, labs: [])
        func m(_ measure: StayMeasure, anchor: TimeAnchor = .none) -> [String: String] {
            let r = DerivationRule(projectId: "x", targetFieldKey: "k", labItemIds: [], anchor: anchor, windowBeforeDays: 1, windowAfterDays: 1,
                                   stayMeasure: measure)
            return Dictionary(uniqueKeysWithValues: DerivationEngine.run(r, c).map { ($0.value.patientId, $0.value.value ?? $0.value.missing!.rawValue) })
        }
        XCTAssertEqual(m(.icuAdmitted), [w.p.id: "1", w.q.id: "0"], "no stays recorded (R) → no value")
        XCTAssertEqual(m(.icuStayCount), [w.p.id: "1", w.q.id: "0"])
        XCTAssertEqual(m(.icuLengthOfStayDays), [w.p.id: "2", w.q.id: "NA"])
        // With an anchor the stay window is by calendar day: P's ICU stay starts on day 3, outside ±1 day of admission.
        let r = DerivationRule(projectId: "x", targetFieldKey: "k", labItemIds: [], anchor: .admission, windowBeforeDays: 1, windowAfterDays: 1,
                               stayMeasure: .icuAdmitted)
        XCTAssertEqual(DerivationEngine.run(r, c).first { $0.value.patientId == w.p.id }?.value.value, "0")
        // Open ICU stay → length unknown → no value.
        var open = world()
        open.resp2 = Transfer(encounterId: open.a2.id, patientId: open.p.id, department: "呼吸科", inAt: t(40))
        open.a1.dischargeAt = nil
        open.resp1.outAt = t(3)
        let c2 = DerivationContext(patients: [open.p], labs: [], events: [], encounters: [open.a1], values: [], transfers: [open.resp1, open.icu])
        let los = DerivationRule(projectId: "x", targetFieldKey: "k", labItemIds: [], anchor: .none, stayMeasure: .icuLengthOfStayDays)
        XCTAssertTrue(DerivationEngine.run(los, c2).isEmpty)
    }

    func testQCFlagsFactsOutsideStaysConflictsAndStayTiming() {
        let w = world()
        let labs = [lab(w.p.id, 900042, 1, t(1)), lab(w.p.id, 900042, 2, t(20)), lab(w.p.id, 900042, 3, t(42), method: .manual, encounterId: w.a1.id)]
        let bad = Transfer(encounterId: w.a1.id, patientId: w.p.id, department: "手术室", inAt: t(4), outAt: t(3))
        let overlap = Transfer(encounterId: w.qa.id, patientId: w.q.id, department: "ICU", inAt: t(1), outAt: t(2))
        var qFirst = w.qStay; qFirst.outAt = t(1, 12)
        let issues = QCEngine.run(fields: [], values: [], labs: labs, config: QCConfig(), events: [], documents: [],
                                  encounters: w.encounters, transfers: [w.resp1, w.icu, w.resp2, qFirst, overlap, bad])
        let kinds = issues.map(\.kind)
        XCTAssertEqual(issues.filter { $0.kind == .outsideStay }.map(\.factId), [labs[1].id], "between admissions")
        XCTAssertEqual(issues.filter { $0.kind == .stayConflict }.map(\.factId), [labs[2].id])
        XCTAssertTrue(issues.contains { $0.kind == .stayTiming && $0.detail.contains("out_before_in") })
        XCTAssertTrue(issues.contains { $0.kind == .stayTiming && $0.detail.contains("overlap") })
        XCTAssertFalse(kinds.isEmpty)
        // No transfers anywhere → no stay issues.
        XCTAssertTrue(QCEngine.run(fields: [], values: [], labs: labs, config: QCConfig(), encounters: w.encounters).isEmpty)
    }

    func testDemoHasRespiratoryToICUTransfersAndReadmissions() {
        let demo = DemoData.make()
        let res = StayResolver(encounters: demo.encounters, transfers: demo.transfers)
        let icuPatients = demo.patients.filter { !res.icuStays(patientId: $0.id).isEmpty }
        XCTAssertEqual(icuPatients.count, 7, "patients 1, 5, 9, 13, 17, 21 + patient 12's earlier admission")
        XCTAssertEqual(demo.encounters.count, 24 + 4)
        let p1 = demo.patients[0]
        XCTAssertEqual(res.encounters(patientId: p1.id)[0].stays.map(\.transfer.careUnitType), [.ed, .ward, .icu, .ward])
        // Every demo patient has stays; the derived ICU variables are filled for everyone.
        let admitted = demo.values.filter { $0.fieldKey == "icu_admitted" }
        XCTAssertEqual(admitted.count, 24)
        XCTAssertEqual(admitted.filter { $0.value == "1" }.count, 7)
        XCTAssertEqual(demo.values.filter { $0.fieldKey == "crp_icu_24h_max" }.count, 7)
        XCTAssertEqual(demo.values.filter { $0.fieldKey == "icu_los_days" && $0.missing == .notApplicable }.count, 17)
        // Wang-score values are unchanged by the stays (separate RNG): every patient still has pf_ada.
        XCTAssertEqual(demo.values.filter { $0.fieldKey == "pf_ada" }.count, 24)
        // Facts were placed: ICU CRP samples point at ICU stays.
        let icuIds = Set(demo.transfers.filter(\.isICU).map(\.id))
        XCTAssertGreaterThanOrEqual(demo.labs.filter { $0.itemId == 900042 && $0.transferId.map(icuIds.contains) == true }.count, 19)
    }

    func testEncounterAndStayLevelExport() throws {
        let demo = DemoData.make(patientCount: 12)
        let ctx = DerivationContext(patients: demo.patients, labs: demo.labs, events: demo.events, encounters: demo.encounters,
                                    values: demo.values, transfers: demo.transfers)
        let keys = ["sex", "icu_admitted", "icu_los_days", "crp_icu_24h_max", "wbc_resp_first"]
        func export(_ shape: ExportShape) throws -> [[String]] {
            let recipe = ExportRecipe(projectId: demo.project.id, name: "stays", fields: keys.map { RecipeField(fieldKey: $0) }, shape: shape)
            let input = ExportInput(project: demo.project, fields: demo.fields, patients: demo.patients, values: demo.values, version: nil,
                                    generatedAt: Date(timeIntervalSince1970: 0), context: ctx, rules: demo.rules)
            let files = Exporter.bundle(recipe, input)
            let readme = String(decoding: try XCTUnwrap(files.first { $0.name == "README.md" }).data, as: UTF8.self)
            XCTAssertTrue(readme.contains("encounter_id"), "README explains row levels")
            let csv = String(decoding: try XCTUnwrap(files.first { $0.name.hasSuffix(".csv") && $0.name.contains("draft") }).data, as: UTF8.self)
            return CSV.parse(csv)
        }
        let enc = try export(.widePerEncounter)
        XCTAssertEqual(enc[0], StayExport.encounterColumns + keys)
        XCTAssertEqual(enc.count - 1, demo.encounters.count)
        let p12 = enc.filter { $0[0] == demo.patients[11].studyCode }
        XCTAssertEqual(p12.map { $0[1] }, ["1", "2"], "earlier admission first")
        XCTAssertEqual(p12[0][9], "1", "patient 12's earlier admission had an ICU stay")
        XCTAssertEqual(p12[1][9], "0")
        let col = { (k: String) in enc[0].firstIndex(of: k)! }
        XCTAssertEqual(p12[0][col("icu_admitted")], "1")
        XCTAssertEqual(p12[1][col("icu_admitted")], "0")
        XCTAssertEqual(p12[0][col("sex")], p12[1][col("sex")], "patient-level field repeats")

        let stay = try export(.widePerStay)
        XCTAssertEqual(stay[0], StayExport.stayColumns + keys)
        XCTAssertEqual(stay.count - 1, demo.transfers.count)
        let sc = { (k: String) in stay[0].firstIndex(of: k)! }
        let icuRows = stay.dropFirst().filter { $0[sc("is_icu")] == "1" }
        XCTAssertEqual(icuRows.count, demo.transfers.filter(\.isICU).count)
        XCTAssertTrue(icuRows.allSatisfy { !$0[sc("crp_icu_24h_max")].isEmpty && $0[sc("icu_admitted")] == "1" })
        let wardRows = stay.dropFirst().filter { $0[sc("care_unit")] == "ward" }
        XCTAssertTrue(wardRows.allSatisfy { $0[sc("icu_admitted")] == "0" && $0[sc("crp_icu_24h_max")].isEmpty })
    }
}
