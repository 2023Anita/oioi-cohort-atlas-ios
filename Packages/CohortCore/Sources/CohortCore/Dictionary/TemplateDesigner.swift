// OiOi Cohort Atlas · b16 让本机大模型设计项目模板 (field dictionary drafted by the on-device model).
//
//  • A person describes the study in one sentence (+ optional study type and outcomes of interest). The on-device
//    model (MedGemma 2 E4B, the app's existing model service) answers with JSON constrained by `designSchema`; the
//    answer is parsed, validated and repaired here (keys made unique and machine-safe, types mapped, a categorical
//    without options becomes text, ranges put in order, units only on numbers, Field IDs numbered). Nothing is
//    saved: the draft lives in a `TemplateWorkspace` until the person taps 确定.
//  • Changes in plain words ("加上 ASA 分级和手术时长", "把吸烟改成包年") come back as a list of add / modify /
//    remove changes (`revisionSchema`), each accepted or rejected on its own; every applied set is a version, with
//    undo / redo and the history kept.
//  • The model only designs fields. It is never given patient data and never computes anything.
//  • `TemplateChangeImpact` lists what would touch stored data (removing a field that has values, changing its
//    type) so the app asks a second time; such a field is deprecated, never deleted, by the store.
//  • `ScriptedTemplateModel` is a deterministic stand-in (unit tests, UI tests, screenshots): same input, same JSON.
// Prompts, schemas and every check are pure Swift and tested on Linux; the app only runs the model.

import Foundation

// MARK: - request

public enum StudyDesignType: String, Codable, Sendable, CaseIterable {
    case retrospectiveCohort, prospectiveCohort, caseControl, crossSectional, randomizedTrial, registry

    var promptText: String {
        switch self {
        case .retrospectiveCohort: "retrospective cohort"
        case .prospectiveCohort: "prospective cohort"
        case .caseControl: "case-control study"
        case .crossSectional: "cross-sectional study"
        case .randomizedTrial: "randomised controlled trial (data collection only)"
        case .registry: "disease registry"
        }
    }
}

public struct TemplateDesignRequest: Sendable, Hashable {
    public var description: String
    public var studyType: StudyDesignType?
    public var outcomes: String
    /// App language (labels in zh-Hans plus English are always asked for).
    public var language: String
    public init(description: String, studyType: StudyDesignType? = nil, outcomes: String = "", language: String = "zh-Hans") {
        self.description = description; self.studyType = studyType; self.outcomes = outcomes; self.language = language
    }
}

// MARK: - prompts and schemas

public enum TemplateDesignPrompt {
    public static let maxFields = 80

    static let rules = """
    You design the data dictionary (case report form fields) of a clinical research project. Output JSON only.
    Every field: key (lowercase ASCII snake_case, unique), label (Simplified Chinese), labelEn (English), group (the form \
    or section it belongs to, in Simplified Chinese, e.g. 基本信息, 病理与分子, 治疗, 结局), type (one of integer, number, \
    text, categorical, date, boolean), unit (only for integer / number, UCUM-style, e.g. mg/dL, kg, 包年), min and max \
    (plausible range, only for integer / number), options (only for categorical: [{"code","label"}]), required (true / \
    false), definition (one short sentence: how the value is defined or read from a record).
    Rules: design fields only — never compute statistics, never give patient data, never invent results. Prefer \
    standard clinical definitions (AJCC 8th TNM, CTCAE v5 grades, ASA I–VI, ECOG 0–5, RECIST 1.1). Keep it to the \
    fields the study needs (typically 20–40, at most \(maxFields)). Dates as date fields; scores as integer with min / max.
    """

    /// System + user message for a new draft.
    public static func design(_ r: TemplateDesignRequest) -> (system: String, user: String) {
        var user = "Study: \(r.description.trimmingCharacters(in: .whitespacesAndNewlines))"
        if let t = r.studyType { user += "\nDesign: \(t.promptText)" }
        let o = r.outcomes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !o.isEmpty { user += "\nOutcomes of interest: \(o)" }
        user += "\nReturn {\"fields\": [...]} grouped by form (baseline, exposure / treatment, outcomes, follow-up)."
        return (rules, user)
    }

    /// System + user message for a change request on the current fields.
    public static func revise(fields: [FieldDefinition], instruction: String) -> (system: String, user: String) {
        let current = fields.map { f -> String in
            var s = "\(f.key) | \(f.label) | \(f.group) | \(f.type.rawValue)"
            if !f.unit.isEmpty { s += " | unit \(f.unit)" }
            if let c = f.codingTable?.codes, !c.isEmpty { s += " | options " + c.map { "\($0.code)=\($0.label)" }.joined(separator: ",") }
            return s
        }.joined(separator: "\n")
        let system = rules + """

        Now you edit an existing dictionary. Return {"changes": [...]} where each change is {"op": "add" | "modify" | \
        "remove", "key": the field key, "field": the full new field for add / modify (omit for remove), "reason": one \
        short sentence}. Only change what the request asks for; keep existing keys.
        """
        return (system, "Current fields (key | label | group | type):\n\(current)\n\nRequest: \(instruction.trimmingCharacters(in: .whitespacesAndNewlines))")
    }

