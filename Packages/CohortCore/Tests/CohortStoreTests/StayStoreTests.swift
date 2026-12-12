import XCTest
import GRDB
@testable import CohortStore
@testable import CohortCore

final class StayStoreTests: XCTestCase {
    let d0 = DayMath.parse("2025-01-10 08:00")!
    func t(_ days: Double, _ hours: Double = 0) -> Date { d0.addingTimeInterval(days * 86_400 + hours * 3600) }

    func testMigrationFromV1KeepsDataAndAddsStayColumns() throws {
        let queue = try DatabaseQueue(configuration: AppDatabase.configuration())
        try AppDatabase.migrator.migrate(queue, upTo: "v1")
        let project = Project(name: "old")
        let patient = Patient(projectId: project.id, studyCode: "P1")
        try queue.write { db in
            try db.execute(sql: "INSERT INTO project (id, name, createdAt, isDemo) VALUES (?, 'old', ?, 0)", arguments: [project.id, Date()])
            try db.execute(sql: "INSERT INTO patient (id, projectId, studyCode, sex, dateShiftDays, sourceRecordId, createdAt) VALUES (?, ?, 'P1', 'unknown', 0, '', ?)",
                           arguments: [patient.id, project.id, Date()])
            try db.execute(sql: """
                INSERT INTO labResult (id, patientId, specimen, rawName, comparator, valueText, unit, refText, sampledAt, method,
                                       modelVersion, confidence, reviewStatus) VALUES ('l1', ?, 'serum', 'CRP', '=', '', 'mg/L', '', ?, 'rule', '', 1, 'accepted')
                """, arguments: [patient.id, t(1)])
        }
        let repo = CohortRepository(try AppDatabase(queue))   // runs v2_transfers
        let lab = try XCTUnwrap(try queue.read { try LabResult.fetchOne($0, key: "l1") })
        XCTAssertNil(lab.transferId)
        let cols = try queue.read { db in try db.columns(in: "document").map(\.name) }
        XCTAssertTrue(cols.contains("documentDate") && cols.contains("transferId"))
        // The old fact is placed as soon as an admission with a stay exists.
        let e = Encounter(patientId: patient.id, admitAt: t(0), dischargeAt: t(5))
        try repo.saveEncounter(e, actor: "t")
        let s = Transfer(encounterId: e.id, patientId: patient.id, department: "呼吸科", inAt: t(0))
        try repo.saveTransfer(s, actor: "t")
        XCTAssertEqual(try repo.facts(transferId: s.id).labs.map(\.id), ["l1"])
    }

