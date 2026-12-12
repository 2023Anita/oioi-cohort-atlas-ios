import XCTest
@testable import CohortCore

/// Date-only facts (rule `stay.dateOnly` v1): a fact recorded as a date (stored at 00:00, precision `.day`) belongs to an
/// admission when its calendar day falls on any day of the admission (admit day … discharge day inclusive); on a day
/// shared by two admissions / stays the one that begins latest (the one starting that day) wins. Facts with a clock
/// time keep the strict timestamp comparison.
final class DateOnlyStayTests: XCTestCase {
    func at(_ s: String) -> Date { DayMath.parse(s)! }
    func day(_ s: String) -> Date { DayMath.utc.startOfDay(for: DayMath.parse(s + " 12:00")!) }

    /// A: admitted 2025-03-01 00:40, 呼吸科 → ICU at 03-03 14:00, discharged 03-10 09:00.
    /// B: readmitted 03-10 15:00 (same day), 呼吸科, discharged 03-14 11:00.
    struct World {
        var p: Patient
        var a: Encounter, b: Encounter
        var resp: Transfer, icu: Transfer, bStay: Transfer
        var resolver: StayResolver { StayResolver(encounters: [a, b], transfers: [resp, icu, bStay]) }
    }

    func world() -> World {
        let p = Patient(projectId: "x", studyCode: "P")
        let a = Encounter(patientId: p.id, admitAt: at("2025-03-01 00:40"), dischargeAt: at("2025-03-10 09:00"), department: "呼吸科")
        let b = Encounter(patientId: p.id, admitAt: at("2025-03-10 15:00"), dischargeAt: at("2025-03-14 11:00"), department: "呼吸科")
        return World(p: p, a: a, b: b,
                     resp: Transfer(encounterId: a.id, patientId: p.id, department: "呼吸科", inAt: at("2025-03-01 00:40")),
                     icu: Transfer(encounterId: a.id, patientId: p.id, department: "重症医学科 ICU", inAt: at("2025-03-03 14:00")),
                     bStay: Transfer(encounterId: b.id, patientId: p.id, department: "呼吸科", inAt: at("2025-03-10 15:00")))
    }

    func obs(_ pid: String, _ item: Int, _ t: Date, _ precision: TimePrecision) -> ClinicalObservation {
        ClinicalObservation(patientId: pid, itemId: item, observedAt: t, timePrecision: precision, value: 60, unit: "kg",
                            method: .manual, reviewStatus: .accepted)
    }

    func testDateOnlyFactOnAdmitDayBelongsToTheAdmission() {
        let w = world(), r = w.resolver
        // The weight is dated 03-01 (00:00) but the admission starts at 00:40.
        let res = r.resolve(patientId: w.p.id, at: day("2025-03-01"), precision: .day)
        XCTAssertEqual(res.encounterId, w.a.id)
        XCTAssertEqual(res.transferId, w.resp.id)
        // A real clock time of 00:00 keeps the strict rule: before admission.
        XCTAssertNil(r.resolve(patientId: w.p.id, at: day("2025-03-01"), precision: .minute).encounterId)
        XCTAssertNil(r.resolve(patientId: w.p.id, at: day("2025-03-01")).encounterId)
        XCTAssertNil(r.resolve(patientId: w.p.id, at: day("2025-03-01"), precision: nil).encounterId)
        // Days outside every admission stay unassigned.
        XCTAssertNil(r.resolve(patientId: w.p.id, at: day("2025-02-28"), precision: .day).encounterId)
        XCTAssertNil(r.resolve(patientId: w.p.id, at: day("2025-03-15"), precision: .day).encounterId)
        // Discharge day is included.
        XCTAssertEqual(r.resolve(patientId: w.p.id, at: day("2025-03-14"), precision: .day).encounterId, w.b.id)
    }

