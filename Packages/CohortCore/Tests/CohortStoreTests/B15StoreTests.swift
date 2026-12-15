// b15 store: undo of a value saved from the 修正卡 (a filled gap goes away again, an edited extracted value comes back
// pending with its confidence, both steps audited), sync conflicts reduced to two values + two members for the
// 待处理 冲突 bucket, and 项目动态 from the space's sync log (empty without a space). Synthetic data only.

import XCTest
@testable import CohortCore
@testable import CohortStore

final class B15StoreTests: XCTestCase {
    var dirs: [URL] = []
    override func tearDown() { for d in dirs { try? FileManager.default.removeItem(at: d) } }

    private func project(_ repo: CohortRepository) throws -> (Project, Patient) {
        let p = try repo.createProject(Project(name: "合成", centerCode: "S01", dateShiftPolicy: .alreadyShifted),
                                       fields: [FieldDefinition(projectId: "", key: "pf_ldh", fieldNumber: 1009, label: "胸水 LDH",
                                                                type: .number, unit: "U/L", requirement: .required)], actor: "t")
        let pt = Patient(projectId: p.id, studyCode: "DEMO-007", dateShiftDays: 0)
        try repo.addPatient(pt, actor: "t")
        return (p, pt)
    }

    func testUndoFilledGapRemovesTheValueAgain() throws {
        let repo = CohortRepository(try AppDatabase.inMemory())
        let (p, pt) = try project(repo)
        let key = try XCTUnwrap(try repo.snapshot(projectId: p.id).fields.first?.key)
        XCTAssertTrue(try repo.snapshot(projectId: p.id).values.isEmpty)
        try repo.setValue(projectId: p.id, patientId: pt.id, fieldKey: key, value: "486", missing: nil, actor: "王医生")
        XCTAssertEqual(try repo.snapshot(projectId: p.id).values.first?.value, "486")
        try repo.undoValueEdit(previous: nil, projectId: p.id, patientId: pt.id, fieldKey: key, actor: "王医生")
        XCTAssertTrue(try repo.snapshot(projectId: p.id).values.isEmpty, "the gap is open again")
        let audit = try repo.audit(projectId: p.id).filter { $0.entity == "fieldValue" }
        XCTAssertTrue(audit.contains { $0.action == .create && $0.newValue == "486" }, "the save stays in the trail")
        XCTAssertTrue(audit.contains { $0.note == "edit undone" && $0.oldValue == "486" }, "the undo is recorded")
        // A missing code is undone the same way.
        try repo.setValue(projectId: p.id, patientId: pt.id, fieldKey: key, value: nil, missing: .notDone, actor: "王医生")
        try repo.undoValueEdit(previous: nil, projectId: p.id, patientId: pt.id, fieldKey: key, actor: "王医生")
        XCTAssertTrue(try repo.snapshot(projectId: p.id).values.isEmpty)
    }

    func testUndoEditOfExtractedValueRestoresItPending() throws {
        let repo = CohortRepository(try AppDatabase.inMemory())
        let (p, pt) = try project(repo)
        let key = try XCTUnwrap(try repo.snapshot(projectId: p.id).fields.first?.key)
        let extracted = FieldValue(projectId: p.id, patientId: pt.id, fieldKey: key, value: "468", origin: .extracted,
                                   confidence: 0.62, reviewStatus: .pending, updatedBy: "rule")
        try repo.db.writer.write { db in try extracted.insert(db) }
        let before = try XCTUnwrap(try repo.snapshot(projectId: p.id).values.first)
        try repo.setValue(projectId: p.id, patientId: pt.id, fieldKey: key, value: "486", missing: nil, actor: "王医生")
        let saved = try XCTUnwrap(try repo.snapshot(projectId: p.id).values.first)
        XCTAssertEqual(saved.value, "486"); XCTAssertEqual(saved.reviewStatus, .edited)
        try repo.undoValueEdit(previous: before, projectId: p.id, patientId: pt.id, fieldKey: key, actor: "王医生")
        let back = try XCTUnwrap(try repo.snapshot(projectId: p.id).values.first)
        XCTAssertEqual(back.id, before.id)
        XCTAssertEqual(back.value, "468")
        XCTAssertEqual(back.reviewStatus, .pending, "back in 待核对, never left confirmed")
        XCTAssertEqual(back.confidence, 0.62, accuracy: 1e-9)
        XCTAssertEqual(back.origin, .extracted)
        XCTAssertEqual(try repo.snapshot(projectId: p.id).values.count, 1)
    }

