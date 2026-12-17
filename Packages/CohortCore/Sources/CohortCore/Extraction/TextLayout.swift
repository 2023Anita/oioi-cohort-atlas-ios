// OiOi Cohort Atlas · page text model shared by PDFKit, Vision OCR and the extraction engines.
// OCR returns loose fragments (one per table cell); lab reports are tables, so fragments are first
// re-assembled into rows by vertical overlap and sorted left → right. This is pure geometry and is
// tested on Linux; the app only converts Vision / PDFKit boxes to top-left normalised coordinates.

import Foundation

public struct TextFragment: Sendable, Hashable {
    public var text: String
    /// Normalised to the page, origin top-left.
    public var box: SourceBox
    public var confidence: Double
    public init(text: String, box: SourceBox, confidence: Double = 1) {
        self.text = text; self.box = box; self.confidence = confidence
    }
}

public struct TextLine: Sendable, Hashable {
    public var text: String
    public var page: Int
    public var box: SourceBox?
    /// Lowest OCR confidence of the fragments on this line (1 for a PDF text layer).
    public var confidence: Double
    /// b19: the cells / words the line was assembled from (OCR fragments, PDF text-layer word runs), left → right, when
    /// known. SourceLocator uses them to put a value's highlight on its own cell and to read a grid's column header.
    public var fragments: [TextFragment]?
    public init(text: String, page: Int, box: SourceBox? = nil, confidence: Double = 1, fragments: [TextFragment]? = nil) {
        self.text = text; self.page = page; self.box = box; self.confidence = confidence; self.fragments = fragments
    }
}

public struct PageText: Sendable, Hashable {
    public var page: Int
    public var lines: [TextLine]
    public var source: TextSource
    public init(page: Int, lines: [TextLine], source: TextSource) {
        self.page = page; self.lines = lines; self.source = source
    }
    public var text: String { lines.map(\.text).joined(separator: "\n") }

    /// Lines from plain text (PDF text layer without geometry, tests, pasted text).
    public static func plain(_ text: String, page: Int = 1, source: TextSource = .pdfText) -> PageText {
        let lines = text.split(whereSeparator: \.isNewline).map { TextLine(text: String($0), page: page) }
        return PageText(page: page, lines: lines, source: source)
    }
}

public enum RowAssembler {
    /// Group fragments into rows. Two fragments share a row when their vertical centres are closer than
    /// half the median fragment height. Gaps wider than ~2 median character widths become two spaces, so
    /// "癌胚抗原  12.3" keeps the column break the parser relies on.
    ///
    /// Multi-column tables (long panels such as a blood count or chemistry printed as 2–4 side-by-side blocks, each
    /// with its own "No / 项目 / 结果 / 单位 / 参考值" header) are split where each further header copy starts
    /// (`columnSplits`): every row of the table becomes one line per block, and the blocks are emitted one after
    /// the other, in reading order. A fragment that crosses a split (a footer such as "采样时间：… 报告时间：…") ends
    /// the table.
    public static func rows(_ fragments: [TextFragment], page: Int) -> [TextLine] {
        let frags = fragments.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !frags.isEmpty else { return [] }
        let groups = rowGroups(frags)
        let splits = columnSplits(groups)
        guard !splits.isEmpty else { return groups.map { line($0, page: page) } }

        // Multi-column tables (2, 3 … side-by-side copies of the same header, b8): every row becomes one line per
        // column; column 1 is emitted row by row, then column 2, column 3 … in reading order.
        var out: [TextLine] = []
        var pending: [[TextLine]] = []
        var active: [Double]?
        func flush() { for col in pending { out += col }; pending = []; active = nil }
        for (i, g) in groups.enumerated() {
            if let s = splits[i] { flush(); active = s; pending = Array(repeating: [], count: s.count) }
            guard let s = active else { out.append(line(g, page: page)); continue }
            // A fragment across a split, or a "label：value" footer line, ends the multi-column region.
            let crosses = g.contains { f in s.contains { f.box.x < $0 - 0.005 && f.box.x + f.box.width > $0 + 0.005 } }
            if crosses || g.contains(where: { $0.text.contains("：") || $0.text.contains(":") }) {
                flush(); out.append(line(g, page: page)); continue
            }
            var cols = Array(repeating: [TextFragment](), count: s.count + 1)
            for f in g {
                let c = f.box.x + f.box.width / 2
                cols[s.filter { c >= $0 }.count].append(f)
            }
            if !cols[0].isEmpty { out.append(line(cols[0], page: page)) }
            for j in 1..<cols.count where !cols[j].isEmpty { pending[j - 1].append(line(cols[j], page: page)) }
        }
        flush()
        return out
    }

    static func rowGroups(_ frags: [TextFragment]) -> [[TextFragment]] {
        let heights = frags.map(\.box.height).sorted()
        let medianH = max(heights[heights.count / 2], 0.002)
        let sorted = frags.sorted { ($0.box.y + $0.box.height / 2) < ($1.box.y + $1.box.height / 2) }
        var groups: [[TextFragment]] = []
        var currentCenter: Double = -1
        for f in sorted {
            let c = f.box.y + f.box.height / 2
            if groups.isEmpty || abs(c - currentCenter) > medianH * 0.5 {
                groups.append([f])
                currentCenter = c
            } else {
                groups[groups.count - 1].append(f)
                let g = groups[groups.count - 1]
                currentCenter = g.map { $0.box.y + $0.box.height / 2 }.reduce(0, +) / Double(g.count)
            }
        }
        return groups.map { $0.sorted { $0.box.x < $1.box.x } }
    }

