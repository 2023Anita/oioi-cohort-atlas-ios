// OiOi Cohort Atlas · b29: what the identity table forgets when patients or records are deleted.

import Foundation

extension IdentityVault {
    /// Drop the rows of deleted patients (name, 住院号 / ID fingerprints, what was shown for them) and take them out
    /// of pending suggestions. Returns how many rows were dropped.
    @discardableResult
    public mutating func forgetPatients(_ ids: Set<String>) -> Int {
        let present = ids.filter { id in patients[id] != nil || pending.values.contains { p in p.decision.candidates.contains(id) } }
        for id in present { forget(patientId: id) }
        return present.count
    }

    /// Drop what the table kept for deleted records: the original file name (it may carry the patient's name), the
    /// pending suggestion and the processed mark, and the record's place in a split group. Returns how many records.
    @discardableResult
    public mutating func forgetDocuments(_ ids: Set<String>) -> Int {
        var n = 0
        for id in ids {
            var hit = false
            if originalFileNames?[id] != nil { originalFileNames?[id] = nil; hit = true }
            if pending[id] != nil { pending[id] = nil; hit = true }
            if processed[id] != nil { processed[id] = nil; hit = true }
            if var groups = splitGroups {
                for (g, docs) in groups where docs.contains(id) {
                    let rest = docs.filter { $0 != id }
                    groups[g] = rest.isEmpty ? nil : rest
                    hit = true
                }
                splitGroups = groups
            }
            if hit { n += 1 }
        }
        return n
    }
}
