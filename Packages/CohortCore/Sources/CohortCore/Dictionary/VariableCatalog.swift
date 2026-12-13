// OiOi Cohort Atlas · variable catalog pages (UK Biobank Showcase style): for every field its Field ID,
// description, coding table with counts, instance / time rule and data coverage, exportable as a Codebook
// (Markdown + CSV). Computed from the project's fields, rules and values only — no patient identifiers.

import Foundation

public struct FieldCoverage: Sendable, Hashable {
    /// Patients in the project.
    public var patients: Int
    /// Patients with at least one real value (any instance).
    public var patientsWithValue: Int
    /// Real values (all instances and array slots).
    public var values: Int
    /// Values held as a missing code, by code.
    public var missingCoded: [MissingCode: Int]
    /// Patients with a real value, per instance (0 = baseline).
    public var patientsByInstance: [Int: Int]
    /// Real values per code of the coding table (codes not in the table are counted under "?").
    public var codeCounts: [String: Int]
    /// Values still pending review.
    public var pending: Int
    /// Numeric summary of real values (number / integer fields).
    public var min: Double?
    public var max: Double?
    public var median: Double?

    public var coverage: Double { patients == 0 ? 0 : Double(patientsWithValue) / Double(patients) }
}

public struct CatalogEntry: Sendable, Hashable, Identifiable {
    public var id: String { field.key }
    public var field: FieldDefinition
    public var rule: DerivationRule?
    public var coverage: FieldCoverage
    /// "single (instance 0)" or "repeated (instances 0…n)" — the instance rule as text.
    public var instanceRule: String
    /// The time rule: the derivation rule's own text, its generated summary, or how the value is collected.
    public var timeRule: String
}

public enum VariableCatalog {
    public static func build(fields: [FieldDefinition], rules: [DerivationRule], patients: [Patient], values: [FieldValue],
                             includeDeprecated: Bool = true) -> [CatalogEntry] {
        let byField = Dictionary(grouping: values, by: \.fieldKey)
        let patientIds = Set(patients.map(\.id))
        return fields.filter { includeDeprecated || !$0.isDeprecated }.map { f in
            let vs = (byField[f.key] ?? []).filter { patientIds.isEmpty || patientIds.contains($0.patientId) }
            let present = vs.filter(\.isPresent)
            var missing: [MissingCode: Int] = [:]
            for v in vs { if let m = v.missing { missing[m, default: 0] += 1 } }
            var byInstance: [Int: Set<String>] = [:]
            for v in present { byInstance[v.instance, default: []].insert(v.patientId) }
            var codes: [String: Int] = [:]
            if let table = f.codingTable, !table.codes.isEmpty {
                let known = Set(table.codes.map(\.code))
                for v in present { let c = v.value ?? ""; codes[known.contains(c) ? c : "?", default: 0] += 1 }
            }
            let nums = (f.type == .number || f.type == .integer) ? present.compactMap { $0.value.flatMap(Num.parse) }.sorted() : []
            let cov = FieldCoverage(patients: patients.count, patientsWithValue: Set(present.map(\.patientId)).count, values: present.count,
                                    missingCoded: missing, patientsByInstance: byInstance.mapValues(\.count), codeCounts: codes,
                                    pending: vs.filter { $0.reviewStatus == .pending }.count,
                                    min: nums.first, max: nums.last, median: nums.isEmpty ? nil : median(nums))
            let rule = rules.first { $0.targetFieldKey == f.key }
            let instances = byInstance.keys.sorted()
            let instanceRule = f.repeated || instances.count > 1
                ? "repeated: instance 0 = baseline, 1… = follow-up" + (instances.isEmpty ? "" : " (data in \(instances.map(String.init).joined(separator: ", ")))")
                : "single: instance 0 (baseline)"
            let timeRule: String
            if let r = rule {
                timeRule = (r.definitionText.isEmpty ? r.summaryZh : r.definitionText) + " [\(r.ruleKey) v\(r.version)]"
            } else {
                timeRule = f.condition.isEmpty ? "collection: \(f.collection.rawValue)" : f.condition
            }
            return CatalogEntry(field: f, rule: rule, coverage: cov, instanceRule: instanceRule, timeRule: timeRule)
        }
    }

