// OiOi Cohort Atlas · b20 (audit A22): internal variable codes (F1008, age_years) are noise for a clinician on the
// working pages — 待处理, 修正卡, 患者, 质控, 今天, the template designer. They stay in the variable catalog, the field
// editor, exports and codebooks (where they are the point), and come back everywhere with 设置 → 显示变量编码.

import Foundation
import CohortCore

enum FieldCodes {
    static let key = "ca.showFieldCodes"
    /// Off by default.
    static var on: Bool { UserDefaults.standard.bool(forKey: key) }

    /// "F1008 " when codes are shown, "" otherwise (put in front of a label).
    static func prefix(_ f: FieldDefinition) -> String { on ? f.displayId + " " : "" }

    /// "F1008 血清 CEA" or "血清 CEA".
    @MainActor static func label(_ f: FieldDefinition) -> String { prefix(f) + f.displayLabel }
}

/// b20 (A28): a time on this device's clock ("2026-12-09 07:46"), not UTC.
enum LocalTime {
    static func text(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: d)
    }
}
