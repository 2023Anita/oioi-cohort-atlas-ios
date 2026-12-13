// b6 fixes found while testing P1: re-extracting a document after adding a synonym also maps rows that were
// already reviewed without an item (their decision and value stay).

import XCTest
@testable import CohortCore
@testable import CohortStore

final class B6StoreTests: XCTestCase {
    func testReExtractMapsReviewedUnmappedRowsToTheNewItem() throws {
        let repo = CohortRepository(try AppDatabase.inMemory())
        let p = try repo.createProject(Project(name: "合成", dateShiftPolicy: .alreadyShifted), actor: "t")
        let pt = Patient(projectId: p.id, studyCode: "S-0001", dateShiftDays: 0)
        try repo.addPatient(pt, actor: "t")
        let doc = Document(projectId: p.id, patientId: pt.id, fileName: "syn.pdf", storedPath: "Files/x.pdf", kind: .labReport, pageCount: 1, sha256: "abc")
        try repo.addDocument(doc, actor: "t")
        let t = Date(timeIntervalSince1970: 1_900_000_000)
        let unmapped = LabResult(patientId: pt.id, specimen: .serum, itemId: nil, rawName: "谷丙转氨酶(速率法)", value: 35, unit: "U/L", sampledAt: t,
                                 sourceDocumentId: doc.id, sourcePage: 0)
        try repo.saveExtraction(ExtractionOutput(labs: [unmapped], engine: "rule"), document: doc, actor: "t")
        let row = try XCTUnwrap(try repo.snapshot(projectId: p.id).labs.first)
        try repo.review(labId: row.id, decision: .accept, actor: "reviewer", projectId: p.id)
        // Synonym added → the rule engine now maps the same line.
        var mapped = unmapped; mapped.id = NewID.make(); mapped.itemId = 900060
        try repo.saveExtraction(ExtractionOutput(labs: [mapped], engine: "rule"), document: doc, actor: "t")
        let labs = try repo.snapshot(projectId: p.id).labs
        XCTAssertEqual(labs.count, 1, "no duplicate row")
        XCTAssertEqual(labs.first?.itemId, 900060)
        XCTAssertEqual(labs.first?.id, row.id)
        XCTAssertNotEqual(labs.first?.reviewStatus, .pending, "review decision kept")
    }
}