    /// Header words of a lab table, compared after `TextNorm.key` (several may be glued: "结果单位").
    static let tableHeaderWords = ["no", "序号", "序號", "项目", "項目", "项目名称", "項目名稱", "检验项目", "檢驗項目", "结果", "結果",
                                   "单位", "單位", "参考值", "參考值", "参考范围", "參考範圍", "参考区间", "參考區間", "提示",
                                   "item", "test", "result", "unit", "reference", "flag"]

    static func headerKind(_ t: String) -> Int? {
        let k = TextNorm.key(t)
        guard !k.isEmpty else { return nil }
        if ["no", "序号", "序號", "no."].contains(k) { return 0 }
        if k.hasPrefix("项目") || k.hasPrefix("項目") || k.hasPrefix("检验项目") || k.hasPrefix("檢驗項目") || k == "item" || k == "test" { return 1 }
        if k.hasPrefix("结果") || k.hasPrefix("結果") || k == "result" { return 2 }
        return tableHeaderWords.contains(where: { k == TextNorm.key($0) }) ? 3 : nil
    }

    /// Row index → split x for rows that are the header of a two-column table: the same header word (No / 项目 /
    /// 结果) appears twice, the second copy at least 0.2 page widths right of the first. The split sits just left
    /// of the second copy's first column. Without any such header on the page (an OCR that lost it) a split is
    /// still found when ≥ 3 consecutive rows carry a row number at the same two x positions, as long panels do.
    static func columnSplits(_ groups: [[TextFragment]]) -> [Int: [Double]] {
        var out: [Int: [Double]] = [:]
        for (i, g) in groups.enumerated() where g.count >= 4 {
            let kinds = g.map { headerKind($0.text) }
            guard kinds.filter({ $0 != nil }).count * 4 >= g.count * 3 else { continue }
            for kind in [0, 1, 2] {
                let xs = zip(g, kinds).filter { $0.1 == kind }.map(\.0.box.x)
                // 2 … 4 copies of the header, evenly far apart (each column at least 0.18 page widths wide).
                guard xs.count >= 2, xs.count <= 4, zip(xs, xs.dropFirst()).allSatisfy({ $1 - $0 > 0.18 }) else { continue }
                var bounds = [-Double.infinity] + xs.dropFirst().map { $0 - 0.001 } + [Double.infinity]
                let parts = (0..<xs.count).map { c in g.filter { $0.box.x >= bounds[c] && $0.box.x < bounds[c + 1] } }
                let counts = parts.map(\.count)
                guard (counts.max() ?? 0) - (counts.min() ?? 0) <= 1 else { continue }
                var cuts: [Double] = []
                for c in 1..<parts.count {
                    let rightStart = parts[c].map(\.box.x).min() ?? xs[c]
                    let leftEdge = parts[c - 1].map { $0.box.x + $0.box.width }.max() ?? rightStart
                    cuts.append(max(leftEdge, rightStart - 0.006))
                }
                out[i] = cuts
                break
            }
        }
        guard out.isEmpty else { return out }
        // Header-less fallback: row numbers at two x positions on consecutive rows. Both numbers must be followed by
        // an item name, and both must count up by one from row to row (a two-digit result is not a row number).
        func rowNumbers(_ g: [TextFragment]) -> [(x: Double, n: Int)] {
            var r: [(Double, Int)] = []
            for (j, f) in g.enumerated() {
                let t = f.text.trimmingCharacters(in: .whitespaces)
                guard t.range(of: #"^\d{1,2}$"#, options: .regularExpression) != nil, let n = Int(t), j + 1 < g.count,
                      g[j + 1].text.range(of: #"^[\p{Han}A-Za-z]"#, options: .regularExpression) != nil else { continue }
                r.append((f.box.x, n))
            }
            return r
        }
        var runStart: Int?, runLen = 0, last: [(x: Double, n: Int)] = []
        func close() {
            if let st = runStart, runLen >= 3 {
                let g = groups[st]
                let rightStart = last[1].x
                let leftEdge = g.filter { $0.box.x < rightStart - 0.001 }.map { $0.box.x + $0.box.width }.max() ?? rightStart
                out[st] = [max(leftEdge, rightStart - 0.006)]
            }
            runStart = nil; runLen = 0
        }
        for (i, g) in groups.enumerated() {
            let nums = rowNumbers(g)
            let ok = nums.count == 2 && abs(nums[0].x - (g.first?.box.x ?? -1)) < 0.001 && nums[1].x - nums[0].x > 0.25
            if ok, runStart != nil, abs(last[0].x - nums[0].x) < 0.01, abs(last[1].x - nums[1].x) < 0.01,
               nums[0].n == last[0].n + 1, nums[1].n == last[1].n + 1 {
                runLen += 1; last = nums
            } else {
                close()
                if ok { runStart = i; runLen = 1; last = nums }
            }
        }
        close()
        return out
    }

    static func line(_ row: [TextFragment], page: Int) -> TextLine {
        var text = ""
        var lastRight: Double?
        for f in row {
            let t = f.text.trimmingCharacters(in: .whitespaces)
            if let r = lastRight {
                let charW = f.box.width / Double(max(t.count, 1))
                text += (f.box.x - r) > max(charW * 2, 0.01) ? "  " : " "
            }
            text += t
            lastRight = f.box.x + f.box.width
        }
        let x0 = row.map(\.box.x).min()!, y0 = row.map(\.box.y).min()!
        let x1 = row.map { $0.box.x + $0.box.width }.max()!, y1 = row.map { $0.box.y + $0.box.height }.max()!
        return TextLine(text: text, page: page, box: SourceBox(x: x0, y: y0, width: x1 - x0, height: y1 - y0),
                        confidence: row.map(\.confidence).min() ?? 1, fragments: row)
    }
}
