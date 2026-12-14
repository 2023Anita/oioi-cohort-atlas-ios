// OiOi Cohort Atlas · b13 store (P0 before real patient data):
//  • P0-6 project deletion leaves a tombstone outside the project (who, when, which project, how many patients /
//    documents, the project's audit archived with its SHA-256, how many original files were destroyed) and returns
//    the project's files so the app can delete them; a 销毁证明 (destruction certificate) is made from the tombstone.
//    Orphan files (on disk, in no document) are found for the launch sweep.
//  • P0-4 documents imported by a person get a stored name 文档类型_日期_序号 (the original name goes to the
//    identity table only); older documents can be renamed the same way.
//  • P0-5 freezing records how many values were still waiting for review and how many QC issues were open.
//  • P0-1 whole-library backup (SQLite online backup + Files/), restore into a staging folder and swap in, and a
//    local snapshot of the database before any migration.

import Foundation
import GRDB
import CohortCore

// MARK: - P0-6 tombstones

public struct ProjectTombstone: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var projectId: String
    public var projectName: String
    public var centerCode: String
    public var ethicsApprovalRef: String
    public var isDemo: Bool
    public var deletedAt: Date
    public var deletedBy: String
    public var deviceId: String
    public var patientCount: Int
    public var documentCount: Int
    public var valueCount: Int
    public var factCount: Int
    public var versionCount: Int
    public var auditCount: Int
    /// The project's audit log at deletion (CSV), so it does not vanish with the project.
    public var auditCSV: String
    public var auditSHA256: String
    public var filesListed: Int
    public var filesDeleted: Int
    public var filesFailed: Int
    public var identityTableDestroyed: Bool
    public var note: String

    public init(id: String = NewID.make(), projectId: String, projectName: String, centerCode: String = "", ethicsApprovalRef: String = "",
                isDemo: Bool = false, deletedAt: Date = Date(), deletedBy: String, deviceId: String = "", patientCount: Int = 0,
                documentCount: Int = 0, valueCount: Int = 0, factCount: Int = 0, versionCount: Int = 0, auditCount: Int = 0,
                auditCSV: String = "", auditSHA256: String = "", filesListed: Int = 0, filesDeleted: Int = 0, filesFailed: Int = 0,
                identityTableDestroyed: Bool = false, note: String = "") {
        self.id = id; self.projectId = projectId; self.projectName = projectName; self.centerCode = centerCode
        self.ethicsApprovalRef = ethicsApprovalRef; self.isDemo = isDemo; self.deletedAt = deletedAt; self.deletedBy = deletedBy
        self.deviceId = deviceId; self.patientCount = patientCount; self.documentCount = documentCount; self.valueCount = valueCount
        self.factCount = factCount; self.versionCount = versionCount; self.auditCount = auditCount; self.auditCSV = auditCSV
        self.auditSHA256 = auditSHA256; self.filesListed = filesListed; self.filesDeleted = filesDeleted; self.filesFailed = filesFailed
        self.identityTableDestroyed = identityTableDestroyed; self.note = note
    }

    /// Every original file of the project is gone from this device.
    public var filesDestroyed: Bool { filesFailed == 0 && filesDeleted >= filesListed }
}

extension ProjectTombstone: FetchableRecord, PersistableRecord { public static let databaseTableName = "projectTombstone" }

/// What deleting a project leaves for the app to do: delete these files (relative to the library root).
public struct ProjectDeletion: Sendable {
    public var tombstone: ProjectTombstone
    public var filePaths: [String]
}

extension AppDatabase {
    static func migrateV9(_ db: Database) throws {
        try db.create(table: "projectTombstone") { t in
            t.primaryKey("id", .text)
            t.column("projectId", .text).notNull()          // no foreign key: the project is gone
            t.column("projectName", .text).notNull()
            t.column("centerCode", .text).notNull().defaults(to: "")
            t.column("ethicsApprovalRef", .text).notNull().defaults(to: "")
            t.column("isDemo", .boolean).notNull().defaults(to: false)
            t.column("deletedAt", .datetime).notNull()
            t.column("deletedBy", .text).notNull()
            t.column("deviceId", .text).notNull().defaults(to: "")
            t.column("patientCount", .integer).notNull().defaults(to: 0)
            t.column("documentCount", .integer).notNull().defaults(to: 0)
            t.column("valueCount", .integer).notNull().defaults(to: 0)
            t.column("factCount", .integer).notNull().defaults(to: 0)
            t.column("versionCount", .integer).notNull().defaults(to: 0)
            t.column("auditCount", .integer).notNull().defaults(to: 0)
            t.column("auditCSV", .text).notNull().defaults(to: "")
            t.column("auditSHA256", .text).notNull().defaults(to: "")
            t.column("filesListed", .integer).notNull().defaults(to: 0)
            t.column("filesDeleted", .integer).notNull().defaults(to: 0)
            t.column("filesFailed", .integer).notNull().defaults(to: 0)
            t.column("identityTableDestroyed", .boolean).notNull().defaults(to: false)
            t.column("note", .text).notNull().defaults(to: "")
        }
    }
}

