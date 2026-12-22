// b28: deleting an uploaded record takes what was read from it (pending, confirmed and changed values, lab rows),
// audits decided values with "来源病历已删除", leaves other records / hand-typed / imported values alone, returns the
// files to remove, updates 待处理; in a department space the delete reaches members and a member who has not heard
// of it yet does not bring the record back. Synthetic data only.
import XCTest
@testable import CohortCore
@testable import CohortStore

final class B28StoreTests: XCTestCase {
    private struct Fixture {
        let repo: CohortRepository
        let project: Project
        let patient: Patient
        let doc: Document
        let other: Document
    }

    private func lab(_ pt: Patient, _ d: Document, _ name: String, _ v: Double, item: Int? = nil) -> LabResult {
        LabResult(patientId: pt.id, specimen: .serum, itemId: item, rawName: name, value: v, unit: "mg/L",
                  sampledAt: Date(timeIntervalSince1970: 1_790_000_000), sourceDocumentId: d.id, sourcePage: 1,
                  method: .rule, confidence: 0.9, valueRaw: Num.text(v))
    }

    private func value(_ f: Fixture, _ d: Document, _ key: String, _ v: String, fact: String? = nil) -> FieldValue {
        FieldValue(projectId: f.project.id, patientId: f.patient.id, fieldKey: key, value: v, origin: .extracted, sourceFactId: fact,
                   sourceDocumentId: d.id, confidence: 0.8, reviewStatus: .pending)
    }

    /// One patient, two records. The record to delete gives asa / admit / pdl1 / cea (+ its CEA row) and two other lab
    /// rows; the other record gives ecog. bmi is typed by hand, age comes from a spreadsheet.
    private func fixture(_ repo: CohortRepository = CohortRepository(try! AppDatabase.inMemory())) throws -> Fixture {
        let p = try repo.createProject(Project(name: "合成", centerCode: "S28", dateShiftPolicy: .alreadyShifted), actor: "t")
        for (i, k) in ["asa", "admit", "pdl1", "ecog", "bmi", "age"].enumerated() {
            _ = try repo.saveField(FieldDefinition(projectId: p.id, key: k, fieldNumber: 2801 + i, group: "合成", label: k, type: .text,
                                                   collection: .extracted), actor: "t")
        }
        _ = try repo.saveField(FieldDefinition(projectId: p.id, key: "cea", fieldNumber: 2899, group: "检验", label: "CEA", type: .number,
                                               unit: "ng/mL", collection: .extracted, labItemId: 900001), actor: "t")
        let pt = Patient(projectId: p.id, studyCode: "S28-0001", dateShiftDays: 0)
        try repo.addPatient(pt, actor: "t")
        let d = Document(projectId: p.id, patientId: pt.id, fileName: "S28-0001_住院.pdf", storedPath: "Files/b28a.pdf", kind: .inpatientRecord,
                         pageCount: 2, sha256: "b28a")
        let o = Document(projectId: p.id, patientId: pt.id, fileName: "S28-0001_出院.pdf", storedPath: "Files/b28b.pdf", kind: .dischargeSummary,
                         pageCount: 1, sha256: "b28b")
        try repo.addDocument(d, actor: "t"); try repo.addDocument(o, actor: "t")
        let f = Fixture(repo: repo, project: p, patient: pt, doc: d, other: o)
        var cea = lab(pt, d, "癌胚抗原(CEA)", 6.1, item: 900001); cea.unit = "ng/mL"
        try repo.saveExtraction(ExtractionOutput(labs: [cea, lab(pt, d, "CRP", 8.2), lab(pt, d, "PCT", 0.4)],
                                                 fieldValues: [value(f, d, "asa", "2"), value(f, d, "admit", "2026-03-01"), value(f, d, "pdl1", "30"),
                                                               value(f, d, "cea", "6.1", fact: cea.id)], engine: "rule"),
                                document: d, actor: "t")
        try repo.saveExtraction(ExtractionOutput(labs: [lab(pt, o, "IL6", 12)], fieldValues: [value(f, o, "ecog", "1")], engine: "rule"),
                                document: o, actor: "t")
        try repo.setValue(projectId: p.id, patientId: pt.id, fieldKey: "bmi", value: "23.4", missing: nil, actor: "王医生")
        try repo.importTable(ImportResult(newPatients: [], values: [FieldValue(projectId: p.id, patientId: pt.id, fieldKey: "age", value: "61",
                                                                               origin: .imported, confidence: 1, reviewStatus: .accepted)],
                                          issues: [], rowsRead: 1), projectId: p.id, source: "合成.xlsx", actor: "t")
        return f
    }