    static var fieldSchema: [String: Any] {
        [
            "type": "object",
            "properties": [
                "key": ["type": "string"], "label": ["type": "string"], "labelEn": ["type": "string"], "group": ["type": "string"],
                "type": ["type": "string", "enum": ["integer", "number", "text", "categorical", "date", "boolean"]],
                "unit": ["type": "string"], "min": ["type": "number"], "max": ["type": "number"],
                "options": ["type": "array", "items": ["type": "object", "properties": ["code": ["type": "string"], "label": ["type": "string"]],
                                                       "required": ["code", "label"]]],
                "required": ["type": "boolean"], "definition": ["type": "string"],
            ],
            "required": ["key", "label", "group", "type"],
        ]
    }

    /// Constrained decoding schema for a new draft.
    public static var designSchema: [String: Any] {
        ["type": "object", "properties": ["fields": ["type": "array", "items": fieldSchema, "maxItems": maxFields]], "required": ["fields"]]
    }

    /// Constrained decoding schema for a change list.
    public static var revisionSchema: [String: Any] {
        ["type": "object", "properties": ["changes": ["type": "array", "items": [
            "type": "object",
            "properties": ["op": ["type": "string", "enum": ["add", "modify", "remove"]], "key": ["type": "string"],
                           "field": fieldSchema, "reason": ["type": "string"]],
            "required": ["op", "key"],
        ]]], "required": ["changes"]]
    }

    public static func json(_ schema: [String: Any]) -> String {
        (try? JSONSerialization.data(withJSONObject: schema, options: [.sortedKeys])).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }
}

// MARK: - parse, validate, repair

/// What the checker changed in the model's answer (shown under the draft so a person sees it was corrected).
public struct TemplateRepair: Sendable, Hashable {
    public enum Kind: String, Sendable, Hashable {
        case keyMadeSafe, keyMadeUnique, typeMapped, optionsMissing, rangeSwapped, unitDropped, rangeDropped, groupFilled,
             noLabelDropped, tooManyFields, unknownKeyDropped, addExistingAsModify, booleanCodes,
             /// b20: an add of a base variable (or the same key twice) was dropped; the answer was cut off (complete items kept).
             baseDuplicateDropped, answerCutOff
    }
    public var kind: Kind
    public var key: String
    public init(kind: Kind, key: String) { self.kind = kind; self.key = key }
}

public enum TemplateDesignError: Error, Equatable, Sendable {
    /// No JSON object in the answer, or no usable field.
    case unreadable
    case empty
}

public enum TemplateDraftParser {
    public static let defaultGroup = "其他"
    public static let firstFieldNumber = 1001

    /// The first JSON object in the answer (code fences and prose around it are ignored).
    static func object(_ answer: String) -> [String: Any]? {
        guard let s = LLMExtraction.firstJSONObject(in: answer), let d = s.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
    }

    /// A new draft from the model's answer, validated and repaired.
    public static func parseDesign(_ answer: String) throws -> (fields: [FieldDefinition], repairs: [TemplateRepair]) {
        guard let obj = object(answer) else { throw TemplateDesignError.unreadable }
        let raw = (obj["fields"] as? [Any]) ?? []
        var repairs: [TemplateRepair] = []
        var out: [FieldDefinition] = []
        var keys = Set<String>()
        for item in raw {
            guard let d = item as? [String: Any] else { continue }
            if out.count >= TemplateDesignPrompt.maxFields { repairs.append(TemplateRepair(kind: .tooManyFields, key: "")); break }
            guard var f = field(from: d, repairs: &repairs) else { continue }
            f.key = unique(f.key, in: keys, repairs: &repairs)
            keys.insert(f.key)
            f.fieldNumber = firstFieldNumber + out.count
            f.sortOrder = out.count + 1
            out.append(f)
        }
        guard !out.isEmpty else { throw TemplateDesignError.empty }
        return (out, repairs)
    }

