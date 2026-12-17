// OiOi Cohort Atlas · b19 原图定位 (proposal-b14-fixes.md B, 优化建议 v2 #1 #2 #8).
//
// A value the model returns carries no coordinates. After extraction the value is looked up again in the page's text
// layer / OCR cells and given the place it was printed, so the 核对卡 can show the original page with that spot
// highlighted. The rule is strict on purpose — a wrong highlight is worse than none:
//   • the number must be printed (same value; censored / titre literals compared by comparator and number);
//   • a label of the item (field label, dictionary name / abbreviation / synonyms, standard chart shorthand T P R BP)
//     must stand right before it on the same line (only spaces and ：: = between, never another number), or head the
//     grid column the number sits in (生命体征单: 体温(℃) over 36.6 / 36.7 …);
//   • a number found without its label is NOT located: the card then shows the whole page and says
//     "未在原文定位到，请看整页" instead of drawing a guessed box.
// ValueConsistency compares what is printed in the highlighted spot with the extracted value (unit conversion
// included); a mismatch turns the card yellow and shows both, and the value cannot be taken over with one tap.
// Pure Swift, tested on Linux (B19Tests) and measured on the synthetic report set (SyntheticLocateTests).

import Foundation

/// Where a value was found on the original page.
public struct SourceLocation: Codable, Sendable, Hashable {
    public enum Basis: String, Codable, Sendable { case sameLine, columnHeader, storedBox }
    public var page: Int
    /// Label + value (the spot to highlight), normalised to the page.
    public var box: SourceBox
    /// The whole printed line (or table row) around it.
    public var lineBox: SourceBox?
    /// The printed line as read (text layer / OCR).
    public var lineText: String
    /// The printed number token as read ("<0.50", "91.3").
    public var printed: String
    public var basis: Basis

    public init(page: Int, box: SourceBox, lineBox: SourceBox?, lineText: String, printed: String, basis: Basis) {
        self.page = page; self.box = box; self.lineBox = lineBox; self.lineText = lineText; self.printed = printed; self.basis = basis
    }
}

/// What to look for: the value (one or more literals — the extracted one, and the same value in another unit) and
/// the item's labels.
public struct LocateQuery: Sendable, Hashable {
    public var values: [String]
    public var labels: [String]
    /// Page the value is known to be on (search it first; nil = every page).
    public var preferPage: Int?
    /// Second number of a pair printed as "130/63" (diastolic pressure): the label stands before the first number.
    public var pairSecond: Bool

    public init(values: [String], labels: [String], preferPage: Int? = nil, pairSecond: Bool = false) {
        self.values = values; self.labels = labels; self.preferPage = preferPage; self.pairSecond = pairSecond
    }
}

public enum SourceLocator {
    // MARK: labels

    /// Chart shorthand that the dictionary's synonyms leave out on purpose (a bare "P" / "R" would wrongly match a lab
    /// name during import), used here only next to a number: 体温 T · 脉搏 P · 呼吸 R · 血压 BP.
    static let shorthand: [Int: [String]] = [
        910001: ["T", "Tmax", "体温", "體溫"],
        910002: ["P", "HR", "脉搏", "脈搏", "心率"],
        910003: ["R", "RR", "呼吸", "呼吸频率"],
        910004: ["BP", "血压", "血壓"],
        910005: ["BP", "血压", "血壓"],
    ]

    /// Labels of a dictionary item (Chinese and English name, abbreviation, synonyms, chart shorthand).
    public static func labels(itemId: Int?, dictionary: LabDictionary = .builtIn) -> [String] {
        guard let id = itemId else { return [] }
        var out: [String] = shorthand[id] ?? []
        if let it = dictionary.item(id: id) { out += [it.nameZh, it.name, it.abbreviation] + it.synonyms }
        return clean(out)
    }

