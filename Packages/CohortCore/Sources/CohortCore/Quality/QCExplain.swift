// OiOi Cohort Atlas · QC issue → human-readable message (localisation key + arguments).
// QCEngine keeps a machine-readable `detail` ("if=final_label;equals=malignant;expect=present"); the app shows
// a sentence built from `qc.msg.*` keys in the in-app language, with field labels and code labels filled in.
// Keys with arguments use positional %n$@ placeholders; keys without arguments are plain strings.

import Foundation

public struct QCMessage: Sendable, Hashable {
    public var key: String
    public var args: [String]
    public init(_ key: String, _ args: [String] = []) { self.key = key; self.args = args }
}

public enum QCExplain {
    /// Every key `message` can return (for the string-catalog check).
    public static let keys: [String] = [
        "qc.msg.aboveMax", "qc.msg.belowMin", "qc.msg.labAboveMax", "qc.msg.labBelowMin", "qc.msg.notNumber", "qc.msg.notDate",
        "qc.msg.notInCoding", "qc.msg.lowConfidence", "qc.msg.logicPresent", "qc.msg.logicPresentAny", "qc.msg.logicAbsent",
        "qc.msg.logicAbsentAny", "qc.msg.temporal", "qc.msg.sampledAfterReport", "qc.msg.duplicate", "qc.msg.duplicateItem", "qc.msg.unit",
        "qc.msg.outsideAdmission", "qc.msg.outsideStayGap", "qc.msg.stayConflict", "qc.msg.outBeforeIn", "qc.msg.otherPatient",
        "qc.msg.inBeforeAdmit", "qc.msg.outAfterDischarge", "qc.msg.overlap", "qc.msg.deathBeforeAdmission",
        "qc.msg.deathAfterDischarge", "qc.msg.diedWithoutTime", "qc.msg.patientDeathMissing", "qc.msg.admissionAfterDeath",
        "qc.msg.deathBeforeDischarge", "qc.msg.aliveAfterDeath", "qc.msg.other",
        "qc.fact.lab", "qc.fact.event", "qc.fact.document", "qc.fact.observation",
    ]

    /// Parse "a=1;b=2;flag" into a dictionary (bare parts keyed by themselves).
    public static func parts(_ detail: String) -> (map: [String: String], bare: [String]) {
        var map: [String: String] = [:], bare: [String] = []
        for p in detail.split(separator: ";", omittingEmptySubsequences: true) {
            if let eq = p.firstIndex(of: "=") { map[String(p[..<eq])] = String(p[p.index(after: eq)...]) } else { bare.append(String(p)) }
        }
        return (map, bare)
    }

