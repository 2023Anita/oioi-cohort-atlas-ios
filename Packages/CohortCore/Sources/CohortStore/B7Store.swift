// OiOi Cohort Atlas · b7 store: device binding of department spaces, read-only lock for viewers (and removed
// devices), owner-assigned Field ID blocks so two devices never pick the same Field ID for different variables,
// owner re-wrap of the current space key for members who join after a rotation, saved cohort queries (shared in
// the space like other project rows), per-centre mappings for the multi-centre merge.

import Foundation
import GRDB
import CohortCore

// MARK: - records

/// A saved cohort query (definition = CohortQuery JSON). Synced in the department space.
public struct StoredCohortQuery: Codable, Sendable, Hashable, Identifiable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "cohortQuery"
    public var id: String
    public var projectId: String
    public var name: String
    public var definition: String
    public var updatedAt: Date

    public init(_ q: CohortQuery) throws {
        id = q.id; projectId = q.projectId; name = q.name; updatedAt = q.updatedAt
        definition = String(decoding: try CanonicalJSON.encode(q), as: UTF8.self)
    }
    public var query: CohortQuery? { try? CanonicalJSON.decode(CohortQuery.self, from: Data(definition.utf8)) }
}

/// What this device may do in a project (shared or not).
public struct ProjectAccess: Sendable, Hashable {
    public var shared: Bool
    public var role: SpaceRole?
    /// Viewer, or removed from the space: the project is read-only on this device.
    public var readOnly: Bool
    /// Field IDs this device assigns to new variables (nil = owner / not shared: numbers below 600000).
    public var fieldRange: ClosedRange<Int>?
    /// A member that has not received its Field ID block from the owner yet (cannot add variables).
    public var fieldBlockPending: Bool
    public static let local = ProjectAccess(shared: false, role: nil, readOnly: false, fieldRange: nil, fieldBlockPending: false)
}

extension AppDatabase {
    static func migrateV8(_ db: Database) throws {
        try db.alter(table: "syncSpace") { t in t.add(column: "myDeviceId", .text).notNull().defaults(to: "") }
        try db.alter(table: "centerImport") { t in t.add(column: "mapping", .text).notNull().defaults(to: "{}") }
        try db.create(table: "cohortQuery") { t in
            t.primaryKey("id", .text)
            t.column("projectId", .text).notNull().indexed().references("project", onDelete: .cascade)
            t.column("name", .text).notNull()
            t.column("definition", .text).notNull()
            t.column("updatedAt", .datetime).notNull()
        }
    }
}

extension CohortRepository {

    // MARK: device binding

    /// Record this device's id on spaces joined before b7 (one database = one device).
    public func bindDevice(_ me: DeviceIdentity) throws {
        try writer.write { db in
            try db.execute(sql: "UPDATE syncSpace SET myDeviceId = ? WHERE myDeviceId = ''", arguments: [me.deviceId])
            for s in try SyncSpace.fetchAll(db) { try ownerMaintenance(db, spaceId: s.id, me: me) }
        }
    }

    func bind(_ db: Database, spaceId: String, me: DeviceIdentity) throws {
        try db.execute(sql: "UPDATE syncSpace SET myDeviceId = ? WHERE id = ? AND myDeviceId = ''", arguments: [me.deviceId, spaceId])
    }

    // MARK: access

    func access(_ db: Database, projectId: String) throws -> ProjectAccess {
        guard let s = try SyncSpace.filter(Column("projectId") == projectId).fetchOne(db), let g = s.genesisRecord else { return .local }
        guard !s.myDeviceId.isEmpty else { return ProjectAccess(shared: true, role: nil, readOnly: false, fieldRange: nil, fieldBlockPending: false) }
        if s.myDeviceId == g.ownerDeviceId { return ProjectAccess(shared: true, role: .owner, readOnly: false, fieldRange: nil, fieldBlockPending: false) }
        let roster = try members(db, spaceId: s.id)
        let role = Roster.role(of: s.myDeviceId, in: roster, genesis: g)
        let block = roster.first { $0.deviceId == s.myDeviceId }?.fieldBlock
        return ProjectAccess(shared: true, role: role, readOnly: role == nil || role == .viewer,
                             fieldRange: block.map(MemberRecord.fieldRange(block:)), fieldBlockPending: role?.canWrite == true && block == nil)
    }

    public func access(projectId: String) throws -> ProjectAccess { try writer.read { try self.access($0, projectId: projectId) } }

