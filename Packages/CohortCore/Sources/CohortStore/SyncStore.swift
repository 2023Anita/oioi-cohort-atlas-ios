// OiOi Cohort Atlas · P2 department space store: spaces, roster, keys, per-row sync state, incremental sealed
// packages (facts + review state + source PDFs), merge with conflicts for people to resolve, sync log, and
// imported second-centre analysis tables. No server and no iCloud: packages move by AirDrop / Files or
// directly between nearby devices; a hospital-intranet relay can carry the same bytes later.
//
// Change tracking is by content hash: before a package is made or applied, every shared row of the space's
// project is hashed; a row whose hash moved since the last scan is a local change (new version, author = this
// device, next local sequence number). Packages for a peer carry rows with a sequence number above what that
// peer acknowledged (files: above the last export), never rows that came from that peer.

import Foundation
import GRDB
import CohortCore

// MARK: - records

public struct SyncSpace: Codable, Sendable, Hashable, Identifiable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "syncSpace"
    public var id: String
    public var projectId: String
    public var genesis: Data
    public var currentEpoch: Int
    public var localSeq: Int
    public var autoSync: Bool
    public var joinedAt: Date
    /// b7 (v8): this device's id in the space, so the store can tell its own role (read-only lock) and Field ID
    /// block without being handed the identity. Empty on spaces joined before b7 until `bindDevice` runs.
    public var myDeviceId: String = ""
    public var genesisRecord: SpaceGenesis? { try? CanonicalJSON.decode(SpaceGenesis.self, from: genesis) }
}

struct SyncSpaceKey: Codable, Sendable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "syncSpaceKey"
    var spaceId: String
    var epoch: Int
    var key: Data
    var record: Data?
}

struct SyncMemberRow: Codable, Sendable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "syncMember"
    var spaceId: String
    var deviceId: String
    var record: Data
}

public struct SyncPeerState: Codable, Sendable, Hashable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "syncPeer"
    public var spaceId: String
    /// A member device id, or "files" for packages exported to AirDrop / Files.
    public var peerId: String
    public var lastSentSeq: Int
    public var lastSyncedAt: Date?
    public var lastReceivedAt: Date?
    public var rosterHash: String
}

struct SyncStateRow: Codable, Sendable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "syncState"
    var spaceId: String
    var entity: String
    var key: String
    var projectId: String
    var recordId: String
    var hash: String
    var version: Int
    var ancestors: String
    var authorDeviceId: String
    var createdByDeviceId: String
    var modifiedAt: Date
    var deleted: Bool
    var seq: Int
    var origin: String
    var fileSHA: String
    var fileOrigin: String

    var local: SyncLocalState {
        SyncLocalState(hash: hash, version: version, ancestors: ancestorList, deleted: deleted)
    }
    var ancestorList: [String] { (try? JSONDecoder().decode([String].self, from: Data(ancestors.utf8))) ?? [] }
    static func encode(_ a: [String]) -> String { String(data: (try? JSONEncoder().encode(a)) ?? Data("[]".utf8), encoding: .utf8) ?? "[]" }
}

public struct SyncConflict: Codable, Sendable, Hashable, Identifiable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "syncConflict"
    public var id: String
    public var spaceId: String
    public var projectId: String
    public var entity: String
    public var key: String
    public var local: Data
    public var incoming: Data
    public var packageId: String
    public var detectedAt: Date
    public var resolvedAt: Date?
    public var resolution: String
    public var reason: String

    public var localRecord: SyncRecord? { try? CanonicalJSON.decode(SyncRecord.self, from: local) }
    public var incomingRecord: SyncRecord? { try? CanonicalJSON.decode(SyncRecord.self, from: incoming) }
}

public struct SyncLogEntry: Codable, Sendable, Hashable, Identifiable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "syncLog"
    public var id: String
    public var spaceId: String
    public var at: Date
    /// export | import | nearby | invite | join | create | member | resolve
    public var kind: String
    public var packageId: String
    public var peer: String
    public var summary: Data
    public var note: String
    public var importSummary: SyncImportSummary? { try? CanonicalJSON.decode(SyncImportSummary.self, from: summary) }
}

public struct CenterImport: Codable, Sendable, Hashable, Identifiable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "centerImport"
    public var id: String
    public var projectId: String
    public var centerCode: String
    public var importedAt: Date
    public var zip: Data
    public var report: Data
    public var rows: Int
    /// b7 (v8): CenterMapping JSON.
    public var mapping: String = "{}"
    public var matchReport: CenterMatchReport? { try? JSONDecoder().decode(CenterMatchReport.self, from: report) }
}

/// Where source PDFs live (the app's protected Files folder; a temp folder in tests).
public protocol SyncFileStore: Sendable {
    func read(storedPath: String) -> Data?
    func exists(storedPath: String) -> Bool
    /// Store a received PDF; returns its stored path. Content-addressed, so the same file is written once.
    func write(_ data: Data, sha256: String) throws -> String
    /// b13 (P0-4): store a received redacted copy (kept apart from originals: `Files/sync-<sha>.redacted.pdf`).
    func writeRedacted(_ data: Data, sha256: String) throws -> String
    /// b13: whether packages carry redacted copies (the app) or the originals (b6–b12 behaviour; core tests only).
    var redactsOutgoing: Bool { get }
    /// b13: a redacted copy of the original stored at `storedPath` (cached), or nil when none can be made — the file is
    /// then withheld from the package rather than sent unredacted.
    func redactedCopy(storedPath: String, sha256: String) -> Data?
}

extension SyncFileStore {
    /// The file at `storedPath` is itself a redacted copy received from another member (it is relayed as it is).
    public func isRedactedCopy(storedPath: String) -> Bool { storedPath.hasSuffix(DirectoryFileStore.redactedSuffix) }
}

public struct DirectoryFileStore: SyncFileStore {
    public let root: URL
    /// b13: makes a redacted copy of an original PDF (the app renders pages and covers identifier lines). nil = send
    /// originals (core tests written before b13).
    public let redactor: (@Sendable (Data) -> Data?)?
    public static let redactedSuffix = ".redacted.pdf"
    /// Cached redacted copies of this device's originals: Files/RedactedCache/<sha prefix>.pdf.
    public static let redactedCacheFolder = "Files/RedactedCache"

    public init(root: URL, redactor: (@Sendable (Data) -> Data?)? = nil) { self.root = root; self.redactor = redactor }
    public var redactsOutgoing: Bool { redactor != nil }
    public func read(storedPath: String) -> Data? { storedPath.isEmpty ? nil : try? Data(contentsOf: root.appendingPathComponent(storedPath)) }
    public func exists(storedPath: String) -> Bool { !storedPath.isEmpty && FileManager.default.fileExists(atPath: root.appendingPathComponent(storedPath).path) }

    public func redactedCopy(storedPath: String, sha256: String) -> Data? {
        guard let redactor else { return nil }
        if isRedactedCopy(storedPath: storedPath) { return read(storedPath: storedPath) }
        let cache = root.appendingPathComponent(Self.redactedCacheFolder).appendingPathComponent("\(sha256.prefix(32)).pdf")
        if let d = try? Data(contentsOf: cache) { return d }
        guard let original = read(storedPath: storedPath), let r = redactor(original) else { return nil }
        try? FileManager.default.createDirectory(at: cache.deletingLastPathComponent(), withIntermediateDirectories: true)
        Self.writeProtected(r, to: cache)
        return r
    }

    public func writeRedacted(_ data: Data, sha256: String) throws -> String {
        let rel = "Files/sync-\(sha256.prefix(32))" + Self.redactedSuffix
        let url = root.appendingPathComponent(rel)
        if !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            Self.writeProtected(data, to: url)
        }
        return rel
    }

    static func writeProtected(_ data: Data, to url: URL) {
        #if os(iOS)
        try? data.write(to: url, options: [.atomic, .completeFileProtection])
        #else
        try? data.write(to: url, options: .atomic)
        #endif
        StorageLocation.protect(url)
    }

    public func write(_ data: Data, sha256: String) throws -> String {
        let rel = "Files/sync-\(sha256.prefix(32)).pdf"
        let url = root.appendingPathComponent(rel)
        if !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            #if os(iOS)
            try data.write(to: url, options: [.atomic, .completeFileProtection])
            #else
            try data.write(to: url, options: .atomic)
            #endif
            StorageLocation.protect(url)
        }
        return rel
    }
}

public enum SyncError: Error, Equatable, Sendable, LocalizedError {
    case unknownSpace, alreadyMember, notOwner, projectAlreadyShared, keyUnavailable(Int), authorNotMember, badSignature,
         removedFromSpace, cannotRemoveOwner, noConflict
    /// b7: the package is not a sealed package at all (truncated / wrong file).
    case malformedPackage
    public var errorDescription: String? { "\(self)" }
}

// MARK: - migration

