// b20 (audit A4, user 2026-12-18 06:50): 新增患者 with 姓名 + 住院号. Both live only in this device's encrypted identity
// table (fingerprints + the values for its own screens); both find the patient; a later record with the same 住院号 and
// name is filed to the patient by itself. Synthetic data only.

import XCTest
import GRDB
@testable import CohortCore
@testable import CohortStore

final class B20IdentityStoreTests: XCTestCase {
    var dirs: [URL] = []
    override func tearDown() { for d in dirs { try? FileManager.default.removeItem(at: d) } }

    func setUp(_ n: String) throws -> (CohortRepository, IdentityLinker, Project) {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("b20-\(n)-\(NewID.make())")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        dirs.append(d)
        let repo = CohortRepository(try AppDatabase.inMemory())
        let project = Project(name: "合成呼吸科队列", centerCode: "R", dateShiftPolicy: .applyOnImport)
        try repo.createProject(project, actor: "负责人")
        let vaults = IdentityVaultStore(directory: d, keyStore: MemoryIdentityKeyStore())
        try vaults.create(projectId: project.id, owner: IdentityAdmin(deviceId: "owner", displayName: "负责人", isOwner: true))
        return (repo, IdentityLinker(repository: repo, vaults: vaults, projectId: project.id), project)
    }

    func testNameAndAdmissionNumberAreSearchableAndFileTheNextRecord() throws {
        let (repo, linker, project) = try setUp("a")
        XCTAssertThrowsError(try linker.createPatient(typedNationalId: nil, requireIdentifier: true, actor: "负责人")) { e in
            XCTAssertEqual(e as? IdentityLinker.TypedIdError, .noIdentifier)
        }
        let p = try linker.createPatient(typedNationalId: nil, name: "测试甲", hospitalNumber: "ZY2026001", requireIdentifier: true,
                                         sex: .male, birthYear: .some(1950), actor: "负责人")
        XCTAssertEqual(linker.search("测试甲"), [p.id])
        XCTAssertEqual(linker.search("zy2026001"), [p.id], "case and spaces ignored")
        XCTAssertEqual(linker.search("2026001"), [p.id])
        XCTAssertEqual(linker.displays()[p.id]?.name, "测试甲")
        // Only a name: allowed, searchable.
        let q = try linker.createPatient(typedNationalId: nil, name: "测试乙", requireIdentifier: true, actor: "负责人")
        XCTAssertEqual(linker.search("测试乙"), [q.id])
        // The same 住院号 again: refused.
        XCTAssertThrowsError(try linker.createPatient(typedNationalId: nil, name: "测试丙", hospitalNumber: "ZY2026001", requireIdentifier: true,
                                                      actor: "负责人")) { e in
            XCTAssertEqual(e as? IdentityLinker.TypedIdError, .admissionNumberTaken(studyCode: p.studyCode))
        }
        // Nothing of it in the research database.
        let dump = try repo.writer.read { db in try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type='table'") }
        for table in dump {
            let rows = try repo.writer.read { db in try Row.fetchAll(db, sql: "SELECT * FROM \"\(table)\"") }
            let text = rows.map { $0.description }.joined()
            XCTAssertFalse(text.contains("测试甲"), "name in \(table)")
            XCTAssertFalse(text.contains("ZY2026001"), "number in \(table)")
        }
        // A record of a later stay with the same 住院号 and name → filed to the patient automatically.
        let lines = ["合成人民医院 入院记录（SYNTHETIC）", "姓名：测试甲  性别：男  年龄：76岁", "住院号：ZY2026001", "入院日期：2026-11-02 09:30",
                     "主诉：反复咳嗽咳痰 10 年，加重 3 天", "初步诊断：慢阻肺急性加重（合成）"]
        let doc = Document(projectId: project.id, fileName: "adm.pdf", storedPath: "Files/adm.pdf", kind: .admissionNote, pageCount: 1,
                           sha256: SyncCrypto.sha256Hex(Data("b20-adm".utf8)), ocrText: "主诉：反复咳嗽咳痰", textSource: .pdfText)
        _ = try repo.addImportedDocument(doc, actor: "负责人", language: "zh-Hans")
        let out = try linker.link(documentId: doc.id, probe: try linker.probe(lines: lines), actor: "负责人")
        XCTAssertEqual(out.decision.kind, .automatic, "\(out.decision)")
        XCTAssertEqual(out.decision.basis, .admissionNumber)
        XCTAssertEqual(try repo.writer.read { try Document.fetchOne($0, key: doc.id) }?.patientId, p.id)
        // A different name with that number stays a suggestion.
        let other = ["姓名：别人  性别：男", "住院号：ZY2026001"]
        XCTAssertNotEqual(LinkageMatcher.decide(try linker.probe(lines: other), vault: try linker.vault()).kind, .automatic)
    }
}