    /// A change list from the model's answer, checked against the current fields.
    public static func parseRevision(_ answer: String, current: [FieldDefinition]) throws -> (changes: [TemplateChange], repairs: [TemplateRepair]) {
        guard let obj = object(answer) else { throw TemplateDesignError.unreadable }
        let raw = (obj["changes"] as? [Any]) ?? []
        var repairs: [TemplateRepair] = []
        var changes: [TemplateChange] = []
        var byKey = Dictionary(current.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        var taken = Set(current.map(\.key))
        var nextNumber = (current.map(\.fieldNumber).max() ?? (firstFieldNumber - 1)) + 1
        for item in raw {
            guard let d = item as? [String: Any], let opRaw = d["op"] as? String else { continue }
            let key = FieldDictionaryLoader.sanitizeKey((d["key"] as? String) ?? "")
            let reason = (d["reason"] as? String) ?? ""
            // A key the model wrote for an existing field by its label ("吸烟" for smoking_status).
            let existing = byKey[key] ?? current.first { f in
                guard let l = (d["field"] as? [String: Any])?["label"] as? String else { return false }
                return f.label == l
            }
            switch opRaw.lowercased() {
            case "remove", "delete":
                guard let old = existing ?? byKey[key] else { repairs.append(TemplateRepair(kind: .unknownKeyDropped, key: key)); continue }
                changes.append(TemplateChange(op: .remove, key: old.key, before: old, after: nil, reason: reason))
                byKey[old.key] = nil
            case "modify", "update", "change", "add", "create":
                guard let fd = d["field"] as? [String: Any] else { continue }
                if let old = existing {
                    if opRaw.lowercased().hasPrefix("add") || opRaw.lowercased() == "create" {
                        repairs.append(TemplateRepair(kind: .addExistingAsModify, key: old.key))
                    }
                    // Missing properties keep their old values.
                    var merged = fd
                    for (k, v) in dictionary(of: old) where merged[k] == nil { merged[k] = v }
                    guard var f = field(from: merged, repairs: &repairs) else { continue }
                    f.id = old.id; f.key = old.key; f.fieldNumber = old.fieldNumber; f.sortOrder = old.sortOrder
                    f.projectId = old.projectId; f.revision = old.revision; f.labels = old.labels
                    f.extractionHint = old.extractionHint; f.labItemId = old.labItemId; f.specimen = old.specimen
                    f.collection = old.collection; f.repeated = old.repeated; f.condition = old.condition
                    guard f.definitionFingerprint != old.definitionFingerprint || f.group != old.group || f.label != old.label else { continue }
                    changes.append(TemplateChange(op: .modify, key: old.key, before: old, after: f, reason: reason))
                    byKey[old.key] = f
                } else {
                    if opRaw.lowercased().hasPrefix("mod") || opRaw.lowercased() == "update" || opRaw.lowercased() == "change" {
                        repairs.append(TemplateRepair(kind: .unknownKeyDropped, key: key))
                        continue
                    }
                    var fd2 = fd
                    if (fd2["key"] as? String)?.isEmpty ?? true { fd2["key"] = key }
                    guard var f = field(from: fd2, repairs: &repairs) else { continue }
                    f.key = unique(f.key, in: taken, repairs: &repairs)
                    taken.insert(f.key)
                    f.fieldNumber = nextNumber; nextNumber += 1
                    f.sortOrder = 0
                    changes.append(TemplateChange(op: .add, key: f.key, before: nil, after: f, reason: reason))
                    byKey[f.key] = f
                }
            default:
                continue
            }
        }
        return (changes, repairs)
    }

    static func dictionary(of f: FieldDefinition) -> [String: Any] {
        var d: [String: Any] = ["key": f.key, "label": f.label, "labelEn": f.labelEn, "group": f.group, "type": f.type.rawValue,
                                "unit": f.unit, "required": f.requirement == .required, "definition": f.definition]
        if let v = f.minValue { d["min"] = v }
        if let v = f.maxValue { d["max"] = v }
        if let c = f.codingTable?.codes { d["options"] = c.map { ["code": $0.code, "label": $0.label] } }
        return d
    }

    static func string(_ v: Any?) -> String { ((v as? String) ?? (v.map { "\($0)" } ?? "")).trimmingCharacters(in: .whitespacesAndNewlines) }
    static func number(_ v: Any?) -> Double? {
        if let d = v as? Double { return d.isFinite ? d : nil }
        if let i = v as? Int { return Double(i) }
        if let s = v as? String { return Num.parse(s) }
        return nil
    }

    static func unique(_ key: String, in taken: Set<String>, repairs: inout [TemplateRepair]) -> String {
        guard taken.contains(key) else { return key }
        var n = 2
        while taken.contains("\(key)_\(n)") { n += 1 }
        repairs.append(TemplateRepair(kind: .keyMadeUnique, key: "\(key)_\(n)"))
        return "\(key)_\(n)"
    }

    /// One field from the model's JSON (nil when it has no label at all).
    static func field(from d: [String: Any], repairs: inout [TemplateRepair]) -> FieldDefinition? {
        let label = string(d["label"]), labelEn = string(d["labelEn"] ?? d["label_en"])
        guard !label.isEmpty || !labelEn.isEmpty else { repairs.append(TemplateRepair(kind: .noLabelDropped, key: string(d["key"]))); return nil }
        let rawKey = string(d["key"])
        var key = FieldDictionaryLoader.sanitizeKey(rawKey.isEmpty ? (labelEn.isEmpty ? label : labelEn) : rawKey)
        if key.isEmpty || key.first?.isNumber == true { key = "f_" + key }
        if key != rawKey { repairs.append(TemplateRepair(kind: .keyMadeSafe, key: key)) }
        let rawType = string(d["type"]).lowercased()
        var type = FieldType.parse(rawType)
        if !["integer", "number", "text", "categorical", "date", "boolean"].contains(rawType) {
            repairs.append(TemplateRepair(kind: .typeMapped, key: key))
            if rawType == "datetime" || rawType == "timestamp" { type = .date }
        }
        if type == .datetime { type = .date }
        var group = string(d["group"])
        if group.isEmpty { group = TemplateDraftParser.defaultGroup; repairs.append(TemplateRepair(kind: .groupFilled, key: key)) }
        var unit = string(d["unit"])
        var lo = number(d["min"]), hi = number(d["max"])
        var codes: [Code] = ((d["options"] as? [Any]) ?? []).compactMap { o in
            if let od = o as? [String: Any] {
                let c = string(od["code"]), l = string(od["label"])
                if c.isEmpty && l.isEmpty { return nil }
                return Code(code: c.isEmpty ? l : c, label: l.isEmpty ? c : l, labelEn: string(od["labelEn"]))
            }
            if let s = o as? String, !s.isEmpty { return Code(code: s, label: s) }
            return nil
        }
        // Unique codes, first wins.
        var seenCodes = Set<String>()
        codes = codes.filter { seenCodes.insert($0.code).inserted }
        switch type {
        case .categorical:
            if codes.count < 2 {
                type = .text; codes = []
                repairs.append(TemplateRepair(kind: .optionsMissing, key: key))
            }
        case .boolean:
            if codes.isEmpty { codes = [Code(code: "1", label: "是", labelEn: "Yes"), Code(code: "0", label: "否", labelEn: "No")] }
            else if codes.count != 2 {
                codes = [Code(code: "1", label: "是", labelEn: "Yes"), Code(code: "0", label: "否", labelEn: "No")]
                repairs.append(TemplateRepair(kind: .booleanCodes, key: key))
            }
        default:
            codes = []
        }
        if type == .number || type == .integer {
            if let a = lo, let b = hi, a > b { lo = b; hi = a; repairs.append(TemplateRepair(kind: .rangeSwapped, key: key)) }
        } else {
            if !unit.isEmpty { unit = ""; repairs.append(TemplateRepair(kind: .unitDropped, key: key)) }
            if lo != nil || hi != nil { lo = nil; hi = nil; repairs.append(TemplateRepair(kind: .rangeDropped, key: key)) }
        }
        let required = (d["required"] as? Bool) ?? (string(d["required"]).lowercased() == "true")
        return FieldDefinition(projectId: "", key: key, fieldNumber: 0, group: group, label: label.isEmpty ? labelEn : label,
                               labelEn: labelEn, type: type, unit: unit,
                               codingTable: codes.isEmpty ? nil : CodingTable(name: key, codes: codes),
                               requirement: required ? .required : .optional, definition: string(d["definition"]),
                               collection: .manual, minValue: lo, maxValue: hi)
    }
}

// MARK: - changes, versions, undo

public struct TemplateChange: Sendable, Hashable, Identifiable {
    public enum Op: String, Sendable, Hashable { case add, modify, remove }
    public var id: String
    public var op: Op
    public var key: String
    public var before: FieldDefinition?
    public var after: FieldDefinition?
    public var reason: String

