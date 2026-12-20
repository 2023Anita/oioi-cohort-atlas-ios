// b24 修改化验行: the card's edit goes through Repository.review(.edit) — status 已修改, who and when, an audit row with
// old → new; undo puts the row back as extracted and keeps both audit rows. Synthetic data only.
import XCTest
@testable import CohortCore
@testable import CohortStore

final class B24LabEditStoreTests: XCTestCase {
    func testHandEditIsAuditedAndUndoable() throws {
        let repo = CohortRepository(try AppDatabase.inMemory())
        let p = try repo.createProject(Project(name: "合成", centerCode: "S24", dateShiftPolicy: .alreadyShifted), actor: "t")
        let pt = Patient(projectId: p.id, studyCode: "S24-0001", dateShiftDays: 0)
        try repo.addPatient(pt, actor: "t")
        let d = Document(projectId: p.id, patientId: pt.id, fileName: "S24-0001_血常规.pdf", storedPath: "Files/a.pdf", kind: .labReport,
                         pageCount: 1, sha256: "b24a")
        try repo.addDocument(d, actor: "t")
        let mn = LabResult(patientId: pt.id, specimen: .wholeBlood, itemId: 900044, rawName: "单核细胞百分比(MN%)", value: 78, unit: "%",
                           refLow: 3, refHigh: 10, sourceDocumentId: d.id, method: .model, confidence: 0.7)
        try repo.saveExtraction(ExtractionOutput(labs: [mn], engine: "medgemma"), document: d, actor: "t")
        let stored = try XCTUnwrap(try repo.snapshot(projectId: p.id).labs.first)
        guard case .edited(let new) = LabHandEdit.apply("<0.5", unit: "%", to: stored) else { return XCTFail("edit") }
        let before = Date().addingTimeInterval(-1)
        try repo.review(labId: new.id, decision: .edit(new), actor: "王医生", projectId: p.id)
        let after = try XCTUnwrap(try repo.snapshot(projectId: p.id).labs.first)
        XCTAssertEqual(after.reviewStatus, .edited)
        XCTAssertEqual(after.displayValue, "<0.5"); XCTAssertEqual(after.comparator, .lt); XCTAssertEqual(after.valueRaw, "<0.5")
        XCTAssertNotNil(after.verifiedBy); XCTAssertGreaterThanOrEqual(after.verifiedAt ?? .distantPast, before)
        let row = try XCTUnwrap(try repo.audit(projectId: p.id).first { $0.entityId == mn.id && $0.action == .update })
        XCTAssertEqual(row.oldValue, "78 %"); XCTAssertEqual(row.newValue, "<0.5 %"); XCTAssertEqual(row.actor, "王医生")
        XCTAssertGreaterThanOrEqual(row.at, before)

        try repo.undoReview(.lab(stored), projectId: p.id, actor: "王医生")
        let back = try XCTUnwrap(try repo.snapshot(projectId: p.id).labs.first)
        XCTAssertEqual(back.reviewStatus, .pending); XCTAssertEqual(back.value, 78)
        XCTAssertTrue(try repo.audit(projectId: p.id).contains { $0.entityId == mn.id && $0.action == .update })
    }
}