extension AppDatabase {
    static func migrateV7(_ db: Database) throws {
        try db.create(table: "syncSpace") { t in
            t.primaryKey("id", .text)
            t.column("projectId", .text).notNull().unique().references("project", onDelete: .cascade)
            t.column("genesis", .blob).notNull()
            t.column("currentEpoch", .integer).notNull()
            t.column("localSeq", .integer).notNull()
            t.column("autoSync", .boolean).notNull().defaults(to: true)
            t.column("joinedAt", .datetime).notNull()
        }
        try db.create(table: "syncSpaceKey") { t in
            t.column("spaceId", .text).notNull().references("syncSpace", onDelete: .cascade)
            t.column("epoch", .integer).notNull()
            t.column("key", .blob).notNull()
            t.column("record", .blob)
            t.primaryKey(["spaceId", "epoch"])
        }
        try db.create(table: "syncMember") { t in
            t.column("spaceId", .text).notNull().references("syncSpace", onDelete: .cascade)
            t.column("deviceId", .text).notNull()
            t.column("record", .blob).notNull()
            t.primaryKey(["spaceId", "deviceId"])
        }
        try db.create(table: "syncPeer") { t in
            t.column("spaceId", .text).notNull().references("syncSpace", onDelete: .cascade)
            t.column("peerId", .text).notNull()
            t.column("lastSentSeq", .integer).notNull()
            t.column("lastSyncedAt", .datetime)
            t.column("lastReceivedAt", .datetime)
            t.column("rosterHash", .text).notNull().defaults(to: "")
            t.primaryKey(["spaceId", "peerId"])
        }
        try db.create(table: "syncState") { t in
            t.column("spaceId", .text).notNull().references("syncSpace", onDelete: .cascade)
            t.column("entity", .text).notNull()
            t.column("key", .text).notNull()
            t.column("projectId", .text).notNull()
            t.column("recordId", .text).notNull()
            t.column("hash", .text).notNull()
            t.column("version", .integer).notNull()
            t.column("ancestors", .text).notNull()
            t.column("authorDeviceId", .text).notNull()
            t.column("createdByDeviceId", .text).notNull()
            t.column("modifiedAt", .datetime).notNull()
            t.column("deleted", .boolean).notNull()
            t.column("seq", .integer).notNull()
            t.column("origin", .text).notNull()
            t.column("fileSHA", .text).notNull().defaults(to: "")
            t.column("fileOrigin", .text).notNull().defaults(to: "")
            t.primaryKey(["spaceId", "entity", "key"])
        }
        try db.create(index: "syncState_seq", on: "syncState", columns: ["spaceId", "seq"])
        try db.create(table: "syncConflict") { t in
            t.primaryKey("id", .text)
            t.column("spaceId", .text).notNull().references("syncSpace", onDelete: .cascade)
            t.column("projectId", .text).notNull()
            t.column("entity", .text).notNull()
            t.column("key", .text).notNull()
            t.column("local", .blob).notNull()
            t.column("incoming", .blob).notNull()
            t.column("packageId", .text).notNull()
            t.column("detectedAt", .datetime).notNull()
            t.column("resolvedAt", .datetime)
            t.column("resolution", .text).notNull()
            t.column("reason", .text).notNull()
        }
        try db.create(table: "syncLog") { t in
            t.primaryKey("id", .text)
            t.column("spaceId", .text).notNull().indexed().references("syncSpace", onDelete: .cascade)
            t.column("at", .datetime).notNull()
            t.column("kind", .text).notNull()
            t.column("packageId", .text).notNull()
            t.column("peer", .text).notNull()
            t.column("summary", .blob).notNull()
            t.column("note", .text).notNull()
        }
        try db.create(table: "centerImport") { t in
            t.primaryKey("id", .text)
            t.column("projectId", .text).notNull().references("project", onDelete: .cascade)
            t.column("centerCode", .text).notNull()
            t.column("importedAt", .datetime).notNull()
            t.column("zip", .blob).notNull()
            t.column("report", .blob).notNull()
            t.column("rows", .integer).notNull()
            t.uniqueKey(["projectId", "centerCode"])
        }
    }
}

// MARK: - entity table

/// How one table takes part in sync. Payload = canonical JSON of the row without device-local columns
/// (`localKeys`) and, for natural-key rows, without the row id (ids differ between devices).
struct SyncEntityDef: Sendable {
    let name: String
    let natural: Bool
    let localKeys: [String]
    let rows: @Sendable (Database, String) throws -> [(key: String, id: String, json: [String: Any])]
    /// Local row id for a sync key (nil = none).
    let localId: @Sendable (Database, String, String) throws -> String?
    let localJSON: @Sendable (Database, String) throws -> [String: Any]?
    let save: @Sendable (Database, [String: Any]) throws -> Void
    let delete: @Sendable (Database, String) throws -> Void
}

private func jsonObject<R: Encodable>(_ r: R) throws -> [String: Any] {
    (try JSONSerialization.jsonObject(with: CanonicalJSON.encode(r))) as? [String: Any] ?? [:]
}

private func record<R: Decodable>(_ type: R.Type, _ obj: [String: Any]) throws -> R {
    try CanonicalJSON.decode(R.self, from: JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]))
}

private func entity<R: Codable & FetchableRecord & PersistableRecord & Sendable>(
    _ name: String, _ type: R.Type, natural: Bool = false, localKeys: [String] = [],
    fetch: @escaping @Sendable (Database, String) throws -> [R], id: @escaping @Sendable (R) -> String,
    key: @escaping @Sendable (R) -> String, findByKey: (@Sendable (Database, String, String) throws -> R?)? = nil
) -> SyncEntityDef {
    SyncEntityDef(
        name: name, natural: natural, localKeys: localKeys,
        rows: { db, pid in try fetch(db, pid).map { r in (key(r), id(r), try jsonObject(r)) } },
        localId: { db, pid, k in
            if let f = findByKey { return try f(db, pid, k).map(id) }
            return try R.fetchOne(db, key: k).map(id)
        },
        localJSON: { db, rid in try R.fetchOne(db, key: rid).map { try jsonObject($0) } },
        save: { db, obj in try record(R.self, obj).save(db) },
        delete: { db, rid in _ = try R.deleteOne(db, key: rid) })
}

private func patientIds(_ db: Database, _ pid: String) throws -> [String] {
    try String.fetchAll(db, sql: "SELECT id FROM patient WHERE projectId = ?", arguments: [pid])
}

/// Apply order (parents first); deletions run in reverse.
let syncEntities: [SyncEntityDef] = [
    entity("project", Project.self, fetch: { db, pid in try Project.filter(Column("id") == pid).fetchAll(db) }, id: \.id, key: \.id),
    entity("projectSettings", ProjectSettings.self, fetch: { db, pid in try ProjectSettings.filter(Column("projectId") == pid).fetchAll(db) },
           id: \.projectId, key: \.projectId),
    entity("reviewer", Reviewer.self, fetch: { db, _ in try Reviewer.fetchAll(db) }, id: \.id, key: \.id),
    entity("patient", Patient.self, fetch: { db, pid in try Patient.filter(Column("projectId") == pid).fetchAll(db) }, id: \.id, key: \.id),
    entity("encounter", Encounter.self, fetch: { db, pid in try Encounter.filter(try patientIds(db, pid).contains(Column("patientId"))).fetchAll(db) }, id: \.id, key: \.id),
    entity("transfer", Transfer.self, fetch: { db, pid in try Transfer.filter(try patientIds(db, pid).contains(Column("patientId"))).fetchAll(db) }, id: \.id, key: \.id),
    entity("document", Document.self, localKeys: ["storedPath"],
           fetch: { db, pid in try Document.filter(Column("projectId") == pid).fetchAll(db) }, id: \.id, key: \.id),
    entity("specimen", Specimen.self, fetch: { db, pid in try Specimen.filter(try patientIds(db, pid).contains(Column("patientId"))).fetchAll(db) }, id: \.id, key: \.id),
    entity("fieldDefinition", FieldDefinition.self, natural: true,
           fetch: { db, pid in try FieldDefinition.filter(Column("projectId") == pid).fetchAll(db) }, id: \.id, key: \.key,
           findByKey: { db, pid, k in try FieldDefinition.filter(Column("projectId") == pid && Column("key") == k).fetchOne(db) }),
    // fieldId is the local id of the field (natural-key rows have device-specific ids): restored from fieldKey.
    entity("fieldRevision", FieldRevision.self, localKeys: ["fieldId"], fetch: { db, pid in try FieldRevision.filter(Column("projectId") == pid).fetchAll(db) }, id: \.id, key: \.id),
    entity("derivationRule", DerivationRule.self, natural: true,
           fetch: { db, pid in try DerivationRule.filter(Column("projectId") == pid).fetchAll(db) }, id: \.id,
           key: { "\($0.targetFieldKey)|\($0.instance)" },
           findByKey: { db, pid, k in
               let parts = k.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
               guard parts.count == 2, let inst = Int(parts[1]) else { return nil }
               return try DerivationRule.filter(Column("projectId") == pid && Column("targetFieldKey") == parts[0] && Column("instance") == inst).fetchOne(db)
           }),
    entity("fieldValue", FieldValue.self, natural: true,
           // Derived values are recomputed on every device from the synced facts and rules.
           fetch: { db, pid in try FieldValue.filter(Column("projectId") == pid && Column("origin") != CollectionMethod.derived.rawValue).fetchAll(db) },
           id: \.id, key: { "\($0.patientId)|\($0.fieldKey)|\($0.instance)|\($0.arrayIndex)" },
           findByKey: { db, pid, k in
               let p = k.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
               guard p.count == 4, let i = Int(p[2]), let a = Int(p[3]) else { return nil }
               return try FieldValue.filter(Column("patientId") == p[0] && Column("fieldKey") == p[1] && Column("instance") == i && Column("arrayIndex") == a).fetchOne(db)
           }),
    entity("labResult", LabResult.self, fetch: { db, pid in try LabResult.filter(try patientIds(db, pid).contains(Column("patientId"))).fetchAll(db) }, id: \.id, key: \.id),
    entity("clinicalEvent", ClinicalEvent.self, fetch: { db, pid in try ClinicalEvent.filter(try patientIds(db, pid).contains(Column("patientId"))).fetchAll(db) }, id: \.id, key: \.id),
    entity("observation", ClinicalObservation.self, fetch: { db, pid in try ClinicalObservation.filter(try patientIds(db, pid).contains(Column("patientId"))).fetchAll(db) }, id: \.id, key: \.id),
    // b7: saved cohort queries are shared with the space.
    entity("cohortQuery", StoredCohortQuery.self, fetch: { db, pid in try StoredCohortQuery.filter(Column("projectId") == pid).fetchAll(db) }, id: \.id, key: \.id),
    // Sync's own entries (package imports) stay on the device that made them; every other audit entry is shared.
    entity("auditEntry", AuditEntry.self, fetch: { db, pid in try AuditEntry.filter(Column("projectId") == pid && Column("entity") != "syncPackage").fetchAll(db) }, id: \.id, key: \.id),
]

