// OiOi Cohort Atlas · rule-based lab report parser.
// Reads report rows of the shape   [No.] item-name  [cmp]value[flag]  [flag]  [unit]  [reference range]
// in Chinese (simplified / traditional) and English, from the PDF text layer or from OCR rows, plus the
// header metadata (specimen, sampling time, report time). Identifying header fields (name, MRN, bed,
// ID-card, phone) are recognised only to be skipped — they are never returned.

import Foundation

public struct ParsedLabRow: Sendable, Hashable {
    public var rawName: String
    public var item: LabItem?
    public var comparator: ValueComparator
    public var value: Double?
    public var valueText: String
    public var unit: String
    public var refLow: Double?
    public var refHigh: Double?
    public var refText: String
    public var flag: AbnormalFlag?
    /// Result tokens exactly as printed ("12.35 ↑", "<0.50", "1:320", "++").
    public var valueRaw: String = ""
    public var valueKind: ValueKind = .numeric
    /// OCR result that looks like a lost decimal point (128 printed against 3.5–15.0, where 12.8 would fit): kept as
    /// read, confidence capped so it is reviewed first.
    public var implausible: Bool = false
    public var page: Int
    public var box: SourceBox?
    public var confidence: Double
    public var lineText: String
}

public struct ParsedLabReport: Sendable {
    public var specimen: SpecimenType?
    public var sampledAt: Date?
    public var reportedAt: Date?
    public var rows: [ParsedLabRow]
    public var sampledPrecision: TimePrecision?
    public var reportedPrecision: TimePrecision?
    public var receivedAt: Date?
    /// Report / barcode number exactly as printed — only ever stored hashed (`ReportNumber.deidentify`).
    public var reportNumberRaw: String = ""
    public var priority: LabPriority = .unknown
    /// Ordering department as printed.
    public var orderDept: String = ""
    /// Analyser time ("测定时间"), used as the sampling time when none is printed.
    public var measuredAt: (date: Date, precision: TimePrecision)?
    public init(specimen: SpecimenType? = nil, sampledAt: Date? = nil, reportedAt: Date? = nil, rows: [ParsedLabRow] = []) {
        self.specimen = specimen; self.sampledAt = sampledAt; self.reportedAt = reportedAt; self.rows = rows
    }
}

public struct LabReportParser: Sendable {
    public var dictionary: LabDictionary
    public init(dictionary: LabDictionary = .builtIn) { self.dictionary = dictionary }

    static let qualitative: Set<String> = ["阴性", "陰性", "阳性", "陽性", "弱阳性", "弱陽性", "未检出", "未檢出", "检出", "檢出",
                                           "negative", "positive", "neg", "pos", "+", "++", "+++", "-", "±", "(-)", "(+)"]
    /// Words that belong to the unit printed before them ("mg/L FEU", "SFCs/2.5×10^5 PBMC").
    static let unitQualifiers: Set<String> = ["FEU", "DDU", "PBMC", "PBMCS"]
    /// Descriptive results of body-fluid routine and microbiology (colour, clarity, smear / culture wording).
    static let descriptive: Set<String> = ["淡黄色", "黄色", "草黄色", "深黄色", "淡红色", "红色", "暗红色", "血性", "淡血性", "乳白色", "乳糜样",
                                           "黄绿色", "脓性", "褐色", "咖啡色", "无色", "清", "清亮", "透明", "清晰", "微浑", "微混", "浑浊", "混浊", "脓样",
                                           "未找到抗酸杆菌", "找到抗酸杆菌", "未见", "未找到", "找到", "无细菌生长", "无菌生长", "有细菌生长",
                                           "淡黃色", "黃色", "草黃色", "淡紅色", "紅色", "渾濁", "微渾"]

