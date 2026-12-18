// OiOi Cohort Atlas · b20 模板设计提速 (work/tdesign/findings.md; audit A6).
//
// A device test of b19's designer (呼吸科 COPD study, common base): 138 s on a CPU, the 1 200-token cap hit, invalid
// JSON — five of ten "add" items re-wrote base fields, the answer was indented JSON, the estimate came from the
// extraction speed (reads a lot, writes little) and showed "约 1 秒". b20:
//   • compact answer: one line {"c":[{"o":"a","k":"fev1_pct","l":"FEV1占预计值%","e":"FEV1 % predicted","g":"肺功能",
//     "t":"n","u":"%","lo":0,"hi":150,"q":1,"d":"…"}]} — short keys, properties in a fixed order, empty ones left out;
//   • "never add a base key" in the prompt, and an add of a base key / label (or the same key twice) is dropped when
//     parsing (repair .baseDuplicateDropped);
//   • a respiratory base (慢阻肺 / 肺炎 / 肺结节 / 哮喘 / 间质性肺病 …) so a 呼吸科 study starts close to what it needs;
//   • the time is estimated from the expected answer length and the designer's own measured writing speed (a
//     conservative speed before the first measurement), and the app shows 已列出 n 条 while the answer streams in;
//   • a cut-off answer (token cap, timeout, 取消设计) keeps every complete item listed so far.
// Pure Swift, tested on Linux (B20Tests).

import Foundation

extension TemplateDesignPrompt {
    /// b20: answer budget of one compact designer call.
    public static let compactAnswerCap = 900
    /// At most this many changes in one answer (change request).
    public static let compactMaxItems = 20
    /// A new draft lists this many additions (schema minItems / maxItems).
    public static let compactMinItems = 8
    public static let compactDesignMaxItems = 12
    /// Marker of a compact prompt (the scripted stand-in tells the two answer formats apart).
    static let compactMarker = "Answer format: compact"

    static let compactFormat = """
    You design the data dictionary (case report form variables) of a clinical research project.
    \(compactMarker). Output ONE line of JSON, no spaces, no line breaks: {"c":[item,...]}.
    item = {"o","k","l","e","g","t","u","lo","hi","x","q","d"} in this order; leave out every property that is empty.
    k: key, lowercase ASCII snake_case. l: label in Simplified Chinese. e: label in English. g: group in Simplified \
    Chinese (基本信息, 诊断, 检查, 治疗, 结局, 随访 …).
    t: "i" integer | "n" number | "t" text | "c" categorical | "d" date | "b" yes/no. u, lo, hi (unit, plausible \
    min / max): only for i and n. x: options of c as "1=label;2=label". q: 1 when required. d: definition, at most 15 words.
    """

    static let compactSafety = """
    Rules: design variables only — never compute statistics, never give patient data, never invent results. Use standard \
    definitions (GOLD 2024, CURB-65, PSI, Lung-RADS, ACT, AJCC 8th, CTCAE v5, ASA, ECOG).
    """

    /// New draft: only additions (o is always "a"). A device run (2026-12-18, CPU, greedy) asked to add / modify / remove
    /// listed nearly every base variable as "r" — the base is kept as it is and the person removes what they do not need.
    /// b20 iterations 5–7 (work/b20/replay_*.log, MedGemma 2 E4B on a CPU, greedy, constrained): one example item, "8 to
    /// 12 items, each a different concept" and the candidate hints of the user message → COPD/NIV study 12–13 useful,
    /// non-repeating additions, valid JSON, ~80 s (b19 prompt: 164.5 s, cut off at the cap, invalid JSON).
    static let compactDesignRules = compactFormat + "\n" + """
    Example item: {"o":"a","k":"rr_admission","l":"入院呼吸频率","e":"Respiratory rate at admission","g":"检查","t":"i","u":"次/分","lo":5,"hi":60,"q":1}
    Rules: design variables only — never compute statistics, never give patient data, never invent results. Use standard \
    definitions (GOLD 2024, CURB-65, PSI, Lung-RADS, ACT, AJCC 8th, CTCAE v5, ASA, ECOG).o is always "a": list ONLY \
    variables this study needs that are NOT already included below. The included variables are kept automatically — never \
    list them again, never add a key or label that is already included. List \(compactMinItems) to \(compactDesignMaxItems) items, each a \
    different concept (never two variants of one measurement): the outcome as the study defines it (and its date), the \
    exposures and risk factors named in the study, severity scores, vital signs, key labs, treatments and confounders the \
    study needs that are missing.
    """