    /// Labels of a research variable: its labels in every language plus those of its lab / observation item.
    public static func labels(field f: FieldDefinition, dictionary: LabDictionary = .builtIn) -> [String] {
        clean([f.label, f.labelEn] + Array(f.labels.values) + labels(itemId: f.labItemId, dictionary: dictionary))
    }

    /// Diastolic pressure is the second number of "130/63".
    public static func isPairSecond(itemId: Int?) -> Bool { itemId == 910005 }

    public static func clean(_ labels: [String]) -> [String] {
        var seen = Set<String>(), out: [String] = []
        for l in labels {
            // "体温(℃)" → also "体温": the unit in brackets is part of a header, not of the name.
            let base = l.replacingOccurrences(of: #"[(（][^)）]*[)）]$"#, with: "", options: .regularExpression)
            for c in [l, base] {
                let k = compactKey(c)
                guard !k.isEmpty, seen.insert(k).inserted else { continue }
                out.append(c)
            }
        }
        return out
    }

    // MARK: text helpers

    /// Half-width, lower-case, glyph-folded, spaces removed (index-free key for label matching).
    static func compactKey(_ s: String) -> String {
        TextNorm.simplifiedGlyphs(TextNorm.halfWidth(s)).lowercased().replacingOccurrences(of: "µ", with: "μ")
            .filter { !$0.isWhitespace }
    }

    /// A line as characters with a compact (no-space, normalised) copy and the map back to positions.
    struct Folded {
        let chars: [Character]
        let compact: [Character]
        let map: [Int]          // compact index → chars index
        init(_ s: String) {
            let c = Array(s)
            chars = c
            var comp: [Character] = [], m: [Int] = []
            for (i, ch) in c.enumerated() where !ch.isWhitespace {
                let n = compactKey(String(ch))
                for x in n { comp.append(x); m.append(i) }
            }
            compact = comp; map = m
        }
    }

    /// A number printed in a line: its character range, value and comparator.
    struct NumberToken: Hashable {
        var start: Int, end: Int          // chars indices, end exclusive
        var value: Double
        var comparator: ValueComparator
        var literal: String
    }

    static let numberPattern = try! NSRegularExpression(pattern: #"(<=|>=|≤|≥|≦|≧|<|>|＜|＞)?\s*(\d+(?:\.\d+)?)"#)

    /// Numbers of a line, leaving out the parts of dates, times, ranges ("0-5", "3.5~5.5") and row numbers glued to a
    /// longer number. "130/63" gives both numbers.
    static func numbers(in s: String) -> [NumberToken] {
        let chars = Array(s)
        let ns = s as NSString
        var out: [NumberToken] = []
        // NSString UTF-16 offsets → Character offsets.
        var utf16ToChar: [Int] = []
        utf16ToChar.reserveCapacity(ns.length + 1)
        for (i, ch) in chars.enumerated() { for _ in 0..<String(ch).utf16.count { utf16ToChar.append(i) } }
        utf16ToChar.append(chars.count)
        for m in numberPattern.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            let numR = m.range(at: 2)
            let start = utf16ToChar[m.range.location], end = utf16ToChar[numR.location + numR.length]
            let numStart = utf16ToChar[numR.location]
            func at(_ i: Int) -> Character? { i >= 0 && i < chars.count ? chars[i] : nil }
            let before = at(numStart - 1), before2 = at(numStart - 2)
            let after = at(end), after2 = at(end + 1)
            // Part of a date / time / range: "2025-04-28", "0-5", "3.5~5.5", "09-16"; a clock time "10:20" (but not the
            // value after a coded label: "CA125:71.0", "CYFRA21-1:9.24").
            let digits = numR.length
            let isInt = !ns.substring(with: numR).contains(".")
            if let b = before, "-~～".contains(b), before2?.isNumber == true { continue }
            if let a = after, "-~～".contains(a), after2?.isNumber == true { continue }
            if let b = before, ":：".contains(b), before2?.isNumber == true, isInt, digits == 2 { continue }
            if let a = after, ":：".contains(a), after2?.isNumber == true, isInt, digits <= 2 { continue }
            if let a = after, "年月日时時分".contains(a) { continue }
            if let b = before, "年月".contains(b) { continue }
            // Glued to letters that make it part of a code ("CA125", "CYFRA21") is handled by the label skip.
            guard let v = Double(ns.substring(with: numR)) else { continue }
            var comp = ValueComparator.eq
            if m.range(at: 1).location != NSNotFound { comp = ValueComparator.parse(ns.substring(with: m.range(at: 1))) ?? .eq }
            out.append(NumberToken(start: comp == .eq ? numStart : start, end: end, value: v, comparator: comp,
                                   literal: String(chars[(comp == .eq ? numStart : start)..<end])))
        }
        return out
    }

    /// Target numbers of a query (comparator, value); qualitative literals give none.
    static func targets(_ values: [String]) -> [(ValueComparator, Double)] {
        var out: [(ValueComparator, Double)] = []
        for raw in values {
            let p = ResultValueParser.parse(raw)
            if let v = p.value, p.kind == .numeric || p.kind == .censored || p.kind == .titer { out.append((p.comparator, v)) }
            else if let v = Num.parse(raw) { out.append((.eq, v)) }
        }
        return out
    }

    static func same(_ a: Double, _ b: Double) -> Bool { abs(a - b) <= max(1e-9, abs(b) * 1e-9) }

    // MARK: locate

    struct Candidate {
        var page: Int
        var order: Int
        var score: Int
        var location: SourceLocation
    }

    /// Find the value on the pages. Nil when no printed number with that value has a label of the item right before
    /// it (same line) or above it (grid column header).
    public static func locate(_ q: LocateQuery, pages: [PageText]) -> SourceLocation? {
        let tg = targets(q.values)
        guard !tg.isEmpty else { return nil }
        let labelKeys = q.labels.map(compactKey).filter { !$0.isEmpty }
        guard !labelKeys.isEmpty else { return nil }
        var best: Candidate?
        var order = 0
        for page in pages {
            let lines = page.lines
            for (li, line) in lines.enumerated() {
                order += 1
                let folded = Folded(line.text)
                let nums = numbers(in: line.text)
                guard nums.contains(where: { n in tg.contains { same($0.1, n.value) } }) else { continue }
                let labelHits = labelOccurrences(folded, keys: labelKeys)
                for n in nums where tg.contains(where: { same($0.1, n.value) }) {
                    // A number inside a label occurrence ("CA125", "CYFRA21-1") is part of the name.
                    if labelHits.contains(where: { $0.start < n.end && n.start < $0.end }) { continue }
                    // "130/63": the first number is the systolic, the second the diastolic pressure.
                    let chars = folded.chars
                    let firstOfPair = n.end + 1 < chars.count && chars[n.end] == "/" && chars[n.end + 1].isNumber
                    let secondOfPair = n.start >= 2 && chars[n.start - 1] == "/" && chars[n.start - 2].isNumber
                    if q.pairSecond ? firstOfPair : secondOfPair { continue }
                    var basis: SourceLocation.Basis?
                    var labelRange: (start: Int, end: Int)?
                    if let hit = sameLineLabel(folded, number: n, labels: labelHits, numbers: nums, pairSecond: q.pairSecond) {
                        basis = .sameLine; labelRange = hit
                    } else if columnHeaderMatches(lines: lines, lineIndex: li, line: line, number: n, labelKeys: labelKeys) {
                        basis = .columnHeader
                    }
                    guard let b = basis else { continue }
                    let comparatorOK = tg.contains { same($0.1, n.value) && $0.0 == n.comparator }
                    let score = (page.page == q.preferPage ? 100 : 0) + (b == .sameLine ? 10 : 5) + (comparatorOK ? 2 : 0)
                    let box = highlightBox(line: line, number: n, label: labelRange)
                    let loc = SourceLocation(page: page.page, box: box, lineBox: line.box, lineText: line.text, printed: n.literal, basis: b)
                    if best == nil || score > best!.score { best = Candidate(page: page.page, order: order, score: score, location: loc) }
                }
            }
        }
        return best?.location
    }

    /// Where the item's labels occur in a line (chars ranges). Short ASCII labels (T, P, R, BP, HR) count only as a
    /// whole word: not glued to other letters on either side ("CT", "TP", "Rivalta" are not "T" / "P" / "R").
    static func labelOccurrences(_ f: Folded, keys: [String]) -> [(start: Int, end: Int, key: String)] {
        var out: [(Int, Int, String)] = []
        let comp = f.compact
        guard !comp.isEmpty else { return [] }
        for key in keys {
            let k = Array(key)
            guard k.count <= comp.count else { continue }
            let asciiShort = k.count <= 4 && k.allSatisfy { $0.isASCII && ($0.isLetter || $0 == "%") }
            var i = 0
            while i + k.count <= comp.count {
                if Array(comp[i..<(i + k.count)]) == k {
                    let s = f.map[i], e = f.map[i + k.count - 1] + 1
                    var ok = true
                    if asciiShort {
                        let before: Character? = s > 0 ? f.chars[s - 1] : nil
                        let after: Character? = e < f.chars.count ? f.chars[e] : nil
                        if let b = before, b.isASCII, b.isLetter { ok = false }
                        if let a = after, a.isASCII, a.isLetter { ok = false }
                    }
                    if ok { out.append((s, e, key)) }
                    i += 1
                } else { i += 1 }
            }
        }
        return out.map { (start: $0.0, end: $0.1, key: $0.2) }
    }

    /// The label right before the number on the same line: between them only spaces, ：: = （ and a unit-free gap of at
    /// most 6 characters (e.g. "癌胚抗原 CEA 1.04", "胸水ADA91.3", "ESR 92", "CA125:71.0", "入院时体温38.5"), and no other
    /// number. For a pair's second number ("BP 130/63") the gap is the first number and "/".
    static func sameLineLabel(_ f: Folded, number n: NumberToken, labels: [(start: Int, end: Int, key: String)],
                              numbers: [NumberToken], pairSecond: Bool) -> (start: Int, end: Int)? {
        let before = labels.filter { $0.end <= n.start }
        // The nearest label first (the longest one when two end at the same place).
        let sorted = before.sorted { a, b in a.end != b.end ? a.end > b.end : (a.end - a.start) > (b.end - b.start) }
        for l in sorted {
            let gap = String(f.chars[l.end..<n.start])
            let numbersBetween = numbers.filter { $0.start >= l.end && $0.end <= n.start }
            if pairSecond {
                guard numbersBetween.count == 1, let first = numbersBetween.first else { continue }
                let around = String(f.chars[l.end..<first.start]) + "|" + String(f.chars[first.end..<n.start])
                let parts = around.split(separator: "|", omittingEmptySubsequences: false)
                guard parts.count == 2, isLabelGap(String(parts[0])), parts[1].trimmingCharacters(in: .whitespaces) == "/" else { continue }
                return (l.start, n.end)
            }
            // Digits inside an item code between the name and its value ("细胞角蛋白19片段 CYFRA21-1 101.50",
            // "糖类抗原125 CA125 1884.0", "淋巴细胞绝对值(LYMPH#) 2.71") are part of the code, not another value.
            let realBetween = numbersBetween.filter { !isInCode(f.chars, $0) }
            guard realBetween.isEmpty, isLabelGap(withoutCodes(gap)) else { continue }
            return (l.start, n.end)
        }
        return nil
    }

    /// A number glued to the letters of an item code ("CYFRA21-1", "CA125", "CA19-9", "LYMPH#").
    static func isInCode(_ chars: [Character], _ n: NumberToken) -> Bool {
        guard n.comparator == .eq else { return false }
        var i = n.start - 1
        // Walk back over the code: digits, "-", letters; it must start with an ASCII letter right before a digit run.
        while i >= 0, chars[i].isASCII, chars[i].isNumber || chars[i] == "-" { i -= 1 }
        return i >= 0 && chars[i].isASCII && chars[i].isLetter
    }

    /// The gap with item codes removed (ASCII words that start with a letter: "CYFRA21-1", "(LYMPH#)", "CA125").
    static func withoutCodes(_ gap: String) -> String {
        gap.replacingOccurrences(of: #"[(（]?[A-Za-z][A-Za-z0-9#%+\-]*[)）]?"#, with: " ", options: .regularExpression)
    }

    /// Text allowed between a label and its number.
    static func isLabelGap(_ gap: String) -> Bool {
        let g = TextNorm.halfWidth(gap)
        if g.contains(where: { $0.isNumber }) { return false }
        let stripped = g.filter { !" :：=\t（(".contains($0) }
        // A short qualifier is allowed ("测定", "定量", "值"), not a clause.
        return stripped.count <= 6 && !stripped.contains("，") && !stripped.contains(",") && !stripped.contains("。")
            && !stripped.contains("；") && !stripped.contains(";")
    }

    /// Grid table: the cell above the number's cell (same column) that is not a number is the column header; it must
    /// carry a label of the item. Needs cell boxes (OCR fragments / text-layer word runs).
    static func columnHeaderMatches(lines: [TextLine], lineIndex: Int, line: TextLine, number n: NumberToken, labelKeys: [String]) -> Bool {
        // The number's own horizontal extent (a fragment may hold several cells: "09-16 10:00 36.6").
        let own = highlightBox(line: line, number: n, label: nil)
        guard line.fragments?.isEmpty == false else { return false }
        let x0 = own.x, x1 = own.x + own.width
        var i = lineIndex - 1
        var steps = 0
        while i >= 0 && steps < 80 {
            defer { i -= 1; steps += 1 }
            guard let frs = lines[i].fragments else { return false }
            // The cell of this row in the same column (largest horizontal overlap).
            let over = frs.map { f -> (TextFragment, Double) in
                let o = min(x1, f.box.x + f.box.width) - max(x0, f.box.x)
                return (f, o / max(0.001, min(x1 - x0, f.box.width)))
            }.filter { $0.1 > 0.3 }.max { $0.1 < $1.1 }
            guard let (above, _) = over else { continue }
            let t = above.text.trimmingCharacters(in: .whitespaces)
            let isNumberCell = t.range(of: #"^[<>≤≥]?\s*\d+(\.\d+)?(/\d+(\.\d+)?)?\s*[↑↓HL]?$"#, options: .regularExpression) != nil
                || t.range(of: #"^[\d\s:：.\-/~]+$"#, options: .regularExpression) != nil
            if isNumberCell { continue }
            let k = compactKey(t)
            return labelKeys.contains { k.contains($0) }
        }
        return false
    }

    /// The fragment of a line that holds a number (by text position).
    static func fragment(of n: NumberToken, in line: TextLine) -> TextFragment? {
        guard let frs = line.fragments, !frs.isEmpty else { return nil }
        let target = n.literal.filter { !$0.isWhitespace }
        // Walk the line text fragment by fragment (RowAssembler joins them with one or two spaces).
        let chars = Array(line.text)
        var pos = 0
        for f in frs {
            let t = Array(f.text.trimmingCharacters(in: .whitespaces))
            // Find this fragment's text from `pos`.
            var found = -1
            var i = pos
            while i + t.count <= chars.count {
                if Array(chars[i..<(i + t.count)]) == t { found = i; break }
                i += 1
            }
            guard found >= 0 else { continue }
            let s = found, e = found + t.count
            if n.start >= s && n.end <= e { return f }
            pos = e
        }
        return frs.first { $0.text.filter { !$0.isWhitespace }.contains(target) }
    }

    /// The spot to highlight: label + number when they share a fragment / line, else the number's own cell (plus the
    /// label cell when that is a different cell of the same row). Within one fragment the span is estimated from the
    /// characters' widths (CJK ≈ 1 em, Latin and digits ≈ 0.55 em).
    static func highlightBox(line: TextLine, number n: NumberToken, label: (start: Int, end: Int)?) -> SourceBox {
        let lineBox = line.box ?? SourceBox(x: 0, y: 0, width: 1, height: 0.02)
        guard let frs = line.fragments, !frs.isEmpty else {
            return span(in: lineBox, text: line.text, start: label?.start ?? n.start, end: n.end)
        }
        // Map text positions to fragments.
        let chars = Array(line.text)
        var cells: [(f: TextFragment, s: Int, e: Int)] = []
        var pos = 0
        for f in frs {
            let t = Array(f.text.trimmingCharacters(in: .whitespaces))
            var i = pos, found = -1
            while i + t.count <= chars.count { if Array(chars[i..<(i + t.count)]) == t { found = i; break }; i += 1 }
            guard found >= 0 else { continue }
            cells.append((f, found, found + t.count)); pos = found + t.count
        }
        func cellBox(_ a: Int, _ b: Int) -> SourceBox? {
            guard let c = cells.first(where: { a >= $0.s && a < $0.e }) else { return nil }
            return span(in: c.f.box, text: String(chars[c.s..<c.e]), start: a - c.s, end: min(b, c.e) - c.s)
        }
        guard let numBox = cellBox(n.start, n.end) else { return lineBox }
        guard let l = label, let labBox = cellBox(l.start, l.end) else { return numBox }
        return union(labBox, numBox)
    }

    static func width(_ c: Character) -> Double {
        guard let u = c.unicodeScalars.first?.value else { return 1 }
        return u < 0x2E80 ? 0.55 : 1
    }

    /// Horizontal sub-span [start, end) of a box holding `text`.
    static func span(in box: SourceBox, text: String, start: Int, end: Int) -> SourceBox {
        let chars = Array(text)
        guard !chars.isEmpty, start < end, end <= chars.count else { return box }
        let w = chars.map(width)
        let total = w.reduce(0, +)
        guard total > 0 else { return box }
        let a = w[0..<start].reduce(0, +) / total, b = w[0..<end].reduce(0, +) / total
        let pad = (box.width / total) * 0.3
        let x0 = max(box.x, box.x + box.width * a - pad), x1 = min(box.x + box.width, box.x + box.width * b + pad)
        return SourceBox(x: x0, y: box.y, width: max(0.002, x1 - x0), height: box.height)
    }

    static func union(_ a: SourceBox, _ b: SourceBox) -> SourceBox {
        let x0 = min(a.x, b.x), y0 = min(a.y, b.y)
        let x1 = max(a.x + a.width, b.x + b.width), y1 = max(a.y + a.height, b.y + b.height)
        return SourceBox(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    /// The printed line that holds a stored box (a rule-read row): the line whose box overlaps it most.
    public static func line(at box: SourceBox, page: Int, pages: [PageText]) -> TextLine? {
        guard let p = pages.first(where: { $0.page == page }) else { return nil }
        func overlap(_ l: TextLine) -> Double {
            guard let b = l.box else { return 0 }
            let w = min(b.x + b.width, box.x + box.width) - max(b.x, box.x)
            let h = min(b.y + b.height, box.y + box.height) - max(b.y, box.y)
            return w > 0 && h > 0 ? w * h : 0
        }
        return p.lines.max { overlap($0) < overlap($1) }.flatMap { overlap($0) > 0 ? $0 : nil }
    }
}

// MARK: - consistency (优化建议 v2 #2)

/// What is printed at the highlighted spot compared with the extracted value.
public struct ValueConsistency: Sendable, Hashable {
    public enum State: String, Sendable, Hashable {
        /// Same number (and comparator).
        case same
        /// Same quantity in another unit (e.g. printed 7.2 mmol/L, stored 130 mg/dL).
        case sameAfterConversion
        /// Different: show both, no one-tap 采用.
        case differs
        /// Nothing printed to compare with (no location, or a qualitative value).
        case unknown
    }
    public var state: State
    /// The printed literal ("1.O4", "<0.50").
    public var printed: String
    public var printedUnit: String

    public init(state: State, printed: String = "", printedUnit: String = "") {
        self.state = state; self.printed = printed; self.printedUnit = printedUnit
    }

    public var isConsistent: Bool { state == .same || state == .sameAfterConversion }

    /// Compare an extracted value (+ its unit) with the printed literal (+ the unit printed next to it).
    /// `printed` is a result literal ("12.3↑", "<0.5"); `printedUnit` may be empty (then the units are assumed equal).
    public static func check(extracted: String, unit: String, printed: String, printedUnit: String, itemId: Int? = nil) -> ValueConsistency {
        let p = ResultValueParser.parse(printed)
        let e = ResultValueParser.parse(extracted)
        guard !printed.trimmingCharacters(in: .whitespaces).isEmpty else { return ValueConsistency(state: .unknown) }
        // Qualitative: compare the words.
        if p.value == nil || e.value == nil {
            if p.value == nil && e.value == nil {
                let same = TextNorm.key(p.valueText) == TextNorm.key(e.valueText)
                return ValueConsistency(state: same ? .same : .differs, printed: printed, printedUnit: printedUnit)
            }
            return ValueConsistency(state: .differs, printed: printed, printedUnit: printedUnit)
        }
        let pv = p.value!, ev = e.value!
        if SourceLocator.same(pv, ev) && p.comparator == e.comparator { return ValueConsistency(state: .same, printed: printed, printedUnit: printedUnit) }
        if !printedUnit.isEmpty, !unit.isEmpty, Units.normalize(printedUnit) != Units.normalize(unit),
           let c = Units.convert(pv, from: printedUnit, to: unit, itemId: itemId), abs(c - ev) <= max(0.01, abs(ev) * 0.005),
           p.comparator == e.comparator {
            return ValueConsistency(state: .sameAfterConversion, printed: printed, printedUnit: printedUnit)
        }
        return ValueConsistency(state: .differs, printed: printed, printedUnit: printedUnit)
    }

    /// The unit printed right after a number in a line ("91.3u/L↑" → "u/L"), or "" when none.
    public static func unitAfter(_ literal: String, in line: String) -> String {
        guard let r = line.range(of: literal) else { return "" }
        let rest = line[r.upperBound...].drop { $0 == " " }
        let m = rest.prefix { !$0.isWhitespace && !"，,；;。)）↑↓".contains($0) }
        let u = String(m)
        return u.range(of: #"^[A-Za-zμµ%‰×*℃°/^0-9\.]+$"#, options: .regularExpression) != nil && u.contains(where: { $0.isLetter || "%℃°".contains($0) }) ? u : ""
    }
}

// MARK: - where a value came from (核对卡 来源标签)

/// The source tag a card shows: 规则 / 大模型 (with its confidence) / 导入 / 手动 / 派生.
public enum SourceTag: String, Sendable, Hashable {
    case rule, model, imported, manual, derived

    public static func of(_ m: ExtractionMethod) -> SourceTag {
        switch m {
        case .rule: .rule
        case .model: .model
        case .import: .imported
        case .manual: .manual
        case .derived: .derived
        }
    }

    /// A research value: from its source fact when it has one, else by how it was collected (a model answer is
    /// `.extracted` with no fact; rule-read fields carry the rule engine's version in `updatedBy`).
    public static func of(_ v: FieldValue, fact: ExtractionMethod?) -> SourceTag {
        if v.derivedByRuleKey != nil { return .derived }
        if let m = fact { return of(m) }
        switch v.origin {
        case .extracted: return v.updatedBy.hasPrefix(RuleFieldFiller.version) ? .rule : .model
        case .imported: return .imported
        case .derived: return .derived
        default: return .manual
        }
    }
}
