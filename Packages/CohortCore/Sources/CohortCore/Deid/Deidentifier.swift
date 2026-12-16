// OiOi Cohort Atlas · de-identification before anything is stored.
// • Identifier columns (name, ID-card, phone, MRN, address …) are detected by header and by content and are
//   dropped on import — they never reach the database.
// • Free text (OCR, PDF text layer) is scrubbed: labelled identifiers ("姓名：…", "住院号：…") and any
//   ID-card / mobile number pattern are replaced before the text is saved.
// • Dates are shifted per patient (MIMIC-IV style): intervals within a patient stay exact, calendar dates
//   are not real. The shift is stored on the device only and never exported.
// Limits (stated in the app): an unlabelled personal name inside narrative text cannot be detected by rules;
// the review screen shows the scrubbed text so the reviewer can catch it.

import Foundation

public enum IdentifierKind: String, Codable, Sendable, CaseIterable {
    case name, nationalId, phone, medicalRecordNumber, address, other
}

public enum Deidentifier {
    static let headerHints: [(IdentifierKind, [String])] = [
        (.name, ["姓名", "病人姓名", "患者姓名", "名字", "name", "patientname"]),
        (.nationalId, ["身份证", "身份證", "证件号", "idcard", "idnumber", "nationalid"]),
        (.phone, ["电话", "電話", "手机", "手機", "联系方式", "phone", "mobile", "tel"]),
        (.medicalRecordNumber, ["住院号", "住院號", "病案号", "病历号", "病歷號", "门诊号", "門診號", "就诊卡", "mrn", "admissionno", "hospitalnumber", "条码", "床号"]),
        (.address, ["地址", "住址", "address"]),
    ]

    /// 18-digit resident ID with a valid ISO 7064 MOD 11-2 check digit, or the legacy 15-digit form.
    public static func isChineseNationalId(_ raw: String) -> Bool {
        let s = TextNorm.halfWidth(raw).trimmingCharacters(in: .whitespaces).uppercased()
        if s.count == 15 { return s.allSatisfy(\.isNumber) }
        guard s.count == 18 else { return false }
        let chars = Array(s)
        guard chars.prefix(17).allSatisfy(\.isNumber) else { return false }
        let weights = [7, 9, 10, 5, 8, 4, 2, 1, 6, 3, 7, 9, 10, 5, 8, 4, 2]
        let sum = zip(chars.prefix(17), weights).reduce(0) { $0 + Int(String($1.0))! * $1.1 }
        let check = Array("10X98765432")[sum % 11]
        return chars[17] == check
    }

    public static func isMobilePhone(_ raw: String) -> Bool {
        let s = TextNorm.halfWidth(raw).replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "-", with: "")
        let core = s.hasPrefix("+86") ? String(s.dropFirst(3)) : s
        return core.range(of: #"^1[3-9]\d{9}$"#, options: .regularExpression) != nil
    }

    /// Identifier columns of a table: by header name, or when ≥ 30 % of the non-empty cells look like an ID-card
    /// or mobile number.
    public static func identifierColumns(_ table: Table) -> [(column: Int, kind: IdentifierKind)] {
        var out: [(Int, IdentifierKind)] = []
        for (c, h) in table.header.enumerated() {
            let k = TextNorm.key(h)
            // Chinese hints match inside a header ("患者姓名"); ASCII hints only as the whole header ("name", not "item_name").
            if let hit = headerHints.first(where: { _, words in words.contains { w in
                let wk = TextNorm.key(w)
                return wk.unicodeScalars.allSatisfy(\.isASCII) ? (k == wk || k == "patient" + wk) : k.contains(wk)
            } }) {
                out.append((c, hit.0)); continue
            }
            let cells = table.rows.compactMap { c < $0.count ? $0[c] : nil }.filter { !$0.isEmpty }
            guard !cells.isEmpty else { continue }
            let ids = cells.filter(isChineseNationalId).count, phones = cells.filter(isMobilePhone).count
            if Double(ids) / Double(cells.count) >= 0.3 { out.append((c, .nationalId)) }
            else if Double(phones) / Double(cells.count) >= 0.3 { out.append((c, .phone)) }
        }
        return out.map { (column: $0.0, kind: $0.1) }
    }

    public static let redaction = "[已去标识]"

    enum ScrubLabelKind { case name, number, address }

