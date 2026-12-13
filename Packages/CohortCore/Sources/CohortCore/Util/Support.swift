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
        let s = padded(raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "：", with: ":"))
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
    /// "2025-1-20 8:43" / "2025/3/2 08:30:15" / "2025.03.12" → zero-padded "yyyy-MM-dd[ HH:mm[:ss]]" (b8: single-digit
    /// month, day or hour, and slash / dot dates with seconds). Anything else is returned unchanged.
    static func padded(_ s: String) -> String {
        guard let re = try? NSRegularExpression(pattern: #"^(\d{4})[-/.](\d{1,2})[-/.](\d{1,2})(?:[ T]+(\d{1,2}):(\d{2})(?::(\d{2}))?)?$"#),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return s }
        func g(_ i: Int) -> Int? { Range(m.range(at: i), in: s).flatMap { Int(s[$0]) } }
        guard let y = g(1), let mo = g(2), let d = g(3), (1...12).contains(mo), (1...31).contains(d) else { return s }
        var out = String(format: "%04d-%02d-%02d", y, mo, d)
        if let h = g(4), let mi = g(5), h < 24, mi < 60 {
            out += String(format: " %02d:%02d", h, mi)
            if let sec = g(6), sec < 60 { out += String(format: ":%02d", sec) }
        }
        return out
    }

    public static func parseWithPrecision(_ raw: String) -> (date: Date, precision: TimePrecision)? {
        let s = padded(raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "：", with: ":"))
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

    /// Key for synonym matching: half-width, lower-case, no spaces / punctuation, μ/µ unified, Japanese / Traditional
    /// glyph variants folded to Simplified (単核細胞 → 单核细胞).
    public static func key(_ s: String) -> String {
        let h = simplifiedGlyphs(halfWidth(s)).lowercased()
            .replacingOccurrences(of: "µ", with: "μ")
        let drop = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "-_·•()（）[]【】:：,，./、"))
        return String(String.UnicodeScalarView(h.unicodeScalars.filter { !drop.contains($0) }))
    }

    /// Japanese shinjitai / Traditional glyphs that OCR and some report systems mix into Simplified lab names, one
    /// character each, folded to Simplified. Deliberately small: only characters seen in lab item names.
    static let glyphFold: [Character: Character] = [
        "単": "单", "單": "单", "細": "细", "総": "总", "總": "总", "値": "值", "検": "检", "檢": "检", "査": "查",
        "塩": "盐", "鹽": "盐", "鈉": "钠", "鉀": "钾", "鈣": "钙", "鎂": "镁", "鐵": "铁", "紅": "红", "計": "计",
        "數": "数", "轉": "转", "膽": "胆", "腎": "肾", "脫": "脱", "氫": "氢", "鹼": "碱", "結": "结",
        "時": "时", "間": "间", "圧": "压", "壓": "压", "濃": "浓", "飽": "饱", "動": "动", "脈": "脉", "標": "标",
        "準": "准", "異": "异", "類": "类", "質": "质", "體": "体", "傷": "伤", "應": "应",
        "顆": "颗", "鹸": "碱", "釈": "释", "釋": "释",
        "測": "测", "驗": "验", "験": "验", "濾": "滤", "過": "过", "氣": "气", "気": "气",
    ]

    /// Fold `glyphFold` (for matching, and for showing an unmapped raw name in zh-Hans).
    public static func simplifiedGlyphs(_ s: String) -> String {
        String(s.map { glyphFold[$0] ?? $0 })
    }

    /// OCR fix-ups on a matching key (`key(_:)` output), applied before dictionary lookup:
    /// digit 0 read for the letter O in gas names (sa02 → sao2, pc02 → pco2), and "%" read as "96" right after a
    /// Latin abbreviation (lymph96 → lymph%), plus "eymph" → "lymph" (L read as E). Only ASCII runs are touched.
    public static func ocrFixed(_ k: String) -> String {
        var s = k
        for (bad, good) in [("sa02", "sao2"), ("sp02", "spo2"), ("pa02", "pao2"), ("pv02", "pvo2"), ("sv02", "svo2"),
                            ("fi02", "fio2"), ("pc02", "pco2"), ("tc02", "tco2"), ("eymph", "lymph")] {
            s = s.replacingOccurrences(of: bad, with: good)
        }
        // "...<letters>96" at the end of the key → "...<letters>%"; two or more Latin letters before it.
        if s.hasSuffix("96") {
            let head = s.dropLast(2)
            let letters = head.reversed().prefix { $0.isASCII && $0.isLetter }
            if letters.count >= 2 { s = String(head) + "%" }
        }
        return s
    }
}
