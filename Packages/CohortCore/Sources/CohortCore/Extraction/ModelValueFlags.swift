// OiOi Cohort Atlas · b21 (proposal-b21-missing-marker.md): what the review card tells the reviewer about a model value.
//
//  • ModelValueFlag: the model gave a value and also marked the field missing (R2: the value is kept, confidence ≤ 0.6);
//    the value's evidence sits under a specimen the field is not for (a serum ADA in a 胸水 ADA field, risk 2: ≤ 0.3).
//    Kept in the value's `updatedBy` after the model version ("medgemma-…#b21:vm,sp"): no schema or sync change, and a
//    person's edit or confirmation (a new `updatedBy`) clears it.
//  • SpecimenCheck: the specimen a field is for (its own, or 胸水 / 血清 … in its label or key), against the specimen of
//    the page section its evidence was found in (标本类型：血清) and the evidence words themselves.
// Pure Swift, tested on Linux (B21ParseTests).

import Foundation

public enum ModelValueFlag: String, Sendable, Hashable, CaseIterable, Codable {
    /// 模型同时标了缺失: a clean value with a contradicting ND / NR / NA / UV.
    case alsoMarkedMissing = "vm"
    /// 标本可能不符: the evidence is under another specimen (血清 for a 胸水 field, or the other way round).
    case specimenMismatch = "sp"

    static let marker = "#b21:"

    /// `version` with the flags appended (unchanged without flags).
    public static func tag(_ version: String, _ flags: [ModelValueFlag]) -> String {
        let base = Self.base(version)
        let all = Array(Set(flags)).sorted { $0.rawValue < $1.rawValue }
        return all.isEmpty ? base : base + marker + all.map(\.rawValue).joined(separator: ",")
    }

    /// Flags kept in an `updatedBy`.
    public static func of(_ updatedBy: String) -> [ModelValueFlag] {
        guard let r = updatedBy.range(of: marker) else { return [] }
        return updatedBy[r.upperBound...].split(separator: ",").compactMap { ModelValueFlag(rawValue: String($0)) }
    }

    /// `updatedBy` without the flags (the model version).
    public static func base(_ updatedBy: String) -> String {
        guard let r = updatedBy.range(of: marker) else { return updatedBy }
        return String(updatedBy[..<r.lowerBound])
    }
}

extension FieldValue {
    /// b21: what the extraction noted about a model value still as the model left it (empty once a person changed it).
    public var modelFlags: [ModelValueFlag] { origin == .extracted ? ModelValueFlag.of(updatedBy) : [] }
}

public enum SpecimenCheck {
    enum Group { case blood, pleural, ascites, csf, urine }

    static func group(_ s: SpecimenType?) -> Group? {
        switch s {
        case .serum?, .plasma?, .wholeBlood?: .blood
        case .pleuralFluid?: .pleural
        case .ascites?: .ascites
        case .csf?: .csf
        case .urine?: .urine
        default: nil
        }
    }

    /// The specimen a field is for: its own, else a clear word in its label or key (胸水 ADA, 血清 CEA, pf_ / serum_).
    static func fieldGroup(_ f: FieldDefinition) -> Group? {
        if let g = group(f.specimen) { return g }
        let k = f.key.lowercased()
        if k.hasPrefix("pf_") || k.hasPrefix("pleural_") { return .pleural }
        if k.hasPrefix("serum_") || k.hasPrefix("plasma_") { return .blood }
        return explicitWord(f.label + " " + f.labels.values.joined(separator: " "))
    }

    /// Only explicit specimen words ("血" alone, "血常规" … are not enough).
    static func explicitWord(_ text: String) -> Group? {
        let t = TextNorm.key(text)
        if t.contains("胸水") || t.contains("胸腔积液") || t.contains("胸液") || t.contains("pleural") { return .pleural }
        if t.contains("腹水") || t.contains("腹腔积液") || t.contains("ascit") { return .ascites }
        if t.contains("脑脊液") || t.contains("csf") { return .csf }
        if t.contains("血清") || t.contains("血浆") || t.contains("serum") || t.contains("plasma") || t.contains("全血") { return .blood }
        return nil
    }

    /// Whether the evidence of a value for `field` sits under another specimen: the evidence words themselves, else the
    /// nearest specimen line above it on its page ("标本类型：血清"; a 临床诊断 line naming 胸腔积液 does not count).
    /// A mismatch only when every place the evidence is found says another specimen.
    public static func mismatch(field: FieldDefinition, evidence: String, pages: [PageText]) -> Bool {
        guard let want = fieldGroup(field) else { return false }
        let ek = TextNorm.key(evidence)
        guard ek.count >= 2 else { return false }
        if let g = explicitWord(evidence) { return g != want }
        var seen: [Group?] = []
        for p in pages {
            let lines = p.text.components(separatedBy: .newlines)
            var acc = "", end: Int?
            for (i, l) in lines.enumerated() {
                acc += TextNorm.key(l)
                if acc.contains(ek) { end = i; break }
            }
            guard let end else { continue }
            var found: Group?
            for l in lines[...end].reversed() where isSpecimenLine(l) {
                if let g = explicitWord(l) ?? group(specimenOf(l)) { found = g; break }
            }
            seen.append(found)
        }
        let known = seen.compactMap { $0 }
        return !known.isEmpty && known.count == seen.count && known.allSatisfy { $0 != want }
    }

    static func isSpecimenLine(_ l: String) -> Bool {
        let t = TextNorm.key(l)
        return t.hasPrefix("标本") || t.hasPrefix("样本") || t.hasPrefix("檢體") || t.hasPrefix("标本类型") || t.hasPrefix("specimen")
            || t.hasPrefix("sampletype")
    }

    static func specimenOf(_ l: String) -> SpecimenType? {
        let t = TextNorm.halfWidth(l)
        guard let r = t.firstIndex(where: { $0 == ":" }) else { return nil }
        let s = SpecimenType.parse(String(t[t.index(after: r)...]))
        return s == .other || s == .unknown ? nil : s
    }
}
