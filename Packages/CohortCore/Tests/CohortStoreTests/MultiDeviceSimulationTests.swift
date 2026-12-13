// b7 · automated multi-device tests (replace the two-phone test the user cannot run). Every device is its own
// in-memory database, its own Keychain-style identity (signing + agreement keys) and its own PDF folder; they
// meet only through sealed .cohortsync packages (files) or the nearby exchange over an in-memory loopback
// channel with the same messages as Multipeer. Synthetic data only.
//
// Scenario (three to five devices): create space → invite → join → full package → Field ID blocks → new variables
// on three devices at once (no collision) → incremental exchange both ways incl. PDFs relayed through a third
// device → dedupe → concurrent edit → conflict → resolution on one device → convergence everywhere (conflicts
// elsewhere close by themselves) → member removal + key rotation → removed device refused both ways → tamper /
// truncation refused with no change → idempotent re-import → late joiner with an old invite (owner re-wraps
// the key) and with a new invite (full package from an editor).

import XCTest
import GRDB
@testable import CohortCore
@testable import CohortStore

final class MultiDeviceSimulationTests: XCTestCase {
    struct Device {
        let name: String
        let repo: CohortRepository
        let me: DeviceIdentity
        let files: DirectoryFileStore
        var endpoint: RepositorySyncEndpoint { RepositorySyncEndpoint(repository: repo, me: me, files: files) }
    }

    var dirs: [URL] = []
    override func tearDown() { for d in dirs { try? FileManager.default.removeItem(at: d) } }