    /// Throws `readOnly` when this device may not change the project (viewer or removed member).
    func ensureWritable(_ db: Database, projectId: String?) throws {
        guard let projectId else { return }
        if try access(db, projectId: projectId).readOnly { throw RepositoryError.readOnly }
    }

    func ensureWritable(_ db: Database, patientId: String?) throws {
        guard let patientId else { return }
        try ensureWritable(db, projectId: try String.fetchOne(db, sql: "SELECT projectId FROM patient WHERE id = ?", arguments: [patientId]))
    }

    // MARK: Field IDs

    /// Next Field ID for a new variable. Not shared, or the space owner: next number below 600000. A member:
    /// first free number of its owner-assigned block (`fieldBlockPending` until the owner assigned one).
    func allocateFieldNumber(_ db: Database, projectId: String, taken: Set<Int>) throws -> Int {
        let a = try access(db, projectId: projectId)
        if a.shared, a.role != .owner, a.role != nil {
            guard let r = a.fieldRange else { throw RepositoryError.fieldBlockPending }
            guard let n = r.first(where: { !taken.contains($0) }) else { throw RepositoryError.fieldBlockFull }
            return n
        }
        return max(1000, taken.filter { $0 < MemberRecord.memberFieldBase }.max() ?? 1000) + 1
    }

    func takenFieldNumbers(_ db: Database, projectId: String) throws -> Set<Int> {
        Set(try Int.fetchAll(db, sql: "SELECT fieldNumber FROM fieldDefinition WHERE projectId = ?", arguments: [projectId]))
    }

    // MARK: owner duties

    /// Owner device only: give every active editor without one a Field ID block (owner-signed roster revision),
    /// and wrap the current space key for active members who joined after the last rotation.
    func ownerMaintenance(_ db: Database, spaceId: String, me: DeviceIdentity, now: Date = Date()) throws {
        guard var s = try SyncSpace.fetchOne(db, key: spaceId), let g = s.genesisRecord, g.ownerDeviceId == me.deviceId else { return }
        if s.myDeviceId.isEmpty { s.myDeviceId = me.deviceId; try s.update(db) }
        let roster = try members(db, spaceId: spaceId)
        var next = (roster.compactMap(\.fieldBlock).max() ?? 0) + 1
        var signed: [MemberRecord] = []
        for m in roster where m.deviceId != g.ownerDeviceId && m.revokedAt == nil && m.fieldBlock == nil && m.role.canWrite {
            var x = m
            x.fieldBlock = next; next += 1; x.revision += 1
            signed.append(try x.signedByOwner(me))
        }
        if !signed.isEmpty {
            try accept(signed, db: db, spaceId: spaceId, genesis: g)
            for m in signed { try log(db, spaceId: spaceId, kind: "member", peer: m.deviceId, note: "field block \(m.fieldBlock ?? 0)") }
        }
        guard s.currentEpoch > 0, var k = try SyncSpaceKey.fetchOne(db, key: ["spaceId": spaceId, "epoch": s.currentEpoch]),
              let data = k.record, let rec = try? CanonicalJSON.decode(KeyEpochRecord.self, from: data) else { return }
        let all = try members(db, spaceId: spaceId)
        let active = all.filter { $0.revokedAt == nil }
        if active.contains(where: { rec.wrapped[$0.deviceId] == nil }) {
            let at = max(now, rec.createdAt.addingTimeInterval(1))
            let removed = Array(Set((rec.removed ?? []) + all.filter { $0.revokedAt != nil }.map(\.deviceId))).sorted()
            let fresh = try KeyEpochRecord.make(spaceId: spaceId, epoch: s.currentEpoch, key: k.key, members: active, owner: me, at: at, removed: removed)
            k.record = try CanonicalJSON.encode(fresh)
            try k.update(db)
            try log(db, spaceId: spaceId, kind: "member", note: "key epoch \(s.currentEpoch) wrapped for \(fresh.wrapped.count) members")
        }
    }

    // MARK: study codes

    /// Research IDs used by more than one patient of the project (e.g. two members numbered new patients alike).
    public func duplicateStudyCodes(projectId: String) throws -> [String] {
        try writer.read { db in
            try String.fetchAll(db, sql: "SELECT studyCode FROM patient WHERE projectId = ? GROUP BY studyCode HAVING COUNT(*) > 1 ORDER BY studyCode",
                                arguments: [projectId])
        }
    }