    static func median(_ xs: [Double]) -> Double {
        let n = xs.count
        return n % 2 == 1 ? xs[n / 2] : (xs[n / 2 - 1] + xs[n / 2]) / 2
    }

    static func pct(_ x: Double) -> String { String(format: "%.1f%%", x * 100) }

    // MARK: Codebook

    public static let csvHeader = ["field_id", "field_key", "status", "revision", "group", "label_zh_hans", "label_en", "label_ja", "label_de",
                                   "label_zh_hant", "type", "unit", "codes", "min", "max", "requirement", "definition", "extraction_hint",
                                   "instance_rule", "time_rule", "rule_key", "rule_version", "item_id", "loinc", "patients",
                                   "patients_with_value", "coverage", "values", "missing_coded", "pending_review", "value_min",
                                   "value_median", "value_max", "code_counts"]

    public static func csv(_ entries: [CatalogEntry], dictionary: LabDictionary = .builtIn) -> String {
        var rows = [csvHeader]
        for e in entries {
            let f = e.field, c = e.coverage
            let codes = (f.codingTable?.codes ?? []).map { "\($0.code)=\($0.label)" + ($0.labelEn.isEmpty ? "" : "/\($0.labelEn)") }.joined(separator: " | ")
            let missing = MissingCode.allCases.compactMap { m in c.missingCoded[m].map { "\(m.rawValue)=\($0)" } }.joined(separator: " | ")
            let codeCounts = c.codeCounts.keys.sorted().map { "\($0)=\(c.codeCounts[$0]!)" }.joined(separator: " | ")
            let item = f.labItemId.flatMap { dictionary.item(id: $0) }
            rows.append([f.displayId, f.key, f.isDeprecated ? "deprecated" : "active", "\(f.revision)", f.group, f.label, f.labelEn,
                         f.labels["ja"] ?? "", f.labels["de"] ?? "", f.labels["zh-Hant"] ?? "", f.type.rawValue, f.unit, codes,
                         f.minValue.map(Num.text) ?? "", f.maxValue.map(Num.text) ?? "", f.requirement.rawValue, f.definition,
                         f.extractionHint, e.instanceRule, e.timeRule, e.rule?.ruleKey ?? "", e.rule.map { "\($0.version)" } ?? "",
                         f.labItemId.map(String.init) ?? "", item?.loinc ?? "", "\(c.patients)", "\(c.patientsWithValue)", pct(c.coverage),
                         "\(c.values)", missing, "\(c.pending)", c.min.map(Num.text) ?? "", c.median.map(Num.text) ?? "",
                         c.max.map(Num.text) ?? "", codeCounts])
        }
        return CSV.write(rows, bom: true)
    }