    /// Labels whose value is removed (longer labels first, so "患者姓名" wins over "姓名").
    static let scrubLabels: [(String, ScrubLabelKind)] = {
        let names = ["病人姓名", "患者姓名", "姓名", "名字", "Name", "Patient"]
        let numbers = ["住院号", "住院號", "病案号", "病历号", "病歷號", "门诊号", "門診號", "床号", "床號", "公民身份号码", "身份证号码",
                       "身份证号", "身份證號", "身份证", "证件号码", "證件號碼", "出生日期", "患者ID", "登记号", "联系电话", "电话", "電話",
                       "手机", "手機", "MRN", "ID No"]
        let addresses = ["地址", "住址"]
        return names.map { ($0, ScrubLabelKind.name) } + numbers.map { ($0, .number) } + addresses.map { ($0, .address) }
    }()

    /// Words that begin the next label on the same line: a name never runs into them, and a label followed by one
    /// of them (a table header such as "姓名 性别 年龄") is not a value.
    static let stopLabels: String = {
        let sp = #"[ \x{3000}]*"#
        let spaced = ["性别", "性別", "年龄", "年齡", "姓名"].map { $0.map(String.init).joined(separator: sp) }
        let plain = ["科室", "科别", "科別", "病床", "职务", "住址", "地址", "电话", "電話", "手机", "手機", "联系", "聯繫", "主诉", "主訴",
                     "诊断", "診斷", "床号", "床號", "住院", "病案", "门诊", "門診", "身份", "出生", "民族", "婚姻", "职业", "職業", "籍贯",
                     "入院", "出院", "病区", "病區", "标本", "標本", "日期", "编号", "編號", "样本", "樣本", "送检", "送檢", "检验", "檢驗",
                     "医生", "醫生", "签名", "簽名", "年", "岁", "歲"]
        return (spaced + plain).joined(separator: "|")
    }()

    /// A personal name: up to 10 Han characters with single spaces or a middle dot between them ("张 三",
    /// "阿卜杜·热合曼"), never running into the next label.
    static let hanName: String = #"\p{Han}(?:(?:[ \x{3000}]|[·•．])?(?!"# + stopLabels + #")\p{Han}){0,9}"#

    /// A label as a pattern: Chinese labels tolerate spaces between their characters ("姓 名"); others are literal.
    static func labelPattern(_ l: String) -> String {
        guard l.unicodeScalars.contains(where: { !$0.isASCII }) else { return NSRegularExpression.escapedPattern(for: l) }
        return l.map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: #"[ \x{3000}]*"#)
    }

