// b29: deleting a patient — the user's case first (a patient typed in with a name only: no 住院号, 0 %, no record),
// then a patient with records, hand-typed / imported / confirmed values and lab rows; the confirmation's numbers, the
// audit, the files to remove, the undo-window snapshot, the identity table forgetting the name, and the department
// space (the delete reaches members; a member who has not heard of it does not bring the patient back). Synthetic only.
import XCTest
@testable import CohortCore
@testable import CohortStore

final class B29StoreTests: XCTestCase {
    var dirs: [URL] = []
    override func tearDown() { for d in dirs { try? FileManager.default.removeItem(at: d) } }

    private func identity(_ repo: CohortRepository, _ project: Project) throws -> IdentityLinker {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("b29-\(NewID.make())")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        dirs.append(d)
        let vaults = IdentityVaultStore(directory: d, keyStore: MemoryIdentityKeyStore())
        try vaults.create(projectId: project.id, owner: IdentityAdmin(deviceId: "owner", displayName: "负责人", isOwner: true))
        return IdentityLinker(repository: repo, vaults: vaults, projectId: project.id)
    }

    /// The reported case: TEST001-0012 合成, 女, a name and no 住院号, nothing else. It can be deleted; its identity row
    /// (the name) goes from the encrypted table; the other patients and their names stay.
    func testPatientWithNameOnlyNoAdmissionNumberNoRecordsIsDeleted() throws {
        let repo = CohortRepository(try AppDatabase.inMemory())
        let project = Project(name: "合成队列", centerCode: "TEST001", dateShiftPolicy: .alreadyShifted)
        try repo.createProject(project, actor: "负责人")
        let linker = try identity(repo, project)
        let keep = try linker.createPatient(typedNationalId: nil, name: "合成卯", hospitalNumber: "ZY2537690", requireIdentifier: true,
                                            sex: .female, actor: "负责人")
        let gone = try linker.createPatient(typedNationalId: nil, name: "合成王", requireIdentifier: true, sex: .female, actor: "负责人")
        XCTAssertEqual(linker.search("合成王"), [gone.id])
        XCTAssertTrue(gone.sourceRecordId.isEmpty)

        let impact = try XCTUnwrap(try repo.patientDeletionImpact(id: gone.id))
        XCTAssertEqual(impact.documents, 0); XCTAssertEqual(impact.values, 0); XCTAssertEqual(impact.decided, 0)
        XCTAssertEqual(impact.pending, 0); XCTAssertEqual(impact.facts, 0); XCTAssertEqual(impact.studyCode, gone.studyCode)

        let del = try XCTUnwrap(try repo.deletePatientWithData(id: gone.id, actor: "负责人"))
        XCTAssertEqual(del.documentIds, []); XCTAssertEqual(del.filePaths, [])
        let s = try repo.snapshot(projectId: project.id)
        XCTAssertEqual(s.patients.map(\.id), [keep.id])
        XCTAssertNil(try repo.deletePatientWithData(id: gone.id, actor: "负责人"), "already gone")

        // The audit names the research code and the numbers, never the name.
        let audit = try repo.audit(projectId: project.id, limit: 100)
        let line = try XCTUnwrap(audit.first { $0.entity == "patient" && $0.action == .delete })
        XCTAssertEqual(line.field, gone.studyCode)
        XCTAssertTrue(line.note.contains("records 0"))
        XCTAssertFalse(audit.contains { $0.note.contains("合成王") || $0.oldValue.contains("合成王") || ($0.field ?? "").contains("合成王") })

        // Identity: the name goes from the table, the other patient keeps hers.
        XCTAssertEqual(try repo.deletedPatientIds(projectId: project.id), [gone.id])
        let forgot = try linker.forgetDeleted()
        XCTAssertEqual(forgot.patients, 1)
        XCTAssertTrue(linker.search("合成王").isEmpty)
        XCTAssertNil(linker.displays()[gone.id])
        XCTAssertEqual(linker.search("合成卯"), [keep.id])
        XCTAssertEqual(try linker.forgetDeleted().patients, 0, "nothing left to forget")
    }

