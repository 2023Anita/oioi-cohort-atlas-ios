// OiOi Cohort Atlas · b12 identity linkage — read the identity fields of one record from its raw (not yet
// de-identified) lines, in memory only. The caller fingerprints the result at once (IdentityFingerprinter) and
// drops it; nothing read here is ever written to disk, the database, a log or an export.
//
// Labelled values only ("身份证号：…", "姓名：…", "住院号：…"), plus any 18-character number that passes the
// GB 11643 check anywhere in the text. A labelled ID that fails the check is reported as unreadable (typically an
// OCR error) so it can never trigger automatic linkage.

import Foundation

/// Identity values of one record, in memory only. Not Codable on purpose: it cannot be saved or sent by mistake.
public struct IdentityFields: Sendable, Equatable {
    /// Canonical 18-character ID that passed the check.
    public var nationalId: String?
    /// Something labelled or shaped like an ID was present but failed the check (e.g. one digit misread).
    public var nationalIdUnreadable = false
    public var medicalRecordNumber: String?
    public var admissionNumber: String?
    public var name: String?
    public var sex: String?
    public var birthDate: String?
    /// Real (unshifted) admission / discharge day, yyyy-MM-dd — shifted by the patient's offset before any use.
    public var admitDay: String?
    public var dischargeDay: String?

    public init(nationalId: String? = nil, nationalIdUnreadable: Bool = false, medicalRecordNumber: String? = nil,
                admissionNumber: String? = nil, name: String? = nil, sex: String? = nil, birthDate: String? = nil,
                admitDay: String? = nil, dischargeDay: String? = nil) {
        self.nationalId = nationalId; self.nationalIdUnreadable = nationalIdUnreadable; self.medicalRecordNumber = medicalRecordNumber
        self.admissionNumber = admissionNumber; self.name = name; self.sex = sex; self.birthDate = birthDate
        self.admitDay = admitDay; self.dischargeDay = dischargeDay
    }

    public var isEmpty: Bool {
        nationalId == nil && !nationalIdUnreadable && medicalRecordNumber == nil && admissionNumber == nil && name == nil
            && birthDate == nil && admitDay == nil
    }

    /// Forget every value (Swift strings cannot be zeroed in place; this drops our references to them).
    public mutating func clear() { self = IdentityFields() }
}

public enum IdentityExtractor {
    static let idLabels = ["公民身份号码", "身份证号码", "身份證號碼", "身份证号", "身份證號", "身份证", "身份證", "证件号码", "證件號碼", "证件号", "證件號", "ID No"]
    static let nameLabels = ["患者姓名", "病人姓名", "姓名", "Name"]
    static let sexLabels = ["性别", "性別", "Sex", "Gender"]
    static let birthLabels = ["出生日期", "出生年月日", "出生", "生日", "DOB"]
    static let mrnLabels = ["病案号", "病案號", "患者ID", "病人ID", "患者编号", "登记号", "登記號", "MRN"]
    static let admissionLabels = ["住院号", "住院號", "住院编号", "住院編號", "Admission No"]
    static let admitLabels = ["入院日期", "入院时间", "入院時間"]
    static let dischargeLabels = ["出院日期", "出院时间", "出院時間"]

