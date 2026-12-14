// b11 store: undoing a review decision puts the row back exactly as it was and both the decision and the undo stay
// in the audit trail; a confirmed-then-undone delete is recorded twice and removes nothing; the last export for the
// 下一步 board. Synthetic data only.

import XCTest
@testable import CohortCore
@testable import CohortStore

final class B11UndoStoreTests: XCTestCase {
    private func setUp(_ repo: CohortRepository) throws -> (Project, Patient, Document, [LabResult]) {
        let p = try repo.createProject(Project(name: "合成", centerCode: "S01", dateShiftPolicy: .alreadyShifted), actor: "t")
        let pt = Patient(projectId: p.id, studyCode: "S01-0001", dateShiftDays: 0)
        try repo.addPatient(pt, actor: "t")
        let d = Document(projectId: p.id, patientId: pt.id, fileName: "S01-0001_肝功能.pdf", storedPath: "Files/a.pdf", kind: .labReport,
                         pageCount: 1, sha256: "b11a")
        try repo.addDocument(d, actor: "t")
        let labs = [LabResult(patientId: pt.id, specimen: .serum, itemId: 900060, rawName: "ALT", value: 35, unit: "U/L",
                              sourceDocumentId: d.id, method: .rule, confidence: 0.95),
                    LabResult(patientId: pt.id, specimen: .serum, itemId: 900061, rawName: "AST", value: 41, unit: "U/L",
                              sourceDocumentId: d.id, method: .rule, confidence: 0.6)]
        try repo.saveExtraction(ExtractionOutput(labs: labs, engine: "rule"), document: d, actor: "t")
        let stored = try repo.snapshot(projectId: p.id).labs.sorted { $0.rawName < $1.rawName }
        return (p, pt, d, stored)
    }

    func testUndoLabDecisionRestoresRowAndKeepsAudit() throws {
        let repo = CohortRepository(try AppDatabase.inMemory())
        let (p, _, _, labs) = try setUp(repo)
        let alt = try XCTUnwrap(labs.first { $0.rawName == "ALT" })
        XCTAssertEqual(alt.reviewStatus, .pending)

        try repo.review(labId: alt.id, decision: .accept, actor: "审核员", projectId: p.id)
        XCTAssertEqual(try repo.snapshot(projectId: p.id).labs.first { $0.id == alt.id }?.reviewStatus, .accepted)
        try repo.undoReview(.lab(alt), projectId: p.id, actor: "审核员")
        let back = try XCTUnwrap(try repo.snapshot(projectId: p.id).labs.first { $0.id == alt.id })
        XCTAssertEqual(back.reviewStatus, .pending, "undo never leaves the value confirmed")
        XCTAssertNil(back.verifiedBy)
        XCTAssertNil(back.verifiedAt)
        let audit = try repo.audit(projectId: p.id).filter { $0.entityId == alt.id }
        XCTAssertTrue(audit.contains { $0.action == .verify }, "the decision stays in the trail")
        XCTAssertTrue(audit.contains { $0.action == .update && $0.field == "undo" && $0.note == "review undone" }, "the undo is recorded")

        // An edit is undone back to the extracted value.
        let ast = try XCTUnwrap(labs.first { $0.rawName == "AST" })
        var edited = ast; edited.value = 14
        try repo.review(labId: ast.id, decision: .edit(edited), actor: "审核员", projectId: p.id)
        XCTAssertEqual(try repo.snapshot(projectId: p.id).labs.first { $0.id == ast.id }?.value, 14)
        try repo.undoReview(.lab(ast), projectId: p.id, actor: "审核员")
        let astBack = try XCTUnwrap(try repo.snapshot(projectId: p.id).labs.first { $0.id == ast.id })
        XCTAssertEqual(astBack.value, 41)
        XCTAssertEqual(astBack.reviewStatus, .pending)
    }

    func testUndoValueAndMissingRow() throws {
        let repo = CohortRepository(try AppDatabase.inMemory())
        let (p, pt, _, _) = try setUp(repo)
        try repo.setValue(projectId: p.id, patientId: pt.id, fieldKey: "age_years", value: "61", missing: nil, actor: "t")
        let before = try XCTUnwrap(try repo.snapshot(projectId: p.id).values.first { $0.fieldKey == "age_years" })
        try repo.setValue(projectId: p.id, patientId: pt.id, fieldKey: "age_years", value: nil, missing: .notRecorded, actor: "t")
        try repo.undoReview(.value(before), projectId: p.id, actor: "t")
        XCTAssertEqual(try repo.snapshot(projectId: p.id).values.first { $0.fieldKey == "age_years" }?.value, "61")
        // A row that is gone cannot be undone.
        var ghost = before; ghost.id = "missing-row"
        XCTAssertThrowsError(try repo.undoReview(.value(ghost), projectId: p.id, actor: "t")) {
            XCTAssertEqual($0 as? RepositoryError, .reviewItemNotFound)
        }
    }

    func testDeleteUndoIsAuditedAndRemovesNothing() throws {
        let repo = CohortRepository(try AppDatabase.inMemory())
        let (p, _, d, _) = try setUp(repo)
        try repo.logDeleteRequested(projectId: p.id, entity: "document", entityId: d.id, label: d.fileName, actor: "t")
        try repo.logDeleteUndone(projectId: p.id, entity: "document", entityId: d.id, label: d.fileName, actor: "t")
        XCTAssertTrue(try repo.snapshot(projectId: p.id).documents.contains { $0.id == d.id })
        let a = try repo.audit(projectId: p.id).filter { $0.entityId == d.id }
        XCTAssertTrue(a.contains { $0.action == .delete && $0.note.contains("10 s") })
        XCTAssertTrue(a.contains { $0.field == "undo" && $0.note == "delete undone" })
        // Unknown project: nothing written, no error (the project itself was the thing deleted).
        XCTAssertNoThrow(try repo.logDeleteRequested(projectId: "gone", entity: "project", entityId: "gone", label: "x", actor: "t"))
    }

    func testLastExport() throws {
        let repo = CohortRepository(try AppDatabase.inMemory())
        let (p, pt, _, _) = try setUp(repo)
        XCTAssertNil(try repo.lastExport(projectId: p.id))
        let recipe = ExportRecipe(projectId: p.id, name: "宽表", fields: [])
        try repo.logExport(projectId: p.id, recipe: recipe, versionId: "v1", actor: "t")
        let e = try XCTUnwrap(try repo.lastExport(projectId: p.id))
        XCTAssertFalse(e.changedSince)
        Thread.sleep(forTimeInterval: 0.01)
        try repo.setValue(projectId: p.id, patientId: pt.id, fieldKey: "age_years", value: "62", missing: nil, actor: "t")
        XCTAssertTrue(try XCTUnwrap(try repo.lastExport(projectId: p.id)).changedSince)
    }
}
