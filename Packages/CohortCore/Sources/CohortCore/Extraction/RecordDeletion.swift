// OiOi Cohort Atlas · b28: what a record delete hides at once (during its 10-second undo window): the values and
// facts read from the record, so 待处理, the badge and the patient's timeline leave them out before the delete is
// carried out. Spreadsheet imports are never part of a record.

import Foundation

public enum RecordDeletion {
    /// Ids of the lab rows, events, observations and values read from any of `documentIds`.
    public static func hiddenRows(documentIds: Set<String>, labs: [LabResult], events: [ClinicalEvent],
                                  observations: [ClinicalObservation], values: [FieldValue]) -> Set<String> {
        guard !documentIds.isEmpty else { return [] }
        var out = Set<String>()
        for l in labs where l.sourceDocumentId.map(documentIds.contains) ?? false { out.insert(l.id) }
        for e in events where e.sourceDocumentId.map(documentIds.contains) ?? false { out.insert(e.id) }
        for o in observations where o.sourceDocumentId.map(documentIds.contains) ?? false { out.insert(o.id) }
        for v in values where v.origin != .imported {
            if v.sourceDocumentId.map(documentIds.contains) ?? false { out.insert(v.id) }
            else if let f = v.sourceFactId, out.contains(f) { out.insert(v.id) }
        }
        return out
    }
}