    public init(id: String = NewID.make(), op: Op, key: String, before: FieldDefinition?, after: FieldDefinition?, reason: String = "") {
        self.id = id; self.op = op; self.key = key; self.before = before; self.after = after; self.reason = reason
    }

    /// Properties a modify changes (for "类型 文本 → 数值 · 单位 → 包年").
    public var changedProperties: [String] {
        guard op == .modify, let a = before, let b = after else { return [] }
        var out: [String] = []
        if a.label != b.label || a.labelEn != b.labelEn { out.append("label") }
        if a.group != b.group { out.append("group") }
        if a.type != b.type { out.append("type") }
        if a.unit != b.unit { out.append("unit") }
        if a.minValue != b.minValue || a.maxValue != b.maxValue { out.append("range") }
        if a.codingTable?.codes != b.codingTable?.codes { out.append("options") }
        if a.requirement != b.requirement { out.append("required") }
        if a.definition != b.definition { out.append("definition") }
        return out
    }
}

/// Localised pieces of a version note built from accepted changes (the app passes its UI language's strings).
public struct TemplateChangeNoteWords: Sendable, Hashable {
    /// Formats with one "%@" for the joined field labels.
    public var added: String, modified: String, removed: String
    public var listSeparator: String, groupSeparator: String
    /// Used when nothing was ticked (apply then makes no version anyway).
    public var fallback: String
    /// English field labels (en / de UI) instead of the Chinese ones.
    public var englishLabels: Bool