    /// Qualitative result token: 阴性/阳性 with an optional grade in brackets ("阳性(+)", "阴性(-)", "弱阳性(±)"),
    /// grades, colour / clarity words, "未检出" style wording.
    static func isQualitative(_ tok: String) -> Bool {
        let t = TextNorm.halfWidth(tok)
        if qualitative.contains(t.lowercased()) || descriptive.contains(t) { return true }
        if t.range(of: #"^(阴性|阳性|弱阳性|陰性|陽性|弱陽性)[(（]?[+\-±]{0,3}[)）]?$"#, options: .regularExpression) != nil { return true }
        if t.range(of: #"^[(（]?[+]{1,4}[)）]?$|^[1-4]\+$"#, options: .regularExpression) != nil { return true }
        if t.range(of: #"^(未检出|检出|未檢出|檢出|未找到|找到|未见|未見).{0,8}$"#, options: .regularExpression) != nil { return true }
        // Culture: organism with a growth note ("肺炎克雷伯菌(生长)").
        if t.range(of: #"^\p{Han}{2,20}[(（](生长|生長|少量|中量|大量|\+{1,4})[)）]$"#, options: .regularExpression) != nil { return true }
        return false
    }

    /// "--" / "—" printed where a result is pending or was not done: kept as a row without a value.
    static func isNotResulted(_ tok: String) -> Bool { ["--", "---", "—", "——"].contains(TextNorm.halfWidth(tok)) }

    static let headerWords = ["项目", "項目", "检验项目", "檢驗項目", "结果", "結果", "参考", "參考", "单位", "單位",
                              "test", "result", "reference", "units"]
    static let identifyingLabels = ["姓名", "病人", "患者", "住院号", "住院號", "门诊号", "門診號", "病历号", "病歷號", "床号", "床號",
                                    "身份证", "身份證", "电话", "電話", "手机", "手機", "地址", "条码", "條碼", "name", "mrn", "patient"]
    static let sampleTimeLabels = ["采样时间", "採樣時間", "采集时间", "採集時間", "送检时间", "送檢時間", "采样日期", "採樣日期", "采集日期",
                                   "採集日期", "取样时间", "取樣時間", "抽血时间", "抽血時間", "collected", "collection time", "sampled"]
    /// Analyser time ("测定时间" on a blood-gas slip): the sampling time only when the report prints no other.
    static let measuredTimeLabels = ["测定时间", "測定時間", "检测时间", "檢測時間", "分析时间", "分析時間", "measured", "analysed"]
    /// Header labels printed without a colon ("科室 呼吸科  标本类型 胸水  标本编号 2196…"): a line with two or more of
    /// these as whole words is header metadata, never a result row.
    static let bareHeaderLabels: Set<String> = ["姓名", "性别", "性別", "年龄", "年齡", "科室", "病区", "病區", "床号", "床號", "住院号", "住院號",
                                                "门诊号", "門診號", "病历号", "病歷號", "标本类型", "標本類型", "样本类型", "樣本類型", "标本", "標本",
                                                "标本编号", "標本編號", "样本号", "樣本號", "条码号", "條碼號", "申请科室", "申請科室", "送检科室", "送檢科室",
                                                "临床诊断", "臨床診斷", "诊断", "診斷", "申请医生", "申請醫生", "送检医生", "送檢醫生", "检验者", "檢驗者",
                                                "审核者", "審核者", "报告时间", "報告時間", "采样时间", "採樣時間", "接收时间", "接收時間", "测定时间",
                                                "測定時間", "仪器", "儀器", "备注", "備註"]
    static let receivedTimeLabels = ["接收时间", "接收時間", "签收时间", "簽收時間", "received"]
    static let reportNoLabels = ["报告单号", "報告單號", "检验单号", "檢驗單號", "标本号", "標本號", "样本号", "樣本號", "条码号", "條碼號",
                                 "条码", "條碼", "申请单号", "申請單號", "标本编号", "標本編號", "样本编号", "樣本編號", "barcode", "reportno", "sampleno", "specimenno", "specimenid", "sampleid"]
    static let priorityLabels = ["优先级", "優先級", "急诊标志", "急診標誌", "检验类别", "檢驗類別", "类别", "類別", "priority"]
    static let orderDeptLabels = ["申请科室", "申請科室", "送检科室", "送檢科室", "开单科室", "開單科室", "科室", "department", "dept"]
    static let reportTimeLabels = ["报告时间", "報告時間", "审核时间", "審核時間", "报告日期", "報告日期", "reported", "report time"]
    static let specimenLabels = ["标本类型", "標本類型", "样本类型", "樣本類型", "标本", "標本", "样本", "樣本", "specimen", "sample type"]

    /// All rows of the document as one report (header values of the first report win). Use `parseReports` when a
    /// PDF holds several reports (one per page, each with its own specimen and times).
    public func parse(pages: [PageText]) -> ParsedLabReport {
        let reports = parseReports(pages: pages)
        guard var first = reports.first else { return ParsedLabReport() }
        for r in reports.dropFirst() {
            first.rows += r.rows
            first.specimen = first.specimen ?? r.specimen
            first.sampledAt = first.sampledAt ?? r.sampledAt
            first.reportedAt = first.reportedAt ?? r.reportedAt
        }
        return first
    }

    /// One report per page that prints its own header (specimen / sample time / report number); a page without
    /// any header continues the previous report. Each report's specimen applies only to its own rows.
    public func parseReports(pages: [PageText]) -> [ParsedLabReport] {
        var reports: [ParsedLabReport] = []
        for page in pages {
            var report = ParsedLabReport()
            for line in page.lines {
                let text = TextNorm.halfWidth(line.text).trimmingCharacters(in: .whitespaces)
                guard !text.isEmpty else { continue }
                // Page footers ("第 1 页 / 共 2 页", "Page 1 of 2") are not result rows.
                if text.range(of: #"第\s*\d+\s*页|共\s*\d+\s*页|第\s*\d+\s*頁|[Pp]age\s*\d+\s*(of|/)\s*\d+"#, options: .regularExpression) != nil { continue }
                if absorbMetadata(text, into: &report) { continue }
                if let row = parseRow(text, line: line, specimenHint: report.specimen ?? reports.last?.specimen) { report.rows.append(row) }
            }
            let hasHeader = report.specimen != nil || report.sampledAt != nil || report.reportedAt != nil || !report.reportNumberRaw.isEmpty
            if hasHeader || reports.isEmpty { reports.append(report) }
            else { reports[reports.count - 1].rows += report.rows }
        }
        // Specimen printed in the header applies to rows whose item has a serum/fluid twin.
        return reports.map { rep in
            var rep = rep
            if rep.sampledAt == nil, let m = rep.measuredAt { rep.sampledAt = m.date; rep.sampledPrecision = m.precision }
            if let sp = rep.specimen {
                rep.rows = rep.rows.map { r in
                    var r = r
                    if let item = r.item, item.specimen != sp, let m = dictionary.match(r.rawName, specimenHint: sp)?.item { r.item = m }
                    return r
                }
            }
            return rep
        }
    }

    /// Header line? Returns true when the line is metadata (consumed or deliberately skipped).
    func absorbMetadata(_ text: String, into report: inout ParsedLabReport) -> Bool {
        let lower = text.lowercased()
        // Stat marks printed anywhere in the header ("【急】", "急诊检验", "STAT").
        if text.contains("【急】") || text.contains("[急]") || text.contains("急诊检验") || text.contains("急診檢驗")
            || lower.range(of: #"\bstat\b"#, options: .regularExpression) != nil {
            report.priority = .stat
        }
        // Several "label: value" pairs can share one header line: handle each segment.
        var segments = splitLabelled(text)
        if segments.isEmpty, let bare = splitBareLabelled(text) { segments = bare }
        var consumed = false
        for (label, value) in segments {
            let l = label.lowercased()
            let lk = TextNorm.key(label)
            // Report / barcode number: kept only as a salted hash (dedupe key), checked before the identifier skip.
            if Self.reportNoLabels.contains(where: { lk.contains($0) }) {
                if report.reportNumberRaw.isEmpty { report.reportNumberRaw = value.split(separator: " ").first.map(String.init) ?? "" }
                consumed = true; continue
            }
            if Self.identifyingLabels.contains(where: { l.contains($0) }) { consumed = true; continue }
            if Self.sampleTimeLabels.contains(where: { l.contains($0) }) {
                if report.sampledAt == nil, let p = DayMath.parseWithPrecision(firstDateTime(in: value) ?? value) {
                    report.sampledAt = p.date; report.sampledPrecision = p.precision
                }
                consumed = true; continue
            }
            if Self.measuredTimeLabels.contains(where: { l.contains($0) }) {
                if report.measuredAt == nil, let p = DayMath.parseWithPrecision(firstDateTime(in: value) ?? value) { report.measuredAt = p }
                consumed = true; continue
            }
            if Self.receivedTimeLabels.contains(where: { l.contains($0) }) {
                report.receivedAt = report.receivedAt ?? DayMath.parse(firstDateTime(in: value) ?? value); consumed = true; continue
            }
            if Self.reportTimeLabels.contains(where: { l.contains($0) }) {
                if report.reportedAt == nil, let p = DayMath.parseWithPrecision(firstDateTime(in: value) ?? value) {
                    report.reportedAt = p.date; report.reportedPrecision = p.precision
                }
                consumed = true; continue
            }
            if Self.priorityLabels.contains(where: { l.contains($0) }) {
                let v = value.lowercased()
                if v.contains("急") || v.contains("stat") || v.contains("urgent") { report.priority = .stat }
                else if v.contains("常规") || v.contains("常規") || v.contains("routine") || v.contains("普通") { report.priority = .routine }
                consumed = true; continue
            }
            if Self.orderDeptLabels.contains(where: { l.contains($0) }) {
                if report.orderDept.isEmpty { report.orderDept = value.split(separator: " ").first.map(String.init) ?? "" }
                consumed = true; continue
            }
            if Self.specimenLabels.contains(where: { l.contains($0) }) {
                let sp = SpecimenType.parse(value)
                if sp != .unknown && sp != .other { report.specimen = sp }
                consumed = true; continue
            }
            if !label.isEmpty { consumed = true }   // other "科室: 呼吸科" style header
        }
        if consumed { return true }
        // Report title naming the specimen ("胸水生化检验报告单", "胸腔积液常规"): specimen context for the rows below.
        if report.specimen == nil, text.range(of: #"\d"#, options: .regularExpression) == nil,
           text.range(of: #"报告|報告|检验单|檢驗單|化验单|化驗單|生化|常规|常規|检验|檢驗"#, options: .regularExpression) != nil {
            let sp = SpecimenType.parse(text)
            if sp != .unknown && sp != .other { report.specimen = sp; return true }
        }
        // Table header row.
        let hits = Self.headerWords.filter { lower.contains($0) }.count
        return hits >= 2
    }

    /// "姓名:张三 性别:男 采样时间:2024-03-02 08:30" → [(姓名,张三),(性别,男),(采样时间,2024-03-02 08:30)].
    /// A label is a run of non-space characters directly before ":" that is not all digits (so "08:30" stays a time).
    func splitLabelled(_ text: String) -> [(String, String)] {
        guard let re = try? NSRegularExpression(pattern: #"([^\s:]+)\s*:"#) else { return [] }
        let ns = text as NSString
        let labels = re.matches(in: text, range: NSRange(location: 0, length: ns.length)).filter {
            let l = ns.substring(with: $0.range(at: 1))
            return l.range(of: #"^[0-9]+$"#, options: .regularExpression) == nil
        }
        var out: [(String, String)] = []
        for (i, m) in labels.enumerated() {
            let start = m.range.location + m.range.length
            let end = i + 1 < labels.count ? labels[i + 1].range.location : ns.length
            let value = end > start ? ns.substring(with: NSRange(location: start, length: end - start)) : ""
            out.append((ns.substring(with: m.range(at: 1)), value.trimmingCharacters(in: .whitespaces)))
        }
        return out
    }

    /// "科室 呼吸科  标本类型 胸水  标本编号 2196" → [(科室,呼吸科),(标本类型,胸水),(标本编号,2196)] when at least two
    /// whole words are known header labels (`bareHeaderLabels`); nil otherwise.
    func splitBareLabelled(_ text: String) -> [(String, String)]? {
        let toks = text.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        let isLabel = toks.map { Self.bareHeaderLabels.contains(TextNorm.key($0)) || Self.bareHeaderLabels.contains($0) }
        guard isLabel.filter({ $0 }).count >= 2 else { return nil }
        var out: [(String, String)] = []
        for (i, t) in toks.enumerated() where isLabel[i] {
            var j = i + 1, vals: [String] = []
            while j < toks.count, !isLabel[j] { vals.append(toks[j]); j += 1 }
            out.append((t, vals.joined(separator: " ")))
        }
        return out
    }

    func firstDateTime(in s: String) -> String? {
        let pattern = #"\d{4}[-/.年]\d{1,2}[-/.月]\d{1,2}日?(\s+\d{1,2}:\d{2}(:\d{2})?)?"#
        guard let r = s.range(of: pattern, options: .regularExpression) else { return nil }
        return String(s[r])
    }

    // MARK: rows

    struct NumberToken { var comparator: ValueComparator; var value: Double; var trailingFlag: AbnormalFlag? }

    /// "<0.50" "≥35" "12.35↑" "45.2H" "8.0*" → number token.
    func numberToken(_ tok: String) -> NumberToken? {
        var s = tok
        var cmp = ValueComparator.eq
        for c in ["<=", ">=", "≤", "≥", "<", ">", "＜", "＞"] where s.hasPrefix(c) {
            cmp = ValueComparator.parse(c) ?? .eq
            s = String(s.dropFirst(c.count))
            break
        }
        var flag: AbnormalFlag?
        for f in ["↑↑", "↓↓", "↑", "↓", "HH", "LL", "H", "L", "*"] where s.hasSuffix(f) && s.count > f.count {
            flag = AbnormalFlag.parse(f)
            s = String(s.dropLast(f.count))
            break
        }
        guard let v = Num.parse(s), s.range(of: #"^[-+]?\d+(\.\d+)?$"#, options: .regularExpression) != nil else { return nil }
        return NumberToken(comparator: cmp, value: v, trailingFlag: flag)
    }

    /// "0-5.0" "0.00--5.00" "3.5~5.5" "<5" "≤35" ">60" "0-5.0 ng/mL" → (low, high).
    func referenceRange(_ s: String) -> (Double?, Double?)? {
        let t = s.replacingOccurrences(of: "～", with: "~").replacingOccurrences(of: "—", with: "-")
            .replacingOccurrences(of: "–", with: "-")
        if let m = t.range(of: #"^\(?\s*(\d+(\.\d+)?)\s*(--|-|~|至|to)\s*(\d+(\.\d+)?)\s*\)?$"#, options: .regularExpression) {
            let body = String(t[m]).trimmingCharacters(in: CharacterSet(charactersIn: "() "))
            let nums = body.components(separatedBy: CharacterSet(charactersIn: "-~至to ")).compactMap { Double($0) }
            if nums.count == 2 { return (nums[0], nums[1]) }
        }
        if let n = numberToken(t), t.first.map({ "<>≤≥＜＞".contains($0) }) == true {
            switch n.comparator {
            case .lt, .le: return (nil, n.value)
            case .gt, .ge: return (n.value, nil)
            case .eq: return nil
            }
        }
        return nil
    }

    /// "总蛋白(g/L)" → ("总蛋白", "g/L"); "白细胞计数 WBC (10^9/L)" → ("白细胞计数 WBC", "10^9/L"). A bracket that is not a
    /// unit ("CEA(化学发光)") stays part of the name.
    func splitUnitFromName(_ name: String) -> (name: String, unit: String?) {
        let t = TextNorm.halfWidth(name)
        guard let m = t.range(of: #"\s*\(\s*[^()]+?\s*\)$"#, options: .regularExpression) else { return (name, nil) }
        let inner = t[m].trimmingCharacters(in: CharacterSet(charactersIn: " ()"))
        let head = String(t[..<m.lowerBound]).trimmingCharacters(in: .whitespaces)
        guard !head.isEmpty, looksLikeUnit(inner) else { return (name, nil) }
        return (head, inner)
    }

    func looksLikeUnit(_ tok: String) -> Bool {
        if dictionary.synonymTable.unit(tok) != nil { return true }
        let u = Units.normalize(tok)
        if u == "%" || u == "°C" || u == "°F" { return true }
        if u.contains("/") { return u.range(of: #"^[0-9^*]*[A-Za-zμ%°/^0-9.×*]+$"#, options: .regularExpression) != nil }
        return ["U", "IU", "mmHg", "s", "sec", "fL", "pg", "ratio", "INR", "Index", "S/CO", "COI"].contains(u)
    }

    func parseRow(_ text: String, line: TextLine, specimenHint: SpecimenType?) -> ParsedLabRow? {
        var toks: [String] = []
        for t in text.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init) {
            // Flag glued to the unit ("↑U/L", "↓%"): flag token + unit token.
            if let f = t.first, "↑↓".contains(f), t.count > 1 {
                let flagPart = String(t.prefix { "↑↓".contains($0) })
                toks.append(flagPart); toks.append(String(t.dropFirst(flagPart.count)))
            } else if t.hasPrefix("(") || t.hasPrefix("（"), t.count <= 6, let last = toks.last, last.range(of: #"\p{Han}$"#, options: .regularExpression) != nil,
                      t.range(of: #"^[(（](生长|生長|少量|中量|大量|\+{1,4})[)）]$"#, options: .regularExpression) != nil {
                // Growth / amount note belongs to the organism before it ("肺炎克雷伯菌 (生长)").
                toks[toks.count - 1] = last + t
            } else { toks.append(t) }
        }
        // Leading row number ("1", "01", "1.", "1、").
        if let f = toks.first, f.range(of: #"^\d{1,3}[.、]?$"#, options: .regularExpression) != nil, toks.count > 2 { toks.removeFirst() }
        guard toks.count >= 2 else { return nil }

        // Candidate split points: name = toks[0..<k], value = toks[k].
        var best: (k: Int, item: LabItem?, conf: Double, num: NumberToken?, qual: String?)?
        for k in 1..<toks.count {
            let name = splitUnitFromName(toks[0..<k].joined(separator: " ")).name
            guard name.range(of: #"[A-Za-z\p{Han}]"#, options: .regularExpression) != nil else { continue }
            let num = numberToken(toks[k])
            let isTiter = toks[k].range(of: #"^1[:：]\d+$"#, options: .regularExpression) != nil
            let qual = num == nil && (Self.isQualitative(toks[k]) || isTiter || Self.isNotResulted(toks[k])) ? toks[k] : nil
            guard num != nil || qual != nil else { continue }
            let m = dictionary.match(name, specimenHint: specimenHint)
            // "--" is a not-resulted row only on a real table row: a known item, or a unit / range after it
            // (so a banner "… / SYNTHETIC DEMO — NOT A REAL PATIENT" is not a row).
            if num == nil, Self.isNotResulted(toks[k]) {
                let next = k + 1 < toks.count ? toks[k + 1] : ""
                guard m != nil || looksLikeUnit(next) || referenceRange(next) != nil else { continue }
            }
            let score = (m?.confidence ?? 0) + (num != nil ? 0.01 : 0)
            if best == nil || score > (best!.conf + (best!.num != nil ? 0.01 : 0)) + 0.0001 {
                best = (k, m?.item, m?.confidence ?? 0, num, qual)
            }
            if m != nil && m!.confidence >= 0.9 { break }
        }
        guard let b = best else { return nil }
        let printedName = splitUnitFromName(toks[0..<b.k].joined(separator: " "))
        let rawName = printedName.name
        var flag = b.num?.trailingFlag
        var unit = ""
        var refText = ""
        var refLow: Double?, refHigh: Double?
        var rest = Array(toks[(b.k + 1)...])

        var valueRaw = toks[b.k]
        // Flag as its own token right after the value.
        if b.num != nil, let f = rest.first, let fl = AbnormalFlag.parse(f), f.count <= 2 || ["偏高", "偏低"].contains(f) {
            flag = flag ?? fl; rest.removeFirst(); valueRaw += " " + f
        }
        // Unit (with a qualifier printed as its own word: "mg/L FEU", "SFCs/2.5×10^5 PBMC").
        if let u = rest.first, looksLikeUnit(u) {
            unit = dictionary.canonicalUnit(u); rest.removeFirst()
            if let q = rest.first, Self.unitQualifiers.contains(q.uppercased()) { unit += " " + q; rest.removeFirst() }
        }
        // Flag after unit (some layouts).
        if let f = rest.first, let fl = AbnormalFlag.parse(f), f.count <= 2 { flag = flag ?? fl; rest.removeFirst() }
        // Reference range: first token that parses as one (allow "0 - 5.0" spread over three tokens).
        let joined = rest.joined(separator: " ")
        if !rest.isEmpty {
            for n in stride(from: min(3, rest.count), through: 1, by: -1) {
                let cand = rest[0..<n].joined(separator: n == 3 ? "" : " ")
                if let r = referenceRange(cand) {
                    refLow = r.0; refHigh = r.1; refText = rest[0..<n].joined(separator: " ")
                    rest.removeFirst(n)
                    break
                }
            }
            if refText.isEmpty, let q = rest.first, Self.isQualitative(q) { refText = q; rest.removeFirst() }
        }
        // Unit printed after the range ("0-5 ng/mL").
        if unit.isEmpty, let u = rest.first, looksLikeUnit(u) {
            unit = dictionary.canonicalUnit(u); rest.removeFirst()
            if let q = rest.first, Self.unitQualifiers.contains(q.uppercased()) { unit += " " + q; rest.removeFirst() }
        }
        _ = joined
        // Unit printed inside the item name ("总蛋白(g/L)", "白细胞计数 WBC (10^9/L)") when the row has no unit column.
        if unit.isEmpty, let u = printedName.unit { unit = dictionary.canonicalUnit(u) }

        // Derive the flag when not printed.
        if flag == nil, let v = b.num?.value, b.num?.comparator == .eq {
            if let hi = refHigh, v > hi { flag = .high } else if let lo = refLow, v < lo { flag = .low }
            else if refLow != nil || refHigh != nil { flag = .normal }
        }

        // Confidence: dictionary match dominates; unit convertibility and a parsed range add evidence.
        var conf = 0.45 + b.conf * 0.4
        if let item = b.item {
            if unit.isEmpty || Units.convert(1, from: unit, to: item.unit, itemId: item.id) != nil { conf += 0.08 } else { conf -= 0.15 }
        }
        if refLow != nil || refHigh != nil { conf += 0.05 }
        if !rest.isEmpty { conf -= 0.05 }                        // unexplained trailing tokens
        conf = min(0.99, max(0.05, conf * (0.6 + 0.4 * line.confidence)))
        // OCR decimal loss: an integer read where the printed two-sided range (low bound > 0, so not a tumour marker
        // or other "0–x" analyte that is really often far above) has decimals, the value far above the range, while
        // value ÷ 10 (or ÷ 100) would sit near it. Never changed, only sent to review first.
        var implausible = false
        if line.confidence < 1, let n = b.num, n.comparator == .eq, !toks[b.k].contains("."), let hi = refHigh, let lo = refLow,
           lo > 0, hi > lo, refText.contains("."), n.value > hi * 5 {
            if [10.0, 100.0].contains(where: { n.value / $0 >= lo * 0.5 && n.value / $0 <= hi * 2 }) {
                implausible = true; conf = min(conf, 0.5)
            }
        }

        // Value semantics from the literal: number / censored / titre / grade / qualitative.
        let parsed = ResultValueParser.parse(toks[b.k])
        var value = b.num?.value, valueText = b.qual ?? ""
        if b.num == nil {
            switch parsed.kind {
            case .titer, .semiQuantitative: value = parsed.value; valueText = parsed.valueText
            default: break
            }
        }
        let kind: ValueKind = b.num != nil ? (b.num!.comparator == .eq ? .numeric : .censored) : parsed.kind
        return ParsedLabRow(rawName: rawName, item: b.item, comparator: b.num?.comparator ?? .eq, value: value,
                            valueText: valueText, unit: unit, refLow: refLow, refHigh: refHigh, refText: refText,
                            flag: flag, valueRaw: valueRaw, valueKind: kind, implausible: implausible, page: line.page, box: line.box,
                            confidence: (conf * 100).rounded() / 100, lineText: line.text)
    }
}
