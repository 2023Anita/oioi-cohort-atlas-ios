// b25 冲突卡: the rows behind a 同一时间有不同结果 item (also rows that wait on their own card), each sentence once,
// and the 保留这个、其余不采用 plan. Synthetic data only.
import XCTest
@testable import CohortCore

final class B25ConflictTests: XCTestCase {
    private func lab(_ v: Double, status: ReviewStatus = .accepted, at: Date) -> LabResult {
        var l = LabResult(patientId: "p1", specimen: .pleuralFluid, itemId: 900012, rawName: "胸水乳酸脱氢酶", value: v, unit: "U/L",
                          sampledAt: at, method: .import, confidence: 1)
        l.reviewStatus = status
        return l
    }

    func testConflictRowsIncludeRowsOnTheirOwnCardAndSentencesOnce() {
        let at = Date(timeIntervalSince1970: 1_741_000_000)
        let rows = [lab(268, at: at), lab(612, at: at), lab(268, status: .pending, at: at)]
        let qc = QCEngine.run(fields: [], values: [], labs: rows, config: QCConfig())
        let dup = qc.filter { $0.kind == .duplicateConflict }
        XCTAssertEqual(dup.count, 3)
        // The item holds only two of the findings (the pending row's finding sits on its own card).
        let item = dup.filter { $0.factId != rows[2].id }
        XCTAssertEqual(Set(DuplicateConflict.labIds(item, all: qc)), Set(rows.map(\.id)))
        XCTAssertEqual(DuplicateConflict.unique(item).count, 1, "the same sentence once")
        // A finding of another kind is kept.
        let other = QCIssue(kind: .outOfRange, severity: .warning, patientId: "p1", fieldKey: "x", detail: "value=1")
        XCTAssertEqual(DuplicateConflict.unique(item + [other]).count, 2)
        XCTAssertTrue(DuplicateConflict.labIds([other], all: qc).isEmpty)
    }

    func testKeepOnlyPlan() {
        let at = Date()
        let a = lab(268, status: .pending, at: at), b = lab(612, at: at), c = lab(268, status: .rejected, at: at), d = lab(300, at: at)
        let plan = DuplicateConflict.keepOnly(a.id, rows: [a, b, c, d])
        XCTAssertEqual(plan.accept, [a.id])
        XCTAssertEqual(plan.reject, [b.id, d.id], "already rejected rows untouched")
        XCTAssertEqual(DuplicateConflict.keepOnly(b.id, rows: [a, b]).accept, [], "an accepted row stays as it is")
    }

    func testAfterKeepOnlyNoConflictLeft() {
        let at = Date(timeIntervalSince1970: 1_741_000_000)
        var rows = [lab(268, at: at), lab(612, at: at), lab(268, at: at)]
        let plan = DuplicateConflict.keepOnly(rows[1].id, rows: rows)
        for i in rows.indices where plan.reject.contains(rows[i].id) { rows[i].reviewStatus = .rejected }
        XCTAssertTrue(QCEngine.run(fields: [], values: [], labs: rows, config: QCConfig()).filter { $0.kind == .duplicateConflict }.isEmpty)
        // Edited to agree (612 → 268): resolved as well.
        var agree = [lab(268, at: at), lab(612, at: at)]
        guard case .edited(let e) = LabHandEdit.apply("268", unit: "U/L", to: agree[1]) else { return XCTFail("edit") }
        agree[1] = e
        XCTAssertTrue(QCEngine.run(fields: [], values: [], labs: agree, config: QCConfig()).filter { $0.kind == .duplicateConflict }.isEmpty)
    }
}
