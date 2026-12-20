// b25 冲突卡 保留这个、其余不采用 through Repository.review: the kept row confirmed, the others 已排除 with audit rows,
// the contradiction gone from QC, and undo puts every row back. Synthetic data only.
import XCTest
@testable import CohortCore
@testable import CohortStore

final class B25ConflictStoreTests: XCTestCase {
    func testKeepOnlyResolvesAndUndoes() throws {
        let repo = CohortRepository(try AppDatabase.inMemory())
        let p = try repo.createProject(Project(name: "合成", centerCode: "S25", dateShiftPolicy: .alreadyShifted), actor: "t")
        let pt = Patient(projectId: p.id, studyCode: "S25-0001", dateShiftDays: 0)
        try repo.addPatient(pt, actor: "t")
        let d = Document(projectId: p.id, patientId: pt.id, fileName: "S25-0001_胸水.pdf", storedPath: "Files/a.pdf", kind: .labReport,
                         pageCount: 1, sha256: "b25a")
        try repo.addDocument(d, actor: "t")
        let at = Date(timeIntervalSince1970: 1_741_000_000)
        let rows = [268.0, 612, 268].map {
            LabResult(patientId: pt.id, specimen: .pleuralFluid, itemId: 900012, rawName: "胸水乳酸脱氢酶", value: $0, unit: "U/L",
                      sampledAt: at, sourceDocumentId: d.id, method: .rule, confidence: 0.9)
        }
        try repo.saveExtraction(ExtractionOutput(labs: rows, engine: "rule"), document: d, actor: "t")
        let stored = try repo.snapshot(projectId: p.id).labs
        func dups(_ labs: [LabResult]) -> [QCIssue] {
            QCEngine.run(fields: [], values: [], labs: labs, config: QCConfig()).filter { $0.kind == .duplicateConflict }
        }
        XCTAssertEqual(dups(stored).count, 3)
        let keep = try XCTUnwrap(stored.first { $0.value == 612 })
        let plan = DuplicateConflict.keepOnly(keep.id, rows: stored)
        XCTAssertEqual(plan.accept, [keep.id]); XCTAssertEqual(plan.reject.count, 2)
        try repo.review(labId: keep.id, decision: .accept, actor: "王医生", projectId: p.id)
        for id in plan.reject { try repo.review(labId: id, decision: .reject, actor: "王医生", projectId: p.id) }
        let after = try repo.snapshot(projectId: p.id).labs
        XCTAssertEqual(after.first { $0.id == keep.id }?.reviewStatus, .accepted)
        XCTAssertEqual(after.filter { $0.reviewStatus == .rejected }.count, 2)
        XCTAssertTrue(dups(after).isEmpty, "conflict resolved")
        XCTAssertEqual(try repo.audit(projectId: p.id).filter { $0.action == .reject && $0.entity == "labResult" }.count, 2)

        for l in stored { try repo.undoReview(.lab(l), projectId: p.id, actor: "王医生") }
        let back = try repo.snapshot(projectId: p.id).labs
        XCTAssertTrue(back.allSatisfy { $0.reviewStatus == .pending })
        XCTAssertEqual(dups(back).count, 3)
    }
}