public enum AuditArchive {
    public static let header = ["at_utc", "actor", "action", "entity", "entity_id", "field", "old_value", "new_value", "note"]

    public static func csv(_ entries: [AuditEntry]) -> String {
        CSV.write([header] + entries.sorted { $0.at < $1.at }.map {
            [DayMath.iso($0.at), $0.actor, $0.action.rawValue, $0.entity, $0.entityId, $0.field, $0.oldValue, $0.newValue, $0.note]
        })
    }
}

extension CohortRepository {
    /// Delete a project (b13): first a tombstone outside the project — counts and the archived audit log — then the
    /// project rows (cascade). Returns the stored files only this project used; the caller deletes them and reports back
    /// with `recordFileDestruction`.
    @discardableResult
    public func deleteProject(id: String, actor: String = "", deviceId: String = "", note: String = "", now: Date = Date()) throws -> ProjectDeletion {
        try writer.write { db in
            guard let p = try Project.fetchOne(db, key: id) else { throw RepositoryError.projectNotFound }
            let docs = try Document.filter(Column("projectId") == id).fetchAll(db)
            let patientIds = try String.fetchAll(db, sql: "SELECT id FROM patient WHERE projectId = ?", arguments: [id])
            func count(_ table: String) throws -> Int {
                guard !patientIds.isEmpty else { return 0 }
                return try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table) WHERE patientId IN (SELECT id FROM patient WHERE projectId = ?)",
                                        arguments: [id]) ?? 0
            }
            let facts = try count("labResult") + count("clinicalEvent") + count("observation")
            let values = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM fieldValue WHERE projectId = ?", arguments: [id]) ?? 0
            let versions = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM datasetVersion WHERE projectId = ?", arguments: [id]) ?? 0
            try AuditEntry(projectId: id, at: now, actor: actor, action: .delete, entity: "project", entityId: id, oldValue: p.name,
                           note: "project deleted; tombstone kept outside the project" + (note.isEmpty ? "" : " · " + note)).insert(db)
            let audit = try AuditEntry.filter(Column("projectId") == id).fetchAll(db)
            let csv = AuditArchive.csv(audit)
            // Files no other project's document points at.
            let paths = Set(docs.map(\.storedPath).filter { !$0.isEmpty })
            var mine: [String] = []
            for path in paths.sorted() {
                let elsewhere = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM document WHERE storedPath = ? AND projectId <> ?", arguments: [path, id]) ?? 0
                if elsewhere == 0 { mine.append(path) }
            }
            let t = ProjectTombstone(projectId: id, projectName: p.name, centerCode: p.centerCode, ethicsApprovalRef: p.ethicsApprovalRef,
                                     isDemo: p.isDemo, deletedAt: now, deletedBy: actor, deviceId: deviceId, patientCount: patientIds.count,
                                     documentCount: docs.count, valueCount: values, factCount: facts, versionCount: versions,
                                     auditCount: audit.count, auditCSV: csv, auditSHA256: SHA256.hex(csv), filesListed: mine.count, note: note)
            try t.insert(db)
            _ = try Project.deleteOne(db, key: id)
            return ProjectDeletion(tombstone: t, filePaths: mine)
        }
    }

    /// After the files of a deleted project were removed: how many went, how many could not be removed.
    public func recordFileDestruction(tombstoneId: String, deleted: Int, failed: Int, identityTableDestroyed: Bool) throws {
        try writer.write { db in
            guard var t = try ProjectTombstone.fetchOne(db, key: tombstoneId) else { return }
            t.filesDeleted = deleted; t.filesFailed = failed; t.identityTableDestroyed = identityTableDestroyed
            try t.update(db)
        }
    }

    public func tombstones() throws -> [ProjectTombstone] {
        try writer.read { try ProjectTombstone.order(Column("deletedAt").desc).fetchAll($0) }
    }

    /// Every stored path a document points at (all projects) — what the orphan sweep keeps.
    public func referencedFilePaths() throws -> Set<String> {
        try writer.read { Set(try String.fetchAll($0, sql: "SELECT DISTINCT storedPath FROM document")) }
    }

    /// SHA-256 of every document (all projects) — what the redacted-copy cache keeps.
    public func referencedDocumentHashes() throws -> Set<String> {
        try writer.read { Set(try String.fetchAll($0, sql: "SELECT DISTINCT sha256 FROM document")) }
    }

    // MARK: P0-4 stored names

    /// Next 序号 for a stored name in this project (one more than the highest used; 1 for the first).
    static func nextDocumentSequence(_ db: Database, projectId: String) throws -> Int {
        let names = try String.fetchAll(db, sql: "SELECT fileName FROM document WHERE projectId = ?", arguments: [projectId])
        let used = names.compactMap { n -> Int? in
            guard DocumentNaming.isStoredName(n) else { return nil }
            let stem = (n as NSString).deletingPathExtension
            return stem.split(separator: "_").last.flatMap { Int($0) }
        }
        return max(used.max() ?? 0, names.count) + 1
    }

    /// Add a document a person imported: it is stored as 文档类型_日期_序号 (`language` = app language); the original name
    /// is returned for the identity table and is not stored here.
    @discardableResult
    public func addImportedDocument(_ d: Document, actor: String, language: String, now: Date = Date()) throws -> (document: Document, originalName: String) {
        var doc = d
        let original = d.fileName
        try writer.write { db in
            try self.ensureWritable(db, projectId: d.projectId)
            if try Document.filter(Column("projectId") == d.projectId && Column("sha256") == d.sha256).fetchCount(db) > 0 {
                throw RepositoryError.duplicateDocument
            }
            doc.fileName = DocumentNaming.storedName(kind: d.kind, date: now, sequence: try Self.nextDocumentSequence(db, projectId: d.projectId),
                                                     language: language)
            try doc.insert(db)
            if let pid = doc.patientId { try reassign(patientIds: [pid], db: db) }
            try AuditEntry(projectId: doc.projectId, actor: actor, action: .create, entity: "document", entityId: doc.id,
                           note: "\(doc.kind.rawValue), \(doc.pageCount) pages, sha256 \(doc.sha256.prefix(12)), stored as \(doc.fileName)").insert(db)
        }
        return (doc, original)
    }

    /// Documents (non-demo projects) still carrying a picked file's own name, oldest first.
    public func documentsWithOriginalNames() throws -> [Document] {
        try writer.read { db in
            try Document.fetchAll(db, sql: """
                SELECT document.* FROM document JOIN project ON project.id = document.projectId
                WHERE project.isDemo = 0 ORDER BY document.importedAt
                """).filter { !DocumentNaming.isStoredName($0.fileName) }
        }
    }

    /// Give documents stored names (one transaction); returns document id → original name for the identity table.
    @discardableResult
    public func renameToStoredNames(_ docs: [Document], language: String, actor: String) throws -> [String: String] {
        try writer.write { db in
            var originals: [String: String] = [:]
            for d0 in docs {
                guard var d = try Document.fetchOne(db, key: d0.id), !DocumentNaming.isStoredName(d.fileName) else { continue }
                originals[d.id] = d.fileName
                d.fileName = DocumentNaming.storedName(kind: d.kind, date: d.importedAt,
                                                       sequence: try Self.nextDocumentSequence(db, projectId: d.projectId), language: language)
                try d.update(db)
                try AuditEntry(projectId: d.projectId, actor: actor, action: .update, entity: "document", entityId: d.id, field: "fileName",
                               newValue: d.fileName, note: "b13: original file name removed from the research database").insert(db)
            }
            return originals
        }
    }

    // MARK: P0-5 review counts

    /// Values (present or coded) still waiting for review, optionally only for some fields.
    public static func pendingReviewCount(_ values: [FieldValue], fieldKeys: Set<String>? = nil) -> Int {
        values.filter { v in
            v.reviewStatus == .pending && (v.isPresent || v.missing != nil) && (fieldKeys.map { $0.contains(v.fieldKey) } ?? true)
        }.count
    }
}

