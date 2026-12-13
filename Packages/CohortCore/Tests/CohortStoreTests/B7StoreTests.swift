// b7 store: the read-only lock covers every editing path for a viewer (and none for editors / owners / local
// projects); saved cohort queries round-trip and sync; centre mappings persist across re-imports.

import XCTest
import GRDB
@testable import CohortCore
@testable import CohortStore

final class B7StoreTests: XCTestCase {
    func shared(role: SpaceRole) throws -> (owner: CohortRepository, member: CohortRepository, ownerMe: DeviceIdentity, me: DeviceIdentity, p: Project, patient: Patient, space: SyncSpace) {
        let owner = CohortRepository(try AppDatabase.inMemory()), member = CohortRepository(try AppDatabase.inMemory())
        let om = DeviceIdentity(deviceId: "o"), mm = DeviceIdentity(deviceId: "m")
        let t = try XCTUnwrap(TemplateLibrary.builtIn(id: TemplateLibrary.periopId))
        let p = Project(name: "ro", centerCode: "R01", dateShiftPolicy: .alreadyShifted)
        let inst = t.instantiate(projectId: p.id)
        try owner.createProject(p, fields: inst.fields, rules: inst.rules, qc: inst.qc, actor: "o")
        let pt = Patient(projectId: p.id, studyCode: "R01-0001", dateShiftDays: 1)
        try owner.addPatient(pt, actor: "o")
        let s = try owner.createSpace(projectId: p.id, hospital: "h", department: "d", myName: "O", me: om)
        try member.joinSpace(code: try owner.makeInvite(spaceId: s.id, role: role, validDays: 1, maxUses: 1, me: om).code, myName: "M", me: mm)
        let files = DirectoryFileStore(root: FileManager.default.temporaryDirectory)
        _ = try member.importPackage(try XCTUnwrap(try owner.makePackage(spaceId: s.id, full: true, me: om, files: files)).data, me: mm, files: files)
        return (owner, member, om, mm, p, pt, s)
    }

    func testViewerIsReadOnlyEverywhereEditorIsNot() throws {
        let x = try shared(role: .viewer)
        let repo = x.member, p = x.p, pt = x.patient
        XCTAssertEqual(try repo.access(projectId: p.id), ProjectAccess(shared: true, role: .viewer, readOnly: true, fieldRange: nil, fieldBlockPending: false))
        let field = try XCTUnwrap(try repo.snapshot(projectId: p.id).fields.first)
        let doc = Document(projectId: p.id, patientId: pt.id, fileName: "x.pdf", storedPath: "", kind: .labReport, pageCount: 1, sha256: "abc")
        let enc = Encounter(patientId: pt.id, admitAt: Date())
        let attempts: [(String, () throws -> Void)] = [
            ("setValue", { try repo.setValue(projectId: p.id, patientId: pt.id, fieldKey: field.key, value: "1", missing: nil, actor: "v") }),
            ("addPatient", { try repo.addPatient(Patient(projectId: p.id, studyCode: "X"), actor: "v") }),
            ("addDocument", { try repo.addDocument(doc, actor: "v") }),
            ("saveField", { _ = try repo.saveField(FieldDefinition(projectId: p.id, key: "new_one", fieldNumber: 0, label: "n", type: .number), actor: "v") }),
            ("editField", { var f = field; f.label = "改"; _ = try repo.saveField(f, actor: "v") }),
            ("deprecateField", { try repo.deprecateField(projectId: p.id, key: field.key, note: "", replacedBy: nil, actor: "v") }),
            ("deleteField", { try repo.deleteField(projectId: p.id, key: field.key, actor: "v") }),
            ("applyTemplate", { _ = try repo.applyTemplate(try XCTUnwrap(TemplateLibrary.builtIn(id: TemplateLibrary.periopId)), projectId: p.id, actor: "v") }),
            ("updateProject", { var q = p; q.name = "x"; try repo.updateProject(q, actor: "v") }),
            ("saveSettings", { try repo.saveSettings(ProjectSettings(projectId: p.id)) }),
            ("saveEncounter", { try repo.saveEncounter(enc, actor: "v") }),
            ("savePatientOutcome", { try repo.savePatientOutcome(patientId: pt.id, deathDate: Date(), deathSource: nil, lastKnownAliveDate: nil, actor: "v") }),
            ("addEvent", { try repo.addEvent(ClinicalEvent(patientId: pt.id, kind: .procedure, rawText: "x"), projectId: p.id, actor: "v") }),
            ("saveCohortQuery", { try repo.saveCohortQuery(CohortQuery(projectId: p.id, name: "q")) }),
        ]
        for (name, f) in attempts {
            XCTAssertThrowsError(try f(), name) { XCTAssertEqual($0 as? RepositoryError, .readOnly, name) }
        }
        // Reading still works.
        XCTAssertEqual(try repo.snapshot(projectId: p.id).patients.count, 1)
        // The owner promotes the viewer → editor: unlocked after the next package.
        let files = DirectoryFileStore(root: FileManager.default.temporaryDirectory)
        _ = try x.owner.importPackage(try XCTUnwrap(try repo.makePackage(spaceId: x.space.id, me: x.me, files: files)).data, me: x.ownerMe, files: files)
        try x.owner.setRole(spaceId: x.space.id, deviceId: x.me.deviceId, role: .editor, me: x.ownerMe)
        _ = try repo.importPackage(try XCTUnwrap(try x.owner.makePackage(spaceId: x.space.id, me: x.ownerMe, files: files)).data, me: x.me, files: files)
        XCTAssertFalse(try repo.access(projectId: p.id).readOnly)
        XCTAssertNotNil(try repo.access(projectId: p.id).fieldRange, "a promoted editor gets its Field ID block")
        try repo.setValue(projectId: p.id, patientId: pt.id, fieldKey: field.key, value: "1", missing: nil, actor: "m")
        // Local (not shared) projects and the owner are never locked.
        XCTAssertEqual(try x.owner.access(projectId: p.id).role, .owner)
        let local = CohortRepository(try AppDatabase.inMemory())
        let lp = Project(name: "local")
        try local.createProject(lp, fields: [], rules: [], qc: QCConfig(), actor: "a")
        XCTAssertEqual(try local.access(projectId: lp.id), .local)
        try local.addPatient(Patient(projectId: lp.id, studyCode: "P-0001"), actor: "a")
        XCTAssertEqual(try local.nextStudyCode(projectId: lp.id), "P-0002")
    }