    /// Change request: add / modify / remove as the request asks.
    static let compactReviseRules = compactFormat + "\n" + compactSafety + """
    o: "a" add a new variable | "m" modify a current variable (k plus only the properties that change) | "r" remove a \
    current variable (only o and k). Change only what the request asks for; keep existing keys. At most \(compactMaxItems) items.
    """

    /// b20 (compatibility name for the format text).
    static var compactRules: String { compactDesignRules }

    /// b20: system + user message for a new draft as compact changes to `base`.
    public static func designCompact(_ r: TemplateDesignRequest, base: [FieldDefinition]) -> (system: String, user: String) {
        let current = base.map { "\($0.key) | \($0.label) | \($0.group) | \($0.type.rawValue)" }.joined(separator: "\n")
        var user = "Study: \(r.description.trimmingCharacters(in: .whitespacesAndNewlines))"
        if let t = r.studyType { user += "\nDesign: \(t.promptText)" }
        let o = r.outcomes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !o.isEmpty { user += "\nOutcomes of interest: \(o)" }
        user += "\nList the variables to add."
        let hints = TemplateBase.candidateHints(r, base: base)
        if !hints.isEmpty {
            user += "\nOften needed in such studies (add the ones this study needs that are not included): " + hints.joined(separator: ", ") + "."
        }
        return (compactDesignRules, user + "\n\nAlready included (kept as they are — do not list):\n" + baseMarker + "\n" + current)
    }

    /// b20: system + user message for a change request on the current fields, answered in the compact format.
    public static func reviseCompact(fields: [FieldDefinition], instruction: String) -> (system: String, user: String) {
        let current = fields.map { f -> String in
            var s = "\(f.key) | \(f.label) | \(f.group) | \(f.type.rawValue)"
            if !f.unit.isEmpty { s += " | unit \(f.unit)" }
            if let c = f.codingTable?.codes, !c.isEmpty { s += " | options " + c.map { "\($0.code)=\($0.label)" }.joined(separator: ";") }
            return s
        }.joined(separator: "\n")
        return (compactReviseRules, "Current fields (key | label | group | type):\n\(current)\n\nRequest: \(instruction.trimmingCharacters(in: .whitespacesAndNewlines))")
    }

    /// b20: constrained-decoding schema of the compact answer, written out so the properties keep their order (the
    /// decoder writes them in schema order; a sorted dictionary put "d" before "k").
    public static let compactSchemaJSON = #"{"type":"object","properties":{"c":{"type":"array","maxItems":25,"items":{"type":"object","properties":{"o":{"type":"string","enum":["a","m","r"]},"k":{"type":"string"},"l":{"type":"string"},"e":{"type":"string"},"g":{"type":"string"},"t":{"type":"string","enum":["i","n","t","c","d","b"]},"u":{"type":"string"},"lo":{"type":"number"},"hi":{"type":"number"},"x":{"type":"string"},"q":{"type":"integer"},"d":{"type":"string"}},"required":["o","k"]}}},"required":["c"]}"#

    /// b20: the new-draft schema — additions only.
    /// b20 iterations 5–7: a short ASCII key, short labels and 6–12 items keep the model from writing long or repeating
    /// answers (iteration 6 with 15 allowed: a pneumonia study re-listed 4 items after the 8th; with 12: 7 items, 59 s).
    public static let compactDesignSchemaJSON = #"{"type":"object","properties":{"c":{"type":"array","maxItems":12,"items":{"type":"object","properties":{"o":{"type":"string","enum":["a"]},"k":{"type":"string","pattern":"^[a-z][a-z0-9]{0,15}(_[a-z0-9]{1,12}){0,4}$"},"l":{"type":"string","maxLength":24},"e":{"type":"string","maxLength":48},"g":{"type":"string","maxLength":8},"t":{"type":"string","enum":["i","n","t","c","d","b"]},"u":{"type":"string","maxLength":12},"lo":{"type":"number"},"hi":{"type":"number"},"x":{"type":"string","maxLength":120},"q":{"type":"integer"},"d":{"type":"string","maxLength":40}},"required":["o","k","l","e","g","t"],"additionalProperties":false},"minItems":6}},"required":["c"]}"#