    public init(added: String, modified: String, removed: String, listSeparator: String, groupSeparator: String,
                fallback: String, englishLabels: Bool) {
        self.added = added; self.modified = modified; self.removed = removed
        self.listSeparator = listSeparator; self.groupSeparator = groupSeparator
        self.fallback = fallback; self.englishLabels = englishLabels
    }

    public static let zhHans = TemplateChangeNoteWords(added: "添加：%@", modified: "修改：%@", removed: "删除：%@",
                                                       listSeparator: "、", groupSeparator: "；", fallback: "接受的修改",
                                                       englishLabels: false)
}

public struct TemplateVersion: Sendable, Hashable, Identifiable {
    public var number: Int
    public var fields: [FieldDefinition]
    /// What made this version ("模型草稿", the request, "手动编辑 F1003").
    public var note: String
    public var at: Date
    public var id: Int { number }
}

/// The draft being designed: versions with undo / redo. Value type; nothing here is stored.
public struct TemplateWorkspace: Sendable, Hashable {
    public private(set) var versions: [TemplateVersion]
    /// Index of the version shown (undo moves it back, redo forward; a new change drops the redo tail).
    public private(set) var cursor: Int

    public init(fields: [FieldDefinition], note: String, at: Date = Date()) {
        versions = [TemplateVersion(number: 1, fields: fields, note: note, at: at)]
        cursor = 0
    }

    public var current: [FieldDefinition] { versions[cursor].fields }
    public var currentVersion: TemplateVersion { versions[cursor] }
    public var canUndo: Bool { cursor > 0 }
    public var canRedo: Bool { cursor < versions.count - 1 }

    /// Fields by form / group, in the order the groups first appear.
    public var grouped: [FieldGroup] { Self.grouped(current) }

    public struct FieldGroup: Sendable, Hashable, Identifiable {
        public var group: String
        public var fields: [FieldDefinition]
        public var id: String { group }
    }

    public static func grouped(_ fields: [FieldDefinition]) -> [FieldGroup] {
        var order: [String] = []
        var map: [String: [FieldDefinition]] = [:]
        for f in fields where f.deprecatedAt == nil {
            let g = f.group.isEmpty ? TemplateDraftParser.defaultGroup : f.group
            if map[g] == nil { order.append(g) }
            map[g, default: []].append(f)
        }
        return order.map { FieldGroup(group: $0, fields: map[$0] ?? []) }
    }

    mutating func push(_ fields: [FieldDefinition], note: String, at: Date) {
        if canRedo { versions.removeSubrange((cursor + 1)...) }
        versions.append(TemplateVersion(number: (versions.map(\.number).max() ?? 0) + 1, fields: fields, note: note, at: at))
        cursor = versions.count - 1
    }

    /// Apply the accepted changes as one new version. Returns false (no version) when nothing was accepted or nothing
    /// changed.
    @discardableResult
    public mutating func apply(_ changes: [TemplateChange], accepted: Set<String>, note: String, at: Date = Date()) -> Bool {
        let chosen = changes.filter { accepted.contains($0.id) }
        guard !chosen.isEmpty else { return false }
        let next = Self.applying(chosen, to: current)
        guard next != current else { return false }
        push(next, note: note, at: at)
        return true
    }

    /// Apply the accepted changes as one new version whose note lists only those changes (b16 fix: a switched-off
    /// change must not appear in the history note, unlike the request text).
    @discardableResult
    public mutating func apply(_ changes: [TemplateChange], accepted: Set<String>, words: TemplateChangeNoteWords,
                               at: Date = Date()) -> Bool {
        apply(changes, accepted: accepted, note: Self.note(for: changes, accepted: accepted, words: words), at: at)
    }

