// OiOi Cohort Atlas · b19 模板设计提速 (proposal-b14-fixes.md D #1).
//
// Build 14 asked the on-device model to write a whole field dictionary (up to 5 000 answer tokens) and showed
// "通常需要 1–2 分钟" with a spinner and no time limit. Now:
//  • a new draft starts from a base chosen on the device (the bundled template closest to the description, else a
//    small common base) and the model answers only with the change list — add / modify (only the properties that
//    change) / remove — capped at `answerTokenCap` tokens; a revision is capped the same way;
//  • the app shows the phase and the time used, estimates the time from this device's measured speed (no fixed
//    "1–2 分钟"), and stops a call after `watchdogSeconds` (cancel / retry);
//  • `DesignTiming` keeps the measured durations (P50 for the acceptance check).
// Pure Swift, tested on Linux (B19Tests); ScriptedTemplateModel answers both prompt kinds for UI tests.

import Foundation

extension TemplateDesignPrompt {
    /// Answer budget of one designer call (a change list, never a whole dictionary).
    public static let answerTokenCap = 1_200
    /// Watchdog of one designer call.
    public static let watchdogSeconds: Double = 180
    /// Marker of a change-list draft prompt (ScriptedTemplateModel and the parser tell the two prompt kinds apart).
    static let baseMarker = "Base fields (key | label | group | type):"

    /// System + user message for a new draft as changes to `base`.
    public static func designChanges(_ r: TemplateDesignRequest, base: [FieldDefinition]) -> (system: String, user: String) {
        let current = base.map { "\($0.key) | \($0.label) | \($0.group) | \($0.type.rawValue)" }.joined(separator: "\n")
        let system = rules + """

        You adapt a base dictionary to a study. Return {"changes": [...]} where each change is {"op": "add" | "modify" | \
        "remove", "key", "field" (for add: the full field; for modify: only the properties that change), "reason"}. \
        Add what the study needs, remove base fields it does not need, keep the rest unchanged (do not list them). \
        At most 25 changes; short definitions; no explanation outside the JSON.
        """
        var user = "Study: \(r.description.trimmingCharacters(in: .whitespacesAndNewlines))"
        if let t = r.studyType { user += "\nDesign: \(t.promptText)" }
        let o = r.outcomes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !o.isEmpty { user += "\nOutcomes of interest: \(o)" }
        return (system, user + "\n\n" + baseMarker + "\n" + current)
    }

    /// Prompt size + answer budget, the unit the device's measured speed is counted in (same as ModelCall.workUnits).
    public static func workUnits(system: String, user: String, maxTokens: Int = answerTokenCap) -> Double {
        Double(system.count + user.count) + 4 * Double(maxTokens)
    }
}

/// The base a new draft starts from.
public enum TemplateBase {
    public struct Choice: Sendable, Hashable {
        /// Bundled template id, or "common".
        public var id: String
        public var fields: [FieldDefinition]
    }

    /// The bundled template whose subject the description names (胸水 / 胸腔积液 → pleural; 麻醉 / 围术期 / 手术 →
    /// perioperative), else the common base.
    public static func pick(_ r: TemplateDesignRequest) -> Choice {
        let t = TextNorm.key(r.description + " " + r.outcomes)
        if ["胸水", "胸腔积液", "胸膜", "pleural"].contains(where: { t.contains(TextNorm.key($0)) }) {
            return Choice(id: TemplateLibrary.pleuralId, fields: TemplateLibrary.pleuralEffusion.fields.filter { $0.deprecatedAt == nil })
        }
        if ["麻醉", "围术期", "术后", "手术", "anesth", "anaesth", "periop", "surgery"].contains(where: { t.contains(TextNorm.key($0)) }) {
            return Choice(id: TemplateLibrary.periopId, fields: TemplateLibrary.perioperative.fields.filter { $0.deprecatedAt == nil })
        }
        return Choice(id: "common", fields: common)
    }