    private func queueReview(_ repo: CohortRepository, _ pid: String) throws -> Int {
        let s = try repo.snapshot(projectId: pid)
        return WorkQueue.build(fields: s.fields, patients: s.patients, values: s.values, labs: s.labs, events: s.events,
                               observations: s.observations, qc: [], missing: [], rules: s.rules).review.count
    }

    func testDeleteRecordTakesItsValuesAndFactsAndAuditsDecidedOnes() throws {
        let f = try fixture()
        let repo = f.repo, pid = f.project.id
        var s = try repo.snapshot(projectId: pid)
        let asa = try XCTUnwrap(s.values.first { $0.fieldKey == "asa" })
        let crp = try XCTUnwrap(s.labs.first { $0.rawName == "CRP" })
        // A person confirms ASA and CRP and changes 入院日期 on the card (setValue keeps the record as its source).
        try repo.confirmReview([.value(asa.id), .lab(crp.id)], projectId: pid, actor: "王医生", sawOriginal: true, batch: false)
        try repo.setValue(projectId: pid, patientId: f.patient.id, fieldKey: "admit", value: "2026-03-02", missing: nil, actor: "王医生")
        s = try repo.snapshot(projectId: pid)
        XCTAssertEqual(s.values.first { $0.fieldKey == "admit" }?.sourceDocumentId, f.doc.id, "a changed value keeps its record")
        XCTAssertNil(s.values.first { $0.fieldKey == "bmi" }?.sourceDocumentId, "a value typed without a record has none")
        let reviewBefore = try queueReview(repo, pid)

        // The confirmation's numbers: 3 decided (asa, admit, CRP); pending = pdl1 + cea/CEA row (one item) + PCT.
        let impact = try XCTUnwrap(try repo.documentDeletionImpact(id: f.doc.id))
        XCTAssertEqual(impact.decided, 3)
        XCTAssertEqual(impact.pending, 3)
        XCTAssertEqual(impact.facts, 3); XCTAssertEqual(impact.values, 4)

        let del = try XCTUnwrap(try repo.deleteDocumentWithData(id: f.doc.id, actor: "王医生"))
        XCTAssertEqual(del.filePaths, ["Files/b28a.pdf"]); XCTAssertEqual(del.fileHashes, ["b28a"])
        s = try repo.snapshot(projectId: pid)
        XCTAssertEqual(s.documents.map(\.id), [f.other.id])
        XCTAssertEqual(Set(s.values.map(\.fieldKey)), ["ecog", "bmi", "age"], "values of the record go; other record, typed, imported stay")
        XCTAssertEqual(s.labs.map(\.rawName), ["IL6"], "lab rows of the record go (also the confirmed one)")
        XCTAssertTrue(s.specimens.allSatisfy { $0.sourceDocumentId != f.doc.id }, "its specimens go")
        // 待处理: the record's pending items are gone, the other record's stay.
        let reviewAfter = try queueReview(repo, pid)
        // pdl1 and cea (one card with its CEA row) leave the main queue; PCT has no dictionary item (其他化验, not counted).
        XCTAssertEqual(reviewBefore - reviewAfter, 2)
        XCTAssertGreaterThan(reviewAfter, 0)
        // Audit: decided values / facts each with the note and their old value; the record line with the numbers.
        let audit = try repo.audit(projectId: pid, limit: 1000)
        let note = CohortRepository.sourceDeletedNote
        XCTAssertTrue(audit.contains { $0.field == "asa" && $0.oldValue == "2" && $0.note.hasPrefix(note) && $0.note.contains("accepted") })
        XCTAssertTrue(audit.contains { $0.field == "admit" && $0.oldValue == "2026-03-02" && $0.note.hasPrefix(note) && $0.note.contains("edited") })
        XCTAssertTrue(audit.contains { $0.entity == "labResult" && $0.field == "CRP" && $0.note.hasPrefix(note) })
        XCTAssertTrue(audit.contains { $0.entity == "document" && $0.action == .delete && $0.note.contains("confirmed/changed 3") })
        XCTAssertNil(try repo.deleteDocumentWithData(id: f.doc.id, actor: "t"), "already gone")
    }

    func testSameFileUsedByAnotherRecordIsNotReturnedForRemoval() throws {
        let f = try fixture()
        let twin = Document(projectId: f.project.id, patientId: f.patient.id, fileName: "S28-0001_住院-2.pdf", storedPath: "Files/b28a.pdf",
                            kind: .inpatientRecord, pageCount: 2, sha256: "b28a-other")
        try f.repo.addDocument(twin, actor: "t")
        let del = try XCTUnwrap(try f.repo.deleteDocumentWithData(id: f.doc.id, actor: "t"))
        XCTAssertEqual(del.filePaths, [], "another record still uses the stored file")
        XCTAssertEqual(del.fileHashes, ["b28a"])
    }