    /// Scrub identifiers from free text. Returns the text and how many replacements were made.
    ///  b13 (P0-4): labels may be written with spaces between their characters ("姓 名：张三"), may stand without a
    ///  colon in table layouts ("姓名 张三", "住院号 | 123456"), and a name may contain spaces or a middle dot
    ///  ("张 三"). A label followed by another label ("姓名 性别 年龄", a table header) is left alone.
    public static func scrub(_ text: String) -> (text: String, replacements: Int) {
        var out = text
        var n = 0
        func replace(_ pattern: String, template: String) {
            guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return }
            let ns = out as NSString
            let matches = re.matches(in: out, range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else { return }
            n += matches.count
            out = re.stringByReplacingMatches(in: out, range: NSRange(location: 0, length: ns.length), withTemplate: template)
        }
        // 1) Labelled values.
        for (l, kind) in scrubLabels {
            let lp = labelPattern(l)
            let template = NSRegularExpression.escapedTemplate(for: l) + "：" + redaction
            // With a colon: a (possibly spaced) Han name for name labels, else the next token.
            let colonValue = kind == .name ? "(?:" + hanName + #"|[^\s:：]+)"# : #"[^\s:：]+"#
            replace(lp + #"\s*[:：]\s*"# + colonValue, template: template)
            // Without a colon (table layout): Chinese labels only, at the start of the text or after a separator,
            // and only when a value follows (not another label, not a word).
            guard l.unicodeScalars.contains(where: { !$0.isASCII }) else { continue }
            let bareValue: String
            switch kind {
            case .name: bareValue = "(?!" + stopLabels + ")" + hanName
            case .number: bareValue = #"(?=[0-9A-Za-z\-/.年月日]*\d)[0-9A-Za-z][0-9A-Za-z\-/.年月日]*"#
            case .address: bareValue = "(?!" + stopLabels + #")\p{Han}[^\s|｜]*"#
            }
            replace(#"(?:^|(?<=[\s|｜]))"# + lp + #"[ \t\x{3000}]*(?:[|｜][ \t\x{3000}]*|[ \t\x{3000}])"# + bareValue, template: template)
        }
        // 1b) b12: a name written with a space ("姓名：[已去标识] 沐辰" from "姓名：王 沐辰") — Han characters right after a
        //     redacted name, up to the next label.
        let stop = "性别|性別|年龄|年齡|科室|科别|科別|病床|职务|住址|地址|电话|電話|手机|手機|联系|聯繫|主诉|主訴|诊断|診斷|床号|床號|住院|病案|门诊|門診|身份|出生|民族|婚姻|职业|職業|籍贯|入院|出院|病区|病區|标本|標本"
        if let re = try? NSRegularExpression(pattern: #"((?:姓名|病人姓名|患者姓名)：\#(NSRegularExpression.escapedPattern(for: redaction)))[ \x{3000}](?!"# + stop + #")\p{Han}{1,4}(?![\p{Han}])"#) {
            let ns = out as NSString
            let ms = re.matches(in: out, range: NSRange(location: 0, length: ns.length))
            n += ms.count
            out = re.stringByReplacingMatches(in: out, range: NSRange(location: 0, length: ns.length), withTemplate: "$1")
        }
        // 2) Any ID-card or mobile number anywhere.
        for pattern in [#"(?<!\d)\d{17}[\dXx](?!\d)"#, #"(?<!\d)(\+?86[- ]?)?1[3-9]\d{9}(?!\d)"#] {
            guard let re = try? NSRegularExpression(pattern: pattern) else { continue }
            let ns = out as NSString
            let ms = re.matches(in: out, range: NSRange(location: 0, length: ns.length))
            for m in ms.reversed() {
                let s = ns.substring(with: m.range)
                if pattern.contains("17") && !isChineseNationalId(s) { continue }
                out = (out as NSString).replacingCharacters(in: m.range, with: redaction)
                n += 1
            }
        }
        return (out, n)
    }

    /// b16: scrub a line, then remove every further occurrence of this record's own identity values (name, ID,
    /// 住院号, 病案号 read from its labelled header, in memory): table cells where the label sits on another line
    /// ("沈建明" alone under 姓名) and narrative text ("患者沈建明，男，60岁…") are caught too.
    public static func scrub(_ text: String, known: [String]) -> (text: String, replacements: Int) {
        var (out, n) = scrub(text)
        for v in known where !v.isEmpty {
            // A name may be written with spaces between its characters ("沈 建 明").
            let pattern = v.unicodeScalars.contains(where: { !$0.isASCII })
                ? v.map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: #"[ \x{3000}]?"#)
                : #"(?<![0-9A-Za-z])"# + NSRegularExpression.escapedPattern(for: v) + #"(?![0-9A-Za-z])"#
            guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            let ns = out as NSString
            let c = re.numberOfMatches(in: out, range: NSRange(location: 0, length: ns.length))
            guard c > 0 else { continue }
            n += c
            out = re.stringByReplacingMatches(in: out, range: NSRange(location: 0, length: ns.length),
                                              withTemplate: NSRegularExpression.escapedTemplate(for: redaction))
        }
        return (out, n)
    }

    /// Per-patient shift in days, uniformly drawn from ±[minDays, maxDays] (never 0) — reproducible from seed.
    public static func dateShift(seed: UInt64, minDays: Int = 30, maxDays: Int = 365) -> Int {
        var rng = SeededRNG(seed: seed)
        let magnitude = Int.random(in: minDays...maxDays, using: &rng)
        return Bool.random(using: &rng) ? magnitude : -magnitude
    }

    /// Fresh random seed for a new patient's shift (not derived from any identifier).
    public static func randomSeed() -> UInt64 { UInt64.random(in: 1...UInt64.max) }

    public static func studyCode(prefix: String, index: Int, width: Int = 4) -> String {
        let p = prefix.isEmpty ? "P" : prefix
        let n = String(index)
        return p + "-" + String(repeating: "0", count: max(0, width - n.count)) + n
    }

    /// HIPAA-style age top-coding: ages ≥ 90 are reported as "≥90".
    public static func ageText(_ age: Int) -> String { age >= 90 ? "≥90" : String(age) }
}