    /// Fields nearly every clinical study collects.
    public static var common: [FieldDefinition] {
        let sex = CodingTable(name: "sex", codes: [Code(code: "1", label: "男", labelEn: "Male"), Code(code: "2", label: "女", labelEn: "Female")])
        let yn = CodingTable(name: "yes_no", codes: [Code(code: "1", label: "是", labelEn: "Yes"), Code(code: "0", label: "否", labelEn: "No")])
        var n = TemplateDraftParser.firstFieldNumber - 1
        func f(_ key: String, _ label: String, _ en: String, _ group: String, _ type: FieldType, unit: String = "",
               coding: CodingTable? = nil, req: Requirement = .optional, def: String = "", min: Double? = nil, max: Double? = nil) -> FieldDefinition {
            n += 1
            return FieldDefinition(projectId: "", key: key, fieldNumber: n, group: group, label: label, labelEn: en, type: type, unit: unit,
                                   codingTable: coding, requirement: req, definition: def, collection: .manual, minValue: min, maxValue: max,
                                   sortOrder: n - TemplateDraftParser.firstFieldNumber + 1)
        }
        return [
            f("age_years", "年龄", "Age", "基本信息", .integer, unit: "岁", req: .required, def: "入院时年龄", min: 0, max: 120),
            f("sex", "性别", "Sex", "基本信息", .categorical, coding: sex, req: .required),
            f("admission_date", "入院日期", "Admission date", "基本信息", .date),
            f("primary_diagnosis", "主要诊断", "Primary diagnosis", "诊断", .text),
            f("comorbidity_diabetes", "糖尿病", "Diabetes", "基本信息", .categorical, coding: yn),
            f("comorbidity_hypertension", "高血压", "Hypertension", "基本信息", .categorical, coding: yn),
            f("last_followup_date", "末次随访日期", "Last follow-up date", "随访", .date),
            f("death", "死亡", "Death", "随访", .categorical, coding: yn),
        ]
    }

    /// The draft: base with the model's accepted changes applied, renumbered in order.
    public static func draft(base: [FieldDefinition], answer: String) throws -> (fields: [FieldDefinition], changes: [TemplateChange], repairs: [TemplateRepair]) {
        let r = try TemplateDraftParser.parseRevision(answer, current: base)
        var fields = TemplateWorkspace.applying(r.changes, to: base)
        for i in fields.indices { fields[i].fieldNumber = TemplateDraftParser.firstFieldNumber + i; fields[i].sortOrder = i + 1 }
        guard !fields.isEmpty else { throw TemplateDesignError.empty }
        return (fields, r.changes, r.repairs)
    }
}

/// Measured designer call durations on this device (seconds), newest last; the app keeps them in UserDefaults.
public struct DesignTiming: Codable, Sendable, Hashable {
    public var seconds: [Double]
    public init(seconds: [Double] = []) { self.seconds = seconds }

    public mutating func record(_ s: Double, keep: Int = 20) {
        seconds.append(s)
        if seconds.count > keep { seconds.removeFirst(seconds.count - keep) }
    }

    /// Median of the recorded durations (nil before the first one).
    public var p50: Double? {
        guard !seconds.isEmpty else { return nil }
        let s = seconds.sorted()
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }

    /// Estimated seconds for a call of `units` work units: from the extraction speed measured on this device
    /// (seconds per unit), else the designer median, else nil (the app says it is measuring).
    public func estimate(units: Double, secondsPerUnit: Double?) -> Double? {
        if let r = secondsPerUnit, r > 0 { return max(10, units * r) }
        return p50
    }
}

extension ScriptedTemplateModel {
    /// A change-list draft: every field the scripted design would have, absent from the base, is added; base fields the
    /// scripted design does not know are kept (the stand-in never removes).
    func designChanges(_ user: String) -> String {
        let baseKeys = Set(user.components(separatedBy: TemplateDesignPrompt.baseMarker).last?
            .split(separator: "\n").compactMap { $0.split(separator: "|").first.map { $0.trimmingCharacters(in: .whitespaces) } } ?? [])
        let full = design(user)
        guard let data = full.data(using: .utf8), let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let fields = obj["fields"] as? [[String: Any]] else { return TemplateDesignPrompt.json(["changes": []]) }
        let changes: [[String: Any]] = fields.compactMap { f in
            guard let k = f["key"] as? String, !baseKeys.contains(k) else { return nil }
            return ["op": "add", "key": k, "field": f, "reason": "研究所需"]
        }
        return TemplateDesignPrompt.json(["changes": changes])
    }
}