    /// The table never forgets a patient only because it is not in the database (yet): only known deletes.
    func testIdentityKeepsPatientsNotKnownToBeDeleted() throws {
        let repo = CohortRepository(try AppDatabase.inMemory())
        let project = Project(name: "合成队列", centerCode: "TEST001", dateShiftPolicy: .alreadyShifted)
        try repo.createProject(project, actor: "负责人")
        let linker = try identity(repo, project)
        let p = try linker.createPatient(typedNationalId: nil, name: "合成甲", requireIdentifier: true, actor: "负责人")
        // A delete asked for and undone in its 10-second window is not a delete.
        try repo.logDeleteRequested(projectId: project.id, entity: "patient", entityId: p.id, label: p.studyCode, actor: "负责人")
        XCTAssertEqual(try repo.documentIds(patientId: p.id), [])
        // Simulate a table restored on a device whose database does not have the patient yet.
        try repo.writer.write { db in _ = try Patient.deleteOne(db, key: p.id) }
        XCTAssertTrue(try repo.deletedPatientIds(projectId: project.id).isEmpty)
        XCTAssertEqual(try linker.forgetDeleted().patients, 0)
        XCTAssertEqual(linker.search("合成甲"), [p.id])
    }

    private struct Fixture {
        let repo: CohortRepository
        let project: Project
        let patient: Patient
        let other: Patient
        let doc: Document
        let doc2: Document
        let otherDoc: Document
    }

    private func lab(_ pt: Patient, _ d: Document, _ name: String, _ v: Double, item: Int? = nil) -> LabResult {
        LabResult(patientId: pt.id, specimen: .serum, itemId: item, rawName: name, value: v, unit: "mg/L",
                  sampledAt: Date(timeIntervalSince1970: 1_790_000_000), sourceDocumentId: d.id, sourcePage: 1,
                  method: .rule, confidence: 0.9, valueRaw: Num.text(v))
    }

    private func value(_ p: Project, _ pt: Patient, _ d: Document, _ key: String, _ v: String, fact: String? = nil) -> FieldValue {
        FieldValue(projectId: p.id, patientId: pt.id, fieldKey: key, value: v, origin: .extracted, sourceFactId: fact,
                   sourceDocumentId: d.id, confidence: 0.8, reviewStatus: .pending)
    }

