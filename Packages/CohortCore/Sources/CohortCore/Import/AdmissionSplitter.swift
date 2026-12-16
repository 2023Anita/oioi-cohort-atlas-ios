// OiOi Cohort Atlas · b16 长 PDF 按住院切分 + document type from page titles.
//
// A bound copy of a whole chart (病案首页, 入院记录, 病程, 检验, 出院小结 … for several admissions in one PDF) is cut
// into one record per admission, each extracted and linked on its own:
//   • Every page's running header (first lines: 姓名 性别 … / 住院号 … 身份证号 … 入院日期 … 第 N 次住院) is read in
//     memory with IdentityExtractor (raw lines, before de-identification; nothing here is stored).
//   • A new admission starts where the admission day changes (strong), or the 住院号 / "第 N 次住院" changes while
//     the day is not printed. A page with no header (e.g. an external gene report that prints only 姓名/性别/出生日期)
//     stays with the pages around it.
//   • Certain cuts are applied; doubtful ones (a page without header right at a cut, a cut seen only in the
//     住院号, a one-page "admission", or a different person) come back as a suggestion a person confirms.
// The result keeps the original page numbers so review can point back to "原第 n 页".

import Foundation

/// What a page's header says (memory only; no value leaves this file except booleans and the admission day the
/// importer shows on the device while the person confirms the cut).
public struct PageHeader: Sendable, Equatable {
    public var page: Int
    public var admissionNumber: String?
    public var admitDay: String?
    public var dischargeDay: String?
    public var admissionOrdinal: Int?
    /// Identity key for "same person" checks (normalised ID, else name + birth date); in memory only.
    var person: String?
    /// A running header names the admission (住院号 or "第 N 次住院"), or prints the admission day next to who the
    /// patient is. An admission day alone in the first lines (e.g. "入院日期 … 出院日期 …" opening the body of a
    /// 出院小结 or 入院记录 whose header is missing) is not a header: such a page stays doubtful at a cut (b16 fix,
    /// the 切分确认 UI test fixture went straight through because its headerless pages print 入院日期 in the body).
    public var hasHeader: Bool { admissionNumber != nil || admissionOrdinal != nil || (admitDay != nil && person != nil) }
    public var titleKind: PageTitleKind?
}

/// Title of one page (the document heading under the hospital name).
public enum PageTitleKind: String, Sendable, Hashable, CaseIterable {
    case frontPage, admissionNote, progressNote, dischargeSummary, operativeNote, anesthesiaRecord, pathologyReport,
         labReport, imagingReport, orders, consent, nursing
}

public struct AdmissionSegment: Sendable, Hashable, Identifiable {
    public var index: Int
    /// Original page numbers (1-based, inclusive).
    public var firstPage: Int
    public var lastPage: Int
    /// Real admission / discharge day as printed (shown to the person while confirming; shifted before storage).
    public var admitDay: String?
    public var dischargeDay: String?
    public var admissionOrdinal: Int?
    /// Pages of this segment that carried no header and were kept with their neighbours.
    public var inheritedPages: [Int]
    /// The cut that starts this segment is certain (always true for the first segment).
    public var certainStart: Bool
    public var kind: DocumentKind
    public var id: Int { index }
    public var pages: ClosedRange<Int> { firstPage...lastPage }
    public var pageCount: Int { lastPage - firstPage + 1 }
}

public struct AdmissionSplit: Sendable, Hashable {
    public enum Doubt: String, Codable, Sendable, Hashable {
        /// A page without header sits right at a cut.
        case headerlessPageAtCut
        /// Cut seen only in the admission number (no admission day printed).
        case admissionNumberOnly
        /// A segment of a single page.
        case singlePageSegment
        /// Two segments look like different people (different ID, or name / birth date).
        case differentPerson
        /// The admission day goes backwards.
        case outOfOrder
    }
    public var pageCount: Int
    public var segments: [AdmissionSegment]
    public var doubts: [Doubt]
    /// More than one admission found.
    public var isSplit: Bool { segments.count > 1 }
    /// Cut without asking (every cut certain, nothing doubtful).
    public var isCertain: Bool { isSplit && doubts.isEmpty && segments.allSatisfy(\.certainStart) }
    /// Original page number → (segment index, page inside the segment).
    public func locate(originalPage p: Int) -> (segment: Int, page: Int)? {
        guard let s = segments.first(where: { $0.pages.contains(p) }) else { return nil }
        return (s.index, p - s.firstPage + 1)
    }
}