    func device(_ name: String) throws -> Device {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("b7-\(name)-\(NewID.make())")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("Files"), withIntermediateDirectories: true)
        dirs.append(dir)
        return Device(name: name, repo: CohortRepository(try AppDatabase.inMemory()), me: DeviceIdentity(deviceId: "dev-\(name)"), files: DirectoryFileStore(root: dir))
    }

    // MARK: helpers

    @discardableResult
    func addPDF(_ d: Device, project: String, patient: String, text: String, labValue: Double, item: Int = 900060) throws -> Document {
        let pdf = Data("%PDF-1.4 synthetic \(text)".utf8)
        let id = NewID.make()
        try pdf.write(to: d.files.root.appendingPathComponent("Files/\(id).pdf"))
        let doc = Document(id: id, projectId: project, patientId: patient, fileName: "SYN-\(d.name)-\(text).pdf", storedPath: "Files/\(id).pdf",
                           kind: .labReport, pageCount: 1, sha256: SyncCrypto.sha256Hex(pdf), ocrText: text, textSource: .pdfText)
        try d.repo.addDocument(doc, actor: d.name)
        let lab = LabResult(patientId: patient, specimen: .serum, itemId: item, rawName: item == 900060 ? "ALT" : "AST", value: labValue, unit: "U/L",
                            sampledAt: Date(timeIntervalSince1970: 1_900_000_000 + labValue * 3600), sourceDocumentId: id)
        try d.repo.saveExtraction(ExtractionOutput(labs: [lab], engine: "rule"), document: doc, actor: d.name)
        return doc
    }

    func file(_ from: Device, _ to: Device, _ spaceId: String, full: Bool = false) throws -> SyncImportSummary? {
        guard let pk = try from.repo.makePackage(spaceId: spaceId, full: full, me: from.me, files: from.files) else { return nil }
        return try to.repo.importPackage(pk.data, me: to.me, files: to.files)
    }

    @discardableResult
    func nearby(_ a: Device, _ b: Device, _ spaceId: String, dropAfter: Int? = nil) async throws -> (NearbyExchangeResult, NearbyExchangeResult) {
        let (ca, cb) = MemoryChannel.pair()
        ca.dropAfterMessages = dropAfter
        async let ra = NearbyExchange.run(channel: ca, endpoint: a.endpoint, spaceId: spaceId)
        async let rb = NearbyExchange.run(channel: cb, endpoint: b.endpoint, spaceId: spaceId)
        return try await (ra, rb)
    }

    /// Everything that must be identical on every member: patients, non-derived values, facts with review state,
    /// documents with their PDF bytes, the variable catalog with Field IDs, saved queries.
    func state(_ d: Device, _ projectId: String) throws -> [String] {
        let s = try d.repo.snapshot(projectId: projectId)
        var out: [String] = []
        out += s.patients.map { "P \($0.id) \($0.studyCode) \($0.dateShiftDays)" }
        out += s.values.filter { $0.origin != .derived }.map { "V \($0.patientId)|\($0.fieldKey)|\($0.instance)|\($0.arrayIndex)=\($0.value ?? "")/\($0.missing?.rawValue ?? "")" }
        out += s.labs.map { "L \($0.id) \($0.value ?? -1) \($0.reviewStatus.rawValue) \($0.sourceDocumentId ?? "")" }
        out += s.documents.map { doc in "D \(doc.id) \(doc.sha256) file=\(d.files.read(storedPath: doc.storedPath).map(SyncCrypto.sha256Hex) == doc.sha256)" }
        out += s.fields.map { "F \($0.fieldNumber) \($0.key) r\($0.revision) \($0.isDeprecated)" }
        out += try d.repo.cohortQueries(projectId: projectId).map { "Q \($0.id) \($0.name) \($0.conditions.count)" }
        return out.sorted()
    }

    func assertConverged(_ ds: [Device], _ projectId: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let ref = try state(ds[0], projectId)
        for d in ds.dropFirst() {
            let s = try state(d, projectId)
            XCTAssertEqual(s, ref, "\(d.name) differs from \(ds[0].name): +\(Set(s).subtracting(ref).sorted().prefix(4)) −\(Set(ref).subtracting(s).sorted().prefix(4))",
                           file: file, line: line)
        }
        for d in ds { XCTAssertFalse(try state(d, projectId).contains { $0.hasSuffix("file=false") }, "\(d.name): every PDF present", file: file, line: line) }
    }

    func numericKey(_ d: Device, _ pid: String) throws -> String {
        try XCTUnwrap(try d.repo.snapshot(projectId: pid).fields.first { $0.type == .number || $0.type == .integer }?.key)
    }

    func value(_ d: Device, _ pid: String, _ patient: String, _ key: String) throws -> String? {
        try d.repo.snapshot(projectId: pid).values.first { $0.patientId == patient && $0.fieldKey == key && $0.origin != .derived }?.value
    }

    // MARK: the scenario

    func testThreeToFiveDevicesEndToEnd() async throws {
        let owner = try device("owner"), bob = try device("bob"), carol = try device("carol")
        // Owner: perioperative project, 3 patients, one PDF with an extracted lab row.
        let t = try XCTUnwrap(TemplateLibrary.builtIn(id: TemplateLibrary.periopId))
        let p = Project(name: "合成围术期 b7", centerCode: "A01", dateShiftPolicy: .alreadyShifted)
        let inst = t.instantiate(projectId: p.id)
        try owner.repo.createProject(p, fields: inst.fields, rules: inst.rules, qc: inst.qc, actor: "主任")
        var pts: [Patient] = []
        for i in 1...3 {
            let pt = Patient(projectId: p.id, studyCode: "A01-000\(i)", sex: .male, dateShiftDays: 10 + i)
            try owner.repo.addPatient(pt, actor: "主任"); pts.append(pt)
        }
        let key = try numericKey(owner, p.id)
        try owner.repo.setValue(projectId: p.id, patientId: pts[0].id, fieldKey: key, value: "40", missing: nil, actor: "主任")
        try addPDF(owner, project: p.id, patient: pts[0].id, text: "owner-1", labValue: 30)

        // 1 · create space → invite → join (separate one-device invites) → full package by file.
        let space = try owner.repo.createSpace(projectId: p.id, hospital: "合成医院", department: "麻醉科", myName: "主任", me: owner.me)
        let oldInvite = try owner.repo.makeInvite(spaceId: space.id, role: .editor, validDays: 30, maxUses: 1, me: owner.me)   // used later by Dave
        for (d, n) in [(bob, "Bob"), (carol, "Carol")] {
            let inv = try owner.repo.makeInvite(spaceId: space.id, role: .editor, validDays: 7, maxUses: 1, me: owner.me)
            try d.repo.joinSpace(code: inv.code, myName: n, me: d.me)
        }
        let full = try XCTUnwrap(try owner.repo.makePackage(spaceId: space.id, full: true, me: owner.me, files: owner.files))
        for d in [bob, carol] {
            let s = try d.repo.importPackage(full.data, me: d.me, files: d.files)
            XCTAssertEqual(s.conflicts, 0); XCTAssertEqual(s.rejected, 0); XCTAssertEqual(s.files, 1)
        }

        // 2 · Field ID blocks: a member cannot add a variable before the owner assigned its block.
        func newField(_ d: Device, _ k: String) throws -> FieldDefinition {
            try d.repo.saveField(FieldDefinition(projectId: p.id, key: k, fieldNumber: 0, label: k, type: .number), actor: d.name)
        }
        XCTAssertThrowsError(try newField(bob, "bob_early")) { XCTAssertEqual($0 as? RepositoryError, .fieldBlockPending) }
        XCTAssertTrue(try bob.repo.access(projectId: p.id).fieldBlockPending)
        _ = try file(bob, owner, space.id); _ = try file(carol, owner, space.id)       // owner learns both, assigns blocks 1 and 2
        // One file package (AirDropped to both): the owner-signed roster revision with their blocks.
        let roster = try XCTUnwrap(try owner.repo.makePackage(spaceId: space.id, me: owner.me, files: owner.files))
        for d in [bob, carol] { _ = try d.repo.importPackage(roster.data, me: d.me, files: d.files) }
        XCTAssertEqual(try bob.repo.access(projectId: p.id).fieldRange, 601_000...601_999)
        XCTAssertEqual(try carol.repo.access(projectId: p.id).fieldRange, 602_000...602_999)
        XCTAssertNil(try owner.repo.access(projectId: p.id).fieldRange)

        // 3 · three devices add variables at the same time → three different Field IDs, no conflict.
        let fo = try newField(owner, "owner_score"), fb = try newField(bob, "bob_score"), fc = try newField(carol, "carol_score")
        XCTAssertLessThan(fo.fieldNumber, 600_000); XCTAssertEqual(fb.fieldNumber, 601_000); XCTAssertEqual(fc.fieldNumber, 602_000)
        // A member asking for a number outside its block gets one from its block.
        let forced = try bob.repo.saveField(FieldDefinition(projectId: p.id, key: "bob_forced", fieldNumber: 2500, label: "x", type: .integer), actor: "Bob")
        XCTAssertTrue((601_000...601_999).contains(forced.fieldNumber))

        // 4 · new data both ways: Bob adds a patient + PDF + lab, Carol edits a value; nearby rounds incl. relay.
        let bp = Patient(projectId: p.id, studyCode: try bob.repo.nextStudyCode(projectId: p.id), sex: .female, dateShiftDays: 20)
        XCTAssertEqual(bp.studyCode, "A01-M1-0001", "members number new patients in their own block")
        try bob.repo.addPatient(bp, actor: "Bob")
        let bobDoc = try addPDF(bob, project: p.id, patient: bp.id, text: "bob-1", labValue: 55)
        try bob.repo.setValue(projectId: p.id, patientId: bp.id, fieldKey: "bob_score", value: "3", missing: nil, actor: "Bob")
        try carol.repo.setValue(projectId: p.id, patientId: pts[1].id, fieldKey: key, value: "41", missing: nil, actor: "Carol")
        try carol.repo.saveCohortQuery(CohortQuery(projectId: p.id, name: "ALT 组", conditions: [CohortCondition(fieldId: fc.fieldNumber, fieldKey: "carol_score", op: .present)]))
        // Bob and Carol never meet: Bob's PDF reaches Carol through the owner.
        try await nearby(owner, bob, space.id)
        let (_, rc) = try await nearby(owner, carol, space.id)
        XCTAssertGreaterThanOrEqual(rc.received?.files ?? 0, 1, "Bob's PDF relayed by the owner")
        try await nearby(owner, bob, space.id)
        try assertConverged([owner, bob, carol], p.id)
        XCTAssertEqual(try carol.repo.documentAuthors(projectId: p.id)[bobDoc.id], "Bob", "attributed to the uploader, not the relay")
        XCTAssertEqual(try owner.repo.snapshot(projectId: p.id).fields.count, inst.fields.count + 4)
        for d in [owner, bob, carol] { XCTAssertTrue(try d.repo.conflicts(spaceId: space.id).isEmpty, "\(d.name): no conflict") }
        // Nothing left to send: a further round moves no rows.
        let (q1, q2) = try await nearby(owner, bob, space.id)
        XCTAssertNil(q1.received); XCTAssertNil(q2.received)

        // 5 · dedupe: Carol and Bob add the same PDF before meeting → one document, its lab once.
        let shared = "%PDF-1.4 synthetic same report"
        for d in [bob, carol] {
            let id = NewID.make()
            try Data(shared.utf8).write(to: d.files.root.appendingPathComponent("Files/\(id).pdf"))
            let doc = Document(id: id, projectId: p.id, patientId: pts[2].id, fileName: "\(d.name).pdf", storedPath: "Files/\(id).pdf", kind: .labReport,
                               pageCount: 1, sha256: SyncCrypto.sha256Hex(Data(shared.utf8)))
            try d.repo.addDocument(doc, actor: d.name)
            try d.repo.saveExtraction(ExtractionOutput(labs: [LabResult(patientId: pts[2].id, specimen: .serum, itemId: 900061, rawName: "AST", value: 22, unit: "U/L",
                                                                         sampledAt: Date(timeIntervalSince1970: 1_900_300_000), sourceDocumentId: id)], engine: "rule"),
                                      document: doc, actor: d.name)
        }
        try await nearby(owner, bob, space.id); try await nearby(owner, carol, space.id); try await nearby(owner, bob, space.id); try await nearby(owner, carol, space.id)
        for d in [owner, bob, carol] {
            let s = try d.repo.snapshot(projectId: p.id)
            XCTAssertEqual(s.documents.filter { $0.sha256 == SyncCrypto.sha256Hex(Data(shared.utf8)) }.count, 1, "\(d.name): one document per PDF")
            XCTAssertEqual(s.labs.filter { $0.itemId == 900061 }.count, 1, "\(d.name): AST not double-counted")
        }

        // 6 · concurrent edit: Bob and Carol change the same value → conflicts; the owner resolves → all converge,
        // Carol's own listed conflict closes by itself when the resolution reaches her.
        try await nearby(owner, carol, space.id)
        try bob.repo.setValue(projectId: p.id, patientId: pts[0].id, fieldKey: key, value: "50", missing: nil, actor: "Bob")
        try carol.repo.setValue(projectId: p.id, patientId: pts[0].id, fieldKey: key, value: "60", missing: nil, actor: "Carol")
        let carolLate = try XCTUnwrap(try carol.repo.makePackage(spaceId: space.id, me: carol.me, files: carol.files))   // AirDropped, arrives late
        try await nearby(owner, bob, space.id)
        let (_, cc) = try await nearby(owner, carol, space.id)
        XCTAssertEqual(cc.received?.conflicts, 1, "Carol: Bob's value vs hers")
        let oc = try XCTUnwrap(try owner.repo.conflicts(spaceId: space.id).first)
        XCTAssertEqual(oc.entity, "fieldValue")
        XCTAssertEqual(try value(owner, p.id, pts[0].id, key), "50"); XCTAssertEqual(try value(carol, p.id, pts[0].id, key), "60")
        try owner.repo.resolveConflict(id: oc.id, takeIncoming: false, me: owner.me, files: owner.files)       // keep Bob's 50
        try await nearby(owner, carol, space.id); try await nearby(owner, bob, space.id)
        for d in [owner, bob, carol] {
            XCTAssertEqual(try value(d, p.id, pts[0].id, key), "50", d.name)
            XCTAssertTrue(try d.repo.conflicts(spaceId: space.id).isEmpty, "\(d.name): conflict closed")
        }
        XCTAssertTrue(try carol.repo.conflicts(spaceId: space.id, includeResolved: true).contains { $0.resolution == "superseded" })
        // A late copy of Carol's losing value (an old file package) is stale now, not a new conflict.
        for d in [owner, bob] {
            let late = try d.repo.importPackage(carolLate.data, me: d.me, files: d.files)
            XCTAssertEqual(late.conflicts, 0, d.name); XCTAssertEqual(late.changed, 0, d.name)
        }
        try assertConverged([owner, bob, carol], p.id)

        // 7 · removal + key rotation: Carol removed → epoch 1; she can neither read nor send any more.
        try owner.repo.removeMember(spaceId: space.id, deviceId: carol.me.deviceId, me: owner.me)
        try await nearby(owner, bob, space.id)
        XCTAssertEqual(try bob.repo.spaceInfo(spaceId: space.id, me: bob.me).currentEpoch, 1)
        do { try await nearby(owner, carol, space.id); XCTFail("removed device must be refused nearby") } catch {}
        do { try await nearby(bob, carol, space.id); XCTFail("Bob knows Carol was removed") } catch {}
        let after = try XCTUnwrap(try owner.repo.makePackage(spaceId: space.id, full: true, me: owner.me, files: owner.files))
        XCTAssertThrowsError(try carol.repo.importPackage(after.data, me: carol.me, files: carol.files)) { XCTAssertEqual($0 as? SyncError, .removedFromSpace) }
        try carol.repo.setValue(projectId: p.id, patientId: pts[1].id, fieldKey: key, value: "99", missing: nil, actor: "Carol")
        let cp = try XCTUnwrap(try carol.repo.makePackage(spaceId: space.id, me: carol.me, files: carol.files))
        let rs = try owner.repo.importPackage(cp.data, me: owner.me, files: owner.files)
        XCTAssertEqual(rs.changed, 0); XCTAssertGreaterThan(rs.rejected, 0)
        XCTAssertEqual(try value(owner, p.id, pts[1].id, key), "41")

        // 8 · tamper / truncation / wrong file: refused, nothing changes.
        let before = try state(bob, p.id)
        try owner.repo.setValue(projectId: p.id, patientId: pts[2].id, fieldKey: key, value: "77", missing: nil, actor: "主任")
        let good = try XCTUnwrap(try owner.repo.makePackage(spaceId: space.id, me: owner.me, files: owner.files))
        var flipped = good.data; flipped[flipped.count / 2] ^= 0x01
        var lastByte = good.data; lastByte[lastByte.count - 1] ^= 0x80
        let cases: [(String, Data)] = [("middle byte", flipped), ("last byte", lastByte), ("truncated", good.data.prefix(good.data.count - 7)),
                                        ("header only", good.data.prefix(40)), ("not a package", Data("hello".utf8)), ("empty", Data())]
        for (name, bad) in cases {
            XCTAssertThrowsError(try bob.repo.importPackage(bad, me: bob.me, files: bob.files), name)
        }
        XCTAssertEqual(try state(bob, p.id), before, "refused packages leave no trace")

        // 9 · idempotent re-import: the good package twice, then an older full package.
        let s1 = try bob.repo.importPackage(good.data, me: bob.me, files: bob.files)
        XCTAssertEqual(s1.changed, 2, "the value and its audit entry"); XCTAssertEqual(s1.conflicts, 0)
        XCTAssertTrue(try bob.repo.importPackage(good.data, me: bob.me, files: bob.files).alreadyImported)
        let old = try bob.repo.importPackage(full.data, me: bob.me, files: bob.files)
        XCTAssertEqual(old.changed, 0); XCTAssertEqual(old.conflicts, 0, "an old full package is stale, never a conflict")
        XCTAssertEqual(try value(bob, p.id, pts[2].id, key), "77")
        try assertConverged([owner, bob], p.id)

        // 10 · late joiner with an invite made before the rotation (epoch-0 key): waits for the owner instead of
        // being told it was removed; after one exchange with the owner it reads epoch-1 packages, incl. from Bob.
        let dave = try device("dave")
        try dave.repo.joinSpace(code: oldInvite.code, myName: "Dave", me: dave.me)
        let fromBob = try XCTUnwrap(try bob.repo.makePackage(spaceId: space.id, full: true, me: bob.me, files: bob.files))
        XCTAssertThrowsError(try dave.repo.importPackage(fromBob.data, me: dave.me, files: dave.files)) { XCTAssertEqual($0 as? SyncError, .keyUnavailable(1)) }
        let daveTags = Set(try dave.repo.nearbyTags(me: dave.me).keys), ownerTags = Set(try owner.repo.nearbyTags(me: owner.me).keys)
        XCTAssertFalse(daveTags.isDisjoint(with: ownerTags), "Dave (epoch-0 key) still discovers the owner nearby")
        XCTAssertEqual(ownerTags.count, 2, "owner advertises one tag per key epoch")
        try await nearby(owner, dave, space.id)                       // owner learns Dave, assigns block 3, wraps epoch 1 for him
        XCTAssertEqual(try dave.repo.spaceInfo(spaceId: space.id, me: dave.me).currentEpoch, 1)
        XCTAssertEqual(try dave.repo.access(projectId: p.id).fieldRange, 603_000...603_999)
        _ = try dave.repo.importPackage(fromBob.data, me: dave.me, files: dave.files)
        try await nearby(owner, bob, space.id)
        try assertConverged([owner, bob, dave], p.id)

        // 11 · new member with a fresh invite: full package from an editor (Bob), PDFs included.
        let erin = try device("erin")
        try erin.repo.joinSpace(code: try owner.repo.makeInvite(spaceId: space.id, role: .viewer, validDays: 1, maxUses: 1, me: owner.me).code, myName: "Erin", me: erin.me)
        let eFull = try XCTUnwrap(try bob.repo.makePackage(spaceId: space.id, full: true, me: bob.me, files: bob.files))
        let es = try erin.repo.importPackage(eFull.data, me: erin.me, files: erin.files)
        XCTAssertGreaterThanOrEqual(es.files, 3); XCTAssertEqual(es.conflicts, 0)
        try assertConverged([owner, bob, dave, erin], p.id)
        XCTAssertTrue(try erin.repo.access(projectId: p.id).readOnly, "viewer")
        XCTAssertThrowsError(try erin.repo.addPatient(Patient(projectId: p.id, studyCode: "X", sex: .male, dateShiftDays: 0), actor: "Erin")) {
            XCTAssertEqual($0 as? RepositoryError, .readOnly)
        }
        XCTAssertTrue(try carol.repo.conflicts(spaceId: space.id).isEmpty)
    }

    // MARK: nearby loopback

    func testNearbyLoopbackMembershipBothDirectionsAndResume() async throws {
        let owner = try device("o"), bob = try device("b")
        let p = Project(name: "loopback", centerCode: "L01", dateShiftPolicy: .alreadyShifted)
        let inst = try XCTUnwrap(TemplateLibrary.builtIn(id: TemplateLibrary.periopId)).instantiate(projectId: p.id)
        try owner.repo.createProject(p, fields: inst.fields, rules: inst.rules, qc: inst.qc, actor: "o")
        let pt = Patient(projectId: p.id, studyCode: "L01-0001", sex: .male, dateShiftDays: 3)
        try owner.repo.addPatient(pt, actor: "o")
        try addPDF(owner, project: p.id, patient: pt.id, text: "o-1", labValue: 11)
        let space = try owner.repo.createSpace(projectId: p.id, hospital: "h", department: "d", myName: "O", me: owner.me)
        try bob.repo.joinSpace(code: try owner.repo.makeInvite(spaceId: space.id, role: .editor, validDays: 1, maxUses: 1, me: owner.me).code, myName: "B", me: bob.me)

        // Handshake: first contact learns Bob's self-join (HMAC proof with the space key + Ed25519 by a roster member).
        let (a1, b1) = try await nearby(owner, bob, space.id)
        XCTAssertEqual(a1.peerName, "B"); XCTAssertEqual(b1.peerName, "O")
        XCTAssertEqual(b1.received?.files, 1, "PDF owner → Bob")
        // Bob → owner: a PDF and a value.
        let key = try numericKey(bob, p.id)
        try await nearby(owner, bob, space.id)                                     // Bob receives his block
        try addPDF(bob, project: p.id, patient: pt.id, text: "b-1", labValue: 12)
        try bob.repo.setValue(projectId: p.id, patientId: pt.id, fieldKey: key, value: "5", missing: nil, actor: "B")
        let (a2, _) = try await nearby(owner, bob, space.id)
        XCTAssertEqual(a2.received?.files, 1, "PDF Bob → owner")
        try assertConverged([owner, bob], p.id)

        // Interrupted after every possible message (hello, proof, package, ack on either side): both ends fail
        // cleanly with no partial state, and the next exchange completes with no duplicate rows or conflicts.
        for cut in 0..<4 {
            try owner.repo.setValue(projectId: p.id, patientId: pt.id, fieldKey: key, value: "\(100 + cut)", missing: nil, actor: "o")
            try addPDF(bob, project: p.id, patient: pt.id, text: "b-cut\(cut)", labValue: Double(20 + cut))
            do { try await nearby(owner, bob, space.id, dropAfter: cut); XCTFail("cut after \(cut) messages must fail") }
            catch { XCTAssertNotNil(error as? NearbySyncError, "\(error)") }
            let (x, y) = try await nearby(owner, bob, space.id)
            XCTAssertEqual(x.received?.conflicts ?? 0, 0); XCTAssertEqual(y.received?.conflicts ?? 0, 0)
            try assertConverged([owner, bob], p.id)
            XCTAssertEqual(try value(bob, p.id, pt.id, key), "\(100 + cut)")
        }
        // Lost acknowledgement (receiver stored the package, sender never heard back): resent rows are duplicates.
        try owner.repo.setValue(projectId: p.id, patientId: pt.id, fieldKey: key, value: "200", missing: nil, actor: "o")
        do { try await nearby(owner, bob, space.id, dropAfter: 3) } catch {}
        let (_, y2) = try await nearby(owner, bob, space.id)
        XCTAssertEqual(y2.received?.changed ?? 0, 0, "already stored before the link dropped")
        XCTAssertEqual(try value(bob, p.id, pt.id, key), "200")

        // Outsider: a device with a self-signed hello for this space but no space key → refused (bad proof).
        let eve = try device("eve")
        let other = Project(name: "eve", centerCode: "E01")
        try eve.repo.createProject(other, fields: [], rules: [], qc: QCConfig(), actor: "e")
        let fake = try eve.repo.createSpace(projectId: other.id, hospital: "h", department: "d", myName: "Eve", me: eve.me)
        do { try await nearby(owner, eve, space.id); XCTFail("unknown space") } catch {}
        do {
            let (ca, cb) = MemoryChannel.pair()
            async let ra = NearbyExchange.run(channel: ca, endpoint: owner.endpoint, spaceId: space.id)
            async let rb = NearbyExchange.run(channel: cb, endpoint: eve.endpoint, spaceId: fake.id)
            _ = try await (ra, rb); XCTFail("wrong space")
        } catch {}
        // Tampered proof on the wire.
        do {
            let (ca, cb) = MemoryChannel.pair()
            ca.tamper = { d in
                guard let m = try? NearbyMessage.decode(d), case let .proof(mac, sig) = m else { return d }
                var bad = mac; bad[0] ^= 1
                return (try? NearbyMessage.proof(mac: bad, signature: sig).encoded()) ?? d
            }
            async let ra = NearbyExchange.run(channel: ca, endpoint: owner.endpoint, spaceId: space.id)
            async let rb = NearbyExchange.run(channel: cb, endpoint: bob.endpoint, spaceId: space.id)
            _ = try await (ra, rb); XCTFail("tampered proof")
        } catch {}
        try assertConverged([owner, bob], p.id)
    }

    // MARK: migration safety of the b7 roster field

    func testB6RosterEntriesStayValidAndGetABlock() throws {
        let owner = DeviceIdentity(deviceId: "o"), bob = DeviceIdentity(deviceId: "b")
        let g = try SpaceGenesis.make(projectId: "p", projectName: "n", hospital: "h", department: "d", owner: owner)
        let token: InviteToken = {
            var t = InviteToken(inviteId: "i", spaceId: g.spaceId, role: .editor, expiresAt: Date().addingTimeInterval(86_400), maxUses: 1, createdAt: Date(), signature: Data())
            t.signature = (try? owner.sign(t.signedBytes)) ?? Data()
            return t
        }()
        let b6 = try MemberRecord.selfJoin(spaceId: g.spaceId, me: bob, name: "B", invite: token)
        XCTAssertNil(b6.fieldBlock)
        XCTAssertTrue(b6.isValid(genesis: g))
        // A b6 JSON record (no fieldBlock key) decodes and verifies.
        var json = try JSONSerialization.jsonObject(with: CanonicalJSON.encode(b6)) as! [String: Any]
        XCTAssertNil(json["fieldBlock"])
        json["displayName"] = "B"
        let decoded = try CanonicalJSON.decode(MemberRecord.self, from: JSONSerialization.data(withJSONObject: json, options: [.sortedKeys]))
        XCTAssertTrue(decoded.isValid(genesis: g))
        var withBlock = b6; withBlock.fieldBlock = 4; withBlock.revision = 2
        withBlock = try withBlock.signedByOwner(owner)
        XCTAssertTrue(withBlock.isValid(genesis: g))
        var forged = withBlock; forged.fieldBlock = 5
        XCTAssertFalse(forged.isValid(genesis: g), "the block is covered by the owner's signature")
        XCTAssertEqual(Roster.merge([b6], [withBlock], genesis: g).first?.fieldBlock, 4)
        XCTAssertEqual(MemberRecord.fieldRange(block: 4), 604_000...604_999)
    }

    func testUpgradeFromB6DatabaseBindsDeviceAndAddsTables() throws {
        let queue = try DatabaseQueue(configuration: AppDatabase.configuration())
        try AppDatabase.migrator.migrate(queue, upTo: "v7_sync")
        let project = Project(name: "b6 project", centerCode: "C01")
        try queue.write { db in try project.insert(db); try ProjectSettings(projectId: project.id).insert(db) }
        let repo = CohortRepository(try AppDatabase(queue))
        try queue.read { db in
            XCTAssertTrue(try db.tableExists("cohortQuery"))
            XCTAssertTrue(try db.columns(in: "syncSpace").contains { $0.name == "myDeviceId" })
            XCTAssertTrue(try db.columns(in: "centerImport").contains { $0.name == "mapping" })
        }
        let me = DeviceIdentity()
        let s = try repo.createSpace(projectId: project.id, hospital: "h", department: "d", myName: "me", me: me)
        try queue.write { db in try db.execute(sql: "UPDATE syncSpace SET myDeviceId = ''") }     // as a b6 space would be
        XCTAssertEqual(try repo.access(projectId: project.id).role, nil)
        try repo.bindDevice(me)
        XCTAssertEqual(try repo.spaces().first?.myDeviceId, me.deviceId)
        XCTAssertEqual(try repo.access(projectId: project.id).role, .owner)
        _ = s
    }
}