    /// Patient S29-0001 with two records (one extracted with confirmed / changed / pending values and lab rows, one
    /// with a pending value), a hand-typed BMI and an imported age; patient S29-0002 with a record of her own.
    private func fixture() throws -> Fixture {
        let repo = CohortRepository(try AppDatabase.inMemory())
        let p = try repo.createProject(Project(name: "合成", centerCode: "S29", dateShiftPolicy: .alreadyShifted), actor: "t")
        for (i, k) in ["asa", "admit", "pdl1", "ecog", "bmi", "age"].enumerated() {
            _ = try repo.saveField(FieldDefinition(projectId: p.id, key: k, fieldNumber: 2901 + i, group: "合成", label: k, type: .text,
                                                   collection: .extracted), actor: "t")
        }
        _ = try repo.saveField(FieldDefinition(projectId: p.id, key: "cea", fieldNumber: 2999, group: "检验", label: "CEA", type: .number,
                                               unit: "ng/mL", collection: .extracted, labItemId: 900001), actor: "t")
        let pt = Patient(projectId: p.id, studyCode: "S29-0001", dateShiftDays: 0)
        let other = Patient(projectId: p.id, studyCode: "S29-0002", sex: .female, dateShiftDays: 0)
        try repo.addPatient(pt, actor: "t"); try repo.addPatient(other, actor: "t")
        let d = Document(projectId: p.id, patientId: pt.id, fileName: "S29-0001_住院.pdf", storedPath: "Files/b29a.pdf", kind: .inpatientRecord,
                         pageCount: 2, sha256: "b29a")
        let d2 = Document(projectId: p.id, patientId: pt.id, fileName: "S29-0001_出院.pdf", storedPath: "Files/b29b.pdf", kind: .dischargeSummary,
                          pageCount: 1, sha256: "b29b")
        let od = Document(projectId: p.id, patientId: other.id, fileName: "S29-0002_住院.pdf", storedPath: "Files/b29c.pdf", kind: .inpatientRecord,
                          pageCount: 1, sha256: "b29c")
        for x in [d, d2, od] { try repo.addDocument(x, actor: "t") }
        var cea = lab(pt, d, "癌胚抗原(CEA)", 6.1, item: 900001); cea.unit = "ng/mL"
        try repo.saveExtraction(ExtractionOutput(labs: [cea, lab(pt, d, "CRP", 8.2), lab(pt, d, "PCT", 0.4)],
                                                 fieldValues: [value(p, pt, d, "asa", "2"), value(p, pt, d, "admit", "2026-03-01"),
                                                               value(p, pt, d, "pdl1", "30"), value(p, pt, d, "cea", "6.1", fact: cea.id)], engine: "rule"),
                                document: d, actor: "t")
        try repo.saveExtraction(ExtractionOutput(labs: [lab(pt, d2, "IL6", 12)], fieldValues: [value(p, pt, d2, "ecog", "1")], engine: "rule"),
                                document: d2, actor: "t")
        try repo.saveExtraction(ExtractionOutput(labs: [lab(other, od, "CRP", 3.3)], fieldValues: [value(p, other, od, "asa", "1")], engine: "rule"),
                                document: od, actor: "t")
        try repo.setValue(projectId: p.id, patientId: pt.id, fieldKey: "bmi", value: "23.4", missing: nil, actor: "王医生")
        try repo.importTable(ImportResult(newPatients: [], values: [FieldValue(projectId: p.id, patientId: pt.id, fieldKey: "age", value: "61",
                                                                               origin: .imported, confidence: 1, reviewStatus: .accepted)],
                                          issues: [], rowsRead: 1), projectId: p.id, source: "合成.xlsx", actor: "t")
        let s = try repo.snapshot(projectId: p.id)
        let asa = try XCTUnwrap(s.values.first { $0.fieldKey == "asa" && $0.patientId == pt.id })
        let crp = try XCTUnwrap(s.labs.first { $0.rawName == "CRP" && $0.patientId == pt.id })
        try repo.confirmReview([.value(asa.id), .lab(crp.id)], projectId: p.id, actor: "王医生", sawOriginal: true, batch: false)
        try repo.setValue(projectId: p.id, patientId: pt.id, fieldKey: "admit", value: "2026-03-02", missing: nil, actor: "王医生")
        return Fixture(repo: repo, project: p, patient: pt, other: other, doc: d, doc2: d2, otherDoc: od)
    }

    func testPatientGoesWithRecordsValuesAndFactsAndTheAuditSaysSo() throws {
        let f = try fixture()
        let repo = f.repo, pid = f.project.id
        // Confirmation: 2 records; decided = asa, admit, bmi, age + CRP row = 5; pending = pdl1, cea (+ its row), ecog,
        // PCT, IL6 = 5; facts 4 (CEA, CRP, PCT, IL6); values 7.
        let impact = try XCTUnwrap(try repo.patientDeletionImpact(id: f.patient.id))
        XCTAssertEqual(impact.documents, 2)
        XCTAssertEqual(impact.decided, 5)
        XCTAssertEqual(impact.pending, 5)
        XCTAssertEqual(impact.facts, 4); XCTAssertEqual(impact.values, 7)

        let del = try XCTUnwrap(try repo.deletePatientWithData(id: f.patient.id, actor: "王医生"))
        XCTAssertEqual(Set(del.documentIds), [f.doc.id, f.doc2.id])
        XCTAssertEqual(Set(del.filePaths), ["Files/b29a.pdf", "Files/b29b.pdf"])
        XCTAssertEqual(Set(del.fileHashes), ["b29a", "b29b"])
        let s = try repo.snapshot(projectId: pid)
        XCTAssertEqual(s.patients.map(\.id), [f.other.id])
        XCTAssertEqual(s.documents.map(\.id), [f.otherDoc.id], "the other patient's record stays")
        XCTAssertTrue(s.values.allSatisfy { $0.patientId == f.other.id })
        XCTAssertEqual(s.values.map(\.fieldKey), ["asa"])
        XCTAssertEqual(s.labs.map(\.rawName), ["CRP"]); XCTAssertEqual(s.labs.first?.patientId, f.other.id)
        XCTAssertTrue(s.encounters.allSatisfy { $0.patientId == f.other.id })
        XCTAssertTrue(s.specimens.allSatisfy { $0.patientId == f.other.id })

        let audit = try repo.audit(projectId: pid, limit: 1000)
        let pnote = CohortRepository.patientDeletedNote, rnote = CohortRepository.sourceDeletedNote
        XCTAssertTrue(audit.contains { $0.field == "bmi" && $0.oldValue == "23.4" && $0.note.hasPrefix(pnote) }, "typed value audited")
        XCTAssertTrue(audit.contains { $0.field == "age" && $0.oldValue == "61" && $0.note.hasPrefix(pnote) }, "imported value audited")
        XCTAssertTrue(audit.contains { $0.field == "asa" && $0.oldValue == "2" && $0.note.hasPrefix(rnote) }, "record values as in b28")
        XCTAssertTrue(audit.contains { $0.entity == "labResult" && $0.field == "CRP" && $0.note.hasPrefix(rnote) })
        XCTAssertEqual(audit.filter { $0.entity == "document" && $0.action == .delete }.count, 2)
        XCTAssertTrue(audit.contains { $0.entity == "patient" && $0.action == .delete && $0.field == "S29-0001"
            && $0.note.contains("records 2") && $0.note.contains("confirmed/changed 5") })
        XCTAssertEqual(try repo.deletedDocumentIds(projectId: pid), [f.doc.id, f.doc2.id])
    }