    /// "添加：ASA 分级、手术时长；修改：吸烟；删除：PD-L1", built from the ticked changes only, in change order per kind.
    public static func note(for changes: [TemplateChange], accepted: Set<String>, words: TemplateChangeNoteWords) -> String {
        let chosen = changes.filter { accepted.contains($0.id) }
        func label(_ c: TemplateChange) -> String {
            let f = c.after ?? c.before
            let zh = f?.label ?? "", en = f?.labelEn ?? ""
            let l = words.englishLabels ? (en.isEmpty ? zh : en) : (zh.isEmpty ? en : zh)
            return l.isEmpty ? c.key : l
        }
        var parts: [String] = []
        for (op, format) in [(TemplateChange.Op.add, words.added), (.modify, words.modified), (.remove, words.removed)] {
            let labels = chosen.filter { $0.op == op }.map(label)
            guard !labels.isEmpty else { continue }
            parts.append(format.replacingOccurrences(of: "%@", with: labels.joined(separator: words.listSeparator)))
        }
        return parts.isEmpty ? words.fallback : parts.joined(separator: words.groupSeparator)
    }

    public static func applying(_ changes: [TemplateChange], to fields: [FieldDefinition]) -> [FieldDefinition] {
        var out = fields
        for c in changes {
            switch c.op {
            case .remove: out.removeAll { $0.key == c.key }
            case .modify:
                if let after = c.after, let i = out.firstIndex(where: { $0.key == c.key }) { out[i] = after }
            case .add:
                guard var f = c.after, !out.contains(where: { $0.key == f.key }) else { continue }
                if out.contains(where: { $0.fieldNumber == f.fieldNumber }) || f.fieldNumber <= 0 {
                    f.fieldNumber = (out.map(\.fieldNumber).max() ?? (TemplateDraftParser.firstFieldNumber - 1)) + 1
                }
                // Next to the last field of its group, else at the end.
                if let i = out.lastIndex(where: { $0.group == f.group }) { out.insert(f, at: i + 1) } else { out.append(f) }
            }
        }
        return out.enumerated().map { i, f in var f = f; f.sortOrder = i + 1; return f }
    }

    /// Manual edit of one field (or a new one) = a new version.
    public mutating func save(field f0: FieldDefinition, note: String, at: Date = Date()) {
        var next = current
        var f = f0
        // Keys stay unique (a hand-made field named like another gets a suffix).
        if f.key.isEmpty { f.key = FieldDictionaryLoader.sanitizeKey(f.labelEn.isEmpty ? f.label : f.labelEn) }
        if f.key.isEmpty { f.key = "field" }
        if next.contains(where: { $0.key == f.key && $0.id != f.id }) {
            var k = 2
            while next.contains(where: { $0.key == "\(f.key)_\(k)" && $0.id != f.id }) { k += 1 }
            f.key = "\(f.key)_\(k)"
        }
        if let i = next.firstIndex(where: { $0.id == f.id }) { next[i] = f } else {
            var n = f
            if n.fieldNumber <= 0 || next.contains(where: { $0.fieldNumber == n.fieldNumber }) {
                n.fieldNumber = (next.map(\.fieldNumber).max() ?? (TemplateDraftParser.firstFieldNumber - 1)) + 1
            }
            next.append(n)
        }
        guard next != current else { return }
        push(next, note: note, at: at)
    }

    public mutating func remove(key: String, note: String, at: Date = Date()) {
        let next = current.filter { $0.key != key }
        guard next.count != current.count else { return }
        push(next, note: note, at: at)
    }

    public mutating func undo() { if canUndo { cursor -= 1 } }
    public mutating func redo() { if canRedo { cursor += 1 } }

    /// Go back to an earlier version (as a new version, so the history stays complete).
    public mutating func restore(version number: Int, note: String, at: Date = Date()) {
        guard let v = versions.first(where: { $0.number == number }), v.fields != current else { return }
        push(v.fields, note: note, at: at)
    }