public enum AdmissionSplitter {
    /// Lines of the running header looked at on each page.
    public static let headerLines = 8

    public static func header(page: Int, lines: [String]) -> PageHeader {
        let top = Array(lines.lazy.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.prefix(headerLines))
        var f = IdentityExtractor.extract(lines: top)
        defer { f.clear() }
        var h = PageHeader(page: page, admissionNumber: f.admissionNumber, admitDay: f.admitDay, dischargeDay: nil,
                           admissionOrdinal: ordinal(top.joined(separator: " ")),
                           person: f.nationalId ?? (f.name.flatMap { n in f.birthDate.map { "\(n)|\($0)" } }),
                           titleKind: DocumentKindDetector.titleKind(top))
        // The discharge day of the admission, wherever the page prints it (出院小结 / 病案首页 body).
        h.dischargeDay = IdentityExtractor.extract(lines: lines).dischargeDay
        return h
    }

    /// "第 3 次住院" / "住院次数：第 3 次".
    static func ordinal(_ text: String) -> Int? {
        let t = text.replacingOccurrences(of: " ", with: "")
        for p in [#"第(\d{1,2})次住院"#, #"住院次数[:：]?第?(\d{1,2})次?"#] {
            if let r = t.range(of: p, options: .regularExpression) {
                let digits = t[r].filter(\.isNumber)
                if let n = Int(digits) { return n }
            }
        }
        return nil
    }

    /// Cut the pages (raw lines per page, page order) into admissions.
    public static func split(pages: [[String]]) -> AdmissionSplit {
        let headers = pages.enumerated().map { header(page: $0.offset + 1, lines: $0.element) }
        return split(headers: headers, pages: pages)
    }