    func testSharedFileIsKept() throws {
        let f = try fixture()
        let twin = Document(projectId: f.project.id, patientId: f.other.id, fileName: "copy.pdf", storedPath: "Files/b29a.pdf",
                            kind: .inpatientRecord, pageCount: 2, sha256: "b29a-copy")
        try f.repo.addDocument(twin, actor: "t")
        let del = try XCTUnwrap(try f.repo.deletePatientWithData(id: f.patient.id, actor: "t"))
        XCTAssertEqual(del.filePaths, ["Files/b29b.pdf"], "another record still uses b29a.pdf")
    }

    /// The 10-second undo window: the snapshot without the patient — the list, 待处理 and 一键抽取 leave them out.
    func testSnapshotHidesThePatientDuringTheUndoWindow() throws {
        let f = try fixture()
        let s = try f.repo.snapshot(projectId: f.project.id)
        let h = s.hidingPatients([f.patient.id])
        XCTAssertEqual(h.patients.map(\.id), [f.other.id])
        XCTAssertEqual(h.documents.map(\.id), [f.otherDoc.id])
        XCTAssertTrue(h.values.allSatisfy { $0.patientId == f.other.id })
        XCTAssertTrue(h.labs.allSatisfy { $0.patientId == f.other.id })
        let q = WorkQueue.build(fields: h.fields, patients: h.patients, values: h.values, labs: h.labs, events: h.events,
                                observations: h.observations, qc: [], missing: [], rules: h.rules)
        XCTAssertTrue(q.review.allSatisfy { $0.patientId == f.other.id })
        XCTAssertEqual(s.hidingPatients([]).patients.count, 2)
        XCTAssertEqual(s.hidingPatients(["nope"]).patients.count, 2)
    }

    func testVaultForgetsRecordsOfTheDeletedPatient() throws {
        var v = IdentityVault(projectId: "p", owner: IdentityAdmin(deviceId: "o", displayName: "o", isOwner: true))
        v.rememberOriginalName(documentId: "d1", name: "合成王_入院记录.pdf")
        v.rememberOriginalName(documentId: "d2", name: "合成卯_入院记录.pdf")
        v.processed["d1"] = "auto"
        v.rememberSplitGroup("g", documentIds: ["d1", "d3"])
        XCTAssertEqual(v.forgetDocuments(["d1"]), 1)
        XCTAssertNil(v.originalName(documentId: "d1")); XCTAssertNil(v.processed["d1"])
        XCTAssertEqual(v.originalName(documentId: "d2"), "合成卯_入院记录.pdf")
        XCTAssertEqual(v.splitGroups?["g"], ["d3"])
    }
}

// MARK: department space

