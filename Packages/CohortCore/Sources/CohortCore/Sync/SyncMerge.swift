// OiOi Cohort Atlas · P2 merge decision for one synced row (pure, tested on Linux).
// Every row carries its content hash and the hashes it was edited from. Receiving a row:
//   • same hash as ours                         → duplicate (idempotent, nothing to do)
//   • our hash is among its ancestors           → fast-forward (they edited what we have) → apply
//   • its hash is among our ancestors           → stale (we already moved past it) → ignore
//   • we never had the row                      → insert (or remember the tombstone)
//   • ours is a placeholder (version 0)         → apply
//   • otherwise                                 → concurrent edit → keep ours, list a conflict for a person
// Resolving a conflict writes a version whose ancestors contain both hashes, so every device then
// fast-forwards to the chosen content.

import Foundation

public struct SyncLocalState: Sendable, Hashable {
    public var hash: String
    public var version: Int
    public var ancestors: [String]
    public var deleted: Bool
    public init(hash: String, version: Int, ancestors: [String], deleted: Bool) {
        self.hash = hash; self.version = version; self.ancestors = ancestors; self.deleted = deleted
    }
}

public enum SyncMergeDecision: String, Sendable, Equatable {
    case insert, fastForward, duplicate, stale, conflict
}

public enum SyncMerge {
    /// Ancestor hashes kept per row (newest first).
    public static let ancestorLimit = 24

    public static func decide(local: SyncLocalState?, incoming: SyncRecord) -> SyncMergeDecision {
        guard let l = local else { return .insert }
        if l.hash == incoming.hash { return .duplicate }
        if l.version == 0 { return .fastForward }
        if incoming.ancestors.contains(l.hash) { return .fastForward }
        if l.ancestors.contains(incoming.hash) { return .stale }
        // Both deleted: nothing to choose.
        if l.deleted && incoming.deleted { return .duplicate }
        return .conflict
    }

    /// History after moving from `old` to `new` content.
    public static func ancestors(after old: SyncLocalState?, extra: [String] = []) -> [String] {
        guard let old else { return Array(extra.prefix(ancestorLimit)) }
        var out: [String] = []
        for h in [old.hash] + extra + old.ancestors where !out.contains(h) { out.append(h) }
        return Array(out.prefix(ancestorLimit))
    }

    /// Union of two histories (newest first, de-duplicated) — used when we take an incoming row.
    public static func union(_ a: [String], _ b: [String]) -> [String] {
        var out: [String] = []
        for h in a + b where !out.contains(h) { out.append(h) }
        return Array(out.prefix(ancestorLimit))
    }

    /// Hash of a tombstone (distinct from any content hash).
    public static func tombstoneHash(of hash: String) -> String { "tomb:" + hash }
}