    public static func markdown(_ entries: [CatalogEntry], projectName: String, generatedAt: Date = Date(),
                                dictionary: LabDictionary = .builtIn) -> String {
        var md = "# Variable catalog / Codebook — \(projectName)\n\n"
        md += "Generated \(DayMath.iso(generatedAt)) UTC · \(entries.count) fields (\(entries.filter { $0.field.isDeprecated }.count) deprecated) · "
        md += "item dictionary \(LabDictionary.version) · synonyms \(SynonymTable.version)\n\n"
        md += "Missing codes (all fields): " + MissingCode.allCases.map { "`\($0.rawValue)` / `\($0.numeric)` \($0.labelZh) (\($0.labelEn))" }.joined(separator: " · ") + "\n\n"
        md += "| Field ID | Key | Label | Type | Coverage |\n|---|---|---|---|---|\n"
        for e in entries {
            md += "| \(e.field.displayId) | `\(e.field.key)` | \(e.field.label)\(e.field.labelEn.isEmpty ? "" : " / " + e.field.labelEn)\(e.field.isDeprecated ? " *(deprecated)*" : "") | \(e.field.type.rawValue) | \(e.coverage.patientsWithValue)/\(e.coverage.patients) (\(pct(e.coverage.coverage))) |\n"
        }
        md += "\n"
        var group: String?
        for e in entries {
            let f = e.field, c = e.coverage
            if f.group != group { group = f.group; md += "## \(f.group.isEmpty ? "—" : f.group)\n\n" }
            md += "### \(f.displayId) · \(f.label)\(f.isDeprecated ? " (deprecated)" : "")\n\n"
            var names = ["zh-Hans: \(f.label)"]
            if !f.labelEn.isEmpty { names.append("en: \(f.labelEn)") }
            for l in ["ja", "de", "zh-Hant"] { if let v = f.labels[l], !v.isEmpty { names.append("\(l): \(v)") } }
            md += "- Labels: " + names.joined(separator: " · ") + "\n"
            md += "- Key: `\(f.key)` · revision \(f.revision) · type \(f.type.rawValue)" + (f.unit.isEmpty ? "" : " · unit \(f.unit)") + "\n"
            if f.minValue != nil || f.maxValue != nil {
                md += "- Allowed range: \(f.minValue.map(Num.text) ?? "−∞") … \(f.maxValue.map(Num.text) ?? "+∞")\n"
            }
            md += "- Requirement: \(f.requirement.rawValue)" + (f.condition.isEmpty ? "" : " — \(f.condition)") + " · collection: \(f.collection.rawValue)\n"
            if !f.definition.isEmpty { md += "- Description: \(f.definition)\n" }
            if !f.extractionHint.isEmpty { md += "- Where to find it: \(f.extractionHint)\n" }
            md += "- Instances: \(e.instanceRule)\n"
            md += "- Time rule: \(e.timeRule)\n"
            if let r = e.rule, !r.reference.isEmpty { md += "- Reference: \(r.reference)\n" }
            if let id = f.labItemId, let item = dictionary.item(id: id) {
                md += "- Source item: \(item.id) \(item.abbreviation) · \(item.nameZh) / \(item.name)" + (item.loinc.map { " · LOINC \($0)" } ?? "") + "\n"
            }
            if f.isDeprecated {
                md += "- Deprecated" + (f.deprecatedAt.map { " \(DayMath.iso($0))" } ?? "") + (f.deprecationNote.isEmpty ? "" : ": \(f.deprecationNote)")
                    + (f.replacedByKey.map { " → `\($0)`" } ?? "") + "\n"
            }
            md += "- Coverage: \(c.patientsWithValue) of \(c.patients) patients (\(pct(c.coverage))), \(c.values) values"
            if !c.patientsByInstance.isEmpty {
                md += " · by instance: " + c.patientsByInstance.keys.sorted().map { "\($0): \(c.patientsByInstance[$0]!)" }.joined(separator: ", ")
            }
            if c.pending > 0 { md += " · \(c.pending) pending review" }
            md += "\n"
            let coded = MissingCode.allCases.compactMap { m in c.missingCoded[m].map { "\(m.rawValue) \($0)" } }
            if !coded.isEmpty { md += "- Missing codes used: " + coded.joined(separator: ", ") + "\n" }
            if let lo = c.min, let hi = c.max { md += "- Observed: min \(Num.text(lo)) · median \(c.median.map(Num.text) ?? "") · max \(Num.text(hi))\n" }
            if let t = f.codingTable, !t.codes.isEmpty {
                md += "\n| Code | Label | n |\n|---|---|---|\n"
                for code in t.codes {
                    md += "| \(code.code) | \(code.label)\(code.labelEn.isEmpty ? "" : " / " + code.labelEn) | \(c.codeCounts[code.code] ?? 0) |\n"
                }
                if let other = c.codeCounts["?"] { md += "| ? | not in the table | \(other) |\n" }
            }
            md += "\n"
        }
        return md
    }
}