    /// Suggested research ID for a new patient: centre prefix + next number; a member of a space numbers inside
    /// its Field ID block number (A01-M3-0001) so two devices never hand out the same code.
    public func nextStudyCode(projectId: String) throws -> String {
        try writer.read { db in
            guard let p = try Project.fetchOne(db, key: projectId) else { throw RepositoryError.projectNotFound }
            let a = try access(db, projectId: projectId)
            let centre = p.centerCode.isEmpty ? "P" : p.centerCode
            let prefix: String
            if a.shared, a.role != .owner, let r = a.fieldRange {
                prefix = "\(centre)-M\((r.lowerBound - MemberRecord.memberFieldBase) / MemberRecord.memberFieldBlockSize)-"
            } else {
                prefix = "\(centre)-"
            }
            let codes = try String.fetchAll(db, sql: "SELECT studyCode FROM patient WHERE projectId = ?", arguments: [projectId])
            let n = codes.compactMap { c -> Int? in c.hasPrefix(prefix) ? Int(c.dropFirst(prefix.count)) : nil }.max() ?? 0
            return prefix + String(format: "%04d", n + 1)
        }
    }

    // MARK: cohort queries

    public func cohortQueries(projectId: String) throws -> [CohortQuery] {
        try writer.read { try StoredCohortQuery.filter(Column("projectId") == projectId).order(Column("name")).fetchAll($0) }.compactMap(\.query)
    }

    @discardableResult
    public func saveCohortQuery(_ q: CohortQuery) throws -> CohortQuery {
        var q = q
        q.name = q.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.name.isEmpty else { throw CohortQueryError.emptyName }
        q.updatedAt = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        q.createdAt = Date(timeIntervalSince1970: q.createdAt.timeIntervalSince1970.rounded(.down))
        let stored = try StoredCohortQuery(q)
        try writer.write { db in
            try ensureWritable(db, projectId: q.projectId)
            try stored.save(db)
        }
        return q
    }

    public func deleteCohortQuery(id: String) throws {
        try writer.write { db in
            guard let q = try StoredCohortQuery.fetchOne(db, key: id) else { return }
            try ensureWritable(db, projectId: q.projectId)
            _ = try q.delete(db)
        }
    }

    public func runCohortQuery(_ q: CohortQuery) throws -> CohortResult {
        let s = try snapshot(projectId: q.projectId)
        return CohortEngine.run(q, fields: s.fields, patients: s.patients, values: s.values)
    }

    // MARK: centre mappings

    public func centerMapping(importId: String) throws -> CenterMapping {
        try writer.read { db in
            let m = try String.fetchOne(db, sql: "SELECT mapping FROM centerImport WHERE id = ?", arguments: [importId]) ?? "{}"
            return (try? JSONDecoder().decode(CenterMapping.self, from: Data(m.utf8))) ?? CenterMapping()
        }
    }

    /// Store a centre's mapping and refresh its match report with it.
    public func saveCenterMapping(importId: String, _ mapping: CenterMapping) throws {
        try writer.write { db in
            guard let ci = try CenterImport.fetchOne(db, key: importId) else { return }
            let fields = try FieldDefinition.filter(Column("projectId") == ci.projectId).fetchAll(db)
            let t = try CenterExchange.read(ci.zip)
            let rep = CenterExchange.match(t, local: fields, mapping: mapping)
            try db.execute(sql: "UPDATE centerImport SET mapping = ?, report = ? WHERE id = ?",
                           arguments: [String(decoding: try JSONEncoder().encode(mapping), as: UTF8.self), try JSONEncoder().encode(rep), importId])
        }
    }

    public func suggestCenterMapping(importId: String) throws -> CenterMapping {
        guard let ci = try writer.read({ try CenterImport.fetchOne($0, key: importId) }) else { return CenterMapping() }
        return CenterExchange.suggestMapping(try CenterExchange.read(ci.zip), local: try snapshot(projectId: ci.projectId).fields)
    }

    /// Merged grid (local + every centre, mappings applied).
    public func mergedCenterGrid(projectId: String) throws -> [[String]] {
        let local = try exportCenterTable(projectId: projectId).table
        let s = try snapshot(projectId: projectId)
        var mappings: [String: CenterMapping] = [:]
        let others: [(CenterTable, CenterMatchReport)] = try centerImports(projectId: projectId).compactMap { ci in
            guard let t = try? CenterExchange.read(ci.zip) else { return nil }
            let m = try centerMapping(importId: ci.id)
            mappings[t.manifest.centerCode] = m
            return (t, CenterExchange.match(t, local: s.fields, mapping: m))
        }
        return CenterExchange.mergedGrid(local: local, others: others, mappings: mappings)
    }

    public func centerSummary(projectId: String) throws -> CenterSummary {
        CenterExchange.summary(merged: try mergedCenterGrid(projectId: projectId))
    }
}