    /// The draft as a template (for 确定 → create the project).
    public func template(name: String, summary: String = "") -> ProjectTemplate {
        ProjectTemplate(name: name, summary: summary, source: .user, fields: current)
    }
}

// MARK: - impact on stored data

public struct TemplateRisk: Sendable, Hashable {
    public enum Kind: String, Sendable, Hashable { case removeWithData, typeChangeWithData }
    public var kind: Kind
    public var changeId: String
    public var key: String
    public var label: String
    public var valueCount: Int
}

public enum TemplateDiff {
    /// Net changes from `old` (the stored fields) to `new` (the draft), by key: removed, added, changed definitions.
    public static func between(old: [FieldDefinition], new: [FieldDefinition]) -> [TemplateChange] {
        let live = old.filter { $0.deprecatedAt == nil }
        let oldByKey = Dictionary(live.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        let newKeys = Set(new.map(\.key))
        var out: [TemplateChange] = []
        for f in live where !newKeys.contains(f.key) { out.append(TemplateChange(op: .remove, key: f.key, before: f, after: nil)) }
        for f in new {
            if let o = oldByKey[f.key] {
                if o.definitionFingerprint != f.definitionFingerprint || o.label != f.label || o.group != f.group || o.labelEn != f.labelEn {
                    var g = f; g.id = o.id; g.fieldNumber = o.fieldNumber; g.projectId = o.projectId; g.revision = o.revision
                    out.append(TemplateChange(op: .modify, key: f.key, before: o, after: g))
                }
            } else {
                out.append(TemplateChange(op: .add, key: f.key, before: nil, after: f))
            }
        }
        return out
    }
}

public enum TemplateChangeImpact {
    /// Accepted changes that touch fields holding values: they need a second confirmation.
    public static func risks(_ changes: [TemplateChange], accepted: Set<String>, valueCounts: [String: Int]) -> [TemplateRisk] {
        changes.filter { accepted.contains($0.id) }.compactMap { c in
            let n = valueCounts[c.key] ?? 0
            guard n > 0 else { return nil }
            switch c.op {
            case .remove: return TemplateRisk(kind: .removeWithData, changeId: c.id, key: c.key, label: c.before?.label ?? c.key, valueCount: n)
            case .modify where c.before?.type != c.after?.type:
                return TemplateRisk(kind: .typeChangeWithData, changeId: c.id, key: c.key, label: c.before?.label ?? c.key, valueCount: n)
            default: return nil
            }
        }
    }

    /// What the store does for each accepted change on an existing project: a removed field that has data (or a
    /// rule / frozen release) is deprecated, never deleted; a type change keeps the values (new revision; values
    /// that do not fit the new type show up in QC).
    public enum Action: Sendable, Hashable {
        case save(FieldDefinition)
        case deprecate(key: String)
        case delete(key: String)
    }

    public static func actions(_ changes: [TemplateChange], accepted: Set<String>, inUse: Set<String>) -> [Action] {
        changes.filter { accepted.contains($0.id) }.compactMap { c in
            switch c.op {
            case .add, .modify: return c.after.map { .save($0) }
            case .remove: return inUse.contains(c.key) ? .deprecate(key: c.key) : .delete(key: c.key)
            }
        }
    }
}

// MARK: - deterministic stand-in model

/// Same input, same JSON: unit tests, UI tests and screenshots (never shown as a model's answer on a device).
public struct ScriptedTemplateModel: Sendable {
    public init() {}

    public func respond(system: String, user: String) -> String {
        if user.contains(TemplateDesignPrompt.baseMarker) { return designChanges(user) }
        if system.contains("\"changes\"") || system.contains(TemplateDesignPrompt.compactMarker) { return revision(user) }
        return design(user)
    }

    static func f(_ key: String, _ label: String, _ en: String, _ group: String, _ type: String, unit: String = "",
                  min: Double? = nil, max: Double? = nil, options: [(String, String)] = [], required: Bool = false,
                  definition: String = "") -> [String: Any] {
        var d: [String: Any] = ["key": key, "label": label, "labelEn": en, "group": group, "type": type, "required": required,
                                "definition": definition]
        if !unit.isEmpty { d["unit"] = unit }
        if let min { d["min"] = min }
        if let max { d["max"] = max }
        if !options.isEmpty { d["options"] = options.map { ["code": $0.0, "label": $0.1] } }
        return d
    }

