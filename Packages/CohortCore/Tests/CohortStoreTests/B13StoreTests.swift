// b13 store tests (synthetic data only):
//  P0-1 encrypted whole-library backup → restore (round trip, wrong code, tampered file, path safety), snapshot before
//       migrations, backup reminder rule;
//  P0-4 department packages carry redacted copies; the original is sealed to the owner only; stored names;
//  P0-5 export review state, reviewed-only default, freeze metadata counts;
//  P0-6 project delete → tombstone with archived audit, files listed and removed, certificate, orphan sweep.

import XCTest
import GRDB
@testable import CohortCore
@testable import CohortStore

final class B13StoreTests: XCTestCase {
    var dirs: [URL] = []
    override func tearDown() { for d in dirs { try? FileManager.default.removeItem(at: d) } }

    func tempDir(_ name: String) throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("b13-\(name)-\(NewID.make())", isDirectory: true)
        try FileManager.default.createDirectory(at: d.appendingPathComponent("Files"), withIntermediateDirectories: true)
        dirs.append(d)
        return d
    }

    /// A library on disk: database at root/cohort.sqlite, one project, 2 patients, 2 documents with files, one value
    /// waiting for review.
    func library(_ root: URL, name: String = "合成项目") throws -> (AppDatabase, CohortRepository, Project, [Document]) {
        let db = try AppDatabase.open(at: root.appendingPathComponent("cohort.sqlite"))
        let repo = CohortRepository(db)
        let t = try XCTUnwrap(TemplateLibrary.builtIn(id: TemplateLibrary.periopId))
        let p = Project(name: name, centerCode: "SYN", dateShiftPolicy: .alreadyShifted)
        let inst = t.instantiate(projectId: p.id)
        try repo.createProject(p, fields: inst.fields, rules: inst.rules, qc: inst.qc, actor: "测试")
        var docs: [Document] = []
        for i in 1...2 {
            let pt = Patient(projectId: p.id, studyCode: "SYN-000\(i)", sex: .male, dateShiftDays: 10 + i)
            try repo.addPatient(pt, actor: "测试")
            let pdf = Data("%PDF-1.4 synthetic \(i) \(NewID.make())".utf8)
            let id = NewID.make()
            try pdf.write(to: root.appendingPathComponent("Files/\(id).pdf"))
            let d = Document(id: id, projectId: p.id, patientId: pt.id, fileName: "SYN_\(i).pdf", storedPath: "Files/\(id).pdf", kind: .labReport,
                             pageCount: 1, sha256: SyncCrypto.sha256Hex(pdf), ocrText: "ALT 3\(i) U/L", textSource: .pdfText)
            try repo.addDocument(d, actor: "测试")
            docs.append(d)
        }
        let key = try XCTUnwrap(inst.fields.first { $0.type == .number || $0.type == .integer }?.key)
        let pid = try repo.snapshot(projectId: p.id).patients[0].id
        try db.writer.write { db in
            try FieldValue(projectId: p.id, patientId: pid, fieldKey: key, value: "7", origin: .extracted, reviewStatus: .pending).insert(db)
        }
        return (db, repo, p, docs)
    }

    // MARK: P0-1

    func testBackupRoundTripRestoresDatabaseAndFiles() throws {
        let root = try tempDir("src")
        let (db, repo, p, docs) = try library(root)
        let code = LibraryBackup.makeCode()
        let out = try tempDir("out").appendingPathComponent("library.cohortbackup")
        let ident = Data(#"{"deviceId":"dev-x"}"#.utf8)
        let m = try LibraryBackupService.make(database: db, root: root, to: out, code: code, appVersion: "1.0 (13)", deviceName: "测试机",
                                              extras: [(LibraryBackup.deviceIdentityEntry, ident)], workDirectory: try tempDir("work"))
        XCTAssertEqual(m.fileCount, 2)
        XCTAssertEqual(m.projects.first?.patients, 2)
        XCTAssertEqual(m.projects.first?.documents, 2)
        XCTAssertEqual(m.schemaVersion, AppDatabase.schemaVersion)
        // Encrypted: no plaintext project name, file name or PDF bytes in the file.
        let raw = try Data(contentsOf: out)
        XCTAssertNil(raw.range(of: Data("合成项目".utf8)))
        XCTAssertNil(raw.range(of: Data("%PDF-1.4 synthetic".utf8)))
        XCTAssertEqual(try LibraryBackup.readManifest(out, code: code).backupId, m.backupId)

        // A new device: empty folder, stage, swap in, open.
        let target = try tempDir("dst")
        try "old".write(to: target.appendingPathComponent("Files/stale.pdf"), atomically: true, encoding: .utf8)
        let staging = target.appendingPathComponent("RestoreStaging")
        let staged = try LibraryRestore.stage(backup: out, code: code.lowercased().replacingOccurrences(of: "-", with: " "), staging: staging)
        XCTAssertEqual(staged.backupId, m.backupId)
        XCTAssertEqual(LibraryRestore.meta(LibraryBackup.deviceIdentityEntry, staging: staging), ident)
        let safety = try LibraryRestore.swapIn(staging: staging, root: target)
        XCTAssertTrue(FileManager.default.fileExists(atPath: safety.appendingPathComponent("Files/stale.pdf").path), "previous library kept aside")
        let restored = CohortRepository(try AppDatabase.open(at: target.appendingPathComponent("cohort.sqlite")))
        let s = try restored.snapshot(projectId: p.id)
        XCTAssertEqual(s.patients.count, 2)
        XCTAssertEqual(Set(s.documents.map(\.id)), Set(docs.map(\.id)))
        for d in docs {
            let a = try Data(contentsOf: root.appendingPathComponent(d.storedPath))
            let b = try Data(contentsOf: target.appendingPathComponent(d.storedPath))
            XCTAssertEqual(a, b)
        }
        XCTAssertEqual(try restored.audit(projectId: p.id).count, try repo.audit(projectId: p.id).count)
    }

    func testBackupRejectsWrongCodeAndTampering() throws {
        let root = try tempDir("src2")
        let (db, _, _, _) = try library(root)
        let code = LibraryBackup.makeCode()
        let out = try tempDir("o2").appendingPathComponent("b.cohortbackup")
        try LibraryBackupService.make(database: db, root: root, to: out, code: code, appVersion: "", deviceName: "", workDirectory: try tempDir("w2"))
        XCTAssertThrowsError(try LibraryBackup.readManifest(out, code: LibraryBackup.makeCode())) { XCTAssertEqual($0 as? LibraryBackupError, .badCode) }
        XCTAssertThrowsError(try LibraryBackup.readManifest(out, code: "not a code")) { XCTAssertEqual($0 as? LibraryBackupError, .badCode) }
        // Flip one byte near the end (inside a sealed chunk): the restore stops and nothing is swapped in.
        var bytes = try Data(contentsOf: out)
        bytes[bytes.count - 40] ^= 0xFF
        let bad = out.deletingLastPathComponent().appendingPathComponent("bad.cohortbackup")
        try bytes.write(to: bad)
        let staging = try tempDir("st").appendingPathComponent("RestoreStaging")
        XCTAssertThrowsError(try LibraryRestore.stage(backup: bad, code: code, staging: staging))
        XCTAssertFalse(FileManager.default.fileExists(atPath: staging.path))
        // Not a backup at all.
        let junk = out.deletingLastPathComponent().appendingPathComponent("junk.cohortbackup")
        try Data("hello".utf8).write(to: junk)
        XCTAssertThrowsError(try LibraryBackup.readManifest(junk, code: code)) { XCTAssertEqual($0 as? LibraryBackupError, .notABackup) }
        XCTAssertNil(LibraryBackup.safeRelativePath("../evil"))
        XCTAssertNil(LibraryBackup.safeRelativePath("/etc/passwd"))
        XCTAssertEqual(LibraryBackup.safeRelativePath("files/a.pdf"), "files/a.pdf")
    }

    func testLargeEntryStreamsInChunks() throws {
        let dir = try tempDir("big")
        let big = dir.appendingPathComponent("big.bin")
        var d = Data(count: LibraryBackup.chunkSize * 2 + 123)
        for i in stride(from: 0, to: d.count, by: 4096) { d[i] = UInt8(i % 251) }
        try d.write(to: big)
        let empty = dir.appendingPathComponent("empty.bin")
        try Data().write(to: empty)
        let code = LibraryBackup.makeCode()
        let out = dir.appendingPathComponent("x.cohortbackup")
        try LibraryBackup.write(to: out, code: code, manifest: BackupManifest(appVersion: "", schemaVersion: "", deviceName: "", projects: []),
                                sources: [("files/big.bin", big), ("files/empty.bin", empty)])
        let x = dir.appendingPathComponent("x")
        let m = try LibraryBackup.extract(out, code: code, to: x)
        XCTAssertEqual(m.entries.count, 2)
        XCTAssertEqual(try Data(contentsOf: x.appendingPathComponent("files/big.bin")), d)
        XCTAssertEqual(try Data(contentsOf: x.appendingPathComponent("files/empty.bin")), Data())
    }

    func testSnapshotBeforeMigration() throws {
        let root = try tempDir("mig")
        let url = root.appendingPathComponent("cohort.sqlite")
        // A database migrated only up to v8 (as a b12 install left it).
        do {
            let q = try DatabaseQueue(path: url.path)
            try AppDatabase.migrator.migrate(q, upTo: "v8_b7")
            try q.close()
        }
        let snaps = root.appendingPathComponent("Snapshots")
        let (db, snap) = try AppDatabase.openWithSnapshot(at: url, snapshotDirectory: snaps)
        let s = try XCTUnwrap(snap)
        XCTAssertTrue(s.lastPathComponent.hasPrefix("pre-v8_b7-"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: s.path))
        XCTAssertTrue(try db.quickCheck())
        try db.writer.close()
        // Already current: no new snapshot.
        let (_, again) = try AppDatabase.openWithSnapshot(at: url, snapshotDirectory: snaps)
        XCTAssertNil(again)
        // Fresh database: nothing to protect.
        let (_, fresh) = try AppDatabase.openWithSnapshot(at: root.appendingPathComponent("new.sqlite"), snapshotDirectory: snaps)
        XCTAssertNil(fresh)
    }

    func testBackupReminderRule() {
        let now = Date()
        XCTAssertFalse(LibraryBackup.reminderDue(lastBackup: nil, hasStudyData: false, now: now))
        XCTAssertTrue(LibraryBackup.reminderDue(lastBackup: nil, hasStudyData: true, now: now))
        XCTAssertFalse(LibraryBackup.reminderDue(lastBackup: now.addingTimeInterval(-3 * 86_400), hasStudyData: true, now: now))
        XCTAssertTrue(LibraryBackup.reminderDue(lastBackup: now.addingTimeInterval(-8 * 86_400), hasStudyData: true, now: now))
        XCTAssertEqual(LibraryBackup.daysSince(now.addingTimeInterval(-8 * 86_400 - 60), now: now), 8)
    }

    // MARK: P0-6

    func testDeleteProjectLeavesTombstoneAndRemovesFiles() throws {
        let root = try tempDir("del")
        let (db, repo, p, docs) = try library(root)
        let (_, _, keep, keepDocs) = try { () throws -> (AppDatabase, CohortRepository, Project, [Document]) in
            // A second project on the same database keeps its files.
            let t = try XCTUnwrap(TemplateLibrary.builtIn(id: TemplateLibrary.periopId))
            let q = Project(name: "保留项目", centerCode: "KEEP", dateShiftPolicy: .alreadyShifted)
            let inst = t.instantiate(projectId: q.id)
            try repo.createProject(q, fields: inst.fields, rules: inst.rules, qc: inst.qc, actor: "测试")
            let pdf = Data("%PDF keep \(NewID.make())".utf8)
            let id = NewID.make()
            try pdf.write(to: root.appendingPathComponent("Files/\(id).pdf"))
            let d = Document(id: id, projectId: q.id, fileName: "k.pdf", storedPath: "Files/\(id).pdf", kind: .other, pageCount: 1,
                             sha256: SyncCrypto.sha256Hex(pdf), ocrText: "", textSource: .pdfText)
            try repo.addDocument(d, actor: "测试")
            return (db, repo, q, [d])
        }()
        let auditBefore = try repo.audit(projectId: p.id).count
        let del = try repo.deleteProject(id: p.id, actor: "主任", deviceId: "dev-1")
        XCTAssertEqual(Set(del.filePaths), Set(docs.map(\.storedPath)))
        XCTAssertEqual(del.tombstone.patientCount, 2)
        XCTAssertEqual(del.tombstone.documentCount, 2)
        XCTAssertEqual(del.tombstone.auditCount, auditBefore + 1)
        XCTAssertTrue(del.tombstone.auditCSV.contains("project deleted"))
        XCTAssertEqual(del.tombstone.auditSHA256, SHA256.hex(del.tombstone.auditCSV))
        XCTAssertTrue(try repo.projects().allSatisfy { $0.id != p.id })
        // The audit of the project is gone from the project tables, but kept in the tombstone.
        XCTAssertEqual(try repo.audit(projectId: p.id).count, 0)
        let r = OrphanFiles.deleteProjectFiles(del.filePaths, root: root, hashes: docs.map(\.sha256))
        XCTAssertEqual(r.deleted, 2); XCTAssertEqual(r.failed, 0)
        try repo.recordFileDestruction(tombstoneId: del.tombstone.id, deleted: r.deleted, failed: r.failed, identityTableDestroyed: true)
        for d in docs { XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(d.storedPath).path)) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent(keepDocs[0].storedPath).path))
        let t = try XCTUnwrap(try repo.tombstones().first)
        XCTAssertTrue(t.filesDestroyed)
        XCTAssertTrue(t.identityTableDestroyed)
        let cert = DestructionCertificate.markdown(t, appVersion: "1.0 (13)")
        XCTAssertTrue(cert.contains("合成项目")); XCTAssertTrue(cert.contains(t.auditSHA256)); XCTAssertTrue(cert.contains("2 deleted"))
        _ = keep
    }

    func testOrphanSweep() throws {
        let root = try tempDir("orph")
        let (_, repo, _, docs) = try library(root)
        let stray = root.appendingPathComponent("Files/failed-import.pdf")
        try Data("x".utf8).write(to: stray)
        let fresh = root.appendingPathComponent("Files/just-written.pdf")
        try Data("y".utf8).write(to: fresh)
        let cacheDir = root.appendingPathComponent(DirectoryFileStore.redactedCacheFolder)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let liveCache = cacheDir.appendingPathComponent("\(docs[0].sha256.prefix(32)).pdf")
        let deadCache = cacheDir.appendingPathComponent("\(String(repeating: "0", count: 32)).pdf")
        try Data("r".utf8).write(to: liveCache); try Data("r".utf8).write(to: deadCache)
        // Make everything but `fresh` look old.
        let old = Date().addingTimeInterval(-3600)
        for u in [stray, liveCache, deadCache] + docs.map({ root.appendingPathComponent($0.storedPath) }) {
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: u.path)
        }
        let found = OrphanFiles.find(root: root, referenced: try repo.referencedFilePaths(), documentHashes: try repo.referencedDocumentHashes())
        XCTAssertEqual(Set(found.map(\.lastPathComponent)), [stray.lastPathComponent, deadCache.lastPathComponent])
        XCTAssertEqual(OrphanFiles.delete(found).deleted, 2)
        for d in docs { XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent(d.storedPath).path)) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: fresh.path), "recent files are left alone")
    }

    // MARK: P0-4 stored names

    func testImportedDocumentGetsStoredNameAndLegacyRename() throws {
        let root = try tempDir("names")
        let (_, repo, p, docs) = try library(root)
        let pdf = Data("%PDF imported \(NewID.make())".utf8)
        let d = Document(projectId: p.id, fileName: "张三_入院记录.pdf", storedPath: "Files/x.pdf", kind: .admissionNote, pageCount: 1,
                         sha256: SyncCrypto.sha256Hex(pdf), ocrText: "", textSource: .pdfText)
        let now = DayMath.parse("2026-12-14 10:00")!
        let (stored, original) = try repo.addImportedDocument(d, actor: "测试", language: "zh-Hans", now: now)
        XCTAssertEqual(original, "张三_入院记录.pdf")
        XCTAssertEqual(stored.fileName, "入院记录_2026-12-14_003.pdf")
        XCTAssertFalse(try repo.snapshot(projectId: p.id).documents.contains { $0.fileName.contains("张三") })
        XCTAssertFalse(try repo.audit(projectId: p.id).contains { $0.note.contains("张三") || $0.newValue.contains("张三") })
        XCTAssertThrowsError(try repo.addImportedDocument(d, actor: "测试", language: "zh-Hans")) {
            XCTAssertEqual($0 as? RepositoryError, .duplicateDocument)
        }
        // Older documents (SYN_1.pdf, SYN_2.pdf) are renamed; originals come back for the identity table.
        let legacy = try repo.documentsWithOriginalNames()
        XCTAssertEqual(Set(legacy.map(\.id)), Set(docs.map(\.id)))
        let originals = try repo.renameToStoredNames(legacy, language: "en", actor: "测试")
        XCTAssertEqual(Set(originals.values), ["SYN_1.pdf", "SYN_2.pdf"])
        XCTAssertTrue(try repo.documentsWithOriginalNames().isEmpty)
        XCTAssertTrue(try repo.snapshot(projectId: p.id).documents.allSatisfy { DocumentNaming.isStoredName($0.fileName) })
    }

    // MARK: P0-5

    func testExportReviewStateAndFreezeCounts() throws {
        let root = try tempDir("exp")
        let (_, repo, p, _) = try library(root)
        let s = try repo.snapshot(projectId: p.id)
        let pendingKey = try XCTUnwrap(s.values.first { $0.reviewStatus == .pending }?.fieldKey)
        XCTAssertEqual(CohortRepository.pendingReviewCount(s.values), 1)
        // Default recipe: reviewed only.
        let r = ExportRecipe(projectId: p.id, name: "t", fields: [RecipeField(fieldKey: pendingKey)])
        XCTAssertTrue(r.reviewedOnly)
        let files = Exporter.bundle(r, ExportInput(project: s.project, fields: s.fields, patients: s.patients, values: s.values, version: nil,
                                                   openQCIssues: 4))
        let csv = String(decoding: try XCTUnwrap(files.first { $0.name.hasSuffix(".csv") && !$0.name.hasPrefix("codebook") && $0.name != "value_times.csv" && $0.name != "missing_report.csv" }).data, as: UTF8.self)
        XCTAssertFalse(csv.contains(",7"), "the pending value is left out")
        let readme = String(decoding: try XCTUnwrap(files.first { $0.name == "README.md" }).data, as: UTF8.self)
        XCTAssertTrue(readme.contains("reviewed values only")); XCTAssertTrue(readme.contains("1 values waiting for review were left out"))
        XCTAssertTrue(readme.contains("Open QC issues at export: 4"))
        let summary = try JSONSerialization.jsonObject(with: try XCTUnwrap(files.first { $0.name == "export_summary.json" }).data) as? [String: Any]
        XCTAssertEqual(summary?["pending_review_in_selection"] as? Int, 1)
        XCTAssertEqual(summary?["pending_review_exported"] as? Int, 0)
        // Including pending values: warned, and value_times says which.
        var all = r; all.reviewedOnly = false
        let f2 = Exporter.bundle(all, ExportInput(project: s.project, fields: s.fields, patients: s.patients, values: s.values, version: nil))
        let readme2 = String(decoding: try XCTUnwrap(f2.first { $0.name == "README.md" }).data, as: UTF8.self)
        XCTAssertTrue(readme2.contains("NOT yet reviewed"))
        let times = CSV.parse(String(decoding: try XCTUnwrap(f2.first { $0.name == "value_times.csv" }).data, as: UTF8.self)
            .replacingOccurrences(of: "\u{FEFF}", with: ""))
        XCTAssertEqual(times[0].last, "review_status")
        XCTAssertTrue(times.dropFirst().contains { $0.last == "pending" })
        // Freeze records the counts.
        let v = try repo.freeze(projectId: p.id, major: false, note: "", actor: "测试", openQCIssues: 4)
        XCTAssertEqual(v.metadata?.pendingReviewValues, 1)
        XCTAssertEqual(v.metadata?.openQCIssues, 4)
        XCTAssertTrue(v.changelog.contains("1 values were still waiting for review"))
        // Old metadata (before b13) still decodes.
        XCTAssertNotNil(DatasetMetadata.decode(#"{"appVersion":"","dictionaryVersion":"d","schemaVersion":"v8_b7","rules":[],"modelVersions":[],"factCounts":{},"staleDerivedValues":0}"#))
    }

    // MARK: P0-4 redacted sync

    struct Dev {
        let repo: CohortRepository
        let me: DeviceIdentity
        let files: DirectoryFileStore
    }

    /// Fake redactor: marks the copy and drops the original bytes (the app renders pages and covers identifier lines).
    static let fakeRedactor: @Sendable (Data) -> Data? = { d in Data("%PDF-REDACTED ".utf8) + Data(SyncCrypto.sha256Hex(d).utf8) }

    func dev(_ name: String) throws -> Dev {
        let dir = try tempDir("sync-\(name)")
        return Dev(repo: CohortRepository(try AppDatabase.inMemory()), me: DeviceIdentity(deviceId: "dev-\(name)"),
                   files: DirectoryFileStore(root: dir, redactor: Self.fakeRedactor))
    }

    func testPackagesCarryRedactedCopiesAndOriginalOnlyForOwner() throws {
        let owner = try dev("owner"), bob = try dev("bob"), carol = try dev("carol")
        let t = try XCTUnwrap(TemplateLibrary.builtIn(id: TemplateLibrary.periopId))
        let p = Project(name: "合成", centerCode: "A01", dateShiftPolicy: .alreadyShifted)
        let inst = t.instantiate(projectId: p.id)
        try owner.repo.createProject(p, fields: inst.fields, rules: inst.rules, qc: inst.qc, actor: "主任")
        let space = try owner.repo.createSpace(projectId: p.id, hospital: "合成医院", department: "麻醉科", myName: "主任", me: owner.me)
        for (d, n) in [(bob, "Bob"), (carol, "Carol")] {
            let inv = try owner.repo.makeInvite(spaceId: space.id, role: .editor, validDays: 7, maxUses: 1, me: owner.me)
            try d.repo.joinSpace(code: inv.code, myName: n, me: d.me)
            // The owner learns the member through their first package.
            _ = try owner.repo.importPackage(try XCTUnwrap(try d.repo.makePackage(spaceId: space.id, me: d.me, files: d.files)).data,
                                             me: owner.me, files: owner.files)
        }
        // As after joining: the owner's full package reaches both members (they learn the owner's keys from it).
        let welcome = try XCTUnwrap(try owner.repo.makePackage(spaceId: space.id, full: true, me: owner.me, files: owner.files))
        for d in [bob, carol] { _ = try d.repo.importPackage(welcome.data, me: d.me, files: d.files) }
        // Bob uploads an original ("姓名：张三" in it).
        let original = Data("%PDF-1.4 姓名：张三 身份证号 synthetic \(NewID.make())".utf8)
        let id = NewID.make()
        try original.write(to: bob.files.root.appendingPathComponent("Files/\(id).pdf"))
        let doc = Document(id: id, projectId: p.id, fileName: "化验单_2026-12-14_001.pdf", storedPath: "Files/\(id).pdf", kind: .labReport,
                           pageCount: 1, sha256: SyncCrypto.sha256Hex(original), ocrText: "姓名：[已去标识]", textSource: .pdfText)
        try bob.repo.addDocument(doc, actor: "Bob")
        let pk = try XCTUnwrap(try bob.repo.makePackage(spaceId: space.id, me: bob.me, files: bob.files))
        XCTAssertEqual(pk.redactedFiles, 1)
        XCTAssertNil(pk.data.range(of: Data("张三".utf8)), "the package never carries the original in the clear")
        // Owner: opens the sealed original.
        let so = try owner.repo.importPackage(pk.data, me: owner.me, files: owner.files)
        XCTAssertEqual(so.originalsReceived, 1)
        let od = try XCTUnwrap(try owner.repo.snapshot(projectId: p.id).documents.first { $0.id == id || $0.sha256 == doc.sha256 })
        XCTAssertEqual(owner.files.read(storedPath: od.storedPath), original)
        // Carol (member) gets the same package by AirDrop: redacted copy only.
        let sc = try carol.repo.importPackage(pk.data, me: carol.me, files: carol.files)
        XCTAssertEqual(sc.originalsReceived, 0)
        XCTAssertEqual(sc.redactedFiles, 1)
        let cd = try XCTUnwrap(try carol.repo.snapshot(projectId: p.id).documents.first { $0.sha256 == doc.sha256 })
        XCTAssertTrue(cd.storedPath.hasSuffix(DirectoryFileStore.redactedSuffix))
        let cdata = try XCTUnwrap(carol.files.read(storedPath: cd.storedPath))
        XCTAssertTrue(cdata.starts(with: Data("%PDF-REDACTED".utf8)))
        XCTAssertNil(cdata.range(of: Data("张三".utf8)))
        // The owner relays to a member: redacted again, never the original.
        let full = try XCTUnwrap(try owner.repo.makePackage(spaceId: space.id, full: true, me: owner.me, files: owner.files))
        XCTAssertNil(full.data.range(of: Data("张三".utf8)))
        XCTAssertGreaterThanOrEqual(full.redactedFiles, 1)
        // Carol relays her redacted copy as it is (she has no original).
        let fromCarol = try XCTUnwrap(try carol.repo.makePackage(spaceId: space.id, full: true, me: carol.me, files: carol.files))
        XCTAssertEqual(fromCarol.filesWithheld, 0)
        XCTAssertNil(fromCarol.data.range(of: Data("张三".utf8)))
    }

    func testFileWithheldWhenNoRedactedCopy() throws {
        let owner = try dev("o2")
        let failing = DirectoryFileStore(root: owner.files.root, redactor: { _ in nil })
        let t = try XCTUnwrap(TemplateLibrary.builtIn(id: TemplateLibrary.periopId))
        let p = Project(name: "合成", centerCode: "A02", dateShiftPolicy: .alreadyShifted)
        let inst = t.instantiate(projectId: p.id)
        try owner.repo.createProject(p, fields: inst.fields, rules: inst.rules, qc: inst.qc, actor: "主任")
        let space = try owner.repo.createSpace(projectId: p.id, hospital: "合成医院", department: "麻醉科", myName: "主任", me: owner.me)
        let original = Data("%PDF 姓名：李四 \(NewID.make())".utf8)
        let id = NewID.make()
        try original.write(to: owner.files.root.appendingPathComponent("Files/\(id).pdf"))
        try owner.repo.addDocument(Document(id: id, projectId: p.id, fileName: "x.pdf", storedPath: "Files/\(id).pdf", kind: .other, pageCount: 1,
                                            sha256: SyncCrypto.sha256Hex(original), ocrText: "", textSource: .pdfText), actor: "主任")
        let pk = try XCTUnwrap(try owner.repo.makePackage(spaceId: space.id, full: true, me: owner.me, files: failing))
        XCTAssertEqual(pk.files, 0)
        XCTAssertEqual(pk.filesWithheld, 1)
        XCTAssertNil(pk.data.range(of: Data("李四".utf8)))
    }
}