// MARK: - P0-6 destruction certificate

public enum DestructionCertificate {
    /// Markdown certificate for one tombstone (五语 labels are the app's; this text is bilingual zh / en so it can be
    /// filed with an ethics committee).
    public static func markdown(_ t: ProjectTombstone, appVersion: String, generatedAt: Date = Date()) -> String {
        """
        # 数据销毁证明 · Data destruction certificate

        - 项目 Project: \(t.projectName)\(t.centerCode.isEmpty ? "" : " (\(t.centerCode))")
        - 项目 ID Project id: `\(t.projectId)`
        - 伦理批件号 Ethics approval: \(t.ethicsApprovalRef.isEmpty ? "—" : t.ethicsApprovalRef)
        - 删除时间 Deleted at (UTC): \(DayMath.iso(t.deletedAt))
        - 删除人 Deleted by: \(t.deletedBy.isEmpty ? "—" : t.deletedBy) · 设备 Device: `\(t.deviceId.isEmpty ? "—" : t.deviceId)`
        - 研究对象 Patients: \(t.patientCount) · 文档 Documents: \(t.documentCount) · 变量值 Values: \(t.valueCount) · 事实 Facts: \(t.factCount) · 冻结版本 Frozen versions: \(t.versionCount)
        - 原件文件 Original files on this device: \(t.filesListed) listed, \(t.filesDeleted) deleted, \(t.filesFailed) not deleted
        - 身份对照表 Identity table: \(t.identityTableDestroyed ? "已销毁 destroyed" : "无 / 未在本机 none on this device")
        - 审计记录 Audit entries archived: \(t.auditCount) · SHA-256 `\(t.auditSHA256)` (audit_log.csv)
        - 结论 Result: \(t.filesDestroyed ? "本机上该项目的数据库记录与原件均已删除。All database rows and original files of this project were deleted from this device." : "⚠︎ 部分原件未能删除，见上。Some original files could not be deleted (see above).")

        本证明只涉及这一台设备。其他设备（科室成员）、已导出的文件、AirDrop / 文件 App 中的副本和整库备份需各自删除。
        This certificate covers this device only. Copies on other devices (department members), exported files, packages
        in AirDrop / Files and library backups must be deleted separately.

        Generated \(DayMath.iso(generatedAt)) UTC · OiOi Cohort Atlas \(appVersion)
        """
    }
}