    static func split(headers: [PageHeader], pages: [[String]]) -> AdmissionSplit {
        let n = headers.count
        guard n > 0 else { return AdmissionSplit(pageCount: 0, segments: [], doubts: []) }
        struct Cut { var page: Int; var certain: Bool; var numberOnly: Bool }
        var cuts: [Cut] = []
        var curAdmit: String? = nil, curNumber: String? = nil, curOrdinal: Int? = nil
        var lastAnchorPage = 0
        for h in headers where h.hasHeader {
            var newAdmission = false, certain = false, numberOnly = false
            if lastAnchorPage > 0 {
                if let a = h.admitDay, let c = curAdmit, a != c {
                    newAdmission = true
                    // The day changed and something else confirms it: another number or ordinal, or the page opens an
                    // admission (病案首页 / 入院记录).
                    let opens = h.titleKind == .frontPage || h.titleKind == .admissionNote
                    let numberChanged = h.admissionNumber != nil && curNumber != nil && h.admissionNumber != curNumber
                    let ordinalChanged = h.admissionOrdinal != nil && curOrdinal != nil && h.admissionOrdinal != curOrdinal
                    certain = opens || numberChanged || ordinalChanged
                } else if h.admitDay == nil || curAdmit == nil {
                    if let o = h.admissionOrdinal, let c = curOrdinal, o != c { newAdmission = true; certain = false }
                    else if let num = h.admissionNumber, let c = curNumber, num != c { newAdmission = true; numberOnly = true }
                }
            }
            if newAdmission { cuts.append(Cut(page: h.page, certain: certain, numberOnly: numberOnly)) }
            if newAdmission || lastAnchorPage == 0 {
                curAdmit = h.admitDay; curNumber = h.admissionNumber; curOrdinal = h.admissionOrdinal
            } else {
                curAdmit = curAdmit ?? h.admitDay; curNumber = curNumber ?? h.admissionNumber; curOrdinal = curOrdinal ?? h.admissionOrdinal
            }
            lastAnchorPage = h.page
        }
        // A headerless page right before a cut that opens an admission (病案首页 / 入院记录) belongs to the new one: the
        // suggested cut moves back to it (the cut stays doubtful and is still confirmed by a person).
        var lowerBound = 1
        for i in cuts.indices {
            var p = cuts[i].page
            var q = p - 1
            while q > lowerBound, !headers[q - 1].hasHeader {
                if let t = headers[q - 1].titleKind, t == .frontPage || t == .admissionNote { p = q }
                q -= 1
            }
            cuts[i].page = p
            lowerBound = p
        }
        // Segments from the cuts. A headerless page just before a cut stays with the earlier admission (the running
        // order of a chart), but the cut is then doubtful.
        var doubts: [AdmissionSplit.Doubt] = []
        let starts = [1] + cuts.map(\.page)
        var certainty = [true] + cuts.map(\.certain)
        if cuts.contains(where: \.numberOnly) { doubts.append(.admissionNumberOnly) }
        var segments: [AdmissionSegment] = []
        for (i, start) in starts.enumerated() {
            let end = i + 1 < starts.count ? starts[i + 1] - 1 : n
            let hs = headers[(start - 1)..<end]
            let inherited = hs.filter { !$0.hasHeader }.map(\.page)
            if i > 0, let prevLast = segments.last?.lastPage, !headers[prevLast - 1].hasHeader {
                if !doubts.contains(.headerlessPageAtCut) { doubts.append(.headerlessPageAtCut) }
                certainty[i] = false
            }
            let first = hs.first(where: \.hasHeader)
            let titles = hs.compactMap(\.titleKind)
            segments.append(AdmissionSegment(index: i, firstPage: start, lastPage: end, admitDay: first?.admitDay,
                                             dischargeDay: hs.compactMap(\.dischargeDay).last,
                                             admissionOrdinal: first?.admissionOrdinal, inheritedPages: inherited,
                                             certainStart: certainty[i], kind: DocumentKindDetector.kind(titles: titles, fallbackText: "")))
        }
        if segments.count > 1 {
            if segments.contains(where: { $0.pageCount == 1 }) { doubts.append(.singlePageSegment) }
            let days = segments.compactMap(\.admitDay)
            if days != days.sorted() { doubts.append(.outOfOrder) }
            // Same person throughout? (normalised ID, else name + birth date, compared in memory.)
            let persons = Set(headers.compactMap(\.person))
            let ids = persons.filter { !$0.contains("|") }
            if ids.count > 1 || (ids.isEmpty && persons.count > 1) { doubts.append(.differentPerson) }
        }
        return AdmissionSplit(pageCount: n, segments: segments, doubts: doubts)
    }

    /// Cut points chosen by a person on the confirmation sheet (first page of every segment after the first) →
    /// segments, reusing what the headers say.
    public static func segments(pages: [[String]], starts: [Int]) -> [AdmissionSegment] {
        let headers = pages.enumerated().map { header(page: $0.offset + 1, lines: $0.element) }
        let n = headers.count
        let cuts = ([1] + starts.filter { $0 > 1 && $0 <= n }).sorted()
        var out: [AdmissionSegment] = []
        for (i, s) in Set(cuts).sorted().enumerated() {
            let next = Set(cuts).sorted().dropFirst(i + 1).first
            let e = (next ?? (n + 1)) - 1
            let hs = headers[(s - 1)..<e]
            let first = hs.first(where: \.hasHeader)
            out.append(AdmissionSegment(index: i, firstPage: s, lastPage: e, admitDay: first?.admitDay,
                                        dischargeDay: hs.compactMap(\.dischargeDay).last, admissionOrdinal: first?.admissionOrdinal,
                                        inheritedPages: hs.filter { !$0.hasHeader }.map(\.page), certainStart: true,
                                        kind: DocumentKindDetector.kind(titles: hs.compactMap(\.titleKind), fallbackText: "")))
        }
        return out
    }
}

// MARK: - document type

