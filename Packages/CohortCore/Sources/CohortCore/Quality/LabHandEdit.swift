// OiOi Cohort Atlas · b24 修改化验行: the 核对卡 lets a person type the result of a lab row (MN% 78 % → 80 %) instead of
// only 采用 / 不采用. The typed text is read the same way a printed result is (ResultValueParser: "<0.5", ">2500",
// "1:320", "++", "阴性", "12.3↑"), the unit beside it is normalised (Units). A row that held a number takes only a
// number-like result (else value.invalid); a qualitative / text row takes any non-empty text. The edit itself is
// written by Repository.review(labId:decision: .edit) — status 已修改, verifiedBy / verifiedAt, an audit row with the
// old and new value.

import Foundation

public enum LabHandEdit {
    public enum Outcome: Equatable, Sendable {
        /// Nothing typed (or only the unit).
        case empty
        /// Not a result this row can hold (letters for a number row).
        case invalid
        /// The same result and unit as the row already has: confirm it as it is.
        case unchanged
        /// The row as edited (status and audit are set by the repository).
        case edited(LabResult)
    }

    /// The text the input starts with: the row's result without the unit.
    public static func prefill(_ lab: LabResult) -> String {
        let shown = lab.displayValue.isEmpty ? lab.valueRaw : lab.displayValue
        return ReviewUnitText.strip(shown, unit: lab.unit)
    }

    public static func apply(_ typed: String, unit typedUnit: String, to lab: LabResult) -> Outcome {
        let unit = Units.normalize(typedUnit)
        var text = TextNorm.halfWidth(typed).trimmingCharacters(in: .whitespacesAndNewlines)
        // "80 %" typed with its unit → the unit once.
        if !unit.isEmpty { text = ReviewUnitText.strip(text, unit: unit) }
        if !lab.unit.isEmpty { text = ReviewUnitText.strip(text, unit: lab.unit) }
        // A decimal comma ("4,1") reads as a point when it is the only separator.
        if text.range(of: #"^[<>≤≥=]*\s*[-+]?\d+,\d+$"#, options: .regularExpression) != nil {
            text = text.replacingOccurrences(of: ",", with: ".")
        }
        guard !text.isEmpty else { return .empty }
        let p = ResultValueParser.parse(text)
        let numberRow: Set<ValueKind> = [.numeric, .censored, .titer, .semiQuantitative]
        if numberRow.contains(lab.valueKind) && lab.value != nil && (p.kind == .text || p.kind == .qualitative) && p.value == nil {
            return .invalid
        }
        var r = lab
        r.valueKind = p.kind
        r.comparator = p.comparator
        r.value = p.value
        r.valueText = p.value == nil ? (p.kind == .text ? text : p.valueText) : (p.kind == .numeric || p.kind == .censored ? "" : p.valueText)
        r.valueRaw = text
        r.unit = unit
        if let f = p.flag {
            r.flag = f
        } else if r.value != lab.value || r.comparator != lab.comparator || r.valueText != lab.valueText {
            r.flag = flag(r)
        }
        if r.displayValue == lab.displayValue && r.unit == Units.normalize(lab.unit) && r.valueKind == lab.valueKind { return .unchanged }
        return .edited(r)
    }

    /// H / L from the reference range for a plain number; nothing otherwise (the old flag no longer applies).
    static func flag(_ r: LabResult) -> AbnormalFlag? {
        guard r.valueKind == .numeric, r.comparator == .eq, let v = r.value else { return nil }
        if let hi = r.refHigh, v > hi { return .high }
        if let lo = r.refLow, v < lo { return .low }
        if r.refLow != nil || r.refHigh != nil { return .normal }
        return nil
    }
}