    /// - Parameters:
    ///   - fieldLabel: display label of a field key ("F1008 Final label"); defaults to the key.
    ///   - codeLabel: display label of a code of a field (key, code) → "Malignant"; defaults to the code.
    ///   - factKind: localised name of a fact kind ("lab", "event", …) — pass the `qc.fact.*` lookup.
    public static func message(_ issue: QCIssue, fieldLabel: (String) -> String = { $0 },
                               codeLabel: (String, String) -> String = { $1 },
                               factKind: (String) -> String = { $0 },
                               fieldType: (String) -> FieldType? = { _ in nil }) -> QCMessage {
        let (m, bare) = parts(issue.detail)
        let d = issue.detail
        switch issue.kind {
        case .outOfRange:
            if let v = m["value"], let mx = m["max"] { return QCMessage("qc.msg.aboveMax", [v, mx]) }
            if let v = m["value"], let mn = m["min"] { return QCMessage("qc.msg.belowMin", [v, mn]) }
        case .implausibleLab:
            if let v = m["value"], let mx = m["max"] { return QCMessage("qc.msg.labAboveMax", [v, mx]) }
            if let v = m["value"], let mn = m["min"] { return QCMessage("qc.msg.labBelowMin", [v, mn]) }
        case .wrongType:
            if let v = m["value"] {
                let t = issue.fieldKey.flatMap(fieldType)
                return QCMessage(t == .date || t == .datetime ? "qc.msg.notDate" : "qc.msg.notNumber", [v])
            }
        case .notInCodingTable:
            if let v = m["value"] { return QCMessage("qc.msg.notInCoding", [v]) }
        case .unreviewedLowConfidence:
            if let c = m["confidence"].flatMap(Double.init) { return QCMessage("qc.msg.lowConfidence", ["\(Int((c * 100).rounded()))%"]) }
        case .logic:
            if let ifField = m["if"], let expect = m["expect"] {
                let then = fieldLabel(issue.fieldKey ?? "")
                let cond = fieldLabel(ifField)
                let eq = m["equals"].flatMap { $0 == "*" ? nil : $0 }
                switch (expect, eq) {
                case ("present", let v?): return QCMessage("qc.msg.logicPresent", [cond, codeLabel(ifField, v), then])
                case ("present", nil): return QCMessage("qc.msg.logicPresentAny", [cond, then])
                case (_, let v?): return QCMessage("qc.msg.logicAbsent", [cond, codeLabel(ifField, v), then])
                default: return QCMessage("qc.msg.logicAbsentAny", [cond, then])
                }
            }
        case .temporal:
            if d == "sampled_after_report" { return QCMessage("qc.msg.sampledAfterReport") }
            if let e = m["earlier"], let l = m["later"] {
                let (ek, ev) = split(e), (lk, lv) = split(l)
                return QCMessage("qc.msg.temporal", [fieldLabel(ek), ev, fieldLabel(lk), lv])
            }
        case .duplicateConflict:
            if let v = m["values"], let item = m["item"], !item.isEmpty {
                let values = v.replacingOccurrences(of: "/", with: " / ")
                return QCMessage("qc.msg.duplicateItem", [item, values, m["unit"] ?? "", (m["src"] ?? "—").replacingOccurrences(of: "/", with: " / ")])
            }
            if let v = m["values"] { return QCMessage("qc.msg.duplicate", [v.replacingOccurrences(of: "/", with: " / ")]) }
        case .unitNotConvertible:
            if let u = m["unit"], let c = m["canonical"] { return QCMessage("qc.msg.unit", [u.isEmpty ? "—" : u, c]) }
        case .outsideStay:
            if let kind = bare.first, let at = m["at"] {
                if m["admission"] == "none" { return QCMessage("qc.msg.outsideAdmission", [factKind(kind), at]) }
                if let a = m["admission"] { return QCMessage("qc.msg.outsideStayGap", [factKind(kind), at, a.replacingOccurrences(of: "#", with: "")]) }
            }
        case .stayConflict:
            if let kind = bare.first, let at = m["at"] { return QCMessage("qc.msg.stayConflict", [factKind(kind), at]) }
        case .stayTiming:
            let dept = bare.first ?? ""
            if bare.contains("out_before_in") { return QCMessage("qc.msg.outBeforeIn", [dept]) }
            if bare.contains("other_patient") { return QCMessage("qc.msg.otherPatient", [dept]) }
            if bare.contains("overlap") {
                let pair = dept.components(separatedBy: "→")
                return QCMessage("qc.msg.overlap", [pair.first ?? dept, pair.count > 1 ? pair[1] : ""])
            }
            if let i = m["in"], let a = m["admit"] { return QCMessage("qc.msg.inBeforeAdmit", [dept, i, a]) }
            if let o = m["out"], let x = m["discharge"] { return QCMessage("qc.msg.outAfterDischarge", [dept, o, x]) }
        case .outcomeConsistency:
            let tag = bare.first ?? ""
            switch tag {
            case "death_before_admission": return QCMessage("qc.msg.deathBeforeAdmission", [m["death"] ?? ""])
            case "death_after_discharge": return QCMessage("qc.msg.deathAfterDischarge", [m["death"] ?? ""])
            case "died_without_time": return QCMessage("qc.msg.diedWithoutTime")
            case "patient_death_missing": return QCMessage("qc.msg.patientDeathMissing")
            case "admission_after_death": return QCMessage("qc.msg.admissionAfterDeath")
            case "death_before_discharge": return QCMessage("qc.msg.deathBeforeDischarge", [m["death"] ?? ""])
            case "alive_after_death": return QCMessage("qc.msg.aliveAfterDeath", [m["alive"] ?? ""])
            default: break
            }
        }
        return QCMessage("qc.msg.other", [d.replacingOccurrences(of: ";", with: " · ")])
    }

    /// "field_key:2024-03-02" → (key, value) — the value may itself contain ":" (times).
    static func split(_ s: String) -> (String, String) {
        guard let i = s.firstIndex(of: ":") else { return (s, "") }
        return (String(s[..<i]), String(s[s.index(after: i)...]))
    }
}