    func design(_ user: String) -> String {
        var fields: [[String: Any]] = [
            Self.f("age_years", "年龄", "Age", "基本信息", "integer", unit: "岁", min: 18, max: 100, required: true, definition: "入院时年龄"),
            Self.f("sex", "性别", "Sex", "基本信息", "categorical", options: [("1", "男"), ("2", "女")], required: true),
            Self.f("smoking_status", "吸烟史", "Smoking status", "基本信息", "categorical", options: [("0", "从不"), ("1", "既往"), ("2", "现在")]),
            Self.f("ecog_ps", "ECOG 评分", "ECOG performance status", "基本信息", "integer", min: 0, max: 5, definition: "治疗开始前 ECOG"),
        ]
        let lung = user.contains("肺") || user.lowercased().contains("lung")
        if lung {
            fields += [
                Self.f("histology", "组织学类型", "Histology", "病理与分子", "categorical",
                       options: [("adc", "腺癌"), ("scc", "鳞癌"), ("other", "其他")], required: true),
                Self.f("clinical_stage", "临床分期（AJCC 第 8 版）", "Clinical stage (AJCC 8th)", "病理与分子", "categorical",
                       options: [("IIIB", "ⅢB"), ("IIIC", "ⅢC"), ("IVA", "ⅣA"), ("IVB", "ⅣB")]),
                Self.f("egfr_mutation", "EGFR 突变类型", "EGFR mutation", "病理与分子", "categorical",
                       options: [("19del", "19 外显子缺失"), ("L858R", "L858R"), ("other", "其他"), ("none", "未检出")], required: true),
                Self.f("pdl1_tps", "PD-L1 TPS", "PD-L1 TPS", "病理与分子", "number", unit: "%", min: 0, max: 100),
            ]
        }
        if user.contains("EGFR") || user.contains("靶向") {
            fields += [
                Self.f("tki_drug", "EGFR-TKI 药物", "EGFR TKI", "治疗", "categorical",
                       options: [("osimertinib", "奥希替尼"), ("gefitinib", "吉非替尼"), ("other", "其他")]),
                Self.f("tki_start_date", "TKI 开始日期", "TKI start date", "治疗", "date"),
                Self.f("tki_progression_date", "TKI 耐药进展日期", "TKI progression date", "治疗", "date", required: true,
                       definition: "影像学证实进展（RECIST 1.1）的日期"),
                Self.f("resistance_mechanism", "耐药机制", "Resistance mechanism", "治疗", "categorical",
                       options: [("T790M", "T790M"), ("C797S", "C797S"), ("MET", "MET 扩增"), ("transformation", "组织学转化"), ("unknown", "未明")]),
            ]
        }
        if user.contains("免疫") || user.lowercased().contains("immun") {
            fields += [
                Self.f("ici_drug", "免疫检查点抑制剂", "Immune checkpoint inhibitor", "治疗", "categorical",
                       options: [("sintilimab", "信迪利单抗"), ("pembrolizumab", "帕博利珠单抗"), ("other", "其他")]),
                Self.f("ici_start_date", "免疫治疗开始日期", "ICI start date", "治疗", "date", required: true),
            ]
        }
        if user.contains("肺炎") || user.lowercased().contains("pneumonitis") {
            fields += [
                Self.f("cip_occurred", "免疫相关性肺炎", "Checkpoint inhibitor pneumonitis", "结局", "boolean", required: true),
                Self.f("cip_grade", "肺炎分级（CTCAE v5）", "Pneumonitis grade (CTCAE v5)", "结局", "integer", min: 1, max: 5,
                       definition: "按 CTCAE v5.0 分级"),
                Self.f("cip_onset_date", "肺炎发生日期", "Pneumonitis onset date", "结局", "date"),
                Self.f("steroid_max_dose", "最大激素剂量（泼尼松当量）", "Peak steroid dose (prednisone equivalent)", "结局", "number",
                       unit: "mg/kg/d", min: 0, max: 30),
            ]
        }
        fields.append(Self.f("last_followup_date", "末次随访日期", "Last follow-up date", "随访", "date"))
        fields.append(Self.f("death", "死亡", "Death", "随访", "boolean"))
        return TemplateDesignPrompt.json(["fields": fields])
    }

    func revision(_ user: String) -> String {
        let request = user.components(separatedBy: "Request:").last ?? user
        var changes: [[String: Any]] = []
        if request.contains("ASA") {
            changes.append(["op": "add", "key": "asa_class", "reason": "麻醉风险分级",
                            "field": Self.f("asa_class", "ASA 分级", "ASA physical status", "围术期", "categorical",
                                            options: [("1", "Ⅰ"), ("2", "Ⅱ"), ("3", "Ⅲ"), ("4", "Ⅳ"), ("5", "Ⅴ"), ("6", "Ⅵ")])])
        }
        if request.contains("手术时长") || request.lowercased().contains("duration") {
            changes.append(["op": "add", "key": "surgery_duration_min", "reason": "切皮至缝皮结束",
                            "field": Self.f("surgery_duration_min", "手术时长", "Duration of surgery", "围术期", "integer",
                                            unit: "min", min: 5, max: 1440, definition: "切皮至缝皮结束的分钟数")])
        }
        if request.contains("包年") {
            changes.append(["op": "modify", "key": "smoking_status", "reason": "以吸烟量（包年）代替分类",
                            "field": Self.f("smoking_status", "吸烟量", "Smoking", "基本信息", "number", unit: "包年", min: 0, max: 200,
                                            definition: "每日吸烟包数 × 吸烟年数")])
        }
        if request.contains("删除") || request.contains("去掉") {
            if request.contains("PD-L1") || request.contains("pdl1") { changes.append(["op": "remove", "key": "pdl1_tps", "reason": "按要求删除"]) }
            if request.contains("ECOG") { changes.append(["op": "remove", "key": "ecog_ps", "reason": "按要求删除"]) }
        }
        return TemplateDesignPrompt.json(["changes": changes])
    }
}
