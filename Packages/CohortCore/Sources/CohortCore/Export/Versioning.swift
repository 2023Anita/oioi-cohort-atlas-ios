// OiOi Cohort Atlas · frozen dataset versions and changelog (MIMIC-style releases).
// The canonical snapshot is a long CSV sorted by (study code, field, instance, slot); its SHA-256 is the
// content hash, so a version id names exactly one set of values.

import Foundation

public enum Versioning {
    public static func canonicalRows(patients: [Patient], values: [FieldValue]) -> [[String]] {
        let code = Dictionary(patients.map { ($0.id, $0.studyCode) }, uniquingKeysWith: { a, _ in a })
        // One value per (patient, field, instance, slot): present beats coded beats empty.
        var best: [String: FieldValue] = [:]
        for v in values {
            let k = "\(v.patientId)|\(v.fieldKey)|\(v.instance)|\(v.arrayIndex)"
            if let cur = best[k] {
                if (!cur.isPresent && v.isPresent) || (cur.missing == nil && !cur.isPresent && v.missing != nil) { best[k] = v }
            } else { best[k] = v }
        }
        return best.values.compactMap { v -> [String]? in
            guard let c = code[v.patientId], v.isPresent || v.missing != nil else { return nil }
            return [c, v.fieldKey, String(v.instance), String(v.arrayIndex), v.value ?? "", v.missing?.rawValue ?? ""]
        }
        .sorted { $0.lexicographicallyPrecedes($1) }
    }

    public static func snapshotCSV(patients: [Patient], values: [FieldValue]) -> String {
        CSV.write([["study_code", "field_key", "instance", "array_index", "value", "missing_code"]] + canonicalRows(patients: patients, values: values))
    }

    public static func contentHash(patients: [Patient], values: [FieldValue]) -> String {
        SHA256.hex(snapshotCSV(patients: patients, values: values))
    }

    /// Next label after the latest: v1.0 → v1.1; `major` → v2.0.
    public static func nextLabel(after previous: String?, major: Bool = false) -> String {
        guard let p = previous, p.hasPrefix("v") else { return "v1.0" }
        let parts = p.dropFirst().split(separator: ".").compactMap { Int($0) }
        guard parts.count == 2 else { return "v1.0" }
        return major ? "v\(parts[0] + 1).0" : "v\(parts[0]).\(parts[1] + 1)"
    }

    public struct Diff: Sendable, Equatable {
        public var added: Int
        public var removed: Int
        public var changed: Int
        /// field key → (added, removed, changed)
        public var byField: [String: [Int]]
        public var newPatients: Int
    }

    public static func diff(old: String, new: String) -> Diff {
        func parse(_ csv: String) -> [String: [String]] {
            var m: [String: [String]] = [:]
            for r in CSV.parse(csv).dropFirst() where r.count >= 6 {
                m[r[0...3].joined(separator: "|")] = [r[4], r[5]]
            }
            return m
        }
        let a = parse(old), b = parse(new)
        var d = Diff(added: 0, removed: 0, changed: 0, byField: [:], newPatients: 0)
        func bump(_ key: String, _ i: Int) {
            let field = key.split(separator: "|")[1]
            var v = d.byField[String(field)] ?? [0, 0, 0]
            v[i] += 1
            d.byField[String(field)] = v
        }
        for (k, v) in b {
            if let o = a[k] { if o != v { d.changed += 1; bump(k, 2) } } else { d.added += 1; bump(k, 0) }
        }
        for k in a.keys where b[k] == nil { d.removed += 1; bump(k, 1) }
        let pa = Set(a.keys.map { $0.split(separator: "|")[0] }), pb = Set(b.keys.map { $0.split(separator: "|")[0] })
        d.newPatients = pb.subtracting(pa).count
        return d
    }

    /// Markdown changelog for a new version.
    public static func changelog(label: String, previousLabel: String?, diff: Diff?, fields: [FieldDefinition], note: String) -> String {
        var md = "## \(label)\n\n"
        if !note.isEmpty { md += note + "\n\n" }
        guard let d = diff, let prev = previousLabel else { return md + "- First frozen release.\n" }
        md += "Changes since \(prev): \(d.added) values added, \(d.changed) changed, \(d.removed) removed; \(d.newPatients) new patients.\n\n"
        let labels = Dictionary(fields.map { ($0.key, "\($0.displayId) \($0.label)") }, uniquingKeysWith: { a, _ in a })
        for (k, v) in d.byField.sorted(by: { $0.key < $1.key }) {
            md += "- \(labels[k] ?? k): +\(v[0]) / ~\(v[2]) / −\(v[1])\n"
        }
        return md
    }

    /// Release provenance appended to the changelog.
    public static func metadataMarkdown(_ m: DatasetMetadata) -> String {
        var md = "\n### Provenance\n\n- App \(m.appVersion.isEmpty ? "—" : m.appVersion) · dictionary \(m.dictionaryVersion) · schema \(m.schemaVersion)\n"
        if !m.rules.isEmpty { md += "- Rules: " + m.rules.map { "\($0.ruleKey) v\($0.version)" }.joined(separator: ", ") + "\n" }
        if !m.modelVersions.isEmpty { md += "- Extraction engines: " + m.modelVersions.joined(separator: ", ") + "\n" }
        md += "- Fact rows: " + m.factCounts.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ") + "\n"
        if m.staleDerivedValues > 0 { md += "- ⚠︎ \(m.staleDerivedValues) derived values were made by an older rule version.\n" }
        if let p = m.pendingReviewValues {
            md += p > 0 ? "- ⚠︎ \(p) values were still waiting for review (not checked by a person) when this release was frozen.\n"
                        : "- Every value was reviewed when this release was frozen.\n"
        }
        if let q = m.openQCIssues { md += "- Open QC issues at freeze: \(q)\n" }
        return md
    }

    public static func freeze(projectId: String, label: String, previous: DatasetVersion?, fields: [FieldDefinition],
                              patients: [Patient], values: [FieldValue], actor: String, note: String, at: Date = Date(),
                              metadata: DatasetMetadata? = nil) -> DatasetVersion {
        let csv = snapshotCSV(patients: patients, values: values)
        let rows = CSV.parse(csv).count - 1
        let d = previous.map { diff(old: $0.snapshotCSV, new: csv) }
        let fieldCount = Set(values.map(\.fieldKey)).count
        return DatasetVersion(projectId: projectId, label: label, frozenAt: at, frozenBy: actor, contentHash: SHA256.hex(csv),
                              patientCount: patients.count, valueCount: rows, fieldCount: fieldCount,
                              changelog: changelog(label: label, previousLabel: previous?.label, diff: d, fields: fields, note: note)
                                + (metadata.map(metadataMarkdown) ?? ""),
                              snapshotCSV: csv, metadataJSON: metadata?.json ?? "{}")
    }
}