let syncEntityOrder: [String: Int] = Dictionary(uniqueKeysWithValues: syncEntities.enumerated().map { ($1.name, $0) })

// MARK: - repository API

public struct SpaceInfo: Sendable, Hashable {
    public var space: SyncSpace
    public var genesis: SpaceGenesis
    public var members: [MemberRecord]
    public var myRole: SpaceRole?
    public var peers: [SyncPeerState]
    public var openConflicts: Int
    public var currentEpoch: Int
    public func lastSynced(_ deviceId: String) -> Date? { peers.first { $0.peerId == deviceId }?.lastSyncedAt }
}

public struct SyncPackageOut: Sendable {
    public var data: Data
    public var packageId: String
    public var records: Int
    public var files: Int
    public var throughSeq: Int
    /// b13: how many of `files` are redacted copies, and how many PDFs were withheld (no redacted copy possible).
    public var redactedFiles: Int = 0
    public var filesWithheld: Int = 0
}

/// b13: a PDF received in a package, after its checks.
struct ReceivedFile {
    var data: Data
    var redacted: Bool
}

extension CohortRepository {

    // MARK: spaces

    public func spaces() throws -> [SyncSpace] { try writer.read { try SyncSpace.fetchAll($0) } }

    public func space(projectId: String) throws -> SyncSpace? {
        try writer.read { try SyncSpace.filter(Column("projectId") == projectId).fetchOne($0) }
    }

    public func spaceInfo(spaceId: String, me: DeviceIdentity) throws -> SpaceInfo {
        try writer.read { db in try self.info(db, spaceId: spaceId, me: me) }
    }

    func info(_ db: Database, spaceId: String, me: DeviceIdentity) throws -> SpaceInfo {
        guard let s = try SyncSpace.fetchOne(db, key: spaceId), let g = s.genesisRecord else { throw SyncError.unknownSpace }
        let roster = try members(db, spaceId: spaceId)
        let peers = try SyncPeerState.filter(Column("spaceId") == spaceId).fetchAll(db)
        let open = try SyncConflict.filter(Column("spaceId") == spaceId && Column("resolvedAt") == nil).fetchCount(db)
        return SpaceInfo(space: s, genesis: g, members: roster, myRole: Roster.role(of: me.deviceId, in: roster, genesis: g),
                         peers: peers, openConflicts: open, currentEpoch: s.currentEpoch)
    }

    func members(_ db: Database, spaceId: String) throws -> [MemberRecord] {
        try SyncMemberRow.filter(Column("spaceId") == spaceId).fetchAll(db).compactMap { try? CanonicalJSON.decode(MemberRecord.self, from: $0.record) }
            .sorted { $0.role != $1.role ? $0.role < $1.role : $0.joinedAt < $1.joinedAt }
    }

    func keys(_ db: Database, spaceId: String) throws -> [Int: Data] {
        Dictionary(uniqueKeysWithValues: try SyncSpaceKey.filter(Column("spaceId") == spaceId).fetchAll(db).map { ($0.epoch, $0.key) })
    }

    /// Accept roster entries (valid signature / invite, invite use limit). Returns how many changed.
    /// Roster after taking `incoming` (signature / invite rules, and an invite's device limit), without saving.
    func rosterAfter(_ incoming: [MemberRecord], db: Database, spaceId: String, genesis: SpaceGenesis) throws -> [MemberRecord] {
        let current = try members(db, spaceId: spaceId)
        return Roster.merge(current, allowedJoins(incoming, current: current, genesis: genesis), genesis: genesis)
    }

    func allowedJoins(_ incoming: [MemberRecord], current: [MemberRecord], genesis: SpaceGenesis) -> [MemberRecord] {
        var allowed: [MemberRecord] = []
        var uses: [String: Int] = [:]
        for m in current { if let i = m.invite?.inviteId { uses[i, default: 0] += 1 } }
        for m in incoming {
            if m.signerDeviceId != genesis.ownerDeviceId, let inv = m.invite, !current.contains(where: { $0.deviceId == m.deviceId }) {
                if uses[inv.inviteId, default: 0] >= max(1, inv.maxUses) { continue }
                uses[inv.inviteId, default: 0] += 1
            }
            allowed.append(m)
        }
        return allowed
    }

    @discardableResult
    func accept(_ incoming: [MemberRecord], db: Database, spaceId: String, genesis: SpaceGenesis) throws -> Int {
        let current = try members(db, spaceId: spaceId)
        var allowed: [MemberRecord] = []
        var uses: [String: Int] = [:]
        for m in current { if let i = m.invite?.inviteId { uses[i, default: 0] += 1 } }
        for m in incoming {
            if m.signerDeviceId != genesis.ownerDeviceId, let inv = m.invite, !current.contains(where: { $0.deviceId == m.deviceId }) {
                if uses[inv.inviteId, default: 0] >= max(1, inv.maxUses) { continue }
                uses[inv.inviteId, default: 0] += 1
            }
            allowed.append(m)
        }
        let merged = Roster.merge(current, allowed, genesis: genesis)
        var changed = 0
        for m in merged where current.first(where: { $0.deviceId == m.deviceId }) != m {
            try SyncMemberRow(spaceId: spaceId, deviceId: m.deviceId, record: CanonicalJSON.encode(m)).save(db)
            changed += 1
        }
        return changed
    }

    func log(_ db: Database, spaceId: String, kind: String, packageId: String = "", peer: String = "", summary: SyncImportSummary? = nil, note: String = "") throws {
        try SyncLogEntry(id: NewID.make(), spaceId: spaceId, at: Date(), kind: kind, packageId: packageId, peer: peer,
                         summary: (try? CanonicalJSON.encode(summary ?? SyncImportSummary())) ?? Data(), note: note).insert(db)
    }

    /// Share a project as a department space; this device becomes its owner.
    @discardableResult
    public func createSpace(projectId: String, hospital: String, department: String, myName: String, me: DeviceIdentity) throws -> SyncSpace {
        try writer.write { db in
            guard let p = try Project.fetchOne(db, key: projectId) else { throw RepositoryError.projectNotFound }
            if try SyncSpace.filter(Column("projectId") == projectId).fetchCount(db) > 0 { throw SyncError.projectAlreadyShared }
            let g = try SpaceGenesis.make(projectId: projectId, projectName: p.name, hospital: hospital, department: department, owner: me)
            let s = SyncSpace(id: g.spaceId, projectId: projectId, genesis: try CanonicalJSON.encode(g), currentEpoch: 0, localSeq: 0,
                              autoSync: true, joinedAt: Date(), myDeviceId: me.deviceId)
            try s.insert(db)
            try SyncSpaceKey(spaceId: s.id, epoch: 0, key: SyncCrypto.randomKey(), record: nil).insert(db)
            let owner = try MemberRecord(spaceId: s.id, deviceId: me.deviceId, displayName: myName, role: .owner,
                                         signingKey: me.signingPublicKey, agreementKey: me.agreementPublicKey, joinedAt: g.createdAt,
                                         invite: nil, revokedAt: nil, revision: 1, signerDeviceId: me.deviceId, signature: Data()).signedByOwner(me)
            try SyncMemberRow(spaceId: s.id, deviceId: me.deviceId, record: CanonicalJSON.encode(owner)).insert(db)
            try log(db, spaceId: s.id, kind: "create", note: "\(hospital) · \(department)")
            try AuditEntry(projectId: projectId, actor: myName, action: .update, entity: "space", entityId: s.id,
                           newValue: "\(hospital) · \(department)", note: "department space created").insert(db)
            return s
        }
    }

