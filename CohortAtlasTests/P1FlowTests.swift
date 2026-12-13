// P1 end to end inside the app process (b6): the same code paths the screens call — new project from the
// perioperative template, field editor (add / edit / deprecate), synonym + re-extraction of a synthetic PDF
// (PDFKit text layer → rule engine), Codebook export, template JSON export → import round trip — plus the P2
// Multipeer channel framing and the department-space flow through AppModel. Synthetic data only.

import XCTest
import PDFKit
@preconcurrency import MultipeerConnectivity
@testable import CohortAtlas
import CohortCore
import CohortStore

@MainActor
final class P1FlowTests: XCTestCase {
    func model() -> AppModel { AppModel(preview: false) }

    func perioperative() throws -> ProjectTemplate { try XCTUnwrap(TemplateLibrary.builtIn(id: TemplateLibrary.periopId)) }

    func testNewProjectFromPerioperativeTemplate() throws {
        let m = model()
        let t = try perioperative()
        let p = m.createProject(from: t, name: "围术期测试", centerCode: "a01", ethics: "SYN-ETH-1", policy: .applyOnImport)
        XCTAssertNil(m.errorMessage)
        let s = try XCTUnwrap(m.snapshot)
        XCTAssertEqual(s.project.id, p.id); XCTAssertEqual(s.project.centerCode, "A01"); XCTAssertEqual(s.project.templateKey, t.id)
        XCTAssertEqual(s.fields.count, t.fields.count); XCTAssertEqual(s.fields.count, 27)
        XCTAssertEqual(s.rules.count, 10)
        XCTAssertEqual(Set(s.fields.map(\.fieldNumber)), Set(t.fields.map(\.fieldNumber)), "template Field IDs kept")
        XCTAssertTrue(s.fields.contains { $0.key == "asa" || $0.label.contains("ASA") })
        XCTAssertEqual(m.section, .overview)
    }

    func testFieldAddEditDeprecateRestore() throws {
        let m = model()
        m.createProject(from: try perioperative(), name: "字段", centerCode: "B", ethics: "", policy: .alreadyShifted)
        let repo = try XCTUnwrap(m.repository), pid = try XCTUnwrap(m.project?.id)
        let number = try repo.nextFieldNumber(projectId: pid)
        var f = FieldDefinition(projectId: pid, key: "syn_lactate", fieldNumber: number, label: "乳酸", labelEn: "Lactate", type: .number, unit: "mmol/L",
                                minValue: 0, maxValue: 30, extractionHint: "动脉血气")
        f = try repo.saveField(f, actor: "test")
        m.reload()
        XCTAssertEqual(m.field("syn_lactate")?.fieldNumber, number)
        // Edit: new revision, Field ID unchanged.
        f.labels = ["ja": "乳酸", "de": "Laktat"]; f.maxValue = 25
        f = try repo.saveField(f, actor: "test", note: "range")
        XCTAssertEqual(f.revision, 2); XCTAssertEqual(f.fieldNumber, number)
        XCTAssertEqual(try repo.fieldRevisions(projectId: pid, fieldId: f.id).count, 2)
        XCTAssertEqual(f.label(for: "de"), "Laktat")
        // With a value it cannot be deleted, only deprecated; deprecated fields leave the missing dashboard.
        let pt = Patient(projectId: pid, studyCode: "B-0001", dateShiftDays: 0)
        try repo.addPatient(pt, actor: "test")
        try repo.setValue(projectId: pid, patientId: pt.id, fieldKey: "syn_lactate", value: "2.1", missing: nil, actor: "test")
        XCTAssertThrowsError(try repo.deleteField(projectId: pid, key: "syn_lactate", actor: "test"))
        m.perform({ try $0.deprecateField(projectId: pid, key: "syn_lactate", note: "replaced", replacedBy: nil, actor: "test") })
        XCTAssertEqual(m.field("syn_lactate")?.isDeprecated, true)
        XCTAssertFalse(m.missingStats.contains { $0.fieldKey == "syn_lactate" })
        XCTAssertEqual(m.values(patientId: pt.id).first { $0.fieldKey == "syn_lactate" }?.value, "2.1", "values kept")
        m.perform({ try $0.restoreField(projectId: pid, key: "syn_lactate", actor: "test") })
        XCTAssertEqual(m.field("syn_lactate")?.isDeprecated, false)
        XCTAssertTrue(m.missingStats.contains { $0.fieldKey == "syn_lactate" })
    }

