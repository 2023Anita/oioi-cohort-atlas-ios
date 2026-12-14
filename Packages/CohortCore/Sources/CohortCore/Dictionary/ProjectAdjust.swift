// OiOi Cohort Atlas · b9 project settings rules (pure logic; the store enforces them, the UI only mirrors them).
//
//  • Title: always editable; leading / trailing spaces are dropped and an empty title is refused.
//  • Starting template: choosing another template on an existing project only APPENDS that template's variables
//    that the project does not have yet. A variable counts as present when its variable name (Field key) is
//    already used, or when its label (zh-Hans or English) is already used by another variable. Nothing is ever
//    deleted, deprecated or redefined, and existing values stay untouched. A template Field ID that is already
//    taken by another variable is not a match (two templates both number from 1001): the new variable gets the
//    next free Field ID instead.
//  • Date-shift policy: free while the project holds no patients and no documents; locked once anything was
//    imported, because changing it midway would leave one patient's dates partly shifted and partly not.

import Foundation

public enum ProjectAdjust {
    /// Trimmed title, or nil when nothing is left.
    public static func normalizedName(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    /// True once the project holds any patient or document (imported tables, documents, manual patients).
    public static func dateShiftLocked(patientCount: Int, documentCount: Int) -> Bool {
        patientCount > 0 || documentCount > 0
    }

    static func norm(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

    /// Template variables the project does not have yet (template order). Deprecated project variables still
    /// count as present: their key and label stay reserved.
    public static func missingFields(of template: ProjectTemplate, in existing: [FieldDefinition]) -> [FieldDefinition] {
        var keys = Set(existing.map { norm($0.key) })
        var labels = Set(existing.flatMap { [norm($0.label), norm($0.labelEn)] }.filter { !$0.isEmpty })
        var out: [FieldDefinition] = []
        for f in template.fields {
            let k = norm(f.key)
            let ls = [norm(f.label), norm(f.labelEn)].filter { !$0.isEmpty }
            if keys.contains(k) || ls.contains(where: { labels.contains($0) }) { continue }
            out.append(f)
            keys.insert(k)
            for l in ls { labels.insert(l) }
        }
        return out
    }
}

/// Result of appending a template's missing variables to a project (`CohortRepository.appendTemplate`).
public struct TemplateAppendSummary: Sendable, Hashable {
    public var fieldsAdded: Int
    /// Template variables already present in the project (by key or label), left exactly as they were.
    public var fieldsAlreadyPresent: Int
    public var rulesAdded: Int
    public var qcRulesAdded: Int
    public init(fieldsAdded: Int = 0, fieldsAlreadyPresent: Int = 0, rulesAdded: Int = 0, qcRulesAdded: Int = 0) {
        self.fieldsAdded = fieldsAdded; self.fieldsAlreadyPresent = fieldsAlreadyPresent
        self.rulesAdded = rulesAdded; self.qcRulesAdded = qcRulesAdded
    }
}