    /// Owner: an invite code for one role, valid for `days`, usable by up to `maxUses` devices.
    public func makeInvite(spaceId: String, role: SpaceRole, validDays: Int, maxUses: Int, me: DeviceIdentity, now: Date = Date()) throws -> InvitePayload {
        try writer.write { db in
            let i = try info(db, spaceId: spaceId, me: me)
            guard i.genesis.ownerDeviceId == me.deviceId else { throw SyncError.notOwner }
            guard role != .owner else { throw SyncError.notOwner }
            guard let key = try keys(db, spaceId: spaceId)[i.currentEpoch] else { throw SyncError.keyUnavailable(i.currentEpoch) }
            let created = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down))
            var t = InviteToken(inviteId: NewID.make(), spaceId: spaceId, role: role,
                                expiresAt: created.addingTimeInterval(Double(max(1, validDays)) * 86_400), maxUses: max(1, maxUses),
                                createdAt: created, signature: Data())
            t.signature = try me.sign(t.signedBytes)
            try log(db, spaceId: spaceId, kind: "invite", note: "\(role.rawValue) · \(validDays)d · ×\(maxUses)")
            return InvitePayload(version: 1, genesis: i.genesis, token: t, keyEpoch: i.currentEpoch, spaceKey: key)
        }
    }

    /// Join with an invite code. Creates the (still empty) shared project locally; its data arrives with the first
    /// package from a member (nearby, or a full package by AirDrop / Files).
    @discardableResult
    public func joinSpace(code: String, myName: String, me: DeviceIdentity, now: Date = Date()) throws -> SyncSpace {
        let inv = try InvitePayload.decode(code, now: now)
        return try writer.write { db in
            if try SyncSpace.fetchOne(db, key: inv.genesis.spaceId) != nil { throw SyncError.alreadyMember }
            let g = inv.genesis
            if try Project.fetchOne(db, key: g.projectId) == nil {
                let p = Project(id: g.projectId, name: g.projectName, summary: "", createdAt: g.createdAt, dateShiftPolicy: .applyOnImport)
                try p.insert(db)
                try ProjectSettings(projectId: p.id).insert(db)
            }
            let s = SyncSpace(id: g.spaceId, projectId: g.projectId, genesis: try CanonicalJSON.encode(g), currentEpoch: inv.keyEpoch,
                              localSeq: 0, autoSync: true, joinedAt: now, myDeviceId: me.deviceId)
            try s.insert(db)
            try SyncSpaceKey(spaceId: s.id, epoch: inv.keyEpoch, key: inv.spaceKey, record: nil).insert(db)
            let m = try MemberRecord.selfJoin(spaceId: s.id, me: me, name: myName, invite: inv.token, at: now)
            try SyncMemberRow(spaceId: s.id, deviceId: me.deviceId, record: CanonicalJSON.encode(m)).insert(db)
            // The placeholder project / settings take whatever the space sends first (version 0 = placeholder).
            for name in ["project", "projectSettings"] {
                guard let def = syncEntities.first(where: { $0.name == name }) else { continue }
                for r in try def.rows(db, g.projectId) {
                    let payload = try self.payload(def, r.json)
                    try SyncStateRow(spaceId: s.id, entity: name, key: r.key, projectId: g.projectId, recordId: r.id, hash: SyncCrypto.sha256Hex(payload),
                                     version: 0, ancestors: "[]", authorDeviceId: "", createdByDeviceId: g.ownerDeviceId, modifiedAt: now,
                                     deleted: false, seq: 0, origin: "", fileSHA: "", fileOrigin: "").insert(db)
                }
            }
            try log(db, spaceId: s.id, kind: "join", note: "\(inv.token.role.rawValue) · \(g.hospital) · \(g.department)")
            return s
        }
    }

    /// Owner: change a member's role.
    public func setRole(spaceId: String, deviceId: String, role: SpaceRole, me: DeviceIdentity) throws {
        try writer.write { db in
            let i = try info(db, spaceId: spaceId, me: me)
            guard i.genesis.ownerDeviceId == me.deviceId else { throw SyncError.notOwner }
            guard deviceId != me.deviceId, role != .owner, var m = i.members.first(where: { $0.deviceId == deviceId }) else { throw SyncError.cannotRemoveOwner }
            m.role = role; m.revision += 1; m.invite = nil
            try accept([try m.signedByOwner(me)], db: db, spaceId: spaceId, genesis: i.genesis)
            try log(db, spaceId: spaceId, kind: "member", peer: deviceId, note: "role \(role.rawValue)")
        }
    }

    /// Owner: remove a member and rotate the space key (new epoch wrapped for the remaining members only), so
    /// later packages are unreadable to the removed device.
    public func removeMember(spaceId: String, deviceId: String, me: DeviceIdentity, now: Date = Date()) throws {
        try writer.write { db in
            let i = try info(db, spaceId: spaceId, me: me)
            guard i.genesis.ownerDeviceId == me.deviceId else { throw SyncError.notOwner }
            guard deviceId != me.deviceId, var m = i.members.first(where: { $0.deviceId == deviceId }) else { throw SyncError.cannotRemoveOwner }
            m.revokedAt = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down)); m.revision += 1; m.invite = nil
            try accept([try m.signedByOwner(me)], db: db, spaceId: spaceId, genesis: i.genesis)
            let all = try members(db, spaceId: spaceId)
            let remaining = all.filter { $0.revokedAt == nil }
            let epoch = i.currentEpoch + 1
            let key = SyncCrypto.randomKey()
            let rec = try KeyEpochRecord.make(spaceId: spaceId, epoch: epoch, key: key, members: remaining, owner: me, at: now,
                                              removed: all.filter { $0.revokedAt != nil }.map(\.deviceId).sorted())
            try SyncSpaceKey(spaceId: spaceId, epoch: epoch, key: key, record: CanonicalJSON.encode(rec)).insert(db)
            var s = i.space; s.currentEpoch = epoch; try s.update(db)
            try log(db, spaceId: spaceId, kind: "member", peer: deviceId, note: "removed; key epoch \(epoch)")
        }
    }

    /// Discovery tags (tag → space id) of the spaces with nearby auto-sync on where this device is an active member.
    public func nearbyTags(me: DeviceIdentity) throws -> [String: String] {
        try writer.read { db in
            var out: [String: String] = [:]
            for s in try SyncSpace.filter(Column("autoSync") == true).fetchAll(db) {
                guard let i = try? info(db, spaceId: s.id, me: me), i.myRole != nil else { continue }
                // b7: one tag per key epoch this device holds, so a member still on an older key (joined with an invite
                // made before a rotation, or offline during it) still finds the owner and gets the new key wrapped.
                for (_, key) in try keys(db, spaceId: s.id) { out[NearbyHandshake.discoveryTag(spaceId: s.id, spaceKey: key)] = s.id }
            }
            return out
        }
    }

    public func setAutoSync(spaceId: String, _ on: Bool) throws {
        try writer.write { db in
            guard var s = try SyncSpace.fetchOne(db, key: spaceId) else { return }
            s.autoSync = on; try s.update(db)
        }
    }

    /// Leave a space on this device (local data stays; nothing is sent).
    public func leaveSpace(spaceId: String) throws { _ = try writer.write { try SyncSpace.deleteOne($0, key: spaceId) } }

    public func syncLog(spaceId: String, limit: Int = 200) throws -> [SyncLogEntry] {
        try writer.read { try SyncLogEntry.filter(Column("spaceId") == spaceId).order(Column("at").desc).limit(limit).fetchAll($0) }
    }

    public func conflicts(spaceId: String, includeResolved: Bool = false) throws -> [SyncConflict] {
        try writer.read { db in
            var q = SyncConflict.filter(Column("spaceId") == spaceId)
            if !includeResolved { q = q.filter(Column("resolvedAt") == nil) }
            return try q.order(Column("detectedAt").desc).fetchAll(db)
        }
    }

    /// Who first added each document of a shared project (device id → member name), for "from <member>" labels.
    public func documentAuthors(projectId: String) throws -> [String: String] {
        try writer.read { db in
            guard let s = try SyncSpace.filter(Column("projectId") == projectId).fetchOne(db) else { return [:] }
            let names = Dictionary(uniqueKeysWithValues: try members(db, spaceId: s.id).map { ($0.deviceId, $0.displayName) })
            var out: [String: String] = [:]
            for st in try SyncStateRow.filter(Column("spaceId") == s.id && Column("entity") == "document").fetchAll(db) {
                if let n = names[st.createdByDeviceId] { out[st.recordId] = n }
            }
            return out
        }
    }

    // MARK: change tracking

    func payload(_ def: SyncEntityDef, _ json: [String: Any]) throws -> Data {
        var o = json
        if def.natural { o.removeValue(forKey: "id") }
        for k in def.localKeys { o.removeValue(forKey: k) }
        return try JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])
    }

    func nextSeq(_ db: Database, spaceId: String) throws -> Int {
        guard var s = try SyncSpace.fetchOne(db, key: spaceId) else { throw SyncError.unknownSpace }
        s.localSeq += 1
        try s.update(db)
        return s.localSeq
    }

    /// Hash every shared row; record local changes (new versions / tombstones). Returns current payloads by
    /// "entity|key".
    @discardableResult
    func scan(_ db: Database, space: SyncSpace, me: DeviceIdentity, now: Date = Date()) throws -> [String: (payload: Data, def: SyncEntityDef, id: String)] {
        let states = Dictionary(uniqueKeysWithValues: try SyncStateRow.filter(Column("spaceId") == space.id).fetchAll(db).map { ("\($0.entity)|\($0.key)", $0) })
        var current: [String: (payload: Data, def: SyncEntityDef, id: String)] = [:]
        var docSHA: [String: String] = [:]
        for d in try Document.filter(Column("projectId") == space.projectId).fetchAll(db) { docSHA[d.id] = d.sha256 }
        for def in syncEntities {
            for r in try def.rows(db, space.projectId) {
                let p = try payload(def, r.json)
                let k = "\(def.name)|\(r.key)"
                current[k] = (p, def, r.id)
                let h = SyncCrypto.sha256Hex(p)
                if var st = states[k] {
                    if st.hash == h && !st.deleted { continue }
                    let old = st.local
                    st.ancestors = SyncStateRow.encode(SyncMerge.ancestors(after: old))
                    st.hash = h; st.version = max(1, st.version + 1); st.authorDeviceId = me.deviceId; st.modifiedAt = now
                    st.deleted = false; st.seq = try nextSeq(db, spaceId: space.id); st.origin = ""; st.recordId = r.id
                    if def.name == "document", let sha = docSHA[r.id], sha != st.fileSHA { st.fileSHA = sha; st.fileOrigin = "" }
                    try st.update(db)
                } else {
                    let sha = def.name == "document" ? (docSHA[r.id] ?? "") : ""
                    try SyncStateRow(spaceId: space.id, entity: def.name, key: r.key, projectId: space.projectId, recordId: r.id, hash: h, version: 1,
                                     ancestors: "[]", authorDeviceId: me.deviceId, createdByDeviceId: me.deviceId, modifiedAt: now, deleted: false,
                                     seq: try nextSeq(db, spaceId: space.id), origin: "", fileSHA: sha, fileOrigin: "").insert(db)
                }
            }
        }
        for (k, var st) in states where !st.deleted && current[k] == nil {
            let old = st.local
            st.ancestors = SyncStateRow.encode(SyncMerge.ancestors(after: old))
            st.hash = SyncMerge.tombstoneHash(of: old.hash); st.version += 1; st.authorDeviceId = me.deviceId; st.modifiedAt = now
            st.deleted = true; st.seq = try nextSeq(db, spaceId: space.id); st.origin = ""
            try st.update(db)
        }
        return current
    }

    func rosterHash(_ members: [MemberRecord]) -> String {
        SyncCrypto.sha256Hex(Data(members.map { "\($0.deviceId)|\($0.revision)|\($0.signature.base64URL)" }.sorted().joined(separator: ";").utf8))
    }

    // MARK: packages

    /// Seal an incremental package for one peer (a member device id, or "files" for AirDrop / Files).
    /// `full` = everything (for a member who joined later). Returns nil when the peer has nothing new.
    /// For "files" the package counts as delivered at once; for a device only after its acknowledgement.
    public func makePackage(spaceId: String, forPeer peer: String = "files", full: Bool = false, me: DeviceIdentity,
                            files: SyncFileStore, now: Date = Date()) throws -> SyncPackageOut? {
        try writer.write { db -> SyncPackageOut? in
            try bind(db, spaceId: spaceId, me: me)
            try ownerMaintenance(db, spaceId: spaceId, me: me, now: now)
            guard let space = try SyncSpace.fetchOne(db, key: spaceId) else { throw SyncError.unknownSpace }
            let i = try info(db, spaceId: spaceId, me: me)
            guard let role = i.myRole else { throw SyncError.removedFromSpace }
            let current = try scan(db, space: space, me: me, now: now)
            let peerState = try SyncPeerState.fetchOne(db, key: ["spaceId": spaceId, "peerId": peer])
            let since = full ? 0 : (peerState?.lastSentSeq ?? 0)
            let rh = rosterHash(i.members)
            var records: [SyncRecord] = []
            var fileList: [SyncFile] = []
            var fileSeen = Set<String>()
            var withheld = 0
            var through = since
            if role.canWrite {
                let rows = try SyncStateRow.filter(Column("spaceId") == spaceId && Column("seq") > since).order(Column("seq")).fetchAll(db)
                // To a device: everything it has not acknowledged, except what came from it. To a file (AirDrop / Files,
                // recipients unknown): this device's own changes; a full package carries everything.
                let relay: (SyncStateRow) -> Bool = { st in full || (peer == "files" ? st.origin.isEmpty : st.origin != peer) }
                for st in rows where relay(st) && st.fileOrigin != "dup" {
                    through = max(through, st.seq)
                    let k = "\(st.entity)|\(st.key)"
                    let payload = st.deleted ? Data() : (current[k]?.payload ?? Data())
                    if !st.deleted && payload.isEmpty { continue }
                    records.append(SyncRecord(entity: st.entity, key: st.key, projectId: st.projectId, payload: payload, hash: st.hash,
                                              version: st.version, ancestors: st.ancestorList, authorDeviceId: st.authorDeviceId,
                                              createdByDeviceId: st.createdByDeviceId, modifiedAt: st.modifiedAt, deleted: st.deleted))
                    // PDFs: a full package carries every file; a device gets each file it did not send; a files-transport
                    // package carries the files this device added itself (others' files travel with their own packages).
                    let sendFile = full || (peer == "files" ? st.fileOrigin.isEmpty : st.fileOrigin != peer)
                    if st.entity == "document", !st.deleted, !st.fileSHA.isEmpty, st.fileOrigin != "dup", sendFile, !fileSeen.contains(st.fileSHA),
                       let d = try Document.fetchOne(db, key: st.recordId), let data = files.read(storedPath: d.storedPath) {
                        fileSeen.insert(st.fileSHA)
                        if let f = try outgoingFile(sha: st.fileSHA, storedPath: d.storedPath, original: data, files: files, spaceId: spaceId,
                                                    owner: i.members.first { $0.deviceId == i.genesis.ownerDeviceId }, me: me) {
                            fileList.append(f)
                        } else {
                            withheld += 1
                        }
                    }
                }
                through = max(through, try Int.fetchOne(db, sql: "SELECT MAX(seq) FROM syncState WHERE spaceId = ?", arguments: [spaceId]) ?? 0)
            }
            if records.isEmpty && !full && peerState?.rosterHash == rh { return nil }
            guard let key = try keys(db, spaceId: spaceId)[space.currentEpoch] else { throw SyncError.keyUnavailable(space.currentEpoch) }
            guard let mine = i.members.first(where: { $0.deviceId == me.deviceId }) else { throw SyncError.removedFromSpace }
            let epochs = try SyncSpaceKey.filter(Column("spaceId") == spaceId).fetchAll(db).compactMap { $0.record }
                .compactMap { try? CanonicalJSON.decode(KeyEpochRecord.self, from: $0) }
            let header = SyncPackageHeader(format: SyncPackageHeader.formatName, version: 1, packageId: NewID.make(), spaceId: spaceId,
                                           keyEpoch: space.currentEpoch, authorDeviceId: me.deviceId, author: mine, epochs: epochs,
                                           createdAt: now, recordCount: records.count, fileCount: fileList.count,
                                           recipientDeviceId: peer == "files" ? "" : peer)
            let payload = SyncPayload(members: i.members, records: records, files: fileList, throughSeq: through)
            let sealed = try SealedPackage.seal(payload, header: header, spaceKey: key, author: me)
            if peer == "files" {
                try SyncPeerState(spaceId: spaceId, peerId: peer, lastSentSeq: max(through, peerState?.lastSentSeq ?? 0), lastSyncedAt: now,
                                  lastReceivedAt: peerState?.lastReceivedAt, rosterHash: rh).save(db)
            }
            var s = SyncImportSummary(); s.packageId = header.packageId; s.inserted = records.count; s.files = fileList.count
            s.redactedFiles = fileList.filter(\.isRedacted).count; s.filesWithheld = withheld
            try log(db, spaceId: spaceId, kind: "export", packageId: header.packageId, peer: peer, summary: s,
                    note: (full ? "full" : "since \(since)") + (files.redactsOutgoing ? " · redacted PDFs \(s.redactedFiles), withheld \(withheld)" : ""))
            return SyncPackageOut(data: sealed.data, packageId: header.packageId, records: records.count, files: fileList.count, throughSeq: through,
                                  redactedFiles: s.redactedFiles, filesWithheld: withheld)
        }
    }

    /// b13 (P0-4): what a package carries for one PDF. Members only ever receive a redacted copy (identifier lines covered,
    /// re-rendered without a text layer); the original stays on the uploading device and is sealed to the space owner (the
    /// default identity admin, who needs it to link records). A redacted copy received from someone else is relayed as is.
    /// nil = no redacted copy could be made: the file is withheld rather than sent unredacted.
    func outgoingFile(sha: String, storedPath: String, original: Data, files: SyncFileStore, spaceId: String, owner: MemberRecord?,
                      me: DeviceIdentity) throws -> SyncFile? {
        guard files.redactsOutgoing else { return SyncFile(sha256: sha, data: original) }
        if files.isRedactedCopy(storedPath: storedPath) {
            return SyncFile(sha256: sha, data: original, redacted: true, contentSHA256: SyncCrypto.sha256Hex(original))
        }
        guard let red = files.redactedCopy(storedPath: storedPath, sha256: sha) else { return nil }
        var f = SyncFile(sha256: sha, data: red, redacted: true, contentSHA256: SyncCrypto.sha256Hex(red))
        if let owner, owner.deviceId != me.deviceId, owner.revokedAt == nil, !owner.agreementKey.isEmpty,
           SyncCrypto.sha256Hex(original) == sha {
            f.sealedOriginal = try SyncCrypto.wrap(original, toAgreementKey: owner.agreementKey,
                                                   context: SyncFile.originalContext(spaceId: spaceId, sha256: sha))
            f.sealedFor = owner.deviceId
        }
        return f
    }

    /// A peer confirmed it stored a package up to `throughSeq` (nearby exchange).
    public func acknowledge(spaceId: String, peer: String, throughSeq: Int, me: DeviceIdentity, at: Date = Date()) throws {
        try writer.write { db in
            let i = try info(db, spaceId: spaceId, me: me)
            var st = try SyncPeerState.fetchOne(db, key: ["spaceId": spaceId, "peerId": peer])
                ?? SyncPeerState(spaceId: spaceId, peerId: peer, lastSentSeq: 0, lastSyncedAt: nil, lastReceivedAt: nil, rosterHash: "")
            if throughSeq >= 0 { st.lastSentSeq = max(st.lastSentSeq, throughSeq); st.rosterHash = rosterHash(i.members) }
            st.lastSyncedAt = at
            try st.save(db)
        }
    }

    public func learnMember(_ m: MemberRecord, spaceId: String, me: DeviceIdentity? = nil) throws {
        try writer.write { db in
            guard let s = try SyncSpace.fetchOne(db, key: spaceId), let g = s.genesisRecord else { throw SyncError.unknownSpace }
            try accept([m], db: db, spaceId: spaceId, genesis: g)
            if let me { try ownerMaintenance(db, spaceId: spaceId, me: me) }
        }
    }

    /// Verify, decrypt and merge a package. Idempotent: a package already imported changes nothing, and any row
    /// seen before is a duplicate.
    public func importPackage(_ data: Data, me: DeviceIdentity, files: SyncFileStore, now: Date = Date()) throws -> SyncImportSummary {
        let sealed: SealedPackage
        do { sealed = try SealedPackage.parse(data) } catch { throw SyncError.malformedPackage }
        let h = sealed.header
        return try writer.write { db in
            guard var space = try SyncSpace.fetchOne(db, key: h.spaceId), let g = space.genesisRecord else { throw SyncError.unknownSpace }
            if space.myDeviceId.isEmpty { space.myDeviceId = me.deviceId; try space.update(db) }
            var summary = SyncImportSummary()
            summary.packageId = h.packageId; summary.authorDeviceId = h.authorDeviceId; summary.authorName = h.author.displayName
            summary.projectId = space.projectId
            if try SyncLogEntry.filter(Column("spaceId") == space.id && Column("packageId") == h.packageId && Column("kind") == "import").fetchCount(db) > 0 {
                summary.alreadyImported = true
                return summary
            }
            // New key epochs (wrapped for this device).
            var keyMap = try keys(db, spaceId: space.id)
            for e in h.epochs where e.isValid(genesis: g) {
                if keyMap[e.epoch] == nil {
                    if let k = try? e.unwrap(for: me) {
                        try SyncSpaceKey(spaceId: space.id, epoch: e.epoch, key: k, record: CanonicalJSON.encode(e)).insert(db)
                        keyMap[e.epoch] = k
                        if e.epoch > space.currentEpoch { space.currentEpoch = e.epoch; try space.update(db) }
                    }
                } else if var stored = try SyncSpaceKey.fetchOne(db, key: ["spaceId": space.id, "epoch": e.epoch]) {
                    // b7: the owner re-wraps an epoch key for members who joined after the rotation; keep the newest
                    // record (more wraps) so this device can relay it to them.
                    let old = stored.record.flatMap { try? CanonicalJSON.decode(KeyEpochRecord.self, from: $0) }
                    if old == nil ? stored.epoch > 0 : (e.wrapped.count > old!.wrapped.count && e.createdAt >= old!.createdAt) {
                        stored.record = try CanonicalJSON.encode(e); try stored.update(db)
                    }
                }
            }
            // Author: a valid roster entry (ours, or the self-join it carries), not removed; signature over the package.
            let roster = try rosterAfter([h.author], db: db, spaceId: space.id, genesis: g)
            guard let author = roster.first(where: { $0.deviceId == h.authorDeviceId }), h.author.deviceId == h.authorDeviceId else {
                throw SyncError.authorNotMember
            }
            guard sealed.signatureValid(publicKey: author.signingKey) else { throw SyncError.badSignature }
            guard let key = keyMap[h.keyEpoch] else {
                // Removed = the owner rotated the key after this device joined and did not wrap it for us. A member who
                // joined after the rotation (with an older invite) is only waiting for the owner to wrap the key.
                let mine = try members(db, spaceId: space.id).first { $0.deviceId == me.deviceId }
                if let rec = h.epochs.first(where: { $0.epoch == h.keyEpoch && $0.isValid(genesis: g) }), rec.wrapped[me.deviceId] == nil, let mine {
                    if let removed = rec.removed { if removed.contains(me.deviceId) { throw SyncError.removedFromSpace } }
                    else if mine.joinedAt < rec.createdAt { throw SyncError.removedFromSpace }      // b6 record: by time
                }
                if mine?.revokedAt != nil { throw SyncError.removedFromSpace }
                throw SyncError.keyUnavailable(h.keyEpoch)
            }
            let payload = try sealed.open(spaceKey: key)
            summary.membersChanged = try accept([h.author] + payload.members, db: db, spaceId: space.id, genesis: g)
            let authorRole = Roster.role(of: h.authorDeviceId, in: try members(db, spaceId: space.id), genesis: g)
            if authorRole == nil || authorRole == .viewer || author.revokedAt != nil {
                summary.rejected = payload.records.count
            } else {
                try scan(db, space: space, me: me, now: now)
                // b13: a redacted copy is checked against its own hash; the original sealed to this device (owner) is opened
                // and checked against the document hash, and then kept instead of the copy.
                var fileData: [String: ReceivedFile] = [:]
                for f in payload.files where fileData[f.sha256] == nil {
                    if f.isRedacted {
                        if f.sealedFor == me.deviceId, let sealedOriginal = f.sealedOriginal,
                           let original = try? SyncCrypto.unwrap(sealedOriginal, agreementKey: me.agreementKey,
                                                                 context: SyncFile.originalContext(spaceId: space.id, sha256: f.sha256)),
                           SyncCrypto.sha256Hex(original) == f.sha256 {
                            fileData[f.sha256] = ReceivedFile(data: original, redacted: false); summary.originalsReceived += 1
                        } else if let c = f.contentSHA256, SyncCrypto.sha256Hex(f.data) == c {
                            fileData[f.sha256] = ReceivedFile(data: f.data, redacted: true)
                        }
                    } else if SyncCrypto.sha256Hex(f.data) == f.sha256 {
                        fileData[f.sha256] = ReceivedFile(data: f.data, redacted: false)
                    }
                }
                var affectedPatients = Set<String>()
                let ordered = payload.records.filter { $0.projectId == space.projectId }.sorted { a, b in
                    let oa = syncEntityOrder[a.entity] ?? 99, ob = syncEntityOrder[b.entity] ?? 99
                    if a.deleted != b.deleted { return !a.deleted }
                    return a.deleted ? oa > ob : oa < ob
                }
                summary.rejected += payload.records.count - ordered.count
                // b28: records a member deleted in this package (the rows read from them go with them, delete wins).
                let deletedDocs = Set(ordered.filter { $0.entity == "document" && $0.deleted }.map(\.key))
                // b29: patients a member deleted in this package (their rows go with them, delete wins).
                let deletedPatients = Set(ordered.filter { $0.entity == "patient" && $0.deleted }.map(\.key))
                for r in ordered {
                    try apply(r, db: db, space: space, from: h.authorDeviceId, packageId: h.packageId, files: files, fileData: fileData,
                              summary: &summary, affected: &affectedPatients, now: now, deletedDocs: deletedDocs, deletedPatients: deletedPatients)
                }
                affectedPatients.subtract(summary.deletedPatientIds)
                _ = try reassign(patientIds: affectedPatients, db: db)
            }
            var peer = try SyncPeerState.fetchOne(db, key: ["spaceId": space.id, "peerId": h.authorDeviceId])
                ?? SyncPeerState(spaceId: space.id, peerId: h.authorDeviceId, lastSentSeq: 0, lastSyncedAt: nil, lastReceivedAt: nil, rosterHash: "")
            peer.lastReceivedAt = now; peer.lastSyncedAt = now
            try peer.save(db)
            try log(db, spaceId: space.id, kind: "import", packageId: h.packageId, peer: h.authorDeviceId, summary: summary,
                    note: h.author.displayName)
            try AuditEntry(projectId: space.projectId, actor: h.author.displayName, action: .importData, entity: "syncPackage", entityId: h.packageId,
                           note: "sync: +\(summary.inserted) ~\(summary.updated) −\(summary.deleted), \(summary.files) PDFs, \(summary.conflicts) conflicts, \(summary.rejected) rejected").insert(db)
            try ownerMaintenance(db, spaceId: space.id, me: me, now: now)
            return summary
        }
    }

    private func apply(_ r: SyncRecord, db: Database, space: SyncSpace, from: String, packageId: String, files: SyncFileStore,
                       fileData: [String: ReceivedFile], summary: inout SyncImportSummary, affected: inout Set<String>, now: Date,
                       deletedDocs: Set<String> = [], deletedPatients: Set<String> = []) throws {
        guard let def = syncEntities.first(where: { $0.name == r.entity }) else { summary.rejected += 1; return }
        if !r.deleted, SyncCrypto.sha256Hex(r.payload) != r.hash { summary.rejected += 1; return }
        let st = try SyncStateRow.fetchOne(db, key: ["spaceId": space.id, "entity": r.entity, "key": r.key])
        if st?.fileOrigin == "dup" { summary.duplicates += 1; return }
        // b28: a record deleted here stays deleted (and what was read from it is not taken again).
        if try readFromDeletedRecord(r, state: st, db: db, space: space) { summary.stale += 1; return }
        // b29: a patient deleted here stays deleted (their rows from a member who has not heard of it are not taken).
        if try fromDeletedPatient(r, db: db, space: space) { summary.stale += 1; return }
        // Facts read from a document that is a duplicate PDF here are not taken twice.
        if ["labResult", "clinicalEvent", "observation", "specimen"].contains(r.entity), !r.deleted,
           let o = (try? JSONSerialization.jsonObject(with: r.payload)) as? [String: Any], let src = o["sourceDocumentId"] as? String,
           let ds = try SyncStateRow.fetchOne(db, key: ["spaceId": space.id, "entity": "document", "key": src]), ds.fileOrigin == "dup" {
            summary.duplicates += 1; return
        }
        var reusePath: String?
        if r.entity == "document", st == nil, !r.deleted,
           let o = (try? JSONSerialization.jsonObject(with: r.payload)) as? [String: Any], let sha = o["sha256"] as? String, !sha.isEmpty,
           let loc = try Document.filter(Column("projectId") == space.projectId && Column("sha256") == sha && Column("id") != r.key).fetchOne(db) {
            summary.duplicateDocuments += 1
            // b7: every device keeps the same copy (the smaller document id), so members converge however the copies
            // travel. The other copy and the facts read from it are dropped here (its PDF file stays and is reused).
            if r.key < loc.id {
                try dropDuplicateDocument(loc, db: db, space: space, from: from, affected: &affected)
                reusePath = loc.storedPath
            } else {
                try SyncStateRow(spaceId: space.id, entity: r.entity, key: r.key, projectId: space.projectId, recordId: r.key, hash: r.hash,
                                 version: r.version, ancestors: "[]", authorDeviceId: r.authorDeviceId, createdByDeviceId: r.createdByDeviceId,
                                 modifiedAt: r.modifiedAt, deleted: true, seq: 0, origin: from, fileSHA: sha, fileOrigin: "dup").insert(db)
                return
            }
        }
        var decision = SyncMerge.decide(local: st?.local, incoming: r)
        // b28: a member deleted a record this device changed meanwhile (a date, its patient): the delete wins, with the
        // rows read from it (below), so the record never stays half there.
        if decision == .conflict, r.entity == "document", r.deleted { decision = .fastForward }
        // …and a row read from that record which this device changed meanwhile goes with it, without a conflict card.
        if decision == .conflict, r.deleted, !deletedDocs.isEmpty, try readFrom(deletedDocs, entity: r.entity, key: r.key, def: def, db: db, space: space) {
            decision = .fastForward
        }
        // b29: a member deleted a patient: the patient and every row of theirs changed here meanwhile go, no conflict card.
        if decision == .conflict, r.deleted, !deletedPatients.isEmpty,
           try belongsTo(deletedPatients, entity: r.entity, key: r.key, def: def, db: db, space: space) {
            decision = .fastForward
        }
        switch decision {
        case .duplicate:
            // b7: same content, maybe a richer history (e.g. a resolution that kept this content): learn the history so a
            // late copy of the side it replaced is stale here instead of a new conflict, and close what it settled.
            if var known = st {
                let merged = SyncMerge.union(known.ancestorList, r.ancestors).filter { $0 != known.hash }
                if merged != known.ancestorList { known.ancestors = SyncStateRow.encode(merged); try known.update(db) }
            }
            try closeSuperseded(db, spaceId: space.id, entity: r.entity, key: r.key, by: r, now: now)
            summary.duplicates += 1; return
        case .stale: summary.stale += 1; return
        case .conflict:
            try recordConflict(r, state: st!, def: def, db: db, space: space, packageId: packageId, reason: "concurrent", now: now)
            summary.conflicts += 1
            return
        case .insert, .fastForward: break
        }
        // Write the row (or delete it).
        var recordId = st?.recordId ?? ""
        var fileSHA = st?.fileSHA ?? ""
        let savepoint = "sync_apply"
        try db.execute(sql: "SAVEPOINT \(savepoint)")
        do {
            if r.deleted {
                if let rid = try def.localId(db, space.projectId, r.key) {
                    if let o = try def.localJSON(db, rid), let pid = o["patientId"] as? String { affected.insert(pid) }
                    if r.entity == "patient", let pt = try Patient.fetchOne(db, key: rid) {
                        // b29: everything of the patient goes with them (also what was changed here meanwhile).
                        try removePatientWithData(pt, db: db, actor: "sync", now: now, note: "patient deleted by a member · 成员删除了这位患者")
                        summary.deletedPatientIds.append(pt.id)
                    } else if r.entity == "document", let doc = try Document.fetchOne(db, key: rid) {
                        // b28: the rows read from the record go with it (also those changed here meanwhile).
                        try removeDocumentWithData(doc, db: db, actor: "sync", now: now, note: "record deleted by a member · 成员删除了这份病历")
                    } else {
                        // b28: a value / fact that goes because its record was deleted by a member says so in the audit.
                        if !deletedDocs.isEmpty, try readFrom(deletedDocs, entity: r.entity, key: r.key, def: def, db: db, space: space) {
                            try auditRemovedWithRecord(entity: r.entity, id: rid, projectId: space.projectId, db: db, now: now)
                        } else if !deletedPatients.isEmpty, try belongsTo(deletedPatients, entity: r.entity, key: r.key, def: def, db: db, space: space) {
                            try auditRemovedWithPatient(entity: r.entity, id: rid, projectId: space.projectId, db: db, now: now)
                        }
                        try def.delete(db, rid)
                    }
                    summary.deleted += 1
                }
            } else {
                guard var obj = (try JSONSerialization.jsonObject(with: r.payload)) as? [String: Any] else { summary.rejected += 1; try db.execute(sql: "RELEASE \(savepoint)"); return }
                let existing = try def.localId(db, space.projectId, r.key)
                let localObj = try existing.flatMap { try def.localJSON(db, $0) }
                if def.natural { obj["id"] = existing ?? NewID.make() }
                for k in def.localKeys { obj[k] = localObj?[k] ?? "" }
                if r.entity == "document" {
                    let sha = obj["sha256"] as? String ?? ""
                    let stored = obj["storedPath"] as? String ?? ""
                    if let reusePath, files.exists(storedPath: reusePath), !files.exists(storedPath: stored) {
                        obj["storedPath"] = reusePath; summary.filesDeduplicated += 1
                    } else if !files.exists(storedPath: stored) {
                        // Same PDF already on this device (any document)? Reuse it; else store the received copy.
                        if let other = try Document.filter(Column("sha256") == sha).fetchAll(db).first(where: { files.exists(storedPath: $0.storedPath) }) {
                            obj["storedPath"] = other.storedPath; summary.filesDeduplicated += 1
                        } else if let f = fileData[sha] {
                            obj["storedPath"] = f.redacted ? try files.writeRedacted(f.data, sha256: sha) : try files.write(f.data, sha256: sha)
                            summary.files += 1
                            if f.redacted { summary.redactedFiles += 1 }
                        }
                    }
                    fileSHA = sha
                }
                if r.entity == "fieldRevision", let fk = obj["fieldKey"] as? String,
                   let local = try FieldDefinition.filter(Column("projectId") == space.projectId && Column("key") == fk).fetchOne(db) {
                    obj["fieldId"] = local.id
                }
                try def.save(db, obj)
                if let pid = obj["patientId"] as? String { affected.insert(pid) }
                recordId = (obj["id"] as? String) ?? (obj["projectId"] as? String) ?? r.key
                if existing == nil { summary.inserted += 1 } else { summary.updated += 1 }
            }
            try db.execute(sql: "RELEASE \(savepoint)")
        } catch {
            try db.execute(sql: "ROLLBACK TO \(savepoint)")
            try db.execute(sql: "RELEASE \(savepoint)")
            if let st {
                try recordConflict(r, state: st, def: def, db: db, space: space, packageId: packageId, reason: "constraint", now: now)
                summary.conflicts += 1
            } else if r.entity == "fieldDefinition" {
                // Same Field ID used for another variable on this device.
                let placeholder = SyncStateRow(spaceId: space.id, entity: r.entity, key: r.key, projectId: space.projectId, recordId: "", hash: "",
                                               version: 0, ancestors: "[]", authorDeviceId: "", createdByDeviceId: "", modifiedAt: now,
                                               deleted: true, seq: 0, origin: "", fileSHA: "", fileOrigin: "")
                try recordConflict(r, state: placeholder, def: def, db: db, space: space, packageId: packageId, reason: "fieldIdCollision", now: now)
                summary.conflicts += 1
            } else {
                summary.rejected += 1
            }
            return
        }
        // Sync state follows the incoming version. The local hash is recomputed from the stored row (columns that
        // stay on this device differ); the incoming hash joins the history, so later copies are duplicates.
        var localHash = r.hash
        if !r.deleted, let rid = try def.localId(db, space.projectId, r.key), let o = try def.localJSON(db, rid) {
            localHash = SyncCrypto.sha256Hex(try payload(def, o))
        }
        // Nothing changed here after all (e.g. only device-local columns differed): keep the state, don't relay.
        if let st, st.hash == localHash, st.deleted == r.deleted {
            summary.updated -= (r.deleted ? 0 : 1); summary.deleted -= (r.deleted ? 1 : 0); summary.duplicates += 1
            return
        }
        let anc = SyncMerge.union(localHash == r.hash ? [] : [r.hash], SyncMerge.union(r.ancestors, st.map { [$0.hash] + $0.ancestorList } ?? []))
        let row = SyncStateRow(spaceId: space.id, entity: r.entity, key: r.key, projectId: space.projectId, recordId: recordId, hash: localHash,
                               version: max(r.version, st?.version ?? 0), ancestors: SyncStateRow.encode(anc.filter { $0 != localHash }),
                               authorDeviceId: r.authorDeviceId, createdByDeviceId: st?.createdByDeviceId.isEmpty == false ? st!.createdByDeviceId : r.createdByDeviceId,
                               modifiedAt: r.modifiedAt, deleted: r.deleted, seq: try nextSeq(db, spaceId: space.id), origin: from,
                               fileSHA: fileSHA, fileOrigin: st?.fileSHA == fileSHA && st?.fileOrigin.isEmpty == false ? st!.fileOrigin : from)
        try row.save(db)
        try closeSuperseded(db, spaceId: space.id, entity: r.entity, key: r.key, by: r, now: now)
    }

    /// b7: drop this device's copy of a PDF another member also added (the other copy wins): the document row and
    /// the facts read from it go; its sync state becomes "dup" so neither copy of it is sent or taken again.
    private func dropDuplicateDocument(_ d: Document, db: Database, space: SyncSpace, from: String, affected: inout Set<String>) throws {
        for (entity, table) in [("labResult", "labResult"), ("clinicalEvent", "clinicalEvent"), ("observation", "observation"), ("specimen", "specimen")] {
            let ids = try String.fetchAll(db, sql: "SELECT id FROM \(table) WHERE sourceDocumentId = ?", arguments: [d.id])
            if ids.isEmpty { continue }
            try db.execute(sql: "DELETE FROM \(table) WHERE sourceDocumentId = ?", arguments: [d.id])
            for id in ids {
                try db.execute(sql: "UPDATE syncState SET deleted = 1, fileOrigin = 'dup' WHERE spaceId = ? AND entity = ? AND key = ?",
                               arguments: [space.id, entity, id])
            }
        }
        try db.execute(sql: "UPDATE fieldValue SET sourceDocumentId = NULL WHERE sourceDocumentId = ?", arguments: [d.id])
        _ = try Document.deleteOne(db, key: d.id)
        if let pid = d.patientId { affected.insert(pid) }
        if var st = try SyncStateRow.fetchOne(db, key: ["spaceId": space.id, "entity": "document", "key": d.id]) {
            st.deleted = true; st.fileOrigin = "dup"; try st.update(db)
        } else {
            try SyncStateRow(spaceId: space.id, entity: "document", key: d.id, projectId: space.projectId, recordId: d.id, hash: "", version: 1,
                             ancestors: "[]", authorDeviceId: "", createdByDeviceId: "", modifiedAt: Date(), deleted: true, seq: 0, origin: from,
                             fileSHA: d.sha256, fileOrigin: "dup").insert(db)
        }
    }

    /// b7: an open conflict on this row is settled when a version arrives that descends from both of its sides
    /// (someone resolved it on another device): mark it resolved ("superseded") instead of leaving it listed.
    private func closeSuperseded(_ db: Database, spaceId: String, entity: String, key: String, by r: SyncRecord, now: Date) throws {
        let known = Set([r.hash] + r.ancestors)
        for var c in try SyncConflict.filter(Column("spaceId") == spaceId && Column("entity") == entity && Column("key") == key && Column("resolvedAt") == nil).fetchAll(db) {
            guard let inc = c.incomingRecord, let loc = c.localRecord, known.contains(inc.hash), known.contains(loc.hash) || loc.hash.isEmpty else { continue }
            c.resolvedAt = now; c.resolution = "superseded"
            try c.update(db)
            try log(db, spaceId: spaceId, kind: "resolve", packageId: c.packageId, peer: r.authorDeviceId, note: "\(entity) \(key): superseded")
        }
    }

    private func recordConflict(_ r: SyncRecord, state st: SyncStateRow, def: SyncEntityDef, db: Database, space: SyncSpace, packageId: String,
                                reason: String, now: Date) throws {
        // One open conflict per row: a newer incoming version replaces the older one.
        try SyncConflict.filter(Column("spaceId") == space.id && Column("entity") == r.entity && Column("key") == r.key && Column("resolvedAt") == nil).deleteAll(db)
        var localPayload = Data()
        if let rid = try def.localId(db, space.projectId, r.key), let o = try def.localJSON(db, rid) { localPayload = try payload(def, o) }
        let local = SyncRecord(entity: st.entity, key: st.key, projectId: st.projectId, payload: localPayload, hash: st.hash, version: st.version,
                               ancestors: st.ancestorList, authorDeviceId: st.authorDeviceId, createdByDeviceId: st.createdByDeviceId,
                               modifiedAt: st.modifiedAt, deleted: st.deleted)
        try SyncConflict(id: NewID.make(), spaceId: space.id, projectId: space.projectId, entity: r.entity, key: r.key,
                         local: try CanonicalJSON.encode(local), incoming: try CanonicalJSON.encode(r), packageId: packageId,
                         detectedAt: now, resolvedAt: nil, resolution: "", reason: reason).insert(db)
    }

    /// Resolve a conflict: keep this device's version, or take the incoming one. Either way the result is a new
    /// version that descends from both, so every member converges on it with the next exchange.
    public func resolveConflict(id: String, takeIncoming: Bool, me: DeviceIdentity, files: SyncFileStore, now: Date = Date()) throws {
        try writer.write { db in
            guard var c = try SyncConflict.fetchOne(db, key: id), c.resolvedAt == nil, let incoming = c.incomingRecord,
                  let space = try SyncSpace.fetchOne(db, key: c.spaceId), let def = syncEntities.first(where: { $0.name == c.entity })
            else { throw SyncError.noConflict }
            try scan(db, space: space, me: me, now: now)
            let st = try SyncStateRow.fetchOne(db, key: ["spaceId": space.id, "entity": c.entity, "key": c.key])
            if takeIncoming {
                if incoming.deleted {
                    if let rid = try def.localId(db, space.projectId, c.key) { try def.delete(db, rid) }
                } else if var obj = (try JSONSerialization.jsonObject(with: incoming.payload)) as? [String: Any] {
                    let existing = try def.localId(db, space.projectId, c.key)
                    let localObj = try existing.flatMap { try def.localJSON(db, $0) }
                    if def.natural { obj["id"] = existing ?? NewID.make() }
                    for k in def.localKeys { obj[k] = localObj?[k] ?? "" }
                    if c.entity == "fieldDefinition", let n = obj["fieldNumber"] as? Int,
                       let clash = try FieldDefinition.filter(Column("projectId") == space.projectId && Column("fieldNumber") == n && Column("key") != c.key).fetchOne(db),
                       try !fieldHasDataDB(db, projectId: space.projectId, key: clash.key) {
                        _ = try FieldDefinition.deleteOne(db, key: clash.id)
                    }
                    try def.save(db, obj)
                }
            }
            var hash = st?.hash ?? incoming.hash
            if !incoming.deleted || !takeIncoming, let rid = try def.localId(db, space.projectId, c.key), let o = try def.localJSON(db, rid) {
                hash = SyncCrypto.sha256Hex(try payload(def, o))
            }
            let history = SyncMerge.union([incoming.hash, st?.hash ?? ""].filter { !$0.isEmpty && $0 != hash },
                                          SyncMerge.union(incoming.ancestors, st?.ancestorList ?? []))
            let deleted = takeIncoming ? incoming.deleted : (st?.deleted ?? false)
            let row = SyncStateRow(spaceId: space.id, entity: c.entity, key: c.key, projectId: space.projectId,
                                   recordId: try def.localId(db, space.projectId, c.key) ?? st?.recordId ?? "",
                                   hash: deleted && takeIncoming ? incoming.hash : hash,
                                   version: max(incoming.version, st?.version ?? 0) + 1, ancestors: SyncStateRow.encode(history),
                                   authorDeviceId: takeIncoming ? incoming.authorDeviceId : me.deviceId,
                                   createdByDeviceId: st?.createdByDeviceId ?? incoming.createdByDeviceId, modifiedAt: now, deleted: deleted,
                                   seq: try nextSeq(db, spaceId: space.id), origin: "", fileSHA: st?.fileSHA ?? "", fileOrigin: st?.fileOrigin ?? "")
            try row.save(db)
            c.resolvedAt = now; c.resolution = takeIncoming ? "incoming" : "local"
            try c.update(db)
            try log(db, spaceId: space.id, kind: "resolve", packageId: c.packageId, peer: incoming.authorDeviceId, note: "\(c.entity) \(c.key): \(c.resolution)")
        }
    }

    func fieldHasDataDB(_ db: Database, projectId: String, key: String) throws -> Bool {
        try FieldValue.filter(Column("projectId") == projectId && Column("fieldKey") == key).fetchCount(db) > 0
    }

    // MARK: second centre

    public func exportCenterTable(projectId: String, appVersion: String = "") throws -> (zip: Data, table: CenterTable) {
        let s = try snapshot(projectId: projectId)
        return try CenterExchange.export(project: s.project, fields: s.fields, patients: s.patients, values: s.values, appVersion: appVersion)
    }

    /// Import another centre's table (replaces an earlier import of the same centre). Returns the match report.
    @discardableResult
    public func importCenterTable(_ zip: Data, projectId: String, actor: String) throws -> CenterMatchReport {
        let t = try CenterExchange.read(zip)
        let s = try snapshot(projectId: projectId)
        if !s.project.centerCode.isEmpty && s.project.centerCode.uppercased() == t.manifest.centerCode.uppercased() { throw CenterExchangeError.sameCenter }
        // b7: a re-import of a centre keeps the mapping a person made for it.
        let kept = try writer.read { db in
            try String.fetchOne(db, sql: "SELECT mapping FROM centerImport WHERE projectId = ? AND centerCode = ?", arguments: [projectId, t.manifest.centerCode])
        } ?? "{}"
        let mapping = (try? JSONDecoder().decode(CenterMapping.self, from: Data(kept.utf8))) ?? CenterMapping()
        let rep = CenterExchange.match(t, local: s.fields, mapping: mapping)
        try writer.write { db in
            try CenterImport.filter(Column("projectId") == projectId && Column("centerCode") == t.manifest.centerCode).deleteAll(db)
            try CenterImport(id: NewID.make(), projectId: projectId, centerCode: t.manifest.centerCode, importedAt: Date(), zip: zip,
                             report: try JSONEncoder().encode(rep), rows: t.rows.count, mapping: kept).insert(db)
            try AuditEntry(projectId: projectId, actor: actor, action: .importData, entity: "centerTable", entityId: t.manifest.centerCode,
                           note: "\(t.rows.count) rows, \(rep.matchedFields) fields matched, \(rep.mismatches.count) mismatches").insert(db)
        }
        return rep
    }

    public func centerImports(projectId: String) throws -> [CenterImport] {
        try writer.read { try CenterImport.filter(Column("projectId") == projectId).order(Column("centerCode")).fetchAll($0) }
    }

    public func deleteCenterImport(id: String) throws { _ = try writer.write { try CenterImport.deleteOne($0, key: id) } }

    /// Local analysis table + every imported centre (CSV), centre mappings applied (b7).
    public func mergedCenterTable(projectId: String) throws -> String {
        CSV.write(try mergedCenterGrid(projectId: projectId))
    }
}

