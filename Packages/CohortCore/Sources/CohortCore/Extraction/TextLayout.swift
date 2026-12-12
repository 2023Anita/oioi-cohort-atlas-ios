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
    public init(text: String, page: Int, box: SourceBox? = nil, confidence: Double = 1) {
        self.text = text; self.page = page; self.box = box; self.confidence = confidence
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
    public static func rows(_ fragments: [TextFragment], page: Int) -> [TextLine] {
        let frags = fragments.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !frags.isEmpty else { return [] }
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
        return groups.map { g in
            let row = g.sorted { $0.box.x < $1.box.x }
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
                            confidence: row.map(\.confidence).min() ?? 1)
        }
    }
}