// MARK: - P0-6 orphan files

public enum OrphanFiles {
    /// Files in `root/Files` that no document points at (top level), and cached redacted copies whose document is gone.
    /// Files modified in the last `grace` seconds are skipped (an import may be writing them).
    public static func find(root: URL, referenced: Set<String>, documentHashes: Set<String>, now: Date = Date(),
                            grace: TimeInterval = 600) -> [URL] {
        let fm = FileManager.default
        let files = root.appendingPathComponent("Files", isDirectory: true)
        var out: [URL] = []
        func old(_ u: URL) -> Bool {
            let m = (try? fm.attributesOfItem(atPath: u.path)[.modificationDate] as? Date) ?? nil
            return now.timeIntervalSince(m ?? .distantPast) >= grace
        }
        for name in (try? fm.contentsOfDirectory(atPath: files.path)) ?? [] {
            let u = files.appendingPathComponent(name)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: u.path, isDirectory: &isDir), !isDir.boolValue else { continue }
            if !referenced.contains("Files/" + name), old(u) { out.append(u) }
        }
        let cacheDir = root.appendingPathComponent(DirectoryFileStore.redactedCacheFolder, isDirectory: true)
        let prefixes = Set(documentHashes.map { String($0.prefix(32)) })
        for name in (try? fm.contentsOfDirectory(atPath: cacheDir.path)) ?? [] {
            let stem = (name as NSString).deletingPathExtension
            let u = cacheDir.appendingPathComponent(name)
            if !prefixes.contains(stem), old(u) { out.append(u) }
        }
        return out.sorted { $0.path < $1.path }
    }

    /// Delete files; returns (deleted, failed).
    @discardableResult
    public static func delete(_ urls: [URL]) -> (deleted: Int, failed: Int) {
        var d = 0, f = 0
        for u in urls {
            if !FileManager.default.fileExists(atPath: u.path) { d += 1; continue }
            do { try FileManager.default.removeItem(at: u); d += 1 } catch { f += 1 }
        }
        return (d, f)
    }

    /// Delete a deleted project's stored files (paths relative to `root`) and any cached redacted copies of them.
    public static func deleteProjectFiles(_ paths: [String], root: URL, hashes: [String] = []) -> (deleted: Int, failed: Int) {
        var r = delete(paths.map { root.appendingPathComponent($0) })
        let cache = root.appendingPathComponent(DirectoryFileStore.redactedCacheFolder, isDirectory: true)
        let extra = delete(hashes.map { cache.appendingPathComponent("\($0.prefix(32)).pdf") }.filter { FileManager.default.fileExists(atPath: $0.path) })
        r.failed += extra.failed
        return r
    }
}

