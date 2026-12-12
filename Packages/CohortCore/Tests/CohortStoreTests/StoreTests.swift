import XCTest
import GRDB
@testable import CohortStore
@testable import CohortCore

final class StoreTests: XCTestCase {
    func repo() throws -> CohortRepository { CohortRepository(try AppDatabase.inMemory()) }

    func testDemoInstallSnapshotAndDerivations() throws {
        let r = try repo()
        let p = try r.installDemo(actor: "test")
        let s = try r.snapshot(projectId: p.id)
        XCTAssertEqual(s.patients.count, 24)
        XCTAssertEqual(s.fields.count, StudyTemplates.pleuralWang(projectId: p.id).count + StudyTemplates.stayVariables(projectId: p.id).fields.count)
        XCTAssertEqual(s.rules.count, 6 + StudyTemplates.stayVariables(projectId: p.id).rules.count)
        XCTAssertFalse(s.labs.isEmpty)
        XCTAssertEqual(s.settings.qc.logic.count, 1)
        // Re-running derivations on unchanged facts changes nothing.
        XCTAssertEqual(try r.runDerivations(projectId: p.id, actor: "test"), 0)
        // Installing the demo again replaces it.
        _ = try r.installDemo(actor: "test")
        XCTAssertEqual(try r.projects().filter(\.isDemo).count, 1)
    }

    func testManualValueIsNotOverwrittenByDerivationAndIsAudited() throws {
        let r = try repo()
        let p = try r.installDemo(actor: "t")
        let s = try r.snapshot(projectId: p.id)
        let pid = try XCTUnwrap(s.values.first { $0.fieldKey == "pf_ada" && $0.origin == .derived }).patientId
        try r.setValue(projectId: p.id, patientId: pid, fieldKey: "pf_ada", value: "11.1", missing: nil, actor: "dr.y")
        _ = try r.runDerivations(projectId: p.id, actor: "rule")
        let after = try r.snapshot(projectId: p.id).values.first { $0.patientId == pid && $0.fieldKey == "pf_ada" }
        XCTAssertEqual(after?.value, "11.1")
        XCTAssertEqual(after?.origin, .manual)
        let audit = try r.audit(projectId: p.id)
        XCTAssertTrue(audit.contains { $0.actor == "dr.y" && $0.field == "pf_ada" && $0.newValue == "11.1" && !$0.oldValue.isEmpty })
        // Missing code by hand.
        try r.setValue(projectId: p.id, patientId: pid, fieldKey: "esr", value: nil, missing: .notDone, actor: "dr.y")
        XCTAssertEqual(try r.snapshot(projectId: p.id).values.first { $0.patientId == pid && $0.fieldKey == "esr" }?.missing, .notDone)
    }

    func testReviewFreezeAndDocumentDedup() throws {
        let r = try repo()
        let p = try r.installDemo(actor: "t")
        var s = try r.snapshot(projectId: p.id)
        let pending = try XCTUnwrap(s.labs.first { $0.reviewStatus == .pending })
        try r.review(labId: pending.id, decision: .accept, actor: "dr.y", projectId: p.id)
        var edited = s.labs.first { $0.id != pending.id }!
        edited.value = 1.23
        try r.review(labId: edited.id, decision: .edit(edited), actor: "dr.y", projectId: p.id)
        s = try r.snapshot(projectId: p.id)
        XCTAssertEqual(s.labs.first { $0.id == pending.id }?.reviewStatus, .accepted)
        XCTAssertEqual(s.labs.first { $0.id == edited.id }?.reviewStatus, .edited)
        // verifiedBy holds the reviewer id; the reviewer table has the name.
        let reviewerId = try XCTUnwrap(s.labs.first { $0.id == edited.id }?.verifiedBy)
        XCTAssertEqual(s.reviewerName(reviewerId), "dr.y")
        XCTAssertEqual(s.reviewers.map(\.displayName), ["dr.y"])
        XCTAssertEqual(s.labs.first { $0.id == edited.id }?.valueRaw.hasSuffix("1.23"), true, "a hand edit keeps the literal in step")

        let v1 = try r.freeze(projectId: p.id, major: false, note: "", actor: "dr.y")
        XCTAssertEqual(v1.label, "v1.0")
        try r.setValue(projectId: p.id, patientId: s.patients[0].id, fieldKey: "followup_days", value: "400", missing: nil, actor: "dr.y")
        let v2 = try r.freeze(projectId: p.id, major: false, note: "补随访", actor: "dr.y")
        XCTAssertEqual(v2.label, "v1.1")
        XCTAssertTrue(v2.changelog.contains("补随访"))
        // Field keys cannot be renamed once a version is frozen.
        var f = try XCTUnwrap(s.fields.first)
        f.key = "renamed"
        XCTAssertThrowsError(try r.saveField(f, actor: "t")) { XCTAssertEqual($0 as? RepositoryError, .frozenFieldRename) }

        let doc = Document(projectId: p.id, patientId: s.patients[0].id, fileName: "a.pdf", storedPath: "Files/a.pdf", kind: .labReport,
                           pageCount: 1, sha256: SHA256.hex("pdf-bytes"))
        try r.addDocument(doc, actor: "t")
        var dup = doc; dup.id = NewID.make()
        XCTAssertThrowsError(try r.addDocument(dup, actor: "t")) { XCTAssertEqual($0 as? RepositoryError, .duplicateDocument) }
    }

