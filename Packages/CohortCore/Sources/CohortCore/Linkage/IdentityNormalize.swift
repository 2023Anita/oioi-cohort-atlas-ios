// OiOi Cohort Atlas · b12 identity linkage — normalisation of identity values before they are fingerprinted.
// The same person must give the same text on every device, so every rule here is fixed and table-based (no ICU,
// no locale): full-width → half-width, spaces and separators removed, traditional → simplified (HantHansTable),
// the ID-card check letter upper-case. Nothing here stores anything; callers fingerprint the result at once.

import Foundation

public enum IdentityNormalize {
    // MARK: national ID (GB 11643-1999, 18 characters)

    /// The 18-character resident ID in canonical form (digits + upper-case X) when its ISO 7064 MOD 11-2 check
    /// character is right; nil otherwise. A 15-digit legacy number has no check character and is not accepted:
    /// it can never trigger automatic linkage.
    public static func nationalId(_ raw: String) -> String? {
        let s = compact(raw).uppercased()
        guard s.count == 18, isValidNationalId(s) else { return nil }
        return s
    }

    /// GB 11643 check: 17 digits, weights 7 9 10 5 8 4 2 1 6 3 7 9 10 5 8 4 2, check = "10X98765432"[sum mod 11],
    /// plus a plausible birth date (positions 7–14). A single wrong digit always fails the check.
    public static func isValidNationalId(_ s: String) -> Bool {
        let chars = Array(s.uppercased())
        guard chars.count == 18, chars.prefix(17).allSatisfy({ $0.isASCII && $0.isNumber }) else { return false }
        let weights = [7, 9, 10, 5, 8, 4, 2, 1, 6, 3, 7, 9, 10, 5, 8, 4, 2]
        var sum = 0
        for (c, w) in zip(chars.prefix(17), weights) { sum += Int(String(c))! * w }
        guard chars[17] == Array("10X98765432")[sum % 11] else { return false }
        return birthDate(fromNationalId: String(chars)) != nil
    }

    /// Birth date (yyyyMMdd) inside an 18-character ID, when it is a real calendar date between 1880 and 2100.
    public static func birthDate(fromNationalId s: String) -> String? {
        let c = Array(s)
        guard c.count == 18 else { return nil }
        let ds = String(c[6..<14])
        return birthDate(ds)
    }

    /// Sex encoded in an 18-character ID (17th digit: odd = male, even = female).
    public static func sex(fromNationalId s: String) -> String? {
        let c = Array(s)
        guard c.count == 18, let d = Int(String(c[16])) else { return nil }
        return d % 2 == 1 ? "M" : "F"
    }

    /// True when the text looks like an attempt at an 18-character ID (17–19 digits/X after compaction) — used to
    /// tell "no ID on this record" from "an ID that did not pass the check" (OCR error).
    public static func looksLikeNationalId(_ raw: String) -> Bool {
        let s = compact(raw).uppercased()
        guard (17...19).contains(s.count) else { return false }
        return s.dropLast().allSatisfy { $0.isASCII && $0.isNumber } && (s.last!.isNumber || s.last == "X")
    }

    // MARK: hospital numbers

    /// Lifelong medical record number / patient ID, or an admission number: half-width, no spaces or separators,
    /// upper-case, leading zeros dropped ("00123456" = "123456"). Nil when nothing is left or it is too short.
    public static func hospitalNumber(_ raw: String) -> String? {
        var s = compact(raw).uppercased()
        while s.hasPrefix("0") && s.count > 1 { s.removeFirst() }
        guard s.count >= 3, s.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        return s
    }

    // MARK: name, sex, birth date

    /// Name: half-width, whitespace and the middle dots of transliterated names removed, traditional → simplified,
    /// Latin letters lower-case. Nil for empty text or text that is clearly not a name (digits, redaction marks).
    public static func name(_ raw: String) -> String? {
        let drop = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "·•・‧.．-_"))
        let h = TextNorm.halfWidth(raw)
        let kept = String(String.UnicodeScalarView(h.unicodeScalars.filter { !drop.contains($0) }))
        // Decimal digits only: Character.isNumber is also true for Han characters with a numeric value (一, 万, 陆, 伍 …),
        // which are ordinary characters of given names and surnames (b12 name check: 金一诺 / 陆瑾瑜 read as no name).
        guard !kept.isEmpty, kept.count <= 30, !kept.unicodeScalars.contains(where: { CharacterSet.decimalDigits.contains($0) }),
              !kept.contains("[") else { return nil }
        return simplified(kept).lowercased()
    }

    /// "M" / "F" from 男 / 女 / M / F / Male / Female (any case, traditional or simplified); nil otherwise.
    public static func sex(_ raw: String) -> String? {
        let s = compact(raw).lowercased()
        switch s {
        case "男", "m", "male", "男性": return "M"
        case "女", "f", "female", "女性": return "F"
        default: return nil
        }
    }

    /// Birth date as yyyyMMdd from "1985-03-02", "1985/3/2", "1985.03.02", "1985年3月2日", "19850302".
    public static func birthDate(_ raw: String) -> String? {
        let s = compact(raw).replacingOccurrences(of: "年", with: "-").replacingOccurrences(of: "月", with: "-")
            .replacingOccurrences(of: "日", with: "").replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ".", with: "-")
        var y = 0, m = 0, d = 0
        if s.count == 8, s.allSatisfy({ $0.isASCII && $0.isNumber }) {
            let c = Array(s)
            y = Int(String(c[0..<4]))!; m = Int(String(c[4..<6]))!; d = Int(String(c[6..<8]))!
        } else {
            let p = s.split(separator: "-").map(String.init)
            guard p.count == 3, let a = Int(p[0]), let b = Int(p[1]), let c = Int(p[2]) else { return nil }
            y = a; m = b; d = c
        }
        guard (1880...2100).contains(y), (1...12).contains(m), (1...31).contains(d) else { return nil }
        var comps = DateComponents(); comps.year = y; comps.month = m; comps.day = d
        guard let date = DayMath.utc.date(from: comps), DayMath.utc.component(.day, from: date) == d else { return nil }
        return String(format: "%04d%02d%02d", y, m, d)
    }

    // MARK: helpers

    /// Half-width, without whitespace and the separators people put inside numbers.
    static func compact(_ raw: String) -> String {
        let drop = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-_·•"))
        return String(String.UnicodeScalarView(TextNorm.halfWidth(raw).unicodeScalars.filter { !drop.contains($0) }))
    }

    static let hantToHans: [Character: Character] = {
        let t = Array(HantHansTable.traditional.filter { $0 != "\n" })
        let s = Array(HantHansTable.simplified.filter { $0 != "\n" })
        var out: [Character: Character] = [:]
        for (a, b) in zip(t, s) where out[a] == nil { out[a] = b }
        return out
    }()

    /// Traditional → simplified, character by character.
    public static func simplified(_ s: String) -> String { String(s.map { hantToHans[$0] ?? $0 }) }
}