    func testSharedDayTieBreakPrefersTheAdmissionOrStayThatBeginsThatDay() {
        let w = world(), r = w.resolver
        // Discharge day of A = admit day of B → B (begins that day).
        let readmit = r.resolve(patientId: w.p.id, at: day("2025-03-10"), precision: .day)
        XCTAssertEqual(readmit.encounterId, w.b.id)
        XCTAssertEqual(readmit.transferId, w.bStay.id)
        // Timed facts on that day still go by the clock.
        XCTAssertEqual(r.resolve(patientId: w.p.id, at: at("2025-03-10 08:00"), precision: .minute).encounterId, w.a.id)
        XCTAssertNil(r.resolve(patientId: w.p.id, at: at("2025-03-10 12:00"), precision: .minute).encounterId, "between the two admissions")
        // Ward transfer day: 呼吸科 → ICU at 14:00 → the ICU stay (begins that day); the day before stays on the ward.
        XCTAssertEqual(r.resolve(patientId: w.p.id, at: day("2025-03-03"), precision: .day).transferId, w.icu.id)
        XCTAssertEqual(r.resolve(patientId: w.p.id, at: day("2025-03-02"), precision: .day).transferId, w.resp.id)
        // Deterministic: the same answer whatever the input order.
        let flipped = StayResolver(encounters: [w.b, w.a], transfers: [w.bStay, w.icu, w.resp])
        XCTAssertEqual(flipped.resolve(patientId: w.p.id, at: day("2025-03-10"), precision: .day), readmit)
    }

    func testAssignmentAndQCUseThePrecisionOfEachFactKind() {
        let w = world()
        let weight = obs(w.p.id, 920002, day("2025-03-01"), .day)
        let height = obs(w.p.id, 920001, day("2025-03-10"), .day)
        let timed = obs(w.p.id, 930001, day("2025-03-01"), .minute)            // 00:00 with a real clock time
        let lab = LabResult(patientId: w.p.id, specimen: .serum, itemId: 900042, rawName: "CRP", value: 10, unit: "mg/L",
                            reportedAt: day("2025-03-01"), method: .rule, reviewStatus: .accepted, reportedPrecision: .day)
        let ev = ClinicalEvent(patientId: w.p.id, kind: .procedure, rawText: "胸穿", startAt: day("2025-03-03"), method: .rule,
                               startPrecision: .day)
        let doc = Document(projectId: "x", patientId: w.p.id, fileName: "a.pdf", storedPath: "", sha256: "h",
                           documentDate: day("2025-03-01"), documentDatePrecision: .day)
        let r = StayAssignment.assign(labs: [lab], events: [ev], documents: [doc], observations: [weight, height, timed], resolver: w.resolver)
        XCTAssertEqual(r.observations[0].encounterId, w.a.id); XCTAssertEqual(r.observations[0].transferId, w.resp.id)
        XCTAssertEqual(r.observations[1].encounterId, w.b.id); XCTAssertEqual(r.observations[1].transferId, w.bStay.id)
        XCTAssertNil(r.observations[2].encounterId)
        XCTAssertEqual(r.labs[0].transferId, w.resp.id)
        XCTAssertEqual(r.events[0].transferId, w.icu.id)
        XCTAssertEqual(r.documents[0].encounterId, w.a.id)
        XCTAssertEqual(r.assignments.filter { $0.status == .unassigned }.map(\.factId), [timed.id])

        let issues = QCEngine.run(fields: [], values: [], labs: [lab], config: QCConfig(), events: [ev], documents: [doc],
                                  encounters: [w.a, w.b], transfers: [w.resp, w.icu, w.bStay], observations: [weight, height, timed])
        XCTAssertEqual(issues.filter { $0.kind == .outsideStay }.map(\.factId), [timed.id], "date-only facts are no longer flagged")
        XCTAssertTrue(issues.filter { $0.kind == .stayConflict }.isEmpty)

        let tl = PatientTimeline.build(patientId: w.p.id, encounters: [w.a, w.b], transfers: [w.resp, w.icu, w.bStay], labs: [lab],
                                       events: [ev], documents: [doc], observations: [weight, height, timed])
        XCTAssertEqual(tl.encounters.map { $0.stays.map(\.facts.count) }, [[3, 1], [1]])
        XCTAssertEqual(tl.unassigned.map(\.factId), [timed.id])
    }

    func testDemoAdmissionHeightAndWeightAreNotFlagged() {
        let demo = DemoData.make()
        let hw = Set(demo.observations.filter { $0.itemId == 920001 || $0.itemId == 920002 }.map(\.id))
        XCTAssertFalse(hw.isEmpty)
        XCTAssertTrue(demo.observations.filter { hw.contains($0.id) }.allSatisfy { $0.encounterId != nil && $0.transferId != nil })
        let issues = QCEngine.run(fields: [], values: [], labs: demo.labs, config: QCConfig(), events: demo.events,
                                  encounters: demo.encounters, transfers: demo.transfers, observations: demo.observations,
                                  patients: demo.patients)
        XCTAssertTrue(issues.filter { $0.kind == .outsideStay && hw.contains($0.factId ?? "") }.isEmpty)
    }
}
