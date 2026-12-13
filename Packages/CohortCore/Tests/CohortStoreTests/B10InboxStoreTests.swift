// b10 store: checklist counts from the audit trail, the 待归档 inbox and batch assignment (audited; documents
// that already belong to a patient are never moved). Synthetic data only.

import XCTest
@testable import CohortCore
@testable import CohortStore

final class B10InboxStoreTests: XCTestCase {
    func testInboxAssignAndChecklist() throws {
        let repo = CohortRepository(try AppDatabase.inMemory())
        let p = try repo.createProject(Project(name: "合成", centerCode: "S01", dateShiftPolicy: .alreadyShifted), actor: "t")
        XCTAssertEqual(try repo.onboarding(projectId: p.id).next, .patient)
        let a = Patient(projectId: p.id, studyCode: "S01-0001", dateShiftDays: 0)
        let b = Patient(projectId: p.id, studyCode: "S01-0002", dateShiftDays: 0)
        try repo.addPatient(a, actor: "t"); try repo.addPatient(b, actor: "t")
        let d1 = Document(projectId: p.id, fileName: "IMG_1.pdf", storedPath: "Files/1.pdf", kind: .labReport, pageCount: 1, sha256: "AA01")
        let d2 = Document(projectId: p.id, fileName: "IMG_2.pdf", storedPath: "Files/2.pdf", kind: .labReport, pageCount: 1, sha256: "aa02")
        let d3 = Document(projectId: p.id, patientId: b.id, fileName: "S01-0002.pdf", storedPath: "Files/3.pdf", pageCount: 1, sha256: "aa03")
        for d in [d1, d2, d3] { try repo.addDocument(d, actor: "t") }
        XCTAssertEqual(Set(try repo.inboxDocuments(projectId: p.id).map(\.id)), [d1.id, d2.id])
        XCTAssertEqual(try repo.documentHashes(projectId: p.id), ["aa01", "aa02", "aa03"])

        // d3 already belongs to B: not moved.
        XCTAssertEqual(try repo.assignDocuments(ids: [d1.id, d2.id, d3.id], patientId: a.id, actor: "t"), 2)
        let docs = try repo.snapshot(projectId: p.id).documents
        XCTAssertEqual(docs.first { $0.id == d1.id }?.patientId, a.id)
        XCTAssertEqual(docs.first { $0.id == d3.id }?.patientId, b.id)
        XCTAssertTrue(try repo.inboxDocuments(projectId: p.id).isEmpty)
        XCTAssertEqual(try repo.audit(projectId: p.id).filter { $0.entity == "document" && $0.field == "patientId" }.count, 2)
        XCTAssertThrowsError(try repo.assignDocuments(ids: [d1.id], patientId: "nope", actor: "t")) {
            XCTAssertEqual($0 as? RepositoryError, .patientNotFound)
        }
        // Another project's patient cannot take this project's documents.
        let q = try repo.createProject(Project(name: "其他", dateShiftPolicy: .alreadyShifted), actor: "t")
        let other = Patient(projectId: q.id, studyCode: "X-1", dateShiftDays: 0)
        try repo.addPatient(other, actor: "t")
        let d4 = Document(projectId: p.id, fileName: "IMG_4.pdf", storedPath: "Files/4.pdf", pageCount: 1, sha256: "aa04")
        try repo.addDocument(d4, actor: "t")
        XCTAssertEqual(try repo.assignDocuments(ids: [d4.id], patientId: other.id, actor: "t"), 0)

        // Checklist: patients + documents done; review counts audited decisions, export counts logged exports.
        var c = try repo.onboarding(projectId: p.id)
        XCTAssertTrue(c.isDone(.patient)); XCTAssertTrue(c.isDone(.document))
        XCTAssertFalse(c.isDone(.extraction)); XCTAssertFalse(c.isDone(.review)); XCTAssertFalse(c.isDone(.export))
        let t = Date(timeIntervalSince1970: 1_900_000_000)
        let labs = (0..<10).map { i in LabResult(patientId: a.id, specimen: .serum, itemId: 900060, rawName: "ALT \(i)", value: Double(20 + i), unit: "U/L",
                                                 sampledAt: t.addingTimeInterval(Double(i) * 3600), sourceDocumentId: d1.id) }
        try repo.saveExtraction(ExtractionOutput(labs: labs, engine: "rule"), document: try XCTUnwrap(try repo.snapshot(projectId: p.id).documents.first { $0.id == d1.id }), actor: "t")
        let stored = try repo.snapshot(projectId: p.id).labs
        XCTAssertEqual(stored.count, 10)
        c = try repo.onboarding(projectId: p.id)
        XCTAssertTrue(c.isDone(.extraction)); XCTAssertFalse(c.isDone(.review), "extraction alone confirms nothing")
        for l in stored.prefix(9) { try repo.review(labId: l.id, decision: .accept, actor: "t", projectId: p.id) }
        try repo.review(labId: stored[0].id, decision: .reject, actor: "t", projectId: p.id)   // same value again: counted once
        XCTAssertEqual(try repo.onboarding(projectId: p.id).reviewed, 9)
        try repo.review(labId: stored[9].id, decision: .accept, actor: "t", projectId: p.id)
        XCTAssertTrue(try repo.onboarding(projectId: p.id).isDone(.review))
        try repo.logExport(projectId: p.id, recipe: ExportRecipe(projectId: p.id, name: "合成", fields: []), versionId: "v1", actor: "t")
        XCTAssertTrue(try repo.onboarding(projectId: p.id).isComplete)
    }
}