final class B29SyncStoreTests: XCTestCase {
    struct Device {
        let repo: CohortRepository
        let me: DeviceIdentity
        let files: DirectoryFileStore
    }
    var dirs: [URL] = []
    override func tearDown() { for d in dirs { try? FileManager.default.removeItem(at: d) } }

    func device(_ name: String) throws -> Device {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("b29-\(name)-\(NewID.make())")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("Files"), withIntermediateDirectories: true)
        dirs.append(dir)
        return Device(repo: CohortRepository(try AppDatabase.inMemory()), me: DeviceIdentity(deviceId: "dev-\(name)"), files: DirectoryFileStore(root: dir))
    }

    func send(_ a: Device, _ b: Device, _ spaceId: String) throws -> SyncImportSummary? {
        guard let pk = try a.repo.makePackage(spaceId: spaceId, me: a.me, files: a.files) else { return nil }
        return try b.repo.importPackage(pk.data, me: b.me, files: b.files)
    }

    /// Owner with two patients: S29-0001 (a PDF record, a value and a lab row read from it, a typed value) and
    /// S29-0002 (nothing — like the reported patient). Bob joined and has it all.
    func shared() throws -> (owner: Device, bob: Device, project: Project, patient: Patient, empty: Patient, spaceId: String) {
        let owner = try device("owner"), bob = try device("bob")
        let p = try owner.repo.createProject(Project(name: "合成科室", centerCode: "S29", dateShiftPolicy: .alreadyShifted), actor: "主任")
        for (i, k) in ["asa", "bmi"].enumerated() {
            _ = try owner.repo.saveField(FieldDefinition(projectId: p.id, key: k, fieldNumber: 2901 + i, group: "合成", label: k, type: .text,
                                                         collection: .extracted), actor: "主任")
        }
        let pt = Patient(projectId: p.id, studyCode: "S29-0001", sex: .female, dateShiftDays: 0)
        let empty = Patient(projectId: p.id, studyCode: "S29-0002", sex: .female, dateShiftDays: 0)
        try owner.repo.addPatient(pt, actor: "主任"); try owner.repo.addPatient(empty, actor: "主任")
        let pdf = Data("%PDF-1.4 synthetic b29 \(NewID.make())".utf8)
        let id = NewID.make()
        try pdf.write(to: owner.files.root.appendingPathComponent("Files/\(id).pdf"))
        let doc = Document(id: id, projectId: p.id, patientId: pt.id, fileName: "SYN-b29.pdf", storedPath: "Files/\(id).pdf", kind: .inpatientRecord,
                           pageCount: 1, sha256: SyncCrypto.sha256Hex(pdf), ocrText: "ASA II", textSource: .pdfText)
        try owner.repo.addDocument(doc, actor: "主任")
        let l = LabResult(patientId: pt.id, specimen: .serum, itemId: 900060, rawName: "ALT", value: 35, unit: "U/L",
                          sampledAt: Date(timeIntervalSince1970: 1_900_000_000), sourceDocumentId: doc.id)
        let v = FieldValue(projectId: p.id, patientId: pt.id, fieldKey: "asa", value: "2", origin: .extracted, sourceDocumentId: doc.id,
                           confidence: 0.8, reviewStatus: .pending)
        try owner.repo.saveExtraction(ExtractionOutput(labs: [l], fieldValues: [v], engine: "rule"), document: doc, actor: "主任")
        try owner.repo.setValue(projectId: p.id, patientId: pt.id, fieldKey: "bmi", value: "22.0", missing: nil, actor: "主任")
        let space = try owner.repo.createSpace(projectId: p.id, hospital: "合成医院", department: "麻醉科", myName: "主任", me: owner.me)
        let inv = try owner.repo.makeInvite(spaceId: space.id, role: .editor, validDays: 7, maxUses: 3, me: owner.me)
        try bob.repo.joinSpace(code: inv.code, myName: "Bob", me: bob.me)
        _ = try send(owner, bob, space.id)
        _ = try send(bob, owner, space.id)
        let b = try bob.repo.snapshot(projectId: p.id)
        XCTAssertEqual(b.patients.count, 2); XCTAssertEqual(b.documents.count, 1); XCTAssertEqual(b.labs.count, 1)
        return (owner, bob, p, pt, empty, space.id)
    }

    func testPatientDeleteReachesMembers() throws {
        let (owner, bob, p, pt, empty, spaceId) = try shared()
        try owner.repo.deletePatientWithData(id: pt.id, actor: "主任")
        try owner.repo.deletePatientWithData(id: empty.id, actor: "主任")
        let s = try XCTUnwrap(try send(owner, bob, spaceId))
        XCTAssertEqual(s.conflicts, 0)
        XCTAssertEqual(Set(s.deletedPatientIds), [pt.id, empty.id])
        let b = try bob.repo.snapshot(projectId: p.id)
        XCTAssertTrue(b.patients.isEmpty); XCTAssertTrue(b.documents.isEmpty); XCTAssertTrue(b.labs.isEmpty); XCTAssertTrue(b.values.isEmpty)
        XCTAssertEqual(try bob.repo.deletedPatientIds(projectId: p.id), [pt.id, empty.id], "Bob's identity table can forget them too")
        _ = try send(bob, owner, spaceId)
        let o = try owner.repo.snapshot(projectId: p.id)
        XCTAssertTrue(o.patients.isEmpty); XCTAssertTrue(o.documents.isEmpty); XCTAssertTrue(o.values.isEmpty)
        XCTAssertTrue(try owner.repo.conflicts(spaceId: spaceId).isEmpty)
    }

    /// Bob changed the patient and her values before he heard of the delete: his package does not bring her back to
    /// the owner and makes no conflict card; then the delete reaches Bob and wins there too (audited).
    func testMemberWhoHasNotHeardOfTheDeleteDoesNotBringThePatientBack() throws {
        let (owner, bob, p, pt, _, spaceId) = try shared()
        let bs = try bob.repo.snapshot(projectId: p.id)
        let lab = try XCTUnwrap(bs.labs.first)
        try bob.repo.review(labId: lab.id, decision: .accept, actor: "Bob", projectId: p.id)
        try bob.repo.setValue(projectId: p.id, patientId: pt.id, fieldKey: "bmi", value: "24.1", missing: nil, actor: "Bob")
        var bp = try XCTUnwrap(bs.patients.first { $0.id == pt.id }); bp.birthYear = 1961
        try bob.repo.writer.write { db in try bp.update(db) }
        // Meanwhile the owner deletes the patient.
        try owner.repo.deletePatientWithData(id: pt.id, actor: "主任")
        let toOwner = try XCTUnwrap(try send(bob, owner, spaceId))
        XCTAssertEqual(toOwner.conflicts, 0, "no conflict card for a deleted patient")
        var o = try owner.repo.snapshot(projectId: p.id)
        XCTAssertFalse(o.patients.contains { $0.id == pt.id }, "the patient is not synced back")
        XCTAssertTrue(o.documents.isEmpty); XCTAssertTrue(o.labs.isEmpty)
        XCTAssertFalse(o.values.contains { $0.patientId == pt.id })
        let toBob = try XCTUnwrap(try send(owner, bob, spaceId))
        XCTAssertEqual(toBob.conflicts, 0)
        let b = try bob.repo.snapshot(projectId: p.id)
        XCTAssertFalse(b.patients.contains { $0.id == pt.id }); XCTAssertTrue(b.documents.isEmpty); XCTAssertTrue(b.labs.isEmpty)
        XCTAssertFalse(b.values.contains { $0.patientId == pt.id })
        XCTAssertTrue(try bob.repo.conflicts(spaceId: spaceId).isEmpty)
        XCTAssertTrue(try bob.repo.audit(projectId: p.id, limit: 500).contains { $0.field == "bmi" && $0.oldValue == "24.1" && $0.note.hasPrefix(CohortRepository.patientDeletedNote) },
                      "Bob's changed value is audited as removed with the patient")
        _ = try send(bob, owner, spaceId); _ = try send(owner, bob, spaceId)
        o = try owner.repo.snapshot(projectId: p.id)
        XCTAssertFalse(o.patients.contains { $0.id == pt.id })
        XCTAssertEqual(o.patients.count, 1, "the other patient stays")
        XCTAssertTrue(try owner.repo.conflicts(spaceId: spaceId).isEmpty)
    }
}