    private struct Device { let repo: CohortRepository; let me: DeviceIdentity; let files: DirectoryFileStore }

    private func device(_ name: String) throws -> Device {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("b15-\(name)-\(NewID.make())")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("Files"), withIntermediateDirectories: true)
        dirs.append(dir)
        return Device(repo: CohortRepository(try AppDatabase.inMemory()), me: DeviceIdentity(deviceId: "dev-\(name)"), files: DirectoryFileStore(root: dir))
    }

    private func exchange(_ a: Device, _ b: Device, _ spaceId: String) throws {
        if let pk = try a.repo.makePackage(spaceId: spaceId, me: a.me, files: a.files) { _ = try b.repo.importPackage(pk.data, me: b.me, files: b.files) }
        if let pk = try b.repo.makePackage(spaceId: spaceId, me: b.me, files: b.files) { _ = try a.repo.importPackage(pk.data, me: a.me, files: a.files) }
    }

    func testSyncConflictBecomesTwoValuesWithMembersAndActivity() throws {
        let owner = try device("owner"), bob = try device("bob")
        let (p, pt) = try project(owner.repo)
        let key = try XCTUnwrap(try owner.repo.snapshot(projectId: p.id).fields.first?.key)
        XCTAssertTrue(try owner.repo.workConflicts(projectId: p.id).isEmpty, "no space: nothing")
        XCTAssertTrue(try owner.repo.projectActivity(projectId: p.id).isEmpty, "no space: 项目动态 hidden")
        try owner.repo.setValue(projectId: p.id, patientId: pt.id, fieldKey: key, value: "30", missing: nil, actor: "王医生")
        let space = try owner.repo.createSpace(projectId: p.id, hospital: "合成医院", department: "呼吸科", myName: "王医生", me: owner.me)
        let inv = try owner.repo.makeInvite(spaceId: space.id, role: .editor, validDays: 7, maxUses: 3, me: owner.me)
        try bob.repo.joinSpace(code: inv.code, myName: "李医生", me: bob.me)
        try exchange(owner, bob, space.id)
        try owner.repo.setValue(projectId: p.id, patientId: pt.id, fieldKey: key, value: "32.4", missing: nil, actor: "王医生")
        try bob.repo.setValue(projectId: p.id, patientId: pt.id, fieldKey: key, value: "23.4", missing: nil, actor: "李医生")
        let pb = try XCTUnwrap(try bob.repo.makePackage(spaceId: space.id, me: bob.me, files: bob.files))
        XCTAssertEqual(try owner.repo.importPackage(pb.data, me: owner.me, files: owner.files).conflicts, 1)

        let cs = try owner.repo.workConflicts(projectId: p.id)
        XCTAssertEqual(cs.count, 1)
        let c = try XCTUnwrap(cs.first)
        XCTAssertEqual(c.patientId, pt.id)
        XCTAssertEqual(c.fieldKey, key)
        XCTAssertEqual(c.localValue, "32.4")
        XCTAssertEqual(c.incomingValue, "23.4")
        XCTAssertEqual(c.localAuthor, "王医生")
        XCTAssertEqual(c.incomingAuthor, "李医生")
        XCTAssertNotNil(c.incomingAt)

        // The queue counts it once, in 冲突.
        let s = try owner.repo.snapshot(projectId: p.id)
        let q = WorkQueue.build(fields: s.fields, patients: s.patients, values: s.values, labs: s.labs, events: s.events,
                                observations: s.observations, qc: [], missing: MissingAnalysis.analyze(fields: s.fields, patients: s.patients, values: s.values),
                                conflicts: cs)
        XCTAssertEqual(q.count(.conflict), 1)
        XCTAssertEqual(q.total, 1)

        let activity = try owner.repo.projectActivity(projectId: p.id)
        XCTAssertEqual(activity.first?.kind, .conflicts, "open conflicts lead 项目动态")
        XCTAssertEqual(activity.first?.count, 1)
        XCTAssertTrue(activity.contains { $0.kind == .received && $0.who == "李医生" }, "received from a named member")

        // Resolving it empties the bucket.
        try owner.repo.resolveConflict(id: c.id, takeIncoming: true, me: owner.me, files: owner.files)
        XCTAssertTrue(try owner.repo.workConflicts(projectId: p.id).isEmpty)
    }
}
