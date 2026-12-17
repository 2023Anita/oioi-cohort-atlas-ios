// P2 store (b6): department space end to end on Linux — two / three devices with their own databases and file
// folders exchange sealed packages (facts, review state, source PDFs), incrementally, idempotently, with
// conflicts for people, role enforcement, key rotation on removal, nearby exchange over a mocked channel,
// migration from a b5 (v6) database, and second-centre analysis tables. Synthetic data only.

import XCTest
import GRDB
@testable import CohortCore
@testable import CohortStore

final class P2SyncStoreTests: XCTestCase {
    struct Device {
        let repo: CohortRepository
        let me: DeviceIdentity
        let files: DirectoryFileStore
        var endpoint: RepositorySyncEndpoint { RepositorySyncEndpoint(repository: repo, me: me, files: files) }
    }

    var dirs: [URL] = []
    override func tearDown() { for d in dirs { try? FileManager.default.removeItem(at: d) } }

    func device(_ name: String) throws -> Device {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("p2-\(name)-\(NewID.make())")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("Files"), withIntermediateDirectories: true)
        dirs.append(dir)
        return Device(repo: CohortRepository(try AppDatabase.inMemory()), me: DeviceIdentity(deviceId: "dev-\(name)"), files: DirectoryFileStore(root: dir))
    }

    /// Owner's project: perioperative fields, 3 patients, manual values, one PDF document with an extracted lab row.
    func seed(_ d: Device) throws -> (Project, [Patient], Document) {
        let t = try XCTUnwrap(TemplateLibrary.builtIn(id: TemplateLibrary.periopId))
        let p = Project(name: "合成围术期", centerCode: "A01", dateShiftPolicy: .alreadyShifted)
        let inst = t.instantiate(projectId: p.id)
        try d.repo.createProject(p, fields: inst.fields, rules: inst.rules, qc: inst.qc, actor: "主任")
        var pts: [Patient] = []
        for i in 1...3 {
            let pt = Patient(projectId: p.id, studyCode: "A01-000\(i)", sex: .female, dateShiftDays: 30 + i)
            try d.repo.addPatient(pt, actor: "主任"); pts.append(pt)
        }
        let key = try XCTUnwrap(inst.fields.first { $0.type == .number || $0.type == .integer }?.key)
        try d.repo.setValue(projectId: p.id, patientId: pts[0].id, fieldKey: key, value: "42", missing: nil, actor: "主任")
        let pdf = Data("%PDF-1.4 synthetic report \(NewID.make())".utf8)
        let id = NewID.make()
        try pdf.write(to: d.files.root.appendingPathComponent("Files/\(id).pdf"))
        let doc = Document(id: id, projectId: p.id, patientId: pts[0].id, fileName: "SYN-lab.pdf", storedPath: "Files/\(id).pdf", kind: .labReport,
                           pageCount: 1, sha256: SyncCrypto.sha256Hex(pdf), ocrText: "ALT 35 U/L", textSource: .pdfText)
        try d.repo.addDocument(doc, actor: "主任")
        let lab = LabResult(patientId: pts[0].id, specimen: .serum, itemId: 900060, rawName: "ALT", value: 35, unit: "U/L",
                            sampledAt: Date(timeIntervalSince1970: 1_900_000_000), sourceDocumentId: doc.id)
        try d.repo.saveExtraction(ExtractionOutput(labs: [lab], engine: "rule"), document: doc, actor: "主任")
        return (p, pts, doc)
    }

    func shared() throws -> (owner: Device, bob: Device, project: Project, patients: [Patient], doc: Document, spaceId: String) {
        let owner = try device("owner"), bob = try device("bob")
        let (p, pts, doc) = try seed(owner)
        let space = try owner.repo.createSpace(projectId: p.id, hospital: "合成医院", department: "麻醉科", myName: "主任", me: owner.me)
        let inv = try owner.repo.makeInvite(spaceId: space.id, role: .editor, validDays: 7, maxUses: 3, me: owner.me)
        try bob.repo.joinSpace(code: inv.code, myName: "Bob", me: bob.me)
        return (owner, bob, p, pts, doc, space.id)
    }

    func exchange(_ a: Device, _ b: Device, _ spaceId: String) throws {
        if let pk = try a.repo.makePackage(spaceId: spaceId, me: a.me, files: a.files) { _ = try b.repo.importPackage(pk.data, me: b.me, files: b.files) }
        if let pk = try b.repo.makePackage(spaceId: spaceId, me: b.me, files: b.files) { _ = try a.repo.importPackage(pk.data, me: a.me, files: a.files) }
    }

    // MARK: tests

    func testFullPackageCarriesFactsReviewStateAndPDFAttributedToUploader() throws {
        let (owner, bob, p, pts, doc, spaceId) = try shared()
        let pk = try XCTUnwrap(try owner.repo.makePackage(spaceId: spaceId, full: true, me: owner.me, files: owner.files))
        XCTAssertEqual(pk.files, 1)
        let s = try bob.repo.importPackage(pk.data, me: bob.me, files: bob.files)
        XCTAssertEqual(s.conflicts, 0); XCTAssertEqual(s.rejected, 0); XCTAssertEqual(s.files, 1); XCTAssertGreaterThan(s.inserted, 30)
        let a = try owner.repo.snapshot(projectId: p.id), b = try bob.repo.snapshot(projectId: p.id)
        XCTAssertEqual(b.project.name, "合成围术期"); XCTAssertEqual(b.project.centerCode, "A01")
        XCTAssertEqual(b.patients.map(\.studyCode), a.patients.map(\.studyCode))
        XCTAssertEqual(b.fields.map(\.key), a.fields.map(\.key)); XCTAssertEqual(b.fields.map(\.fieldNumber), a.fields.map(\.fieldNumber))
        XCTAssertEqual(b.labs.count, 1); XCTAssertEqual(b.labs.first?.reviewStatus, .pending); XCTAssertEqual(b.labs.first?.value, 35)
        XCTAssertEqual(Set(b.values.filter { $0.origin != .derived }.map(\.value)), Set(a.values.filter { $0.origin != .derived }.map(\.value)))
        let bd = try XCTUnwrap(b.documents.first { $0.id == doc.id })
        XCTAssertEqual(bob.files.read(storedPath: bd.storedPath).map(SyncCrypto.sha256Hex), doc.sha256, "PDF arrives intact")
        XCTAssertEqual(try bob.repo.documentAuthors(projectId: p.id)[doc.id], "主任")
        XCTAssertEqual(try bob.repo.spaceInfo(spaceId: spaceId, me: bob.me).members.count, 2)
        XCTAssertEqual(try bob.repo.spaceInfo(spaceId: spaceId, me: bob.me).myRole, .editor)
        XCTAssertFalse(try bob.repo.audit(projectId: p.id).filter { $0.entity == "syncPackage" }.isEmpty, "import is in the audit log")
        _ = pts
    }

    func testImportIsIdempotentAndIncremental() throws {
        let (owner, bob, p, pts, _, spaceId) = try shared()
        let pk = try XCTUnwrap(try owner.repo.makePackage(spaceId: spaceId, me: owner.me, files: owner.files))
        let first = try bob.repo.importPackage(pk.data, me: bob.me, files: bob.files)
        XCTAssertFalse(first.alreadyImported)
        let again = try bob.repo.importPackage(pk.data, me: bob.me, files: bob.files)
        XCTAssertTrue(again.alreadyImported); XCTAssertEqual(again.changed, 0)
        // A full package with the same rows: all duplicates, nothing changes.
        let full = try XCTUnwrap(try owner.repo.makePackage(spaceId: spaceId, full: true, me: owner.me, files: owner.files))
        let dup = try bob.repo.importPackage(full.data, me: bob.me, files: bob.files)
        XCTAssertEqual(dup.changed, 0); XCTAssertEqual(dup.conflicts, 0); XCTAssertGreaterThan(dup.duplicates, 30)
        XCTAssertEqual(dup.filesDeduplicated + dup.files, 0, "the PDF is already there")
        // Nothing new since the last export → no package for the files transport.
        XCTAssertNil(try owner.repo.makePackage(spaceId: spaceId, me: owner.me, files: owner.files))
        // Bob edits one value → his package to the owner has that row (plus his own first-time rows), not the owner's rows.
        let key = try XCTUnwrap(try bob.repo.snapshot(projectId: p.id).fields.first { $0.type == .number || $0.type == .integer }?.key)
        try bob.repo.setValue(projectId: p.id, patientId: pts[1].id, fieldKey: key, value: "7", missing: nil, actor: "Bob")
        let back = try XCTUnwrap(try bob.repo.makePackage(spaceId: spaceId, me: bob.me, files: bob.files))
        XCTAssertEqual(back.files, 0, "the owner's PDF is not sent back")
        XCTAssertLessThan(back.data.count, pk.data.count)
        let sb = try owner.repo.importPackage(back.data, me: owner.me, files: owner.files)
        XCTAssertEqual(sb.conflicts, 0)
        XCTAssertEqual(try owner.repo.snapshot(projectId: p.id).values.first { $0.patientId == pts[1].id && $0.fieldKey == key }?.value, "7")
        // Converged: after relaying once more, nothing is left to send either way.
        try exchange(owner, bob, spaceId)
        try exchange(owner, bob, spaceId)
        XCTAssertNil(try bob.repo.makePackage(spaceId: spaceId, me: bob.me, files: bob.files))
        XCTAssertNil(try owner.repo.makePackage(spaceId: spaceId, me: owner.me, files: owner.files))
    }

    func testConcurrentEditsBecomeConflictsAndResolutionConverges() throws {
        let (owner, bob, p, pts, _, spaceId) = try shared()
        try exchange(owner, bob, spaceId)
        let key = try XCTUnwrap(try owner.repo.snapshot(projectId: p.id).fields.first { $0.type == .number || $0.type == .integer }?.key)
        try owner.repo.setValue(projectId: p.id, patientId: pts[0].id, fieldKey: key, value: "43", missing: nil, actor: "主任")
        try bob.repo.setValue(projectId: p.id, patientId: pts[0].id, fieldKey: key, value: "44", missing: nil, actor: "Bob")
        let pa = try XCTUnwrap(try owner.repo.makePackage(spaceId: spaceId, me: owner.me, files: owner.files))
        let pb = try XCTUnwrap(try bob.repo.makePackage(spaceId: spaceId, me: bob.me, files: bob.files))
        XCTAssertEqual(try bob.repo.importPackage(pa.data, me: bob.me, files: bob.files).conflicts, 1)
        XCTAssertEqual(try owner.repo.importPackage(pb.data, me: owner.me, files: owner.files).conflicts, 1)
        func value(_ d: Device) throws -> String? { try d.repo.snapshot(projectId: p.id).values.first { $0.patientId == pts[0].id && $0.fieldKey == key }?.value }
        XCTAssertEqual(try value(owner), "43", "a conflict keeps the local value until someone decides")
        XCTAssertEqual(try value(bob), "44")
        let c = try XCTUnwrap(try owner.repo.conflicts(spaceId: spaceId).first)
        XCTAssertEqual(c.entity, "fieldValue"); XCTAssertNotNil(c.localRecord); XCTAssertNotNil(c.incomingRecord)
        XCTAssertEqual(try owner.repo.spaceInfo(spaceId: spaceId, me: owner.me).openConflicts, 1)
        // Owner takes Bob's value; Bob keeps his own → both end on 44 with no new conflicts.
        try owner.repo.resolveConflict(id: c.id, takeIncoming: true, me: owner.me, files: owner.files)
        try bob.repo.resolveConflict(id: try XCTUnwrap(try bob.repo.conflicts(spaceId: spaceId).first).id, takeIncoming: false, me: bob.me, files: bob.files)
        try exchange(owner, bob, spaceId)
        try exchange(owner, bob, spaceId)
        XCTAssertEqual(try value(owner), "44"); XCTAssertEqual(try value(bob), "44")
        XCTAssertTrue(try owner.repo.conflicts(spaceId: spaceId).isEmpty); XCTAssertTrue(try bob.repo.conflicts(spaceId: spaceId).isEmpty)
        XCTAssertTrue(try owner.repo.syncLog(spaceId: spaceId).contains { $0.kind == "resolve" })
    }

    func testTamperedPackageIsRefusedAndNothingChanges() throws {
        let (owner, bob, p, _, _, spaceId) = try shared()
        let pk = try XCTUnwrap(try owner.repo.makePackage(spaceId: spaceId, me: owner.me, files: owner.files))
        var bad = pk.data; bad[bad.count - 20] ^= 0x40
        XCTAssertThrowsError(try bob.repo.importPackage(bad, me: bob.me, files: bob.files)) { XCTAssertEqual($0 as? SyncError, .badSignature) }
        XCTAssertTrue(try bob.repo.snapshot(projectId: p.id).patients.isEmpty)
        // Header changed (recipient) → signature no longer matches.
        let sealed = try SealedPackage.parse(pk.data)
        var h = sealed.header; h.recordCount = 0
        let forged = SealedPackage(header: h, headerBytes: try CanonicalJSON.encode(h), signature: sealed.signature, ciphertext: sealed.ciphertext)
        XCTAssertThrowsError(try bob.repo.importPackage(forged.data, me: bob.me, files: bob.files))
        // A package for another space.
        let other = try device("other")
        XCTAssertThrowsError(try other.repo.importPackage(pk.data, me: other.me, files: other.files)) { XCTAssertEqual($0 as? SyncError, .unknownSpace) }
    }

    func testViewerChangesAreNotAcceptedAndRemovedMemberLosesAccess() throws {
        let (owner, bob, p, pts, _, spaceId) = try shared()
        let carol = try device("carol")
        let inv = try owner.repo.makeInvite(spaceId: spaceId, role: .viewer, validDays: 1, maxUses: 1, me: owner.me)
        try carol.repo.joinSpace(code: inv.code, myName: "Carol", me: carol.me)
        let full = try XCTUnwrap(try owner.repo.makePackage(spaceId: spaceId, forPeer: "files", full: true, me: owner.me, files: owner.files))
        _ = try carol.repo.importPackage(full.data, me: carol.me, files: carol.files)
        _ = try bob.repo.importPackage(full.data, me: bob.me, files: bob.files)
        XCTAssertEqual(try carol.repo.snapshot(projectId: p.id).patients.count, 3, "viewers read everything")
        // A viewer's local edit never leaves as data.
        let key = try XCTUnwrap(try carol.repo.snapshot(projectId: p.id).fields.first { $0.type == .number || $0.type == .integer }?.key)
        // b7: the viewer's UI and store refuse edits; a change made anyway (b6 build, direct write) never leaves as data.
        XCTAssertThrowsError(try carol.repo.setValue(projectId: p.id, patientId: pts[2].id, fieldKey: key, value: "99", missing: nil, actor: "Carol")) {
            XCTAssertEqual($0 as? RepositoryError, .readOnly)
        }
        try carol.repo.writer.write { try FieldValue(projectId: p.id, patientId: pts[2].id, fieldKey: key, value: "99").insert($0) }
        let cp = try XCTUnwrap(try carol.repo.makePackage(spaceId: spaceId, me: carol.me, files: carol.files))
        XCTAssertEqual(cp.records, 0)
        let s = try owner.repo.importPackage(cp.data, me: owner.me, files: owner.files)
        XCTAssertEqual(s.changed, 0)
        XCTAssertEqual(try owner.repo.spaceInfo(spaceId: spaceId, me: owner.me).members.count, 2, "Carol's self-join learned from her package")
        // The invite was for one device only.
        let dave = try device("dave")
        try dave.repo.joinSpace(code: inv.code, myName: "Dave", me: dave.me)
        let dp = try XCTUnwrap(try dave.repo.makePackage(spaceId: spaceId, me: dave.me, files: dave.files))
        XCTAssertThrowsError(try owner.repo.importPackage(dp.data, me: owner.me, files: owner.files)) { XCTAssertEqual($0 as? SyncError, .authorNotMember) }
        // Owner removes Bob → key epoch 1; the next package cannot be opened by Bob, Carol can.
        _ = try owner.repo.importPackage(try XCTUnwrap(try bob.repo.makePackage(spaceId: spaceId, me: bob.me, files: bob.files)).data, me: owner.me, files: owner.files)
        try owner.repo.removeMember(spaceId: spaceId, deviceId: bob.me.deviceId, me: owner.me)
        XCTAssertEqual(try owner.repo.spaceInfo(spaceId: spaceId, me: owner.me).currentEpoch, 1)
        try owner.repo.setValue(projectId: p.id, patientId: pts[0].id, fieldKey: key, value: "50", missing: nil, actor: "主任")
        let next = try XCTUnwrap(try owner.repo.makePackage(spaceId: spaceId, full: true, me: owner.me, files: owner.files))
        XCTAssertThrowsError(try bob.repo.importPackage(next.data, me: bob.me, files: bob.files)) { XCTAssertEqual($0 as? SyncError, .removedFromSpace) }
        let cs = try carol.repo.importPackage(next.data, me: carol.me, files: carol.files)
        XCTAssertGreaterThan(cs.updated, 0)
        XCTAssertEqual(try carol.repo.spaceInfo(spaceId: spaceId, me: carol.me).currentEpoch, 1)
        // Bob's later package is refused by the owner.
        try bob.repo.setValue(projectId: p.id, patientId: pts[1].id, fieldKey: key, value: "1", missing: nil, actor: "Bob")
        let bp = try XCTUnwrap(try bob.repo.makePackage(spaceId: spaceId, me: bob.me, files: bob.files))
        let rs = try owner.repo.importPackage(bp.data, me: owner.me, files: owner.files)
        XCTAssertEqual(rs.changed, 0); XCTAssertGreaterThan(rs.rejected, 0)
    }

    func testIdenticalPDFIsStoredOnceAndItsFactsNotDoubled() throws {
        let (owner, bob, p, pts, _, spaceId) = try shared()
        try exchange(owner, bob, spaceId)
        // Both members add the same PDF before they next meet (each extracts it on their own device).
        let pdf = Data("%PDF-1.4 synthetic shared report".utf8)
        let sha = SyncCrypto.sha256Hex(pdf)
        func add(_ d: Device, _ actor: String) throws -> Document {
            let id = NewID.make()
            try pdf.write(to: d.files.root.appendingPathComponent("Files/\(id).pdf"))
            let doc = Document(id: id, projectId: p.id, patientId: pts[1].id, fileName: "\(actor).pdf", storedPath: "Files/\(id).pdf", kind: .labReport,
                               pageCount: 1, sha256: sha)
            try d.repo.addDocument(doc, actor: actor)
            let lab = LabResult(patientId: pts[1].id, specimen: .serum, itemId: 900061, rawName: "AST", value: 20, unit: "U/L",
                                sampledAt: Date(timeIntervalSince1970: 1_900_100_000), sourceDocumentId: id)
            try d.repo.saveExtraction(ExtractionOutput(labs: [lab], engine: "rule"), document: doc, actor: actor)
            return doc
        }
        let mine = try add(owner, "主任")
        let theirs = try add(bob, "Bob")
        let kept = min(mine.id, theirs.id)          // b7: every device keeps the copy with the smaller id
        let pk = try XCTUnwrap(try bob.repo.makePackage(spaceId: spaceId, me: bob.me, files: bob.files))
        let s = try owner.repo.importPackage(pk.data, me: owner.me, files: owner.files)
        XCTAssertEqual(s.duplicateDocuments, 1); XCTAssertEqual(s.files, 0, "the file is already here")
        let snap = try owner.repo.snapshot(projectId: p.id)
        XCTAssertEqual(snap.documents.filter { $0.sha256 == sha }.map(\.id), [kept], "one document per PDF")
        XCTAssertEqual(snap.labs.filter { $0.itemId == 900061 }.count, 1, "its result is not counted twice")
        // Bob's next package does not resend it, and the owner's own copy never comes back as a tombstone.
        try exchange(owner, bob, spaceId)
        XCTAssertEqual(try owner.repo.snapshot(projectId: p.id).documents.filter { $0.sha256 == sha }.count, 1)
        XCTAssertEqual(try bob.repo.snapshot(projectId: p.id).documents.filter { $0.sha256 == sha }.map(\.id), [kept])
        XCTAssertEqual(try bob.repo.snapshot(projectId: p.id).labs.filter { $0.itemId == 900061 }.count, 1)
    }

    func testNearbyExchangeBetweenTwoDatabases() async throws {
        let (owner, bob, p, pts, _, spaceId) = try shared()
        let key = try XCTUnwrap(try owner.repo.snapshot(projectId: p.id).fields.first { $0.type == .number || $0.type == .integer }?.key)
        let (ca, cb) = MemoryChannel.pair()
        async let ra = NearbyExchange.run(channel: ca, endpoint: owner.endpoint, spaceId: spaceId)
        async let rb = NearbyExchange.run(channel: cb, endpoint: bob.endpoint, spaceId: spaceId)
        let (x, y) = try await (ra, rb)
        XCTAssertEqual(x.peerName, "Bob"); XCTAssertEqual(y.peerName, "主任")
        XCTAssertGreaterThan(y.received?.inserted ?? 0, 30)
        XCTAssertEqual(try bob.repo.snapshot(projectId: p.id).patients.count, 3)
        XCTAssertNotNil(try owner.repo.spaceInfo(spaceId: spaceId, me: owner.me).lastSynced(bob.me.deviceId))
        XCTAssertNotNil(try bob.repo.spaceInfo(spaceId: spaceId, me: bob.me).lastSynced(owner.me.deviceId))
        // Second round: only Bob's new edit travels; acknowledged sequence numbers keep packages incremental.
        try bob.repo.setValue(projectId: p.id, patientId: pts[2].id, fieldKey: key, value: "12", missing: nil, actor: "Bob")
        let (c1, c2) = MemoryChannel.pair()
        async let r1 = NearbyExchange.run(channel: c1, endpoint: owner.endpoint, spaceId: spaceId)
        async let r2 = NearbyExchange.run(channel: c2, endpoint: bob.endpoint, spaceId: spaceId)
        let (o2, b2) = try await (r1, r2)
        XCTAssertEqual(o2.received?.conflicts, 0)
        XCTAssertGreaterThanOrEqual(o2.received?.changed ?? 0, 1)
        XCTAssertNil(b2.received, "owner had nothing new")
        XCTAssertLessThan(c2.sentBytes, ca.sentBytes)
        XCTAssertEqual(try owner.repo.snapshot(projectId: p.id).values.first { $0.patientId == pts[2].id && $0.fieldKey == key }?.value, "12")
    }

    func testUpgradeFromB5DatabaseAddsSyncTables() throws {
        let queue = try DatabaseQueue(configuration: AppDatabase.configuration())
        try AppDatabase.migrator.migrate(queue, upTo: "v6_catalog")
        let project = Project(name: "b5 project", centerCode: "C01")
        let patient = Patient(projectId: project.id, studyCode: "C01-0001", dateShiftDays: 5)
        try queue.write { db in
            try project.insert(db); try patient.insert(db)
            try ProjectSettings(projectId: project.id).insert(db)
            try FieldDefinition(projectId: project.id, key: "age", fieldNumber: 1001, label: "年龄", type: .integer).insert(db)
            // b19: the row as that schema had it (fieldValue gained sourcePage / sourceBox in v12_b19).
            try db.execute(sql: """
                INSERT INTO fieldValue (id, projectId, patientId, fieldKey, instance, arrayIndex, value, origin, confidence, reviewStatus, updatedAt, updatedBy)
                VALUES (?, ?, ?, ?, 0, 0, ?, 'manual', 1, 'accepted', ?, '')
                """, arguments: [NewID.make(), project.id, patient.id, "age", "61", Date()])
        }
        let repo = CohortRepository(try AppDatabase(queue))
        try queue.read { db in
            for t in ["syncSpace", "syncSpaceKey", "syncMember", "syncPeer", "syncState", "syncConflict", "syncLog", "centerImport"] {
                XCTAssertTrue(try db.tableExists(t), t)
            }
        }
        XCTAssertEqual(try repo.snapshot(projectId: project.id).values.first?.value, "61")
        XCTAssertTrue(try repo.spaces().isEmpty)
        let me = DeviceIdentity()
        let s = try repo.createSpace(projectId: project.id, hospital: "h", department: "d", myName: "me", me: me)
        let pk = try XCTUnwrap(try repo.makePackage(spaceId: s.id, me: me, files: DirectoryFileStore(root: FileManager.default.temporaryDirectory)))
        XCTAssertGreaterThanOrEqual(pk.records, 4)
        XCTAssertThrowsError(try repo.createSpace(projectId: project.id, hospital: "h", department: "d", myName: "me", me: me))
    }

    func testCenterTablesImportReportAndMerge() throws {
        let a = try device("centerA"), b = try device("centerB")
        let (pa, _, _) = try seed(a)
        let (pb, _, _) = try seed(b)
        var proj = try b.repo.snapshot(projectId: pb.id).project; proj.centerCode = "B02"
        try b.repo.updateProject(proj, actor: "b")
        let (zip, table) = try b.repo.exportCenterTable(projectId: pb.id)
        XCTAssertEqual(table.rows.count, 3)
        XCTAssertTrue(table.rows.allSatisfy { $0[1].hasPrefix("B02-") })
        let rep = try a.repo.importCenterTable(zip, projectId: pa.id, actor: "a")
        XCTAssertEqual(rep.centerCode, "B02"); XCTAssertGreaterThan(rep.matchedFields, 10)
        XCTAssertFalse(rep.mismatches.contains { $0.kind == .extraInRemote }, "same template → every field matches")
        _ = try a.repo.importCenterTable(zip, projectId: pa.id, actor: "a")
        XCTAssertEqual(try a.repo.centerImports(projectId: pa.id).count, 1, "re-import replaces the centre's earlier table")
        let merged = CSV.parse(try a.repo.mergedCenterTable(projectId: pa.id), delimiter: ",")
        XCTAssertEqual(merged.count, 1 + 3 + 3)
        XCTAssertThrowsError(try a.repo.importCenterTable(try a.repo.exportCenterTable(projectId: pa.id).zip, projectId: pa.id, actor: "a")) {
            XCTAssertEqual($0 as? CenterExchangeError, .sameCenter)
        }
        // No PDFs, no facts, no free text, no date shift in the centre file.
        let names = try Zip.read(zip).map(\.name)
        XCTAssertEqual(Set(names), ["analysis.csv", "manifest.json"])
        XCTAssertFalse(String(decoding: zip, as: UTF8.self).contains("dateShift"))
    }
}
