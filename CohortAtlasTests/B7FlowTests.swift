// b7 inside the app process: the file-open path iOS uses for a .cohortsync package from AirDrop / Files
// (.onOpenURL → AppModel.open(url:)), the read-only lock for a viewer, and a cohort query saved through the same
// repository calls the screen makes. Synthetic data only (AppModel.makeSyntheticOwner, UITestFixtures.swift).

import XCTest
@testable import CohortAtlas
import CohortCore
import CohortStore

@MainActor
final class B7FlowTests: XCTestCase {
    func receiver(role: SpaceRole) throws -> (AppModel, AppModel.SyntheticOwner) {
        let owner = try AppModel.makeSyntheticOwner(name: "hosted-\(role.rawValue)")
        let m = AppModel(preview: false)
        let code = try owner.repo.makeInvite(spaceId: owner.space.id, role: role, validDays: 1, maxUses: 1, me: owner.me).code
        _ = try XCTUnwrap(m.repository).joinSpace(code: code, myName: "Hosted", me: m.device)
        m.reloadProjects()
        return (m, owner)
    }

    func packageFile(_ owner: AppModel.SyntheticOwner) throws -> URL {
        let pk = try XCTUnwrap(try owner.repo.makePackage(spaceId: owner.space.id, full: true, me: owner.me, files: owner.files))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("hosted-\(NewID.make()).\(SealedPackage.fileExtension)")
        try pk.data.write(to: url)
        return url
    }

    func testOpeningCohortSyncFileImportsAndShowsSharing() throws {
        let (m, owner) = try receiver(role: .editor)
        let url = try packageFile(owner)
        m.open(url: url)
        XCTAssertNil(m.errorMessage)
        let s = try XCTUnwrap(m.lastImport)
        XCTAssertFalse(s.alreadyImported)
        XCTAssertEqual(s.projectId, owner.project.id)
        XCTAssertEqual(m.section, .sharing, "lands on the 协作 page with the import summary")
        XCTAssertEqual(m.snapshot?.patients.map(\.studyCode).sorted(), ["A01-0001", "A01-0002", "A01-0003"])
        XCTAssertEqual(m.snapshot?.documents.count, 1, "synthetic PDF travelled with the package")
        // Opening the same file again changes nothing.
        m.open(url: url)
        XCTAssertEqual(m.lastImport?.alreadyImported, true)
        XCTAssertEqual(m.snapshot?.patients.count, 3)
    }

    func testViewerIsReadOnlyInStoreAndModel() throws {
        let (m, owner) = try receiver(role: .viewer)
        m.open(url: try packageFile(owner))
        m.select(owner.project.id)
        XCTAssertTrue(m.readOnly)
        let repo = try XCTUnwrap(m.repository)
        XCTAssertThrowsError(try repo.addPatient(Patient(projectId: owner.project.id, studyCode: "X-1", dateShiftDays: 0), actor: "viewer")) { e in
            XCTAssertEqual(e as? RepositoryError, .readOnly)
        }
        XCTAssertEqual(m.snapshot?.patients.count, 3, "viewer still reads everything")
    }

    func testCohortQueryOnSyncedProject() throws {
        let (m, owner) = try receiver(role: .editor)
        m.open(url: try packageFile(owner))
        m.select(owner.project.id)
        let s = try XCTUnwrap(m.snapshot)
        let asa = try XCTUnwrap(s.fields.first { $0.key == "asa_class" })
        var q = CohortQuery(projectId: s.project.id, name: "ASA ≥ 3")
        q.conditions = [CohortCondition(fieldId: asa.fieldNumber, fieldKey: asa.key, op: .inCodes, operands: ["3", "4"])]
        let r = CohortEngine.run(q, fields: s.fields, patients: s.patients, values: s.values)
        XCTAssertEqual(r.total, 3)
        XCTAssertEqual(r.count, 2, "synthetic ASA 2 / 3 / 4 → two patients")
        let saved = try XCTUnwrap(m.repository).saveCohortQuery(q)
        XCTAssertEqual(try XCTUnwrap(m.repository).cohortQueries(projectId: s.project.id).map(\.id), [saved.id])
    }
}
