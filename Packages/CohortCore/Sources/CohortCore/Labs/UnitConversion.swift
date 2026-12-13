// OiOi Cohort Atlas · unit normalisation and conversion.
// Generic conversions (mass/volume prefixes, g/L ↔ g/dL, U/L = IU/L, ng/mL = μg/L …) plus analyte-specific
// molar ↔ mass factors (glucose, creatinine). Conversions never guess: if a pair is unknown, nil is returned
// and QC flags the value for review.

import Foundation

public enum Units {
    /// Canonical spelling of a unit as printed (μ/µ/u, full width, case, superscripts, "℃").
    public static func normalize(_ raw: String) -> String {
        var s = TextNorm.halfWidth(raw).trimmingCharacters(in: .whitespaces)
        let swaps: [(String, String)] = [
            ("µ", "μ"), ("℃", "°C"), ("º", "°"), ("×", "*"), ("⁹", "9"), ("⁶", "6"), ("¹²", "12"),
            ("ml", "mL"), ("ML", "mL"), ("dl", "dL"), ("DL", "dL"), ("Iu", "IU"), ("iu", "IU"), ("u/", "U/"),
            ("mm/hr", "mm/h"), ("mm/H", "mm/h"),
        ]
        for (a, b) in swaps { s = s.replacingOccurrences(of: a, with: b) }
        // "umol/L" → "μmol/L"; "ug/L" → "μg/L"
        for base in ["mol", "g", "IU", "U"] {
            s = s.replacingOccurrences(of: "u" + base, with: "μ" + base)
        }
        s = s.replacingOccurrences(of: "IU/L", with: "U/L").replacingOccurrences(of: "IU/mL", with: "U/mL")
        // "10*9/L", "10^9/L", "x10^9/L", "*10^9/L", "G/L" (count units)
        // Only a leading multiplier is dropped; "SFCs/2.5*10^5" keeps its inner "×".
        for p in ["x10", "*10", "X10"] where s.hasPrefix(p) { s = String(s.dropFirst(1)) }
        s = s.replacingOccurrences(of: "/x10", with: "/10")
        if s.hasPrefix("10*") { s = "10^" + s.dropFirst(3) }
        if s == "G/L" { s = "10^9/L" }
        if s.hasSuffix("/l") { s = String(s.dropLast()) + "L" }
        if s == "c" || s == "C" || s == "度" { s = "°C" }
        if s == "/μL" || s == "个/μL" { s = "/μL" }
        if s == "%" || s == "％" { s = "%" }
        // Vital-sign and drainage units.
        if ["次/分", "次/min", "bpm", "/分", "次/分钟", "beats/min", "breaths/min"].contains(s) { s = "/min" }
        if ["kg/m²", "kg/m^2"].contains(s) { s = "kg/m2" }
        if ["mL/24h", "mL/24 h", "mL/天", "mL/日", "mL/day"].contains(s) { s = "mL/d" }
        if s == "公斤" { s = "kg" }
        if s == "厘米" { s = "cm" }
        return s
    }

    /// Mass-concentration factors to g/L.
    private static let massPerL: [String: Double] = [
        "g/L": 1, "g/dL": 10, "mg/dL": 0.01, "mg/L": 0.001, "μg/L": 1e-6, "ng/mL": 1e-6, "μg/mL": 1e-3,
        "ng/L": 1e-9, "pg/mL": 1e-9, "mg/mL": 1, "μg/dL": 1e-5,
    ]
    /// Molar-concentration factors to mol/L.
    private static let molPerL: [String: Double] = ["mol/L": 1, "mmol/L": 1e-3, "μmol/L": 1e-6, "nmol/L": 1e-9]
    /// Activity per volume, to U/L.
    private static let activity: [String: Double] = ["U/L": 1, "U/mL": 1000, "kU/L": 1000, "mU/mL": 1]
    /// Counts, to per litre.
    private static let counts: [String: Double] = ["10^9/L": 1e9, "10^6/L": 1e6, "10^12/L": 1e12, "/μL": 1e6, "/mm3": 1e6, "/L": 1]

    /// Molar mass (g/mol) for analytes reported in either system.
    private static let molarMass: [Int: Double] = [
        900016: 180.16, 900017: 180.16,    // glucose
        900019: 113.12,                    // creatinine
    ]

    /// Convert `value` from `from` to `to` for lab item `itemId` (needed for molar ↔ mass). nil = not convertible.
    public static func convert(_ value: Double, from: String, to: String, itemId: Int? = nil) -> Double? {
        let f = normalize(from), t = normalize(to)
        if f == t { return value }
        if f.isEmpty || t.isEmpty { return nil }
        if let a = massPerL[f], let b = massPerL[t] { return value * a / b }
        if let a = molPerL[f], let b = molPerL[t] { return value * a / b }
        if let a = activity[f], let b = activity[t] { return value * a / b }
        if let a = counts[f], let b = counts[t] { return value * a / b }
        if let id = itemId, let mm = molarMass[id] {
            if let a = massPerL[f], let b = molPerL[t] { return value * a / mm / b }
            if let a = molPerL[f], let b = massPerL[t] { return value * a * mm / b }
        }
        if (f == "mL" && t == "mL/d") || (f == "mL/d" && t == "mL") { return value }   // daily volume items
        if f == "°F", t == "°C" { return (value - 32) * 5 / 9 }
        if f == "°C", t == "°F" { return value * 9 / 5 + 32 }
        if f == "%", t == "fraction" { return value / 100 }
        if f == "fraction", t == "%" { return value * 100 }
        return nil
    }

    /// Value of a result in the item's canonical unit (rounded to 4 significant decimals to hide float noise).
    public static func canonical(_ value: Double, unit: String, item: LabItem) -> Double? {
        // Units printed without a unit on fixed-format reports: assume canonical.
        let u = unit.trimmingCharacters(in: .whitespaces).isEmpty ? item.unit : unit
        guard let v = convert(value, from: u, to: item.unit, itemId: item.id) else { return nil }
        return (v * 10_000).rounded() / 10_000
    }
}
