// OiOi Cohort Atlas · b15 store: what the 待处理 queue and the 今天 page read from the department space (open sync
// conflicts reduced to two values and two members, the recent sync log as 项目动态), and the undo of a value saved
// from the 修正卡 (the row goes back exactly as it was, or away again when there was none; both steps are audited).

import Foundation
import GRDB
import CohortCore

/// One line of 项目动态 (from the department space's sync log).
public struct ProjectActivity: Sendable, Hashable, Identifiable {
    public enum Kind: String, Sendable, Hashable { case received, sent, joined, resolved, conflicts }
    public var id: String
    public var kind: Kind
    public var at: Date
    /// Member name (or "" for this device / unknown).
    public var who: String
    /// Values changed / files received (received), records sent (sent), open conflicts (conflicts).
    public var count: Int
    public var files: Int
}

extension CohortRepository {
    /// Open sync conflicts of a project's department space, with the two values and who wrote them.
    /// Empty when the project is not in a space.
    public func workConflicts(projectId: String) throws -> [WorkConflict] {
        try writer.read { db in
            guard let s = try SyncSpace.filter(Column("projectId") == projectId).fetchOne(db) else { return [] }
            let names = Dictionary(try members(db, spaceId: s.id).map { ($0.deviceId, $0.displayName) }, uniquingKeysWith: { a, _ in a })
            let open = try SyncConflict.filter(Column("spaceId") == s.id && Column("resolvedAt") == nil)
                .order(Column("detectedAt").desc).fetchAll(db)
            return open.map { c in
                let a = c.localRecord, b = c.incomingRecord
                var patientId: String?
                var fieldKey: String?
                if c.entity == "fieldValue" {
                    let p = c.key.split(separator: "|").map(String.init)
                    if p.count >= 2 { patientId = p[0]; fieldKey = p[1] }
                }
                if patientId == nil {
                    patientId = Self.payloadString(a, "patientId") ?? Self.payloadString(b, "patientId")
                }
                return WorkConflict(id: c.id, entity: c.entity, patientId: patientId, fieldKey: fieldKey,
                                    localValue: Self.shownValue(a), incomingValue: Self.shownValue(b),
                                    localAuthor: names[a?.authorDeviceId ?? ""] ?? "",
                                    incomingAuthor: names[b?.authorDeviceId ?? ""] ?? "",
                                    localAt: a?.modifiedAt, incomingAt: b?.modifiedAt, detectedAt: c.detectedAt, reason: c.reason)
            }
        }
    }

    /// The value a conflict side shows: a field value's value or missing code, a lab's printed value, else "—".
    static func shownValue(_ r: SyncRecord?) -> String {
        guard let r else { return "—" }
        if r.deleted { return "∅" }
        if let v = payloadString(r, "value"), !v.isEmpty { return v }
        if let m = payloadString(r, "missing"), !m.isEmpty { return m }
        if let v = payloadString(r, "valueRaw"), !v.isEmpty { return v }
        if let v = payloadString(r, "name"), !v.isEmpty { return v }
        return "—"
    }

    static func payloadString(_ r: SyncRecord?, _ key: String) -> String? {
        guard let r, let o = (try? JSONSerialization.jsonObject(with: r.payload)) as? [String: Any], let v = o[key] else { return nil }
        if v is NSNull { return nil }
        if let s = v as? String { return s }
        return "\(v)"
    }

    /// 项目动态: the latest sync log lines of the project's space (packages received / sent, joins, resolutions),
    /// newest first. Empty when the project is not in a space (the 今天 page then hides the card).
    public func projectActivity(projectId: String, limit: Int = 5) throws -> [ProjectActivity] {
        try writer.read { db in
            guard let s = try SyncSpace.filter(Column("projectId") == projectId).fetchOne(db) else { return [] }
            let names = Dictionary(try members(db, spaceId: s.id).map { ($0.deviceId, $0.displayName) }, uniquingKeysWith: { a, _ in a })
            let log = try SyncLogEntry.filter(Column("spaceId") == s.id).order(Column("at").desc).limit(40).fetchAll(db)
            var out: [ProjectActivity] = []
            let open = try SyncConflict.filter(Column("spaceId") == s.id && Column("resolvedAt") == nil).fetchCount(db)
            if open > 0, let newest = try SyncConflict.filter(Column("spaceId") == s.id && Column("resolvedAt") == nil)
                .order(Column("detectedAt").desc).fetchOne(db) {
                out.append(ProjectActivity(id: "conflicts", kind: .conflicts, at: newest.detectedAt, who: "", count: open, files: 0))
            }
            for e in log {
                let kind: ProjectActivity.Kind
                var count = 0, files = 0
                switch e.kind {
                case "import", "nearby":
                    guard let sum = e.importSummary else { continue }
                    let changed = sum.inserted + sum.updated + sum.deleted
                    if changed == 0 && sum.files == 0 { continue }
                    kind = .received; count = changed; files = sum.files
                case "export": kind = .sent
                case "join", "member": kind = .joined
                case "resolve": kind = .resolved
                default: continue
                }
                out.append(ProjectActivity(id: e.id, kind: kind, at: e.at, who: names[e.peer] ?? "", count: count, files: files))
                if out.count >= limit { break }
            }
            return Array(out.prefix(limit))
        }
    }

    /// Undo a value saved from the 修正卡: put `previous` back as it was (same id, value, status, confidence, origin),
    /// or remove the row again when the slot had no row before. The save's audit entry stays; the undo adds one.
    public func undoValueEdit(previous: FieldValue?, projectId: String, patientId: String, fieldKey: String,
                              instance: Int = 0, arrayIndex: Int = 0, actor: String) throws {
        try writer.write { db in
            try self.ensureWritable(db, projectId: projectId)
            let now = try FieldValue
                .filter(Column("patientId") == patientId && Column("fieldKey") == fieldKey
                        && Column("instance") == instance && Column("arrayIndex") == arrayIndex)
                .fetchOne(db)
            let current = now.map { ($0.value ?? $0.missing?.rawValue ?? "") } ?? ""
            if var old = previous {
                if let now, now.id != old.id { try now.delete(db) }
                old.projectId = projectId
                if try FieldValue.fetchOne(db, key: old.id) != nil { try old.update(db) } else { try old.insert(db) }
                try AuditEntry(projectId: projectId, actor: actor, action: .update, entity: "fieldValue", entityId: old.id,
                               field: fieldKey, oldValue: current, newValue: old.value ?? old.missing?.rawValue ?? "",
                               note: "edit undone").insert(db)
            } else if let now {
                try now.delete(db)
                try AuditEntry(projectId: projectId, actor: actor, action: .update, entity: "fieldValue", entityId: now.id,
                               field: fieldKey, oldValue: current, newValue: "", note: "edit undone").insert(db)
            }
        }
    }
}