/// The store side of a nearby exchange for one device.
public struct RepositorySyncEndpoint: SyncEndpoint {
    public let repository: CohortRepository
    public let me: DeviceIdentity
    public let files: SyncFileStore
    public init(repository: CohortRepository, me: DeviceIdentity, files: SyncFileStore) {
        self.repository = repository; self.me = me; self.files = files
    }

    public func handshakeContext(spaceId: String) throws -> HandshakeContext {
        try repository.writer.read { db in
            let i = try repository.info(db, spaceId: spaceId, me: me)
            return HandshakeContext(me: me, genesis: i.genesis, members: i.members, keys: try repository.keys(db, spaceId: spaceId),
                                    currentEpoch: i.currentEpoch)
        }
    }
    public func makePackage(spaceId: String, forPeer deviceId: String) throws -> (data: Data, throughSeq: Int)? {
        try repository.makePackage(spaceId: spaceId, forPeer: deviceId, me: me, files: files).map { ($0.data, $0.throughSeq) }
    }
    public func importPackage(_ data: Data) throws -> SyncImportSummary { try repository.importPackage(data, me: me, files: files) }
    public func acknowledge(spaceId: String, peer deviceId: String, throughSeq: Int, at: Date) throws {
        try repository.acknowledge(spaceId: spaceId, peer: deviceId, throughSeq: throughSeq, me: me, at: at)
    }
    public func learn(member: MemberRecord, spaceId: String) throws { try repository.learnMember(member, spaceId: spaceId, me: me) }
}