    func testCohortQueriesSaveRunAndSync() throws {
        let x = try shared(role: .editor)
        let key = try XCTUnwrap(try x.owner.snapshot(projectId: x.p.id).fields.first { $0.key == "age_years" })
        try x.owner.setValue(projectId: x.p.id, patientId: x.patient.id, fieldKey: key.key, value: "70", missing: nil, actor: "o")
        let q = try x.owner.saveCohortQuery(CohortQuery(projectId: x.p.id, name: "  老年  ",
                                                         conditions: [CohortCondition(fieldId: key.fieldNumber, fieldKey: key.key, op: .greaterOrEqual, operands: ["65"])]))
        XCTAssertEqual(q.name, "老年")
        XCTAssertThrowsError(try x.owner.saveCohortQuery(CohortQuery(projectId: x.p.id, name: " ")))
        XCTAssertEqual(try x.owner.runCohortQuery(q).count, 1)
        let files = DirectoryFileStore(root: FileManager.default.temporaryDirectory)
        _ = try x.member.importPackage(try XCTUnwrap(try x.owner.makePackage(spaceId: x.space.id, me: x.ownerMe, files: files)).data, me: x.me, files: files)
        let got = try x.member.cohortQueries(projectId: x.p.id)
        XCTAssertEqual(got.map(\.name), ["老年"]); XCTAssertEqual(got.first?.conditions, q.conditions)
        XCTAssertEqual(try x.member.runCohortQuery(try XCTUnwrap(got.first)).count, 1)
        try x.member.deleteCohortQuery(id: q.id)
        _ = try x.owner.importPackage(try XCTUnwrap(try x.member.makePackage(spaceId: x.space.id, me: x.me, files: files)).data, me: x.ownerMe, files: files)
        XCTAssertTrue(try x.owner.cohortQueries(projectId: x.p.id).isEmpty, "deletion travels too")
    }

    func testCentreMappingPersistsAcrossReimport() throws {
        let a = CohortRepository(try AppDatabase.inMemory()), b = CohortRepository(try AppDatabase.inMemory())
        let t = try XCTUnwrap(TemplateLibrary.builtIn(id: TemplateLibrary.periopId))
        let pa = Project(name: "A", centerCode: "A01"), pb = Project(name: "B", centerCode: "B02")
        for (r, p) in [(a, pa), (b, pb)] {
            let inst = t.instantiate(projectId: p.id)
            try r.createProject(p, fields: inst.fields, rules: inst.rules, qc: inst.qc, actor: "x")
            try r.addPatient(Patient(projectId: p.id, studyCode: "\(p.centerCode)-0001"), actor: "x")
        }
        let bp = try XCTUnwrap(try b.snapshot(projectId: pb.id).patients.first)
        try b.setValue(projectId: pb.id, patientId: bp.id, fieldKey: "preop_creatinine", value: "1.1", missing: nil, actor: "x")
        _ = try a.importCenterTable(try b.exportCenterTable(projectId: pb.id).zip, projectId: pa.id, actor: "a")
        let ci = try XCTUnwrap(try a.centerImports(projectId: pa.id).first)
        try a.saveCenterMapping(importId: ci.id, CenterMapping(unitFactor: ["preop_creatinine": 88.4]))
        func creat() throws -> String {
            let g = try a.mergedCenterGrid(projectId: pa.id)
            return try XCTUnwrap(g.first { $0.first == "B02" })[try XCTUnwrap(g[0].firstIndex(of: "preop_creatinine"))]
        }
        XCTAssertEqual(try creat(), "97.24")
        _ = try a.importCenterTable(try b.exportCenterTable(projectId: pb.id).zip, projectId: pa.id, actor: "a")
        let again = try XCTUnwrap(try a.centerImports(projectId: pa.id).first)
        XCTAssertEqual(try a.centerMapping(importId: again.id).unitFactor["preop_creatinine"], 88.4, "kept on re-import")
        XCTAssertEqual(try creat(), "97.24")
        XCTAssertEqual(try a.centerSummary(projectId: pa.id).centres.map(\.code), ["A01", "B02"])
    }
}