    func testExtractionSaveReplacesOnlyPendingFacts() async throws {
        let r = try repo()
        let p = try r.createProject(Project(name: "胸水"), actor: "t")
        let pt = Patient(projectId: p.id, studyCode: "C01-0001")
        try r.addPatient(pt, actor: "t")
        let doc = Document(projectId: p.id, patientId: pt.id, fileName: "lab.pdf", storedPath: "Files/x.pdf", pageCount: 1, sha256: "abc")
        try r.addDocument(doc, actor: "t")
        let text = DemoData.reports()[1].lines.joined(separator: "\n")
        let out = try await RuleEngine().extract(ExtractionInput(documentId: doc.id, patientId: pt.id, kind: .other,
                                                                 pages: [.plain(text)], fields: []), projectId: p.id)
        try r.saveExtraction(out, document: doc, actor: "t")
        var s = try r.snapshot(projectId: p.id)
        XCTAssertEqual(s.labs.count, 5)
        XCTAssertEqual(s.documents.first?.kind, .labReport)
        try r.review(labId: s.labs[0].id, decision: .accept, actor: "t", projectId: p.id)
        let again = try await RuleEngine().extract(ExtractionInput(documentId: doc.id, patientId: pt.id, kind: .other,
                                                                   pages: [.plain(text)], fields: []), projectId: p.id)
        try r.saveExtraction(again, document: s.documents[0], actor: "t")   // re-run
        s = try r.snapshot(projectId: p.id)
        XCTAssertEqual(s.labs.count, 5, "accepted fact kept and not duplicated, 4 fresh pending facts")
        XCTAssertEqual(s.labs.filter { $0.reviewStatus == .accepted }.count, 1)
        XCTAssertEqual(s.labs.first { $0.sourceBox == nil && $0.itemId == 900002 }?.comparator, .lt)
    }

    func testApplyDictionaryAndSynonymLearning() throws {
        let r = try repo()
        let p = try r.createProject(Project(name: "x"), actor: "t")
        let json = #"{"fields":[{"field_id":"a","label_zh":"甲","type":"integer","required":"required"},{"field_id":"b","label_zh":"乙","allowed_codes":["是","否"]}]}"#
        let d = try FieldDictionaryLoader.load(json: Data(json.utf8), projectId: p.id)
        XCTAssertEqual(try r.applyDictionary(d, projectId: p.id, actor: "t").added, 2)
        let d2 = try FieldDictionaryLoader.load(json: Data(json.replacingOccurrences(of: "甲", with: "甲改").utf8), projectId: p.id)
        let res = try r.applyDictionary(d2, projectId: p.id, actor: "t")
        XCTAssertEqual(res.added, 0); XCTAssertEqual(res.updated, 2)
        XCTAssertEqual(try r.snapshot(projectId: p.id).fields.first { $0.key == "a" }?.label, "甲改")

        try r.learnSynonym("CEA(电化学发光法)", itemId: 900001)
        XCTAssertEqual(try r.labDictionary().match("CEA(电化学发光法)")?.item.id, 900001)
        XCTAssertGreaterThan(try r.labDictionary().match("CEA(电化学发光法)")?.confidence ?? 0, 0.95)
    }

    func testOnDiskDatabaseInPreparedDirectory() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cohort-\(UUID().uuidString)")
        try StorageLocation.prepare(dir)
        let db = try AppDatabase.open(at: dir.appendingPathComponent("cohort.sqlite"))
        let r = CohortRepository(db)
        _ = try r.createProject(Project(name: "disk"), actor: "t")
        XCTAssertEqual(try r.projects().count, 1)
        try? FileManager.default.removeItem(at: dir)
    }
}