    func testTransfersPlaceFactsAndAreQueryable() throws {
        let repo = CohortRepository(try AppDatabase.inMemory())
        let project = try repo.createProject(Project(name: "ICU"), actor: "t")
        let p = Patient(projectId: project.id, studyCode: "P1"), other = Patient(projectId: project.id, studyCode: "P2")
        try repo.addPatient(p, actor: "t"); try repo.addPatient(other, actor: "t")
        let a1 = Encounter(patientId: p.id, admitAt: t(0), dischargeAt: t(10), department: "呼吸科")
        let a2 = Encounter(patientId: p.id, admitAt: t(30), dischargeAt: t(35), department: "呼吸科")
        try repo.saveEncounter(a1, actor: "t"); try repo.saveEncounter(a2, actor: "t")
        let crpICU = LabResult(patientId: p.id, specimen: .serum, itemId: 900042, rawName: "CRP", value: 150, unit: "mg/L", sampledAt: t(4), method: .rule)
        let crpWard = LabResult(patientId: p.id, specimen: .serum, itemId: 900042, rawName: "CRP", value: 30, unit: "mg/L", sampledAt: t(1), method: .rule)
        let crpA2 = LabResult(patientId: p.id, specimen: .serum, itemId: 900042, rawName: "CRP", value: 12, unit: "mg/L", sampledAt: t(31), method: .rule)
        let doc = Document(projectId: project.id, patientId: p.id, fileName: "x.pdf", storedPath: "x.pdf", sha256: "abc")
        try repo.addDocument(doc, actor: "t")
        try repo.saveExtraction(ExtractionOutput(labs: [crpICU, crpWard, crpA2], engine: "test"),
                                document: doc, actor: "t")
        // Admission only: the facts know their admission but no stay yet.
        var tl = try repo.patientTimeline(patientId: p.id)
        XCTAssertEqual(tl.encounters.map { $0.outsideStays.count }, [3, 1], "2 labs + the report (dated by its first sample)")

        let ward = Transfer(encounterId: a1.id, patientId: p.id, department: "呼吸科", inAt: t(0), outAt: t(3))
        let icu = Transfer(encounterId: a1.id, patientId: p.id, department: "重症医学科", inAt: t(3), outAt: t(6))
        let back = Transfer(encounterId: a1.id, patientId: p.id, department: "呼吸科", inAt: t(6))
        for s in [ward, icu, back] { try repo.saveTransfer(s, actor: "dr.y") }
        XCTAssertEqual(icu.careUnitType, .icu)
        XCTAssertEqual(try repo.facts(transferId: icu.id).labs.map(\.value), [150])
        XCTAssertEqual(try repo.facts(transferId: ward.id).labs.map(\.value), [30])
        XCTAssertEqual(try repo.facts(transferId: ward.id).documents.map(\.id), [doc.id], "report dated by its earliest sample")
        tl = try repo.patientTimeline(patientId: p.id)
        XCTAssertEqual(tl.encounters[0].stays.map(\.facts.count), [2, 1, 0])
        XCTAssertEqual(tl.encounters[1].outsideStays.count, 1, "second admission has no stays: admission only")
        XCTAssertTrue(try repo.audit(projectId: project.id).contains { $0.entity == "transfer" && $0.actor == "dr.y" })

        // Validation.
        XCTAssertThrowsError(try repo.saveTransfer(Transfer(encounterId: a1.id, patientId: other.id, department: "ICU", inAt: t(1)), actor: "t")) {
            XCTAssertEqual($0 as? RepositoryError, .transferEncounterMismatch)
        }
        XCTAssertThrowsError(try repo.saveTransfer(Transfer(encounterId: a1.id, patientId: p.id, department: "ICU", inAt: t(2), outAt: t(1)), actor: "t")) {
            XCTAssertEqual($0 as? RepositoryError, .invalidStayTimes)
        }
        XCTAssertThrowsError(try repo.saveTransfer(Transfer(encounterId: "nope", patientId: p.id, department: "ICU", inAt: t(2)), actor: "t")) {
            XCTAssertEqual($0 as? RepositoryError, .encounterNotFound)
        }

        // Deleting the ICU stay: its sample falls back to the admission (gap between ward and back).
        try repo.deleteTransfer(id: icu.id, actor: "t")
        let lab = try XCTUnwrap(try repo.snapshot(projectId: project.id).labs.first { $0.id == crpICU.id })
        XCTAssertNil(lab.transferId)
        XCTAssertEqual(lab.encounterId, a1.id)
        let summary = try repo.assignFactsToStays(projectId: project.id, actor: "t")
        XCTAssertEqual(summary.changed, 0)
        XCTAssertEqual(summary.inStay, 2, "ward lab + report")
        XCTAssertEqual(summary.encounterOnly, 2)
    }

    func testStayRulesRoundTripAndDeriveFromStore() throws {
        let repo = CohortRepository(try AppDatabase.inMemory())
        let p = try repo.installDemo(actor: "t")
        var s = try repo.snapshot(projectId: p.id)
        XCTAssertEqual(s.transfers.count, DemoData.make().transfers.count)
        XCTAssertEqual(try repo.assignFactsToStays(projectId: p.id, actor: "t").changed, 0, "demo facts are stored placed")
        let rule = try XCTUnwrap(s.rules.first { $0.targetFieldKey == "wbc_resp_first" })
        XCTAssertEqual(rule.scope, .department("呼吸科"))
        XCTAssertEqual(s.rules.first { $0.targetFieldKey == "icu_los_days" }?.stayMeasure, .icuLengthOfStayDays)
        var r2 = rule
        r2.scope = .firstHoursOfICU(48); r2.anchor = .icuAdmission
        try repo.saveRule(r2, actor: "t")
        s = try repo.snapshot(projectId: p.id)
        XCTAssertEqual(s.rules.first { $0.id == rule.id }?.scope, .firstHoursOfICU(48))
        XCTAssertEqual(s.rules.first { $0.id == rule.id }?.anchor, .icuAdmission)
        _ = try repo.runDerivations(projectId: p.id, actor: "t")
        // Demo ICU patient 1: 急诊 → 呼吸科 → ICU → 呼吸科.
        let tl = try repo.patientTimeline(patientId: s.patients[0].id)
        XCTAssertEqual(tl.encounters[0].stays.map(\.transfer.careUnitType), [.ed, .ward, .icu, .ward])
        XCTAssertEqual(tl.icu.stayCount, 1)
        XCTAssertFalse(tl.encounters[0].stays[2].facts.isEmpty)
        // QC through the snapshot sees no stay-timing errors in the demo.
        let issues = QCEngine.run(fields: s.fields, values: s.values, labs: s.labs, config: s.settings.qc, events: s.events,
                                  documents: s.documents, encounters: s.encounters, transfers: s.transfers)
        XCTAssertFalse(issues.contains { $0.kind == .stayTiming })
    }
}