    /// Identity fields of one record from its raw lines (text layer or OCR, before `Deidentifier.scrub`).
    public static func extract(lines: [String]) -> IdentityFields {
        var f = IdentityFields()
        let text = lines.joined(separator: "\n")
        // ID card: labelled first; a labelled value that fails the check marks the ID unreadable.
        for v in values(after: idLabels, in: text) {
            if let id = IdentityNormalize.nationalId(v) { f.nationalId = id; break }
            if IdentityNormalize.looksLikeNationalId(v) { f.nationalIdUnreadable = true }
        }
        if f.nationalId == nil {
            // Any valid 18-character ID anywhere (unlabelled, e.g. a table cell).
            for m in matches(#"(?<![0-9A-Za-z])\d{17}[\dXx](?![0-9A-Za-z])"#, in: text) {
                if let id = IdentityNormalize.nationalId(m) { f.nationalId = id; break }
            }
        }
        if f.nationalId != nil { f.nationalIdUnreadable = false }
        f.name = values(after: nameLabels, in: text, valuePattern: namePattern).lazy.compactMap { v -> String? in
            guard let n = IdentityNormalize.name(cutAtLabel(v)), n.count >= 2 else { return nil }
            return n
        }.first
        if f.name == nil {
            f.name = values(after: nameLabels, in: text).lazy.compactMap { v -> String? in
                guard let n = IdentityNormalize.name(cutAtLabel(v)), n.count >= 2 else { return nil }
                return n
            }.first
        }
        f.sex = values(after: sexLabels, in: text).lazy.compactMap { IdentityNormalize.sex($0) ?? IdentityNormalize.sex(String($0.prefix(1))) }.first
        f.birthDate = values(after: birthLabels, in: text, allowSpaces: true).lazy.compactMap(birth).first
        f.medicalRecordNumber = values(after: mrnLabels, in: text).lazy.compactMap(IdentityNormalize.hospitalNumber).first
        f.admissionNumber = values(after: admissionLabels, in: text).lazy.compactMap(IdentityNormalize.hospitalNumber).first
        f.admitDay = values(after: admitLabels, in: text, allowSpaces: true).lazy.compactMap(day).first
        f.dischargeDay = values(after: dischargeLabels, in: text, allowSpaces: true).lazy.compactMap(day).first
        // A valid ID carries sex and birth date: fill what the record does not state, never override what it states.
        if let id = f.nationalId {
            if f.birthDate == nil { f.birthDate = IdentityNormalize.birthDate(fromNationalId: id) }
            if f.sex == nil { f.sex = IdentityNormalize.sex(fromNationalId: id) }
        }
        return f
    }

    /// b16: this record's identity values as written (name with at least 2 characters, ID, 住院号 / 病案号 with at
    /// least 5 characters), for `Deidentifier.scrub(_:known:)`. Memory only; the caller drops them.
    public static func knownValues(lines: [String]) -> [String] {
        var f = extract(lines: lines)
        defer { f.clear() }
        var out: [String] = []
        if let n = f.name, n.count >= 2 { out.append(n) }
        if let id = f.nationalId { out.append(id) }
        for v in [f.admissionNumber, f.medicalRecordNumber].compactMap({ $0 }) where v.count >= 5 { out.append(v) }
        return Array(Set(out)).sorted { $0.count > $1.count }
    }

    /// Values following any of the labels: "label：value" / "label: value" / "label value" up to the next
    /// whitespace run (or, with `allowSpaces`, the rest of a date such as "1985 年 3 月 2 日").
    /// Chinese name: Han characters (and the middle dot of transliterated names) with at most one space between
    /// them ("王 沐辰" from OCR); cut at the next label by `cutAtLabel`.
    static let namePattern = #"(\p{Han}(?:[ \x{3000}]?[\p{Han}·•]){1,9})"#
    static let stopLabels = ["性别", "性別", "年龄", "年齡", "科室", "床号", "床號", "住院", "病案", "门诊", "門診", "身份", "出生", "民族",
                             "婚姻", "职业", "職業", "籍贯", "入院", "出院", "病区", "病區", "标本", "標本", "Sex", "Age"]

    static func cutAtLabel(_ v: String) -> String {
        var out = v
        for l in stopLabels { if let r = out.range(of: l) { out = String(out[..<r.lowerBound]) } }
        return out
    }

    static func values(after labels: [String], in text: String, allowSpaces: Bool = false, valuePattern: String? = nil) -> [String] {
        var out: [String] = []
        for l in labels {
            let value = valuePattern ?? (allowSpaces ? #"([0-9]{4}\s*[-/.年]\s*[0-9]{1,2}\s*[-/.月]\s*[0-9]{1,2}\s*日?|[0-9]{8})"# : #"([^\s:：|，,；;]+)"#)
            // Not preceded by a letter (so "Name" does not match inside "Username" and 姓名 not inside 联系人姓名).
            let pattern = #"(?<![A-Za-z\p{Han}])"# + NSRegularExpression.escapedPattern(for: l) + #"\s*[:：]?\s*"# + value
            guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            let ns = text as NSString
            for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) where m.numberOfRanges > 1 {
                out.append(ns.substring(with: m.range(at: 1)))
            }
        }
        return out
    }

    static func matches(_ pattern: String, in text: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) }
    }

    static func birth(_ v: String) -> String? { IdentityNormalize.birthDate(v.replacingOccurrences(of: " ", with: "")) }

    static func day(_ v: String) -> String? {
        guard let b = IdentityNormalize.birthDate(v.replacingOccurrences(of: " ", with: "")) else { return nil }
        let c = Array(b)
        return String(c[0..<4]) + "-" + String(c[4..<6]) + "-" + String(c[6..<8])
    }
}
