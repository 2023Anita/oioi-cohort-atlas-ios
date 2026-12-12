// OiOi Cohort Atlas · RFC 4180 CSV reader / writer.
// Reader: quoted fields, doubled quotes, CRLF / LF / CR, UTF-8 BOM, auto-detect "," ";" or tab.
// Writer: quotes only when needed, CRLF line ends, optional UTF-8 BOM (Excel on Windows needs it to show
// Chinese correctly; R/Python readers ignore it).

import Foundation

public enum CSV {
    public static func parse(_ text: String, delimiter: Character? = nil) -> [[String]] {
        var s = Substring(text)
        if s.hasPrefix("\u{FEFF}") { s = s.dropFirst() }
        let delim = delimiter ?? detectDelimiter(s)
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        var i = s.startIndex
        while i < s.endIndex {
            let c = s[i]
            if inQuotes {
                if c == "\"" {
                    let n = s.index(after: i)
                    if n < s.endIndex, s[n] == "\"" { field.append("\""); i = s.index(after: n); continue }
                    inQuotes = false
                } else {
                    field.append(c)
                }
            } else if c == "\"" && field.isEmpty {
                inQuotes = true
            } else if c == delim {
                row.append(field); field = ""
            } else if c == "\n" || c == "\r" || c == "\r\n" {
                row.append(field); field = ""
                rows.append(row); row = []
                if c == "\r" { let n = s.index(after: i); if n < s.endIndex, s[n] == "\n" { i = n } }
            } else {
                field.append(c)
            }
            i = s.index(after: i)
        }
        if !field.isEmpty || !row.isEmpty { row.append(field); rows.append(row) }
        // Drop trailing completely empty rows.
        while let last = rows.last, last.allSatisfy({ $0.isEmpty }) { rows.removeLast() }
        return rows
    }

    static func detectDelimiter(_ s: Substring) -> Character {
        let firstLine = s.prefix { $0 != "\n" && $0 != "\r" && $0 != "\r\n" }
        let counts: [(Character, Int)] = [",", ";", "\t"].map { d in (d, firstLine.filter { $0 == d }.count) }
        return counts.max { $0.1 < $1.1 }.flatMap { $0.1 > 0 ? $0.0 : nil } ?? ","
    }

    public static func escape(_ field: String) -> String {
        if field.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" || $0 == "\r\n" }) || field.hasPrefix(" ") || field.hasSuffix(" ") {
            return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return field
    }

    public static func write(_ rows: [[String]], bom: Bool = false) -> String {
        (bom ? "\u{FEFF}" : "") + rows.map { $0.map(escape).joined(separator: ",") }.joined(separator: "\r\n") + "\r\n"
    }
}

/// A rectangular table with a header row, as read from CSV or one XLSX sheet.
public struct Table: Sendable, Equatable {
    public var name: String
    public var header: [String]
    public var rows: [[String]]

    public init(name: String = "", header: [String], rows: [[String]]) {
        self.name = name
        self.header = header
        self.rows = rows.map { r in r.count < header.count ? r + Array(repeating: "", count: header.count - r.count) : r }
    }

    /// First row that looks like a header (≥ half of the non-empty cells are text) becomes the header.
    /// Templates often have a title block above the header (the 补录模板 header is on row 6).
    public static func fromGrid(_ grid: [[String]], name: String = "", headerRow: Int? = nil) -> Table {
        let trimmed = grid.map { r -> [String] in
            var r = r
            while let l = r.last, l.isEmpty { r.removeLast() }
            return r
        }
        let maxWidth = trimmed.map(\.count).max() ?? 0
        let h: Int = headerRow ?? {
            // The header is the first row that is at least 60 % as wide as the widest row and mostly text.
            for (i, r) in trimmed.enumerated() {
                let cells = r.filter { !$0.isEmpty }
                guard cells.count >= max(2, Int(Double(maxWidth) * 0.6)) else { continue }
                let text = cells.filter { Double($0) == nil }.count
                if Double(text) >= Double(cells.count) * 0.5 { return i }
            }
            return 0
        }()
        guard h < trimmed.count else { return Table(name: name, header: [], rows: []) }
        // Leading empty columns (templates start at column B).
        let lead = (0..<maxWidth).first { c in trimmed[h].count > c && !trimmed[h][c].isEmpty } ?? 0
        let header = Array(trimmed[h].dropFirst(lead))
        let skip = hintRowsAfterHeader(trimmed, headerRow: h)
        let rows = trimmed.dropFirst(h + 1 + skip).map { Array($0.dropFirst(min(lead, $0.count)).prefix(header.count)) }
            .filter { r in r.contains { !$0.trimmingCharacters(in: .whitespaces).isEmpty } }
        return Table(name: name, header: header, rows: rows)
    }

    static let hintWords: Set<String> = ["必填", "条件必填", "建议", "选填", "可选", "required", "conditional", "recommended", "optional"]

    /// Templates often put a "必填 / 条件必填 / 建议" row under the header: it is not data.
    public static func hintRowsAfterHeader(_ grid: [[String]], headerRow h: Int) -> Int {
        var n = 0
        while h + 1 + n < grid.count {
            let cells = grid[h + 1 + n].map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            guard !cells.isEmpty, cells.allSatisfy({ hintWords.contains($0.lowercased()) }) else { break }
            n += 1
        }
        return n
    }

    public func column(_ name: String) -> Int? {
        let k = TextNorm.key(name)
        return header.firstIndex { TextNorm.key($0) == k }
    }
}
