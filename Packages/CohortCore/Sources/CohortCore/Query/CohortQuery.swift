// OiOi Cohort Atlas · P3 cohort search (b7). A query is a list of conditions on variables, addressed by their
// Field ID (the number that never changes; the key is kept for display and as a fallback), combined with
// "all" (AND, shown as an attrition funnel in order) or "any" (OR). Evaluated per patient over the stored
// values of the selected instance (or any instance). Missing codes (ND / NR / NA / UV) count as missing.
// Pure logic: the same engine runs on the device, in the hosted tests and on Linux.

import Foundation

public enum CohortMatch: String, Codable, Sendable, CaseIterable { case all, any }

public enum CohortOperator: String, Codable, Sendable, CaseIterable {
    case present, missing, equals, notEquals, less, lessOrEqual, greater, greaterOrEqual, between, inCodes, notInCodes, contains

    /// Number of operands the operator takes (-1 = one or more).
    public var operandCount: Int {
        switch self {
        case .present, .missing: 0
        case .between: 2
        case .inCodes, .notInCodes: -1
        default: 1
        }
    }

    /// Operators that make sense for a field type.
    public static func allowed(for type: FieldType) -> [CohortOperator] {
        switch type {
        case .integer, .number, .date, .datetime: [.present, .missing, .equals, .notEquals, .less, .lessOrEqual, .greater, .greaterOrEqual, .between]
        case .categorical: [.present, .missing, .inCodes, .notInCodes]
        case .boolean: [.present, .missing, .equals]
        case .text: [.present, .missing, .contains, .equals]
        }
    }

    public var symbol: String {
        switch self {
        case .present: "∃"
        case .missing: "∅"
        case .equals: "="
        case .notEquals: "≠"
        case .less: "<"
        case .lessOrEqual: "≤"
        case .greater: ">"
        case .greaterOrEqual: "≥"
        case .between: "∈ [ , ]"
        case .inCodes: "∈"
        case .notInCodes: "∉"
        case .contains: "⊃"
        }
    }
}

public struct CohortCondition: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    /// Field ID (F-number) of the variable.
    public var fieldId: Int
    /// Key when the condition was written (display; used only if the Field ID is not in the project).
    public var fieldKey: String
    public var op: CohortOperator
    public var operands: [String]
    /// Instance (0 = baseline, 1… = follow-up); nil = any instance.
    public var instance: Int?

    public init(id: String = NewID.make(), fieldId: Int, fieldKey: String, op: CohortOperator, operands: [String] = [], instance: Int? = nil) {
        self.id = id; self.fieldId = fieldId; self.fieldKey = fieldKey; self.op = op; self.operands = operands; self.instance = instance
    }
}

public struct CohortQuery: Codable, Sendable, Hashable, Identifiable {
    public static let formatName = "oioi-cohort-atlas/cohort-query"
    public var id: String
    public var projectId: String
    public var name: String
    public var match: CohortMatch
    public var conditions: [CohortCondition]
    public var note: String
    public var author: String
    public var createdAt: Date
    public var updatedAt: Date

    public init(id: String = NewID.make(), projectId: String, name: String, match: CohortMatch = .all, conditions: [CohortCondition] = [],
                note: String = "", author: String = "", createdAt: Date = Date(), updatedAt: Date = Date()) {
        self.id = id; self.projectId = projectId; self.name = name; self.match = match; self.conditions = conditions
        self.note = note; self.author = author; self.createdAt = createdAt; self.updatedAt = updatedAt
    }
}

public enum CohortQueryIssue: Hashable, Sendable {
    /// No variable with this Field ID (nor the key) in the project.
    case unknownField(conditionId: String, fieldId: Int)
    /// The Field ID exists but now carries another key (renamed variable) — still evaluated by Field ID.
    case keyChanged(conditionId: String, fieldId: Int, oldKey: String, newKey: String)
    case operatorNotAllowed(conditionId: String)
    case operandCount(conditionId: String)
    case notANumber(conditionId: String, operand: String)
    case unknownCode(conditionId: String, code: String)
    case deprecatedField(conditionId: String, fieldId: Int)
}

public struct CohortStep: Sendable, Hashable {
    public var conditionId: String
    /// Patients that satisfy this condition on its own.
    public var matched: Int
    /// Patients left after this and every earlier condition ("all"), or matched so far ("any").
    public var remaining: Int
}

public struct CohortResult: Sendable, Hashable {
    public var total: Int
    public var patientIds: [String]
    public var steps: [CohortStep]
    public var issues: [CohortQueryIssue]
    public var count: Int { patientIds.count }
}

public enum CohortEngine {

    /// The project's variable for a condition: by Field ID first, then by key.
    public static func field(for c: CohortCondition, in fields: [FieldDefinition]) -> FieldDefinition? {
        fields.first { $0.fieldNumber == c.fieldId } ?? fields.first { $0.key == c.fieldKey }
    }

