// b16 store tests (synthetic only): the 59-page complex60 chart (5 admissions, a new 住院号 from admission 3, page 24
// without ID) imported into an empty project → cut into 5 records → none matches anybody (empty project) →
// 用这份病历新建患者 on the first segment (name / sex / birth date confirmed) → the other 4 follow automatically
// (admission 2 by ID + 住院号, admissions 3–5 by the ID fingerprint despite the new 住院号). Origins of the
// segments are stored; a re-import of the same bound PDF is a duplicate. Applying template changes to a project
// with data deprecates, never deletes.

import XCTest
import GRDB
@testable import CohortCore
@testable import CohortStore

final class B16StoreTests: XCTestCase {
    var dirs: [URL] = []
    override func tearDown() { for d in dirs { try? FileManager.default.removeItem(at: d) } }

    func tempDir(_ n: String) throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("b16-\(n)-\(NewID.make())")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        dirs.append(d)
        return d
    }

    /// complex60 page text, read from the core tests' fixture (test targets do not share resources).
    static func complex60() throws -> [[String]] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("CohortCoreTests/Fixtures/b16/complex60_pages.json")
        let obj = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        return try XCTUnwrap(obj?["pages"] as? [[String]])
    }

    func testComplex60SplitNewPatientFromTheFirstSegmentAndTheOtherFourFollow() throws {
        let pages = try Self.complex60()
        let repo = CohortRepository(try AppDatabase.inMemory())
        let project = Project(name: "合成肿瘤队列（空项目）", centerCode: "P", dateShiftPolicy: .applyOnImport)
        try repo.createProject(project, actor: "负责人")
        let vaults = IdentityVaultStore(directory: try tempDir("id"), keyStore: MemoryIdentityKeyStore())
        try vaults.create(projectId: project.id, owner: IdentityAdmin(deviceId: "owner", displayName: "负责人", isOwner: true))
        let linker = IdentityLinker(repository: repo, vaults: vaults, projectId: project.id)

        let split = AdmissionSplitter.split(pages: pages)
        XCTAssertEqual(split.segments.count, 5)
        XCTAssertTrue(split.isCertain)
        let sourceSha = SyncCrypto.sha256Hex(Data("complex60-bound-pdf".utf8))
        let group = NewID.make()
        var docIds: [String] = []
        var origins: [DocumentOrigin] = []
        // The app scrubs labelled identifiers and then every occurrence of the record's own values (all page headers).
        var known = Set<String>()
        for p in pages { known.formUnion(IdentityExtractor.knownValues(lines: Array(p.prefix(8)))) }
        let knownList = known.sorted { $0.count > $1.count }
        for s in split.segments {
            let lines = Array(pages[(s.firstPage - 1)...(s.lastPage - 1)]).flatMap { $0 }
            let doc = Document(projectId: project.id, fileName: "seg\(s.index).pdf", storedPath: "Files/seg\(s.index).pdf", kind: s.kind,
                               pageCount: s.pageCount, sha256: SyncCrypto.sha256Hex(Data("seg-\(s.index)".utf8)),
                               ocrText: lines.map { Deidentifier.scrub($0, known: knownList).text }.joined(separator: "\n"), textSource: .pdfText)
            let added = try repo.addImportedDocument(doc, actor: "负责人", language: "zh-Hans")
            XCTAssertTrue(added.document.fileName.hasPrefix("住院病历_"), added.document.fileName)
            docIds.append(doc.id)
            origins.append(DocumentOrigin(documentId: doc.id, projectId: project.id, groupId: group, sourceSha256: sourceSha,
                                          sourcePageCount: pages.count, firstPage: s.firstPage, lastPage: s.lastPage,
                                          segmentIndex: s.index, segmentCount: split.segments.count, confirmedBy: "auto"))
            let out = try linker.link(documentId: doc.id, probe: try linker.probe(lines: lines), actor: "负责人")
            XCTAssertEqual(out.decision.kind, .inbox, "empty project: nobody to match")
        }
        try repo.saveOrigins(origins, actor: "负责人")
        try linker.rememberSplitGroup(group, documentIds: docIds)
        XCTAssertEqual(try repo.inboxDocuments(projectId: project.id).count, 5)
        XCTAssertEqual(try repo.origin(documentId: docIds[1])?.originalPage(13), 24, "page 13 of admission 2 = 原第 24 页")
        XCTAssertTrue(try repo.sourceHashes(projectId: project.id).contains(sourceSha), "same bound PDF again = duplicate")

        // 用这份病历新建患者 on segment 1 (what the sheet read and the person confirmed).
        let read = IdentityExtractor.extract(lines: Array(pages[0...10]).flatMap { $0 })
        XCTAssertEqual(read.name, "沈建明"); XCTAssertEqual(read.sex, "M"); XCTAssertNotNil(read.nationalId)
        let made = try linker.createPatient(forDocument: docIds[0],
                                            confirmed: .init(name: read.name, sex: .male, birthDate: read.birthDate), actor: "负责人")
        XCTAssertEqual(made.patient.sex, .male)
        XCTAssertEqual(made.patient.birthYear, 1964)
        XCTAssertEqual(Set(made.alsoFiled), Set(docIds.dropFirst()), "the other four follow")
        let docs = try repo.writer.read { db in try Document.filter(keys: docIds).fetchAll(db) }
        XCTAssertEqual(Set(docs.compactMap(\.patientId)), [made.patient.id], "all five segments → one patient")
        XCTAssertTrue(try repo.inboxDocuments(projectId: project.id).isEmpty)
        // Admission 3 (new 住院号 ZY0533091) was filed by the ID fingerprint.
        let audit = try repo.writer.read { db in
            try AuditEntry.filter(Column("entityId") == docIds[2] && Column("field") == "patientId").fetchOne(db)
        }
        XCTAssertEqual(audit.flatMap { LinkageAuditNote.autoBasis($0.note) }, .nationalId)
        // Two admission-number fingerprints and one ID for the patient; no identity value anywhere in the database.
        let row = try XCTUnwrap(try linker.vault().patients[made.patient.id])
        XCTAssertEqual(Set(row.admissions.map(\.fingerprint)).count, 2)
        XCTAssertNotNil(row.nationalId)
        XCTAssertEqual(row.names?.count, 1)
        let dump = try repo.writer.read { db -> String in
            var s = ""
            for t in try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table'") {
                for r in try Row.fetchAll(db, sql: "SELECT * FROM \"\(t)\"") { s += r.description }
            }
            return s
        }
        for v in ["999999196408170536", "ZY0418726", "ZY0533091", "沈建明"] { XCTAssertFalse(dump.contains(v), "\(v) stored") }
        // New admissions wait for a person to confirm (dates shifted), one per segment.
        XCTAssertEqual(try linker.admissionsToConfirm(patientId: made.patient.id).count, 5)
    }

    func testASegmentWithoutAnyFingerprintFollowsItsSibling() throws {
        let pages = try Self.complex60()
        let repo = CohortRepository(try AppDatabase.inMemory())
        let project = Project(name: "合成", centerCode: "P", dateShiftPolicy: .alreadyShifted)
        try repo.createProject(project, actor: "负责人")
        let vaults = IdentityVaultStore(directory: try tempDir("id2"), keyStore: MemoryIdentityKeyStore())
        try vaults.create(projectId: project.id, owner: IdentityAdmin(deviceId: "owner", displayName: "负责人", isOwner: true))
        let linker = IdentityLinker(repository: repo, vaults: vaults, projectId: project.id)
        let first = Array(pages[0...10]).flatMap { $0 }
        let bare = ["合成演示医院", "肿瘤基因检测报告", "样本编号：MP26-0121 报告日期：2026-01-30", "EGFR 19del 持续存在"]
        var ids: [String] = []
        for (i, lines) in [first, bare].enumerated() {
            let doc = Document(projectId: project.id, fileName: "s\(i).pdf", storedPath: "Files/s\(i).pdf", kind: .inpatientRecord, pageCount: 1,
                               sha256: SyncCrypto.sha256Hex(Data("s\(i)".utf8)), ocrText: "", textSource: .pdfText)
            try repo.addDocument(doc, actor: "负责人")
            ids.append(doc.id)
            _ = try linker.link(documentId: doc.id, probe: try linker.probe(lines: lines), actor: "负责人")
        }
        try linker.rememberSplitGroup("g", documentIds: ids)
        let made = try linker.createPatient(forDocument: ids[0], confirmed: .init(name: "沈建明", sex: .male, birthDate: "1964-08-17"), actor: "负责人")
        XCTAssertEqual(made.alsoFiled, [ids[1]])
        let audit = try repo.writer.read { db in try AuditEntry.filter(Column("entityId") == ids[1] && Column("field") == "patientId").fetchOne(db) }
        XCTAssertEqual(audit.flatMap { LinkageAuditNote.autoBasis($0.note) }, .sameSourceFile)
    }

    func testTemplateChangesOnAProjectWithDataDeprecateInsteadOfDelete() throws {
        let repo = CohortRepository(try AppDatabase.inMemory())
        let model = ScriptedTemplateModel()
        let p0 = TemplateDesignPrompt.design(TemplateDesignRequest(description: "肺腺癌 EGFR 靶向耐药队列，看免疫治疗肺炎"))
        let fields = try TemplateDraftParser.parseDesign(model.respond(system: p0.system, user: p0.user)).fields
        let t = TemplateWorkspace(fields: fields, note: "草稿").template(name: "AI 草稿")
        let project = Project(name: "合成 EGFR 队列", centerCode: "E", templateKey: t.id, dateShiftPolicy: .alreadyShifted)
        let inst = t.instantiate(projectId: project.id)
        try repo.createProject(project, fields: inst.fields, rules: inst.rules, qc: inst.qc, actor: "负责人")
        let pt = Patient(projectId: project.id, studyCode: "E-0001", sex: .male, dateShiftDays: 0)
        try repo.addPatient(pt, actor: "负责人")
        try repo.setValue(projectId: project.id, patientId: pt.id, fieldKey: "pdl1_tps", value: "5", missing: nil, actor: "负责人")
        let stored = try repo.snapshot(projectId: project.id).fields
        let p = TemplateDesignPrompt.revise(fields: stored, instruction: "删除 PD-L1 和 ECOG，加上 ASA 分级")
        let (changes, _) = try TemplateDraftParser.parseRevision(model.respond(system: p.system, user: p.user), current: stored)
        let inUse = Set(try stored.map(\.key).filter { try repo.fieldHasData(projectId: project.id, key: $0) })
        XCTAssertEqual(inUse, ["pdl1_tps"])
        for a in TemplateChangeImpact.actions(changes, accepted: Set(changes.map(\.id)), inUse: inUse) {
            switch a {
            case .save(var f): f.projectId = project.id; try repo.saveField(f, actor: "负责人", note: "b16 model change")
            case .deprecate(let k): try repo.deprecateField(projectId: project.id, key: k, note: "b16", replacedBy: nil, actor: "负责人")
            case .delete(let k): try repo.deleteField(projectId: project.id, key: k, actor: "负责人")
            }
        }
        let after = try repo.snapshot(projectId: project.id).fields
        XCTAssertNotNil(after.first { $0.key == "pdl1_tps" }?.deprecatedAt, "field with data deprecated")
        XCTAssertNil(after.first { $0.key == "ecog_ps" }, "empty field deleted")
        XCTAssertNotNil(after.first { $0.key == "asa_class" })
        XCTAssertEqual(try repo.snapshot(projectId: project.id).values.filter { $0.fieldKey == "pdl1_tps" }.count, 1, "value kept")
    }
}