// MARK: - P0-1 whole-library backup and restore

extension AppDatabase {
    /// Copy the live database into a new file at `url` (SQLite online backup: consistent while the app writes).
    public func copy(to url: URL) throws {
        try? FileManager.default.removeItem(at: url)
        let dst = try DatabaseQueue(path: url.path)
        try writer.backup(to: dst)
        try dst.close()
    }

    /// Open the database at `url`; when migrations are pending on an existing database, first keep a copy of it in
    /// `snapshotDirectory` (pre-<last migration>-<time>.sqlite; the newest `keep` are kept). Returns the snapshot made.
    public static func openWithSnapshot(at url: URL, snapshotDirectory: URL, keep: Int = 3, now: Date = Date()) throws -> (database: AppDatabase, snapshot: URL?) {
        let pool = try DatabasePool(path: url.path, configuration: configuration())
        let m = migrator
        let (applied, complete) = try pool.read { db in (try m.appliedMigrations(db), try m.hasCompletedMigrations(db)) }
        var snap: URL?
        if !applied.isEmpty && !complete {
            try FileManager.default.createDirectory(at: snapshotDirectory, withIntermediateDirectories: true)
            let stamp = DayMath.iso(now).replacingOccurrences(of: " ", with: "_").replacingOccurrences(of: ":", with: "")
            let dest = snapshotDirectory.appendingPathComponent("pre-\(applied.last ?? "v0")-\(stamp).sqlite")
            let dst = try DatabaseQueue(path: dest.path)
            try pool.backup(to: dst)
            try dst.close()
            StorageLocation.protect(dest)
            snap = dest
            let all = ((try? FileManager.default.contentsOfDirectory(atPath: snapshotDirectory.path)) ?? [])
                .filter { $0.hasPrefix("pre-") && $0.hasSuffix(".sqlite") }
                .map { snapshotDirectory.appendingPathComponent($0) }
                .sorted { a, b in
                    let da = (try? FileManager.default.attributesOfItem(atPath: a.path)[.modificationDate] as? Date) ?? .distantPast
                    let dbb = (try? FileManager.default.attributesOfItem(atPath: b.path)[.modificationDate] as? Date) ?? .distantPast
                    return (da ?? .distantPast) > (dbb ?? .distantPast)
                }
            for old in all.dropFirst(keep) { try? FileManager.default.removeItem(at: old) }
        }
        return (try AppDatabase(pool), snap)
    }

    /// Quick integrity check (PRAGMA quick_check) — used on a restored database before it replaces the live one.
    public func quickCheck() throws -> Bool {
        try writer.read { try String.fetchOne($0, sql: "PRAGMA quick_check") == "ok" }
    }

    /// Project summaries for a backup manifest.
    public func projectSummaries() throws -> [BackupManifest.ProjectSummary] {
        try writer.read { db in
            try Project.order(Column("createdAt")).fetchAll(db).map { p in
                BackupManifest.ProjectSummary(
                    id: p.id, name: p.name,
                    patients: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM patient WHERE projectId = ?", arguments: [p.id]) ?? 0,
                    documents: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM document WHERE projectId = ?", arguments: [p.id]) ?? 0,
                    isDemo: p.isDemo)
            }
        }
    }
}