    public static func validate(_ q: CohortQuery, fields: [FieldDefinition]) -> [CohortQueryIssue] {
        var out: [CohortQueryIssue] = []
        for c in q.conditions {
            guard let f = field(for: c, in: fields) else { out.append(.unknownField(conditionId: c.id, fieldId: c.fieldId)); continue }
            if f.fieldNumber == c.fieldId, f.key != c.fieldKey, !c.fieldKey.isEmpty {
                out.append(.keyChanged(conditionId: c.id, fieldId: c.fieldId, oldKey: c.fieldKey, newKey: f.key))
            }
            if f.isDeprecated { out.append(.deprecatedField(conditionId: c.id, fieldId: f.fieldNumber)) }
            if !CohortOperator.allowed(for: f.type).contains(c.op) { out.append(.operatorNotAllowed(conditionId: c.id)); continue }
            let n = c.op.operandCount
            let ops = c.operands.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if (n >= 0 && ops.count != n) || (n < 0 && ops.isEmpty) { out.append(.operandCount(conditionId: c.id)); continue }
            if f.type == .integer || f.type == .number {
                for o in ops where Num.parse(o) == nil { out.append(.notANumber(conditionId: c.id, operand: o)) }
            }
            if f.type == .categorical, let table = f.codingTable, !table.codes.isEmpty {
                let codes = Set(table.codes.map(\.code))
                for o in ops where !codes.contains(o) { out.append(.unknownCode(conditionId: c.id, code: o)) }
            }
        }
        return out
    }

    /// Evaluate a query. Conditions with an issue that prevents evaluation (unknown field, wrong operands)
    /// match nobody, so a broken query never silently widens the cohort.
    public static func run(_ q: CohortQuery, fields: [FieldDefinition], patients: [Patient], values: [FieldValue]) -> CohortResult {
        let issues = validate(q, fields: fields)
        let blocking = Set(issues.compactMap { i -> String? in
            switch i {
            case .unknownField(let c, _), .operatorNotAllowed(let c), .operandCount(let c), .notANumber(let c, _): c
            default: nil
            }
        })
        var byPatient: [String: [String: [FieldValue]]] = [:]
        for v in values { byPatient[v.patientId, default: [:]][v.fieldKey, default: []].append(v) }
        let ids = patients.sorted { $0.studyCode < $1.studyCode }.map(\.id)
        var steps: [CohortStep] = []
        var remaining = Set(q.match == .all ? ids : [])
        var matchedSets: [Set<String>] = []
        for c in q.conditions {
            var m = Set<String>()
            if !blocking.contains(c.id), let f = field(for: c, in: fields) {
                for pid in ids where matches(c, field: f, values: byPatient[pid]?[f.key] ?? []) { m.insert(pid) }
            }
            matchedSets.append(m)
            if q.match == .all { remaining.formIntersection(m) } else { remaining.formUnion(m) }
            steps.append(CohortStep(conditionId: c.id, matched: m.count, remaining: remaining.count))
        }
        if q.conditions.isEmpty { remaining = Set(ids) }
        return CohortResult(total: ids.count, patientIds: ids.filter(remaining.contains), steps: steps, issues: issues)
    }

    /// Does one patient's set of values for the field satisfy the condition?
    public static func matches(_ c: CohortCondition, field f: FieldDefinition, values: [FieldValue]) -> Bool {
        let vs = values.filter { c.instance == nil || $0.instance == c.instance! }
        let present = vs.compactMap { v -> String? in
            guard v.missing == nil, let s = v.value?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
            return s
        }
        switch c.op {
        case .present: return !present.isEmpty
        case .missing: return present.isEmpty
        case .notInCodes:
            // A patient with no value is not "outside" the codes; it is missing.
            return !present.isEmpty && present.allSatisfy { !c.operands.contains($0) }
        default: return present.contains { test(c, f, $0) }
        }
    }

