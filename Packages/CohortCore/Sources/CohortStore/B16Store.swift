// OiOi Cohort Atlas · b16 store: where a document came from when it was cut out of a bound multi-admission PDF
// (长 PDF 按住院切分). One row per segment: the source file's SHA-256 (so importing the same bound PDF again is
// caught as a duplicate even though each segment is a new file), its page count, and the segment's original page
// range — review shows "原第 n 页" from it. No identity value is stored.

import Foundation
import GRDB
import CohortCore

public struct DocumentOrigin: Codable, Sendable, Hashable, Identifiable {
    public var documentId: String
    public var projectId: String
    /// Segments of one source file share this id.
    public var groupId: String
    public var sourceSha256: String
    public var sourcePageCount: Int
    public var firstPage: Int
    public var lastPage: Int
    public var segmentIndex: Int
    public var segmentCount: Int
    /// A person confirmed the cut (doubtful cuts) or it was certain.
    public var confirmedBy: String
    public var at: Date
    public var id: String { documentId }

    public init(documentId: String, projectId: String, groupId: String, sourceSha256: String, sourcePageCount: Int,
                firstPage: Int, lastPage: Int, segmentIndex: Int, segmentCount: Int, confirmedBy: String, at: Date = Date()) {
        self.documentId = documentId; self.projectId = projectId; self.groupId = groupId; self.sourceSha256 = sourceSha256
        self.sourcePageCount = sourcePageCount; self.firstPage = firstPage; self.lastPage = lastPage
        self.segmentIndex = segmentIndex; self.segmentCount = segmentCount; self.confirmedBy = confirmedBy; self.at = at
    }

    /// Page `p` of the segment (1-based) in the source file.
    public func originalPage(_ p: Int) -> Int { firstPage + max(p, 1) - 1 }
}

extension DocumentOrigin: FetchableRecord, PersistableRecord { public static let databaseTableName = "documentOrigin" }

extension AppDatabase {
    static func migrateV10(_ db: Database) throws {
        try db.create(table: "documentOrigin") { t in
            t.primaryKey("documentId", .text).references("document", onDelete: .cascade)
            t.column("projectId", .text).notNull().references("project", onDelete: .cascade)
            t.column("groupId", .text).notNull()
            t.column("sourceSha256", .text).notNull()
            t.column("sourcePageCount", .integer).notNull()
            t.column("firstPage", .integer).notNull()
            t.column("lastPage", .integer).notNull()
            t.column("segmentIndex", .integer).notNull()
            t.column("segmentCount", .integer).notNull()
            t.column("confirmedBy", .text).notNull().defaults(to: "")
            t.column("at", .datetime).notNull()
        }
        try db.create(index: "documentOrigin_project_sha", on: "documentOrigin", columns: ["projectId", "sourceSha256"])
        try db.create(index: "documentOrigin_group", on: "documentOrigin", columns: ["groupId"])
    }
}

extension CohortRepository {
    public func saveOrigins(_ origins: [DocumentOrigin], actor: String) throws {
        try writer.write { db in
            for o in origins {
                try o.save(db)
                try AuditEntry(projectId: o.projectId, actor: actor, action: .create, entity: "document", entityId: o.documentId,
                               field: "origin", newValue: "\(o.segmentIndex + 1)/\(o.segmentCount) p\(o.firstPage)-\(o.lastPage)",
                               note: "b16: one admission cut from a bound PDF (\(o.sourcePageCount) pages, sha256 \(o.sourceSha256.prefix(12)))").insert(db)
            }
        }
    }

    public func origin(documentId: String) throws -> DocumentOrigin? {
        try writer.read { try DocumentOrigin.fetchOne($0, key: documentId) }
    }

    public func origins(groupId: String) throws -> [DocumentOrigin] {
        try writer.read { try DocumentOrigin.filter(Column("groupId") == groupId).order(Column("segmentIndex")).fetchAll($0) }
    }

    public func documents(ids: [String]) throws -> [Document] {
        try writer.read { try Document.filter(keys: ids).fetchAll($0) }
    }

    /// SHA-256 of source files already imported as segments (duplicate check before an import).
    public func sourceHashes(projectId: String) throws -> Set<String> {
        try writer.read { Set(try String.fetchAll($0, sql: "SELECT lower(sourceSha256) FROM documentOrigin WHERE projectId = ?", arguments: [projectId])) }
    }
}