public enum LibraryBackupService {
    /// Write an encrypted backup of the whole library to `url`: database (online backup), every document's stored file
    /// that exists under `root`, and `extras` (entry name → data, e.g. the device identity for 换机迁移). `workDirectory`
    /// holds the temporary database copy and is cleaned up.
    @discardableResult
    public static func make(database: AppDatabase, root: URL, to url: URL, code: String, appVersion: String, deviceName: String,
                            extras: [(name: String, data: Data)] = [], workDirectory: URL, now: Date = Date()) throws -> BackupManifest {
        let fm = FileManager.default
        try fm.createDirectory(at: workDirectory, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDirectory) }
        let dbCopy = workDirectory.appendingPathComponent("cohort.sqlite")
        try database.copy(to: dbCopy)
        var sources: [(name: String, file: URL)] = [(LibraryBackup.databaseEntry, dbCopy)]
        let paths = try database.writer.read { Set(try String.fetchAll($0, sql: "SELECT DISTINCT storedPath FROM document")) }
        for p in paths.sorted() where p.hasPrefix("Files/") {
            let u = root.appendingPathComponent(p)
            if fm.fileExists(atPath: u.path) { sources.append((LibraryBackup.filesPrefix + String(p.dropFirst("Files/".count)), u)) }
        }
        for (i, e) in extras.enumerated() {
            let u = workDirectory.appendingPathComponent("extra-\(i)")
            try e.data.write(to: u)
            sources.append((e.name, u))
        }
        let manifest = BackupManifest(createdAt: now, appVersion: appVersion, schemaVersion: AppDatabase.schemaVersion, deviceName: deviceName,
                                      projects: try database.projectSummaries())
        let m = try LibraryBackup.write(to: url, code: code, manifest: manifest, sources: sources)
        StorageLocation.protect(url)
        return m
    }
}

public enum LibraryRestore {
    public enum RestoreError: Error, Equatable, Sendable { case noDatabase, databaseDamaged }

    /// Unseal a backup into `staging` (root/RestoreStaging) and check its database: it must open (migrations run on the
    /// staged copy) and pass quick_check. Nothing live is touched.
    @discardableResult
    public static func stage(backup: URL, code: String, staging: URL) throws -> BackupManifest {
        try? FileManager.default.removeItem(at: staging)
        let m: BackupManifest
        do { m = try LibraryBackup.extract(backup, code: code, to: staging) } catch {
            try? FileManager.default.removeItem(at: staging); throw error
        }
        let db = staging.appendingPathComponent(LibraryBackup.databaseEntry)
        guard FileManager.default.fileExists(atPath: db.path) else { throw RestoreError.noDatabase }
        do {
            let opened = try AppDatabase.open(at: db)
            guard try opened.quickCheck() else { throw RestoreError.databaseDamaged }
            try opened.writer.close()
        } catch let e as RestoreError { throw e } catch { throw RestoreError.databaseDamaged }
        return m
    }

    /// Replace the live library with a staged one. The current database and Files/ move to root/PreRestore-<time> first
    /// (kept as a safety copy until the person removes it); the live database must be closed before this is called.
    /// Returns the safety folder.
    @discardableResult
    public static func swapIn(staging: URL, root: URL, now: Date = Date()) throws -> URL {
        let fm = FileManager.default
        let stamp = DayMath.iso(now).replacingOccurrences(of: " ", with: "_").replacingOccurrences(of: ":", with: "")
        let safety = root.appendingPathComponent("PreRestore-\(stamp)", isDirectory: true)
        try fm.createDirectory(at: safety, withIntermediateDirectories: true)
        for name in ["cohort.sqlite", "cohort.sqlite-wal", "cohort.sqlite-shm", "Files"] {
            let u = root.appendingPathComponent(name)
            if fm.fileExists(atPath: u.path) { try fm.moveItem(at: u, to: safety.appendingPathComponent(name)) }
        }
        let stagedDB = staging.appendingPathComponent(LibraryBackup.databaseEntry)
        for suffix in ["", "-wal", "-shm"] {
            let u = URL(fileURLWithPath: stagedDB.path + suffix)
            if fm.fileExists(atPath: u.path) { try fm.moveItem(at: u, to: root.appendingPathComponent("cohort.sqlite" + suffix)) }
        }
        let stagedFiles = staging.appendingPathComponent(String(LibraryBackup.filesPrefix.dropLast()), isDirectory: true)
        let files = root.appendingPathComponent("Files", isDirectory: true)
        if fm.fileExists(atPath: stagedFiles.path) { try fm.moveItem(at: stagedFiles, to: files) }
        else { try fm.createDirectory(at: files, withIntermediateDirectories: true) }
        try? StorageLocation.prepare(files)
        StorageLocation.protect(root.appendingPathComponent("cohort.sqlite"))
        return safety
    }

    /// Data of a meta entry left in the staging folder (device identity, settings), if the backup had it.
    public static func meta(_ entry: String, staging: URL) -> Data? {
        try? Data(contentsOf: staging.appendingPathComponent(entry))
    }
}
