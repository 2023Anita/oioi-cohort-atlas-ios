// OiOi Cohort Atlas · b25 冲突卡可直接修改: a 冲突 item for "same item, same time, different results" (QCKind
// .duplicateConflict, one finding per lab row) lists every row behind it so each can be edited on the card, and offers
// 保留这个、其余不采用 (keep one row, reject the others). A row that also waits for review carries its finding on its own
// card, so the rows are gathered from every finding with the same patient + detail, not only the item's own findings.

import Foundation

public enum DuplicateConflict {
    /// The lab row ids behind the conflict findings of an item, in a stable order (first seen first).
    public static func labIds(_ findings: [QCIssue], all: [QCIssue]) -> [String] {
        let keys = Set(findings.filter { $0.kind == .duplicateConflict }.map { $0.patientId + "|" + $0.detail })
        guard !keys.isEmpty else { return [] }
        var seen = Set<String>(), out: [String] = []
        for i in findings + all where i.kind == .duplicateConflict && keys.contains(i.patientId + "|" + i.detail) {
            if let f = i.factId, seen.insert(f).inserted { out.append(f) }
        }
        return out
    }

    /// The findings of an item with each sentence once (a group carries one finding per result, all reading the same).
    public static func unique(_ findings: [QCIssue]) -> [QCIssue] {
        var seen = Set<String>()
        return findings.filter { i in
            let k = i.kind == .duplicateConflict ? [i.kind.rawValue, i.patientId, i.detail].joined(separator: "|") : i.id
            return seen.insert(k).inserted
        }
    }

    /// 保留这个、其余不采用: what to write — the kept row confirmed when it still waits, every other usable row rejected.
    public struct KeepPlan: Equatable, Sendable {
        public var accept: [String]
        public var reject: [String]
    }

    public static func keepOnly(_ keepId: String, rows: [LabResult]) -> KeepPlan {
        let keep = rows.first { $0.id == keepId }
        return KeepPlan(accept: keep.map { $0.reviewStatus == .pending ? [$0.id] : [] } ?? [],
                        reject: rows.filter { $0.id != keepId && $0.reviewStatus != .rejected }.map(\.id))
    }
}