public enum DocumentKindDetector {
    /// Title keywords (spaces removed: "入 院 记 录" → "入院记录"). Order matters: the first match wins.
    static let titleKeywords: [(PageTitleKind, [String])] = [
        (.frontPage, ["病案首页", "病案首頁", "住院病案首页"]),
        (.dischargeSummary, ["出院小结", "出院小結", "出院记录", "出院記錄", "死亡记录", "Dischargesummary"]),
        (.admissionNote, ["入院记录", "入院記錄", "再次入院记录", "入出院记录", "Admissionnote"]),
        (.anesthesiaRecord, ["麻醉记录", "麻醉記錄", "麻醉术前访视", "麻醉術前訪視", "麻醉访视"]),
        (.operativeNote, ["手术记录", "手術記錄", "操作记录", "操作記錄", "Operativenote"]),
        (.progressNote, ["病程记录", "病程記錄", "首次病程", "日常病程", "查房记录", "转科记录", "轉科記錄", "转入记录",
                         "会诊记录", "會診記錄", "会诊意见", "病情变化记录", "术后病程", "MDT讨论", "术前讨论", "交班记录"]),
        (.pathologyReport, ["病理诊断报告", "病理報告", "病理诊断", "病理報告單", "细胞学", "細胞學", "基因检测报告", "基因檢測報告", "Pathology"]),
        (.labReport, ["检验报告", "檢驗報告", "化验单", "化驗單", "血气分析", "血氣分析", "累积报告", "Laboratory"]),
        (.imagingReport, ["影像学检查报告", "影像學檢查報告", "CT报告", "MRI报告", "超声检查报告", "放射学报告", "影像报告", "Imaging", "PET-CT"]),
        (.orders, ["医嘱单", "醫囑單"]),
        (.consent, ["知情同意书", "知情同意書"]),
        (.nursing, ["护理记录", "護理記錄"]),
    ]

    static func squeeze(_ s: String) -> String {
        s.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "\u{3000}", with: "")
    }

    /// The page's title kind from its first lines (short lines only: a heading, not a sentence that mentions it).
    public static func titleKind(_ topLines: [String]) -> PageTitleKind? {
        for raw in topLines.prefix(5) {
            let l = squeeze(raw)
            guard !l.isEmpty, l.count <= 40, !l.contains("：") || l.count <= 14 else { continue }
            for (kind, words) in titleKeywords where words.contains(where: { l.localizedCaseInsensitiveContains($0) }) { return kind }
        }
        return nil
    }

    /// Document kind from the page titles: a chart (病案首页, or admission + discharge, or ≥ 3 kinds of clinical notes)
    /// is an inpatient record; otherwise the most frequent title (clinical notes before reports when tied).
    public static func kind(titles: [PageTitleKind], fallbackText: String) -> DocumentKind {
        let set = Set(titles)
        let notes: Set<PageTitleKind> = [.admissionNote, .progressNote, .dischargeSummary, .operativeNote, .anesthesiaRecord]
        if set.contains(.frontPage) || (set.contains(.admissionNote) && set.contains(.dischargeSummary)) || set.intersection(notes).count >= 3 {
            return .inpatientRecord
        }
        let map: [PageTitleKind: DocumentKind] = [
            .admissionNote: .admissionNote, .progressNote: .progressNote, .dischargeSummary: .dischargeSummary,
            .operativeNote: .operativeNote, .anesthesiaRecord: .operativeNote, .pathologyReport: .pathologyReport,
            .labReport: .labReport, .imagingReport: .imagingReport,
        ]
        let priority: [DocumentKind] = [.dischargeSummary, .admissionNote, .operativeNote, .progressNote, .pathologyReport,
                                        .imagingReport, .labReport]
        var counts: [DocumentKind: Int] = [:]
        for t in titles { if let k = map[t] { counts[k, default: 0] += 1 } }
        if let best = counts.max(by: { a, b in
            a.value != b.value ? a.value < b.value : (priority.firstIndex(of: a.key) ?? 99) > (priority.firstIndex(of: b.key) ?? 99)
        }) {
            return best.key
        }
        return fallbackText.isEmpty ? .other : RuleEngine.detectKind(fallbackText)
    }

    /// Kind of a whole PDF from its pages (lines per page).
    public static func kind(pages: [[String]]) -> DocumentKind {
        let titles = pages.compactMap { lines in
            titleKind(Array(lines.lazy.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.prefix(AdmissionSplitter.headerLines)))
        }
        return kind(titles: titles, fallbackText: pages.map { $0.joined(separator: "\n") }.joined(separator: "\n"))
    }
}