    static func test(_ c: CohortCondition, _ f: FieldDefinition, _ v: String) -> Bool {
        let ops = c.operands.map { $0.trimmingCharacters(in: .whitespaces) }
        switch f.type {
        case .integer, .number:
            guard let x = Num.parse(v) else { return false }
            let a = ops.first.flatMap(Num.parse), b = ops.count > 1 ? Num.parse(ops[1]) : nil
            switch c.op {
            case .equals: return a.map { abs(x - $0) < 1e-9 } ?? false
            case .notEquals: return a.map { abs(x - $0) >= 1e-9 } ?? false
            case .less: return a.map { x < $0 } ?? false
            case .lessOrEqual: return a.map { x <= $0 } ?? false
            case .greater: return a.map { x > $0 } ?? false
            case .greaterOrEqual: return a.map { x >= $0 } ?? false
            case .between: if let a, let b { return x >= min(a, b) && x <= max(a, b) } else { return false }
            default: return false
            }
        case .date, .datetime:
            // ISO dates compare as text (yyyy-MM-dd[ HH:mm]); a date operand covers the whole day.
            let a = ops.first ?? "", b = ops.count > 1 ? ops[1] : ""
            func day(_ s: String) -> String { String(s.prefix(10)) }
            // Compare at the operand's precision: a date operand compares days, a date-time operand the full stamp.
            func cut(_ s: String, like op: String) -> String { f.type == .datetime && op.count > 10 ? s : day(s) }
            let x = cut(v, like: a), y = cut(a, like: a)
            switch c.op {
            case .equals: return x == y
            case .notEquals: return x != y
            case .less: return x < y
            case .lessOrEqual: return x <= y
            case .greater: return x > y
            case .greaterOrEqual: return x >= y
            case .between:
                let lo = min(day(a), day(b)), hi = max(day(a), day(b))
                return day(v) >= lo && day(v) <= hi
            default: return false
            }
        case .categorical:
            return c.op == .inCodes && ops.contains(v)
        case .boolean:
            func norm(_ s: String) -> String {
                switch s.lowercased() { case "1", "true", "yes", "是", "y": "1"; case "0", "false", "no", "否", "n": "0"; default: s.lowercased() }
            }
            return c.op == .equals && norm(v) == norm(ops.first ?? "")
        case .text:
            if c.op == .contains { return v.range(of: ops.first ?? "", options: [.caseInsensitive, .diacriticInsensitive]) != nil && !(ops.first ?? "").isEmpty }
            if c.op == .equals { return v == (ops.first ?? "") }
            return false
        }
    }

    /// One line per condition, e.g. "F2004 asa_class ∈ 3, 4 · 基线" (the app localises the instance word).
    public static func describe(_ c: CohortCondition, fields: [FieldDefinition]) -> String {
        let f = field(for: c, in: fields)
        let name = f.map { "F\($0.fieldNumber) \($0.key)" } ?? "F\(c.fieldId) \(c.fieldKey)"
        let ops = c.operands.filter { !$0.isEmpty }
        switch c.op {
        case .present, .missing: return "\(name) \(c.op.symbol)"
        case .between: return "\(name) ∈ [\(ops.first ?? ""), \(ops.count > 1 ? ops[1] : "")]"
        default: return "\(name) \(c.op.symbol) \(ops.joined(separator: ", "))"
        }
    }

    /// Wide CSV of the cohort: research ID + every active variable (instance columns key__iN), header row with
    /// Field IDs. Missing codes as their numeric codes (−91 … −94), as in the other exports.
    public static func cohortCSV(_ result: CohortResult, fields: [FieldDefinition], patients: [Patient], values: [FieldValue]) -> String {
        let fs = fields.filter { !$0.isDeprecated }.sorted { $0.fieldNumber < $1.fieldNumber }
        var instances: [String: Int] = [:]
        for v in values { instances[v.fieldKey] = max(instances[v.fieldKey] ?? 0, v.instance) }
        var cols: [(FieldDefinition, Int)] = []
        for f in fs { for i in 0...(instances[f.key] ?? 0) { cols.append((f, i)) } }
        let header = ["study_code"] + cols.map { $0.1 == 0 ? $0.0.key : "\($0.0.key)__i\($0.1)" }
        let ids = ["Field ID"] + cols.map { "F\($0.0.fieldNumber)" }
        var index: [String: FieldValue] = [:]
        for v in values where v.arrayIndex == 0 { index["\(v.patientId)|\(v.fieldKey)|\(v.instance)"] = v }
        let byId = Dictionary(uniqueKeysWithValues: patients.map { ($0.id, $0) })
        var rows: [[String]] = [header, ids]
        for pid in result.patientIds {
            guard let p = byId[pid] else { continue }
            var r = [p.studyCode]
            for (f, i) in cols {
                let v = index["\(pid)|\(f.key)|\(i)"]
                r.append(v?.missing.map { String($0.numeric) } ?? v?.value ?? "")
            }
            rows.append(r)
        }
        return CSV.write(rows)
    }

    /// Query file (share / import between projects or centres): Field IDs travel with the conditions.
    public static func exportJSON(_ q: CohortQuery) throws -> Data {
        struct File: Codable { var format: String; var version: Int; var query: CohortQuery }
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]; e.dateEncodingStrategy = .iso8601
        return try e.encode(File(format: CohortQuery.formatName, version: 1, query: q))
    }

    public static func importJSON(_ d: Data, projectId: String) throws -> CohortQuery {
        struct File: Codable { var format: String; var version: Int; var query: CohortQuery }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        guard let f = try? dec.decode(File.self, from: d), f.format == CohortQuery.formatName else { throw CohortQueryError.badFile }
        var q = f.query
        q.id = NewID.make(); q.projectId = projectId; q.updatedAt = Date()
        return q
    }
}

public enum CohortQueryError: Error, Equatable, Sendable { case badFile, emptyName }
