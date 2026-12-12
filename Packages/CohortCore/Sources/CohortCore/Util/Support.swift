// OiOi Cohort Atlas · small shared helpers (ids, seeded RNG, dates, number formatting).

import Foundation

public enum NewID {
    /// New random id (UUID string, lower-case). Stable across export and future sync.
    public static func make() -> String { UUID().uuidString.lowercased() }
}

/// Deterministic RNG (SplitMix64) — demo data and date shifts must be reproducible from a seed.
public struct SeededRNG: RandomNumberGenerator, Sendable {
    private var state: UInt64
    public init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

public enum DayMath {
    public static let utc: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    /// Whole days from `a` to `b` (b − a), by UTC calendar day.
    public static func days(from a: Date, to b: Date) -> Int {
        let s = utc.startOfDay(for: a), e = utc.startOfDay(for: b)
        return utc.dateComponents([.day], from: s, to: e).day ?? 0
    }

    public static func minutes(from a: Date, to b: Date) -> Int { Int((b.timeIntervalSince(a) / 60).rounded()) }

    public static func add(days: Int, to d: Date) -> Date { d.addingTimeInterval(Double(days) * 86_400) }

    private static let isoFormats: [String] = [
        "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd",
        "yyyy/MM/dd HH:mm:ss", "yyyy/MM/dd HH:mm", "yyyy/MM/dd", "yyyy.MM.dd HH:mm", "yyyy.MM.dd",
        "yyyy年MM月dd日 HH:mm", "yyyy年M月d日 HH:mm", "yyyy年MM月dd日", "yyyy年M月d日",
    ]

    /// Parse the date formats found on Chinese / English lab reports and spreadsheets. Times are read as UTC
    /// wall-clock (the app only ever compares dates within one patient, so a fixed zone is what we want).
    public static func parse(_ raw: String) -> Date? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "：", with: ":")
        guard !s.isEmpty else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        for fmt in isoFormats {
            f.dateFormat = fmt
            if let d = f.date(from: s) { return d }
        }
        // Excel serial day number (1900 system).
        if let n = Double(s), n > 20_000, n < 80_000 {
            return Date(timeIntervalSince1970: (n - 25_569) * 86_400)
        }
        return nil
    }

    /// Parse and say how precise the text was: a time of day → minute, a date only → day (stored at 00:00, MIMIC
    /// `chartdate` convention), "2024-03" → month.
    public static func parseWithPrecision(_ raw: String) -> (date: Date, precision: TimePrecision)? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "：", with: ":")
        guard !s.isEmpty else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        for fmt in isoFormats {
            f.dateFormat = fmt
            if let d = f.date(from: s) { return (d, fmt.contains("HH") ? .minute : .day) }
        }
        for fmt in ["yyyy-MM", "yyyy/MM", "yyyy年M月", "yyyy年MM月"] {
            f.dateFormat = fmt
            if let d = f.date(from: s) { return (d, .month) }
        }
        if let n = Double(s), n > 20_000, n < 80_000 {
            return (Date(timeIntervalSince1970: (n - 25_569) * 86_400), n == n.rounded() ? .day : .minute)
        }
        return nil
    }

    /// Text for a time at its precision ("2024-03-02" for a day-precision time, "2024-03" for a month).
    public static func iso(_ d: Date, precision: TimePrecision?) -> String {
        switch precision ?? .minute {
        case .day: return iso(d, time: false)
        case .month: return String(iso(d, time: false).prefix(7))
        default: return iso(d)
        }
    }

    public static func iso(_ d: Date, time: Bool = true) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = time ? "yyyy-MM-dd HH:mm" : "yyyy-MM-dd"
        return f.string(from: d)
    }
}

public enum Num {
    /// Shortest faithful text for a numeric value (no trailing ".0", no exponent for normal lab ranges).
    public static func text(_ v: Double) -> String {
        if v.isNaN { return "" }
        if v == v.rounded(), abs(v) < 1e15 { return String(Int64(v)) }
        var s = String(format: "%.6f", v)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s
    }

    /// Parse numbers as written on reports: full-width digits, "," decimal commas, leading "+".
    public static func parse(_ raw: String) -> Double? {
        var s = raw.trimmingCharacters(in: .whitespaces)
        s = TextNorm.halfWidth(s)
        s = s.replacingOccurrences(of: ",", with: ".")
        if s.hasPrefix("+") { s.removeFirst() }
        guard !s.isEmpty else { return nil }
        return Double(s)
    }
}

public enum TextNorm {
    /// Full-width ASCII → half-width (ＣＥＡ → CEA, １２．３ → 12.3) and ideographic space → space.
    public static func halfWidth(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        for u in s.unicodeScalars {
            if u.value >= 0xFF01 && u.value <= 0xFF5E, let h = Unicode.Scalar(u.value - 0xFEE0) {
                out.append(h)
            } else if u.value == 0x3000 {
                out.append(" ")
            } else {
                out.append(u)
            }
        }
        return String(out)
    }

    /// Key for synonym matching: half-width, lower-case, no spaces / punctuation, μ/µ unified.
    public static func key(_ s: String) -> String {
        let h = halfWidth(s).lowercased()
            .replacingOccurrences(of: "µ", with: "μ")
        let drop = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "-_·•()（）[]【】:：,，./、"))
        return String(String.UnicodeScalarView(h.unicodeScalars.filter { !drop.contains($0) }))
    }
}