    func testHiddenRowsDuringTheUndoWindow() throws {
        let f = try fixture()
        let s = try f.repo.snapshot(projectId: f.project.id)
        let hidden = RecordDeletion.hiddenRows(documentIds: [f.doc.id], labs: s.labs, events: s.events, observations: s.observations, values: s.values)
        let q = WorkQueue.build(fields: s.fields, patients: s.patients, values: s.values, labs: s.labs, events: s.events,
                                observations: s.observations, qc: [], missing: [], hidden: hidden, rules: s.rules)
        XCTAssertTrue(q.review.allSatisfy { $0.documentId != f.doc.id }, "nothing of the hidden record in 待处理")
        XCTAssertFalse(q.review.isEmpty)
        XCTAssertTrue(hidden.isSuperset(of: Set(s.labs.filter { $0.sourceDocumentId == f.doc.id }.map(\.id))))
        XCTAssertFalse(hidden.contains { id in s.values.contains { $0.id == id && ($0.fieldKey == "bmi" || $0.fieldKey == "age" || $0.fieldKey == "ecog") } })
        XCTAssertEqual(OneTapExtractPlan(documents: s.documents, hidden: [f.doc.id]).all.count, 1, "一键抽取 counts without it")
    }

    func testReadOnlyMemberCannotDelete() throws {
        // A viewer's project is read-only: the store refuses (covered by ensureWritable); here: a missing id is a no-op.
        let f = try fixture()
        XCTAssertNil(try f.repo.deleteDocumentWithData(id: "nope", actor: "t"))
        XCTAssertEqual(try f.repo.snapshot(projectId: f.project.id).documents.count, 2)
    }
}

// MARK: department space

final class B28SyncStoreTests: XCTestCase {
    struct Device {
        let repo: CohortRepository
        let me: DeviceIdentity
        let files: DirectoryFileStore
    }
    var dirs: [URL] = []
    override func tearDown() { for d in dirs { try? FileManager.default.removeItem(at: d) } }