    /// The same schema as a dictionary (for callers that take one).
    public static var compactSchema: [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(compactSchemaJSON.utf8))) as? [String: Any] ?? [:]
    }
}

/// b20: the compact answer, also when it was cut off.
public enum CompactChanges {
    /// Complete item objects of the "c" array (or of "changes"), in order; `complete` is false when the answer was
    /// cut off (token cap, timeout, cancel) — the items before the cut are still returned.
    public static func items(in answer: String) -> (items: [[String: Any]], complete: Bool) {
        let chars = Array(answer.unicodeScalars)
        // Find the array that holds the items: "c": [ … ] or "changes": [ … ].
        guard let start = arrayStart(chars) else { return ([], false) }
        var out: [[String: Any]] = []
        var i = start + 1
        while i < chars.count {
            let c = chars[i]
            if c == "]" { return (out, true) }
            if c == "{" {
                guard let end = objectEnd(chars, from: i) else { return (out, false) }
                var s = String.UnicodeScalarView(); s.append(contentsOf: chars[i...end])
                if let d = String(s).data(using: .utf8), let obj = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] {
                    out.append(obj)
                }
                i = end + 1
                continue
            }
            i += 1
        }
        return (out, false)
    }

    /// How many complete items the streamed text holds so far (已列出 n 条).
    public static func countListed(_ partial: String) -> Int { items(in: partial).items.count }

    /// b20: the answer has started to loop — a complete item repeats the key or the label of an earlier item of the same
    /// answer, or keeps re-listing included variables (3 or more). The app stops the call there and keeps the items
    /// listed before the first repeat.
    public static func isLooping(_ partial: String, included: [FieldDefinition] = []) -> Bool {
        loopCut(partial, included: included) != nil
    }

    /// Number of items to keep (those before the first repeat) when the answer loops; nil while it does not.
    public static func loopCut(_ partial: String, included: [FieldDefinition] = []) -> Int? {
        let list = items(in: partial).items
        var keys = Set<String>(), labels = Set<String>()
        let baseKeys = Set(included.map(\.key)), baseLabels = Set(included.map { TextNorm.key($0.label) }.filter { !$0.isEmpty })
        var baseRepeats = 0
        for (i, it) in list.enumerated() {
            // Only additions can loop (a change request may modify / remove a key it also adds).
            let op = (((it["o"] ?? it["op"]) as? String) ?? "a").lowercased()
            guard op == "a" || op == "add" else { continue }
            let k = FieldDictionaryLoader.sanitizeKey(((it["k"] ?? it["key"]) as? String) ?? "")
            let l = TextNorm.key(((it["l"] ?? (it["field"] as? [String: Any])?["label"]) as? String) ?? "")
            if (!k.isEmpty && keys.contains(k)) || (!l.isEmpty && labels.contains(l)) { return i }
            if baseKeys.contains(k) || (!l.isEmpty && baseLabels.contains(l)) {
                baseRepeats += 1
                if baseRepeats >= 3 { return i }
            }
            if !k.isEmpty { keys.insert(k) }
            if !l.isEmpty { labels.insert(l) }
        }
        return nil
    }

    /// The text of the first `n` complete items as a closed answer ({"c":[…]}), for a call stopped by the loop check.
    public static func firstItems(_ partial: String, _ n: Int) -> String {
        let list = Array(items(in: partial).items.prefix(n))
        return TemplateDesignPrompt.json(["c": list])
    }

    private static func arrayStart(_ c: [Unicode.Scalar]) -> Int? {
        let keys: [[Unicode.Scalar]] = [Array("\"c\"".unicodeScalars), Array("\"changes\"".unicodeScalars)]
        for k in keys {
            var i = 0
            while i + k.count <= c.count {
                if Array(c[i..<(i + k.count)]) == k {
                    var j = i + k.count
                    while j < c.count, c[j] == " " || c[j] == "\n" || c[j] == "\t" || c[j] == "\r" { j += 1 }
                    if j < c.count, c[j] == ":" {
                        j += 1
                        while j < c.count, c[j] == " " || c[j] == "\n" || c[j] == "\t" || c[j] == "\r" { j += 1 }
                        if j < c.count, c[j] == "[" { return j }
                    }
                }
                i += 1
            }
        }
        return nil
    }

    /// Index of the "}" closing the object that starts at `from` (strings and escapes respected); nil when cut off.
    private static func objectEnd(_ c: [Unicode.Scalar], from: Int) -> Int? {
        var depth = 0, inString = false, escaped = false
        var i = from
        while i < c.count {
            let ch = c[i]
            if inString {
                if escaped { escaped = false } else if ch == "\\" { escaped = true } else if ch == "\"" { inString = false }
            } else if ch == "\"" {
                inString = true
            } else if ch == "{" || ch == "[" {
                depth += 1
            } else if ch == "}" || ch == "]" {
                depth -= 1
                if depth == 0 { return ch == "}" ? i : nil }
            }
            i += 1
        }
        return nil
    }

    /// One compact item as the change dictionary TemplateDraftParser reads ({"op","key","field","reason"}). Long-form
    /// items (op / key / field) pass through unchanged.
    public static func expand(_ item: [String: Any]) -> [String: Any]? {
        if item["op"] != nil { return item }
        guard let o = (item["o"] as? String)?.lowercased() else { return nil }
        let op: String
        switch o {
        case "a", "add": op = "add"
        case "m", "modify": op = "modify"
        case "r", "remove": op = "remove"
        default: return nil
        }
        let key = (item["k"] as? String) ?? ""
        var out: [String: Any] = ["op": op, "key": key]
        if op == "remove" { return out }
        var f: [String: Any] = [:]
        if !key.isEmpty { f["key"] = key }
        if let v = item["l"] as? String, !v.isEmpty { f["label"] = v }
        if let v = item["e"] as? String, !v.isEmpty { f["labelEn"] = v }
        if let v = item["g"] as? String, !v.isEmpty { f["group"] = v }
        if let t = (item["t"] as? String)?.lowercased(), !t.isEmpty {
            let map = ["i": "integer", "n": "number", "t": "text", "c": "categorical", "d": "date", "b": "boolean"]
            f["type"] = map[t] ?? t
        }
        if let v = item["u"] as? String, !v.isEmpty { f["unit"] = v }
        if let v = item["lo"] { f["min"] = v }
        if let v = item["hi"] { f["max"] = v }
        if let x = item["x"] as? String, !x.isEmpty { f["options"] = options(x) }
        if let q = item["q"] {
            let s = "\(q)".lowercased()
            f["required"] = s == "1" || s == "true"
        }
        if let v = item["d"] as? String, !v.isEmpty { f["definition"] = v }
        // A modify with nothing to change is no change.
        if op == "modify" && f.keys.allSatisfy({ $0 == "key" }) { return nil }
        if op == "add" && f["type"] == nil { f["type"] = "text" }
        out["field"] = f
        return out
    }

    /// "1=是;0=否" (also "|" / "," / "；" separated, or bare labels) → [{"code","label"}].
    static func options(_ x: String) -> [[String: String]] {
        let parts = x.split(whereSeparator: { $0 == ";" || $0 == "；" || $0 == "|" || $0 == "," || $0 == "，" })
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return parts.enumerated().map { i, p in
            if let eq = p.firstIndex(where: { $0 == "=" || $0 == "：" || $0 == ":" }) {
                let c = String(p[..<eq]).trimmingCharacters(in: .whitespaces)
                let l = String(p[p.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
                return ["code": c.isEmpty ? String(i + 1) : c, "label": l.isEmpty ? c : l]
            }
            return ["code": String(i + 1), "label": p]
        }
    }

    /// The answer (complete or cut off) as a long-form {"changes": [...]} JSON string for TemplateDraftParser.
    public static func normalized(_ answer: String) -> (json: String, items: Int, complete: Bool) {
        let r = items(in: answer)
        let changes = r.items.compactMap(expand)
        let json = TemplateDesignPrompt.json(["changes": changes])
        return (json, changes.count, r.complete)
    }
}

extension TemplateDraftParser {
    /// b20: a change list (compact or long form, complete or cut off) against `current`. With `dropBaseDuplicates`
    /// (a new draft from a base) an "add" whose key or label is already in `current`, or a key listed twice, is
    /// dropped instead of being turned into a modify.
    public static func parseChanges(_ answer: String, current: [FieldDefinition], dropBaseDuplicates: Bool)
        throws -> (changes: [TemplateChange], repairs: [TemplateRepair], complete: Bool) {
        let n = CompactChanges.items(in: answer)
        // Not the compact / changes shape at all (e.g. a whole {"fields": …} answer): the b19 parser decides.
        if n.items.isEmpty && n.complete == false && object(answer) == nil { throw TemplateDesignError.unreadable }
        var repairs: [TemplateRepair] = []
        var kept: [[String: Any]] = []
        var seen = Set<String>()
        let baseKeys = Set(current.map(\.key))
        let baseLabels = Set(current.map { TextNorm.key($0.label) }.filter { !$0.isEmpty })
        for raw in n.items {
            guard let c = CompactChanges.expand(raw) else { continue }
            let op = ((c["op"] as? String) ?? "").lowercased()
            let key = FieldDictionaryLoader.sanitizeKey((c["key"] as? String) ?? "")
            if dropBaseDuplicates && (op == "add" || op == "create") {
                let label = TextNorm.key(((c["field"] as? [String: Any])?["label"] as? String) ?? "")
                if baseKeys.contains(key) || (!label.isEmpty && baseLabels.contains(label)) || seen.contains(key) {
                    repairs.append(TemplateRepair(kind: .baseDuplicateDropped, key: key))
                    continue
                }
            }
            if !key.isEmpty && seen.contains(key) && op != "remove" {
                repairs.append(TemplateRepair(kind: .baseDuplicateDropped, key: key))
                continue
            }
            seen.insert(key)
            kept.append(c)
        }
        if !n.complete { repairs.append(TemplateRepair(kind: .answerCutOff, key: "")) }
        let json = TemplateDesignPrompt.json(["changes": kept])
        let r = try parseRevision(json, current: current)
        return (r.changes, repairs + r.repairs, n.complete)
    }
}

extension TemplateBase {
    /// b20: the draft from a compact (or long-form) answer; a cut-off answer keeps its complete items.
    public static func draftB20(base: [FieldDefinition], answer: String) throws
        -> (fields: [FieldDefinition], changes: [TemplateChange], repairs: [TemplateRepair], complete: Bool) {
        let r = try TemplateDraftParser.parseChanges(answer, current: base, dropBaseDuplicates: true)
        var fields = TemplateWorkspace.applying(r.changes, to: base)
        for i in fields.indices { fields[i].fieldNumber = TemplateDraftParser.firstFieldNumber + i; fields[i].sortOrder = i + 1 }
        guard !fields.isEmpty else { throw TemplateDesignError.empty }
        return (fields, r.changes, r.repairs, r.complete)
    }

    static let respiratoryWords = ["呼吸", "慢阻肺", "慢性阻塞", "copd", "aecopd", "肺炎", "pneumonia", "cap", "肺结节", "pulmonary nodule", "lung nodule",
                                   "哮喘", "asthma", "间质性肺", "间质性肺病", "ild", "肺纤维化", "fibrosis", "支气管扩张", "bronchiectasis",
                                   "呼吸衰竭", "respiratory", "无创通气", "niv", "肺功能", "fev1", "肺癌筛查"]

    /// b20: the bundled template / base for the description — pleural and perioperative first (as in b19), then the
    /// respiratory base, else the common base.
    public static func pickB20(_ r: TemplateDesignRequest) -> Choice {
        let b19 = pick(r)
        if b19.id != "common" { return b19 }
        let t = TextNorm.key(r.description + " " + r.outcomes)
        // Latin abbreviations must stand alone ("cap" inside "capacity" is not pneumonia).
        let words = Set(TextNorm.halfWidth(r.description + " " + r.outcomes).lowercased()
            .split(whereSeparator: { !($0.isASCII && ($0.isLetter || $0.isNumber)) }).map(String.init))
        let hit = respiratoryWords.contains { w in
            let k = TextNorm.key(w)
            return w.unicodeScalars.allSatisfy(\.isASCII) && k.count <= 5 ? words.contains(k) : t.contains(k)
        }
        if hit { return Choice(id: "respiratory", fields: respiratory(r)) }
        return b19
    }

    /// b20 iteration 5: concepts studies of this kind usually need, named in the user message so a small model picks
    /// useful additions instead of inventing variants (those already in the base are left out).
    public static func candidateHints(_ r: TemplateDesignRequest, base: [FieldDefinition]) -> [String] {
        let t = TextNorm.key(r.description + " " + r.outcomes)
        func has(_ ws: [String]) -> Bool { ws.contains { t.contains(TextNorm.key($0)) } }
        var hints: [(String, [String])] = []   // (hint, base keys that already cover it)
        let respiratory = pickB20(r).id == "respiratory"
        if respiratory {
            hints += [("respiratory rate", ["rr_admission", "respiratory_rate_admission"]), ("heart rate", ["hr_admission", "heart_rate_admission"])]
        }
        if has(["无创通气", "niv", "呼吸衰竭", "插管", "慢阻肺急性加重", "aecopd"]) {
            hints += [("Glasgow coma scale", ["gcs_admission"]), ("APACHE II", ["apache_ii_score", "apache_ii"]), ("BMI", ["bmi"]),
                      ("serum albumin", ["albumin_admission", "serum_albumin_admission"]), ("pneumonia on admission", ["pneumonia_admission"]),
                      ("heart failure", ["heart_failure"]), ("NIV start time", ["niv_start_time"]), ("IPAP/EPAP", ["ipap", "epap"]),
                      ("pH and PaCO2 1–2 h after NIV start", ["ph_niv_2h", "paco2_niv_2h"]), ("NIV duration", ["niv_duration"]),
                      ("NIV failure", ["niv_failure"]), ("time to intubation", ["time_to_intubation"]), ("in-hospital death", ["in_hospital_death"])]
        } else if has(["慢阻肺", "慢性阻塞", "copd"]) {
            hints += [("CAT score", ["cat_score"]), ("mMRC dyspnoea grade", ["mmrc"]), ("BMI", ["bmi"]), ("inhaled therapy (LAMA/LABA/ICS)", ["inhaled_therapy"]),
                      ("systemic corticosteroids", ["systemic_steroid"]), ("readmission within 30 days", ["readmission_30d"]), ("in-hospital death", ["in_hospital_death"])]
        }
        if has(["肺炎", "pneumonia"]) {
            hints += [("PSI class", ["psi_class"]), ("respiratory rate", ["rr_admission"]), ("systolic blood pressure", ["sbp_admission"]),
                      ("blood urea nitrogen", ["bun_admission"]), ("time to clinical stability", ["time_to_stability"]), ("30-day mortality", ["death_30d"])]
        }
        if has(["肺结节", "nodule", "肺部结节"]) {
            hints += [("nodule location (lobe)", ["nodule_lobe"]), ("spiculation", ["spiculation"]), ("nodule growth / volume doubling time", ["vdt"]),
                      ("family history of lung cancer", ["family_history_lung_cancer"]), ("follow-up CT date", ["followup_ct_date"])]
        }
        if has(["哮喘", "asthma"]) {
            hints += [("FeNO", ["feno"]), ("blood eosinophils", ["eosinophils"]), ("exacerbations in the past year", ["exacerbations_prev_year"]),
                      ("GINA step", ["gina_step"]), ("oral corticosteroid courses", ["ocs_courses"])]
        }
        if !respiratory && hints.isEmpty {
            hints += [("the primary outcome and its date", []), ("severity score", []), ("key vital signs", []), ("key labs", []),
                      ("main treatment", []), ("main confounders", [])]
        }
        let have = Set(base.map(\.key))
        var seen = Set<String>()
        return hints.filter { h in !h.1.contains(where: have.contains) && seen.insert(h.0).inserted }.map(\.0)
    }

    /// Common base + what most respiratory studies collect, + the disease's own block (by keyword).
    public static func respiratory(_ r: TemplateDesignRequest) -> [FieldDefinition] {
        let t = TextNorm.key(r.description + " " + r.outcomes)
        func has(_ ws: [String]) -> Bool { ws.contains { t.contains(TextNorm.key($0)) } }
        let yn = CodingTable(name: "yes_no", codes: [Code(code: "1", label: "是", labelEn: "Yes"), Code(code: "0", label: "否", labelEn: "No")])
        let smoke = CodingTable(name: "smoking", codes: [Code(code: "0", label: "从不吸烟", labelEn: "Never"), Code(code: "1", label: "既往吸烟", labelEn: "Former"),
                                                        Code(code: "2", label: "目前吸烟", labelEn: "Current")])
        var fields = common
        var n = (fields.map(\.fieldNumber).max() ?? (TemplateDraftParser.firstFieldNumber - 1))
        func f(_ key: String, _ label: String, _ en: String, _ group: String, _ type: FieldType, unit: String = "",
               coding: CodingTable? = nil, def: String = "", min: Double? = nil, max: Double? = nil) {
            n += 1
            fields.append(FieldDefinition(projectId: "", key: key, fieldNumber: n, group: group, label: label, labelEn: en, type: type, unit: unit,
                                          codingTable: coding, requirement: .optional, definition: def, collection: .manual,
                                          minValue: min, maxValue: max, sortOrder: fields.count + 1))
        }
        f("smoking_status", "吸烟状态", "Smoking status", "基本信息", .categorical, coding: smoke)
        f("pack_years", "吸烟量", "Pack-years", "基本信息", .number, unit: "包年", min: 0, max: 200)
        f("spo2_admission", "入院 SpO2", "SpO2 on admission", "检查", .integer, unit: "%", min: 50, max: 100)
        f("paco2_admission", "入院 PaCO2", "PaCO2 on admission", "检查", .number, unit: "mmHg", min: 10, max: 150)
        f("ph_admission", "入院动脉血 pH", "Arterial pH on admission", "检查", .number, min: 6.8, max: 7.8)
        f("wbc_admission", "入院白细胞", "WBC on admission", "检查", .number, unit: "10^9/L", min: 0, max: 100)
        f("crp_admission", "入院 C 反应蛋白", "CRP on admission", "检查", .number, unit: "mg/L", min: 0, max: 500)
        f("icu_admission", "入住 ICU", "ICU admission", "结局", .categorical, coding: yn)
        f("los_days", "住院天数", "Length of stay", "结局", .integer, unit: "d", min: 0, max: 365)
        if has(["慢阻肺", "慢性阻塞", "copd", "aecopd", "无创通气", "niv", "呼吸衰竭"]) {
            f("fev1_pct_pred", "FEV1 占预计值%", "FEV1 % predicted", "肺功能", .number, unit: "%", min: 5, max: 150)
            f("fev1_fvc", "FEV1/FVC", "FEV1/FVC", "肺功能", .number, unit: "%", min: 10, max: 100)
            f("gold_grade", "GOLD 分级", "GOLD grade", "诊断", .categorical,
              coding: CodingTable(name: "gold", codes: (1...4).map { Code(code: "\($0)", label: "GOLD \($0)") }))
            f("eosinophils", "血嗜酸性粒细胞", "Blood eosinophils", "检查", .number, unit: "10^9/L", min: 0, max: 5)
            f("exacerbations_prev_year", "既往 1 年急性加重次数", "Exacerbations in the previous year", "基本信息", .integer, min: 0, max: 20)
            f("niv_use", "无创通气", "Non-invasive ventilation", "治疗", .categorical, coding: yn)
            f("intubation", "气管插管", "Intubation", "结局", .categorical, coding: yn)
        }
        if has(["肺炎", "pneumonia", "社区获得性"]) {
            f("curb65", "CURB-65 评分", "CURB-65 score", "诊断", .integer, min: 0, max: 5)
            f("pct_admission", "入院降钙素原", "Procalcitonin on admission", "检查", .number, unit: "ng/mL", min: 0, max: 200)
            f("pathogen", "病原学结果", "Pathogen", "检查", .text)
            f("antibiotic_initial", "初始抗菌药物", "Initial antibiotic", "治疗", .text)
        }
        if has(["肺结节", "nodule", "肺癌筛查", "肺部结节"]) {
            f("nodule_size_mm", "结节最大径", "Nodule diameter", "影像", .number, unit: "mm", min: 0, max: 100)
            f("nodule_type", "结节类型", "Nodule type", "影像", .categorical,
              coding: CodingTable(name: "nodule_type", codes: [Code(code: "1", label: "实性"), Code(code: "2", label: "部分实性"), Code(code: "3", label: "磨玻璃")]))
            f("lung_rads", "Lung-RADS 分类", "Lung-RADS category", "影像", .text)
            f("pathology_malignant", "病理恶性", "Malignant on pathology", "结局", .categorical, coding: yn)
        }
        if has(["哮喘", "asthma"]) {
            f("act_score", "哮喘控制测试 ACT", "Asthma Control Test", "检查", .integer, min: 5, max: 25)
            f("ics_use", "吸入糖皮质激素", "Inhaled corticosteroid", "治疗", .categorical, coding: yn)
            f("total_ige", "总 IgE", "Total IgE", "检查", .number, unit: "IU/mL", min: 0, max: 20000)
        }
        if has(["间质性肺", "ild", "肺纤维化", "fibrosis"]) {
            f("fvc_pct_pred", "FVC 占预计值%", "FVC % predicted", "肺功能", .number, unit: "%", min: 10, max: 150)
            f("dlco_pct_pred", "DLCO 占预计值%", "DLCO % predicted", "肺功能", .number, unit: "%", min: 5, max: 150)
            f("hrct_pattern", "HRCT 表现", "HRCT pattern", "影像", .text)
            f("antifibrotic", "抗纤维化治疗", "Antifibrotic therapy", "治疗", .categorical, coding: yn)
        }
        return fields
    }
}

/// b20: how long a designer call takes, from the answer it is expected to write and this device's measured speeds.
public struct DesignSpeed: Codable, Sendable, Hashable {
    /// Measured writing (decode) speeds of designer calls on this device, tokens / s, newest last.
    public var decodeTPS: [Double] = []
    /// Measured reading (prefill) speeds, tokens / s.
    public var prefillTPS: [Double] = []
    public init() {}

    /// Before the first measurement (CPU-class device speeds measured 2026-12-18: decode ≈ 8 tok/s, prefill ≈ 40–75).
    public static let conservativeDecodeTPS = 8.0
    public static let conservativePrefillTPS = 60.0
    /// A compact change item ≈ this many tokens (b20 iteration 5: 619 tokens for 13 items); a typical answer lists ~13.
    public static let tokensPerItem = 47.0
    public static let typicalItems = 11.0

    public mutating func record(decodeTPS d: Double?, prefillTPS p: Double?, keep: Int = 10) {
        if let d, d.isFinite, d > 0 { decodeTPS.append(d); if decodeTPS.count > keep { decodeTPS.removeFirst(decodeTPS.count - keep) } }
        if let p, p.isFinite, p > 0 { prefillTPS.append(p); if prefillTPS.count > keep { prefillTPS.removeFirst(prefillTPS.count - keep) } }
    }

    public var isMeasured: Bool { !decodeTPS.isEmpty }

    static func median(_ xs: [Double]) -> Double? {
        guard !xs.isEmpty else { return nil }
        let s = xs.sorted()
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }

    /// Expected answer tokens of one call (capped at the answer budget).
    public static func expectedAnswerTokens(cap: Int = TemplateDesignPrompt.compactAnswerCap) -> Double {
        min(Double(cap), typicalItems * tokensPerItem + 20)
    }

    /// Seconds for a call: prompt read at the prefill speed + the expected answer written at the decode speed.
    public func estimate(promptCharacters: Int, answerTokens: Double = DesignSpeed.expectedAnswerTokens()) -> Double {
        let d = Self.median(decodeTPS) ?? Self.conservativeDecodeTPS
        let p = Self.median(prefillTPS) ?? Self.conservativePrefillTPS
        let prompt = ModelWatchdog.estimatedTokens(characters: promptCharacters)
        return max(5, prompt / max(1, p) + answerTokens / max(0.5, d))
    }

    /// Seconds still to go once `listed` items are out (the rest of the expected answer at the decode speed).
    public func remaining(listed: Int, answerTokens: Double = DesignSpeed.expectedAnswerTokens()) -> Double {
        let d = Self.median(decodeTPS) ?? Self.conservativeDecodeTPS
        return max(0, answerTokens - Double(listed) * Self.tokensPerItem) / max(0.5, d)
    }
}