    /// A synthetic lab report with a name the dictionary does not know; a synonym makes the re-extraction map it.
    func testSynonymThenReExtractMatchesSyntheticReport() async throws {
        let m = model()
        m.createProject(from: try perioperative(), name: "同义词", centerCode: "S", ethics: "", policy: .alreadyShifted)
        let repo = try XCTUnwrap(m.repository), pid = try XCTUnwrap(m.project?.id)
        let pt = Patient(projectId: pid, studyCode: "S-0001", dateShiftDays: 0)
        try repo.addPatient(pt, actor: "test")
        let term = "丙氨酸转氨测定酶"
        let report = DemoReport(fileName: "syn_liver.pdf", title: "OiOi 演示医院 检验报告单", lines: [
            "示例 · 合成数据 · 非真实患者 / SYNTHETIC DEMO — NOT A REAL PATIENT",
            "研究编号: S-0001    科室: 麻醉科    标本类型: 血清",
            "采样时间: 2031-05-02 07:40    报告时间: 2031-05-02 11:12",
            "No  项目              结果      单位     参考范围",
            "1   \(term)          88 ↑      U/L      9-50",
            "2   白蛋白            41.2      g/L      40-55",
        ], patientIndex: 1)
        let imported = try await DocumentPipeline.store(pdfData: DemoPDF.render(report), fileName: report.fileName, projectId: pid, patientId: pt.id)
        try repo.addDocument(imported.document, actor: "test")
        m.reload()
        let doc = try XCTUnwrap(m.snapshot?.documents.first)
        func extract() async throws -> [LabResult] {
            let s = try XCTUnwrap(m.snapshot)
            let r = try await ExtractionRunner.run(document: doc, project: s, dictionary: m.labDictionary, useModel: false)
            try repo.saveExtraction(r.output, document: doc, actor: "test", run: r.run)
            m.reload()
            return m.snapshot?.labs ?? []
        }
        let before = try await extract()
        let row = try XCTUnwrap(before.first { $0.rawName.contains(term) }, "the unknown row is still read: \(before.map(\.rawName))")
        XCTAssertNil(row.itemId)
        XCTAssertTrue(before.contains { $0.itemId != nil }, "albumin maps without help")
        try repo.saveSynonym(SynonymEntry(kind: .labItem, term: term, target: "900060", note: "test"))
        m.reload()
        let after = try await extract()
        XCTAssertEqual(after.first { $0.rawName.contains(term) }?.itemId, 900060)
        XCTAssertEqual(after.filter { $0.rawName.contains(term) }.count, 1, "re-extraction replaces, no duplicate")
        try repo.deleteSynonym(id: try XCTUnwrap(try repo.synonymTable().entries.first { $0.term == term }?.id))
    }

    func testCodebookExportIsNotEmpty() throws {
        let m = model()
        m.createProject(from: try perioperative(), name: "Codebook", centerCode: "C", ethics: "", policy: .alreadyShifted)
        let s = try XCTUnwrap(m.snapshot)
        let url = try CodebookExport.make(snapshot: s, dictionary: m.labDictionary)
        let entries = try Zip.read(Data(contentsOf: url))
        let md = try XCTUnwrap(entries.first { $0.name.hasSuffix("codebook.md") })
        let csv = try XCTUnwrap(entries.first { $0.name.hasSuffix("codebook.csv") })
        XCTAssertGreaterThan(md.data.count, 1000)
        let rows = CSV.parse(String(decoding: csv.data, as: UTF8.self).replacingOccurrences(of: "\u{FEFF}", with: ""), delimiter: ",").filter { !$0.allSatisfy(\.isEmpty) }
        XCTAssertEqual(rows.count, s.fields.count + 1)
        XCTAssertTrue(String(decoding: md.data, as: UTF8.self).contains("F"))
    }