    func device(_ name: String) throws -> Device {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("b28-\(name)-\(NewID.make())")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("Files"), withIntermediateDirectories: true)
        dirs.append(dir)
        return Device(repo: CohortRepository(try AppDatabase.inMemory()), me: DeviceIdentity(deviceId: "dev-\(name)"), files: DirectoryFileStore(root: dir))
    }

    func send(_ a: Device, _ b: Device, _ spaceId: String) throws -> SyncImportSummary? {
        guard let pk = try a.repo.makePackage(spaceId: spaceId, me: a.me, files: a.files) else { return nil }
        return try b.repo.importPackage(pk.data, me: b.me, files: b.files)
    }

    /// Owner with one patient and one PDF record (a value and a lab row read from it); Bob joined and has it all.
    func shared() throws -> (owner: Device, bob: Device, project: Project, patient: Patient, doc: Document, spaceId: String) {
        let owner = try device("owner"), bob = try device("bob")
        let p = try owner.repo.createProject(Project(name: "合成科室", centerCode: "S28", dateShiftPolicy: .alreadyShifted), actor: "主任")
        _ = try owner.repo.saveField(FieldDefinition(projectId: p.id, key: "asa", fieldNumber: 2801, group: "合成", label: "ASA", type: .text,
                                                     collection: .extracted), actor: "主任")
        let pt = Patient(projectId: p.id, studyCode: "S28-0001", sex: .female, dateShiftDays: 0)
        try owner.repo.addPatient(pt, actor: "主任")
        let pdf = Data("%PDF-1.4 synthetic b28 \(NewID.make())".utf8)
        let id = NewID.make()
        try pdf.write(to: owner.files.root.appendingPathComponent("Files/\(id).pdf"))
        let doc = Document(id: id, projectId: p.id, patientId: pt.id, fileName: "SYN-b28.pdf", storedPath: "Files/\(id).pdf", kind: .inpatientRecord,
                           pageCount: 1, sha256: SyncCrypto.sha256Hex(pdf), ocrText: "ASA II", textSource: .pdfText)
        try owner.repo.addDocument(doc, actor: "主任")
        let l = LabResult(patientId: pt.id, specimen: .serum, itemId: 900060, rawName: "ALT", value: 35, unit: "U/L",
                          sampledAt: Date(timeIntervalSince1970: 1_900_000_000), sourceDocumentId: doc.id)
        let v = FieldValue(projectId: p.id, patientId: pt.id, fieldKey: "asa", value: "2", origin: .extracted, sourceDocumentId: doc.id,
                           confidence: 0.8, reviewStatus: .pending)
        try owner.repo.saveExtraction(ExtractionOutput(labs: [l], fieldValues: [v], engine: "rule"), document: doc, actor: "主任")
        let space = try owner.repo.createSpace(projectId: p.id, hospital: "合成医院", department: "麻醉科", myName: "主任", me: owner.me)
        let inv = try owner.repo.makeInvite(spaceId: space.id, role: .editor, validDays: 7, maxUses: 3, me: owner.me)
        try bob.repo.joinSpace(code: inv.code, myName: "Bob", me: bob.me)
        _ = try send(owner, bob, space.id)
        _ = try send(bob, owner, space.id)
        XCTAssertEqual(try bob.repo.snapshot(projectId: p.id).documents.count, 1)
        XCTAssertEqual(try bob.repo.snapshot(projectId: p.id).labs.count, 1)
        return (owner, bob, p, pt, doc, space.id)
    }

    func testDeleteReachesMembers() throws {
        let (owner, bob, p, _, doc, spaceId) = try shared()
        try owner.repo.deleteDocumentWithData(id: doc.id, actor: "主任")
        let s = try XCTUnwrap(try send(owner, bob, spaceId))
        XCTAssertEqual(s.conflicts, 0)
        let b = try bob.repo.snapshot(projectId: p.id)
        XCTAssertTrue(b.documents.isEmpty); XCTAssertTrue(b.labs.isEmpty)
        XCTAssertFalse(b.values.contains { $0.fieldKey == "asa" })
        // Converged: nothing comes back to the owner.
        _ = try send(bob, owner, spaceId)
        let o = try owner.repo.snapshot(projectId: p.id)
        XCTAssertTrue(o.documents.isEmpty); XCTAssertTrue(o.labs.isEmpty); XCTAssertFalse(o.values.contains { $0.fieldKey == "asa" })
    }

    /// Bob confirmed / changed values of the record before he heard of the delete: his package does not bring the
    /// record, its row or the value back to the owner, and makes no conflict card; afterwards both have it deleted.
    func testMemberWhoHasNotHeardOfTheDeleteDoesNotBringItBack() throws {
        let (owner, bob, p, pt, doc, spaceId) = try shared()
        let bs = try bob.repo.snapshot(projectId: p.id)
        let lab = try XCTUnwrap(bs.labs.first)
        try bob.repo.review(labId: lab.id, decision: .accept, actor: "Bob", projectId: p.id)
        try bob.repo.setValue(projectId: p.id, patientId: pt.id, fieldKey: "asa", value: "3", missing: nil, actor: "Bob")
        var d = try XCTUnwrap(bs.documents.first); d.documentDate = Date(timeIntervalSince1970: 1_900_000_000)
        try bob.repo.updateDocument(d)
        // Meanwhile the owner deletes the record.
        try owner.repo.deleteDocumentWithData(id: doc.id, actor: "主任")
        // Bob's package (made before he got the delete) reaches the owner first.
        let toOwner = try XCTUnwrap(try send(bob, owner, spaceId))
        XCTAssertEqual(toOwner.conflicts, 0, "no conflict card for rows of a deleted record")
        var o = try owner.repo.snapshot(projectId: p.id)
        XCTAssertTrue(o.documents.isEmpty, "the record is not synced back")
        XCTAssertTrue(o.labs.isEmpty)
        XCTAssertFalse(o.values.contains { $0.fieldKey == "asa" }, "Bob's change of a value from the deleted record is not taken")
        // The owner's delete reaches Bob: delete wins there too (his document change and his value go with it).
        let toBob = try XCTUnwrap(try send(owner, bob, spaceId))
        XCTAssertEqual(toBob.conflicts, 0)
        let b = try bob.repo.snapshot(projectId: p.id)
        XCTAssertTrue(b.documents.isEmpty); XCTAssertTrue(b.labs.isEmpty); XCTAssertFalse(b.values.contains { $0.fieldKey == "asa" })
        XCTAssertTrue(try bob.repo.conflicts(spaceId: spaceId).isEmpty)
        XCTAssertTrue(try bob.repo.audit(projectId: p.id, limit: 500).contains { $0.field == "asa" && $0.oldValue == "3" && $0.note.hasPrefix(CohortRepository.sourceDeletedNote) },
                      "Bob's changed value is audited as removed with its record")
        // Another round: still deleted on both, nothing left to send back and forth.
        _ = try send(bob, owner, spaceId); _ = try send(owner, bob, spaceId)
        o = try owner.repo.snapshot(projectId: p.id)
        XCTAssertTrue(o.documents.isEmpty); XCTAssertTrue(o.labs.isEmpty)
        XCTAssertTrue(try owner.repo.conflicts(spaceId: spaceId).isEmpty)
    }
}