    func testTemplateJSONExportImportRoundTrip() throws {
        let m = model()
        m.createProject(from: try perioperative(), name: "模板来源", centerCode: "T", ethics: "", policy: .alreadyShifted)
        let repo = try XCTUnwrap(m.repository), pid = try XCTUnwrap(m.project?.id)
        try repo.saveSynonym(SynonymEntry(kind: .drug, term: "合成药名X", target: "丙泊酚", note: "t"))
        let t = try repo.template(fromProject: pid, name: "我的围术期", summary: "s", appVersion: m.appVersion)
        let url = try TemplateIO.exportFile(t)
        let back = try TemplateIO.importData(Data(contentsOf: url), repository: repo)
        XCTAssertEqual(back.source, .imported)
        XCTAssertTrue(try repo.storedTemplates().contains { $0.id == back.id })
        let p2 = m.createProject(from: back, name: "从模板新建", centerCode: "T2", ethics: "", policy: .alreadyShifted)
        let a = try repo.snapshot(projectId: pid), b = try repo.snapshot(projectId: p2.id)
        XCTAssertEqual(b.fields.map(\.key), a.fields.map(\.key))
        XCTAssertEqual(b.fields.map(\.fieldNumber), a.fields.map(\.fieldNumber))
        XCTAssertEqual(b.rules.count, a.rules.count)
        // A bundled template imported again becomes a copy with its own id.
        let copy = try TemplateIO.importData(try perioperative().json(), repository: repo)
        XCTAssertNotEqual(copy.id, TemplateLibrary.periopId)
        XCTAssertThrowsError(try TemplateIO.importData(Data("{\"schema\":\"x\"}".utf8), repository: repo))
    }

    /// Every P2 string exists in every language (the String Catalog check runs on CI too).
    func testSharingStringsInEveryLanguage() throws {
        let before = AppLanguage.shared.selection
        defer { AppLanguage.shared.select(before) }
        for code in AppLanguages.all {
            AppLanguage.shared.select(code)
            for key in ["section.sharing", "space.create", "space.join", "nearby.toggle", "sync.export", "center.export", "conflict.keepMine"] {
                XCTAssertNotEqual(L(key), key, "\(code): \(key)")
            }
            XCTAssertFalse(LF("sync.summary", 1, 2, 3, 4, 5, 6, 7).contains("%"))
        }
        let info = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "NSBonjourServices") as? [String])
        XCTAssertTrue(info.contains("_\(NearbySyncService.serviceType)._tcp"))
        XCTAssertNotNil(Bundle.main.object(forInfoDictionaryKey: "NSLocalNetworkUsageDescription"))
    }

    /// Multipeer frames arriving out of order are handed to the exchange in order.
    func testMultipeerChannelOrdersFrames() async throws {
        let me = MCPeerID(displayName: "ca-test-a"), peer = MCPeerID(displayName: "ca-test-b")
        let ch = MultipeerChannel(session: MCSession(peer: me), peer: peer)
        func frame(_ seq: UInt64, _ s: String) -> Data { var b = seq.bigEndian; var d = Data(bytes: &b, count: 8); d.append(Data(s.utf8)); return d }
        ch.deliverFramed(frame(1, "second"))
        ch.deliverFramed(frame(0, "first"))
        let a = try await ch.receive(), b = try await ch.receive()
        XCTAssertEqual(String(decoding: a, as: UTF8.self), "first"); XCTAssertEqual(String(decoding: b, as: UTF8.self), "second")
        ch.fail(NearbySyncError.timeout)
        do { _ = try await ch.receive(); XCTFail() } catch {}
    }

    /// Department space through the app model: create, invite, a second device joins and imports the package.
    func testSpaceCreateInviteJoinImportThroughAppModel() throws {
        let owner = model()
        owner.createProject(from: try perioperative(), name: "共享项目", centerCode: "D", ethics: "", policy: .alreadyShifted)
        let repo = try XCTUnwrap(owner.repository), pid = try XCTUnwrap(owner.project?.id)
        try repo.addPatient(Patient(projectId: pid, studyCode: "D-0001", dateShiftDays: 0), actor: "o")
        let space = try repo.createSpace(projectId: pid, hospital: "合成医院", department: "麻醉科", myName: "主任", me: owner.device)
        let code = try repo.makeInvite(spaceId: space.id, role: .editor, validDays: 7, maxUses: 1, me: owner.device).code
        XCTAssertEqual(QRCode.inviteCode(from: QRCode.joinURL(code: code)), code)
        XCTAssertNotNil(QRCode.image(QRCode.joinURL(code: code)))
        let pk = try XCTUnwrap(try repo.makePackage(spaceId: space.id, full: true, me: owner.device, files: owner.files))

        let other = model()
        let otherDevice = DeviceIdentity(deviceId: "test-other")
        let orepo = try XCTUnwrap(other.repository)
        let joined = try orepo.joinSpace(code: code, myName: "Bob", me: otherDevice)
        let s = try orepo.importPackage(pk.data, me: otherDevice, files: other.files)
        XCTAssertEqual(s.conflicts, 0)
        XCTAssertEqual(try orepo.snapshot(projectId: joined.projectId).patients.map(\.studyCode), ["D-0001"])
        XCTAssertEqual(try orepo.snapshot(projectId: joined.projectId).fields.count, 27)
    }
}
