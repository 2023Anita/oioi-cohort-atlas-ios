// OiOi Cohort Atlas · XLSX (Office Open XML spreadsheet) read, write and template refill.
// Reader: every sheet → grid of strings (shared strings, inline strings, numbers, booleans; dates stay as
// Excel serials and are converted by DayMath.parse when a field is a date).
// Writer: new workbook with one sheet per Table, header row bold, inline strings, numbers as numbers.
// Refill: writes values into an existing template sheet *in place* — styles, drop-down validations,
// column widths, other sheets and the 填写说明 page are left byte-for-byte untouched.
// Legacy binary .xls (BIFF) is not supported: the app asks the user to save as .xlsx or .csv.

import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

public enum XLSXError: Error, Equatable {
    case notXLSX
    case sheetNotFound(String)
    case legacyXLS
}

public struct XLSXSheet: Sendable {
    public var name: String
    /// Path inside the package ("xl/worksheets/sheet2.xml").
    public var path: String
    public var grid: [[String]]
}

public enum XLSX {
    // MARK: read

    public static func read(_ data: Data) throws -> [XLSXSheet] {
        if data.starts(with: [0xD0, 0xCF, 0x11, 0xE0]) { throw XLSXError.legacyXLS }
        let entries = try Zip.read(data)
        func entry(_ name: String) -> Data? { entries.first { $0.name == name }?.data }
        guard let wb = entry("xl/workbook.xml") else { throw XLSXError.notXLSX }
        let rels = entry("xl/_rels/workbook.xml.rels").map(parseRels) ?? [:]
        let shared = entry("xl/sharedStrings.xml").map(parseSharedStrings) ?? []
        return parseWorkbookSheets(wb).compactMap { sheet in
            guard let target = rels[sheet.rid] else { return nil }
            let path = target.hasPrefix("/") ? String(target.dropFirst()) : "xl/" + target
            guard let xml = entry(path) else { return nil }
            return XLSXSheet(name: sheet.name, path: path, grid: parseSheet(xml, shared: shared))
        }
    }

    /// Convenience: one sheet as a Table (header auto-detected, see Table.fromGrid).
    public static func table(_ data: Data, sheet: String? = nil) throws -> Table {
        let sheets = try read(data)
        guard let s = sheet.map({ n in sheets.first { $0.name == n } }) ?? sheets.first else {
            throw XLSXError.sheetNotFound(sheet ?? "")
        }
        return Table.fromGrid(s.grid, name: s.name)
    }

    // MARK: write

    public static func write(_ tables: [Table]) -> Data {
        var entries: [ZipEntry] = []
        func add(_ name: String, _ s: String) { entries.append(ZipEntry(name: name, data: Data(s.utf8))) }
        let n = tables.count
        add("[Content_Types].xml", """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>\((1...max(n, 1)).map { "<Override PartName=\"/xl/worksheets/sheet\($0).xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/>" }.joined())</Types>
        """)
        add("_rels/.rels", """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/></Relationships>
        """)
        let sheetsXML = tables.enumerated().map { i, t in
            "<sheet name=\"\(xmlEscape(sheetName(t.name, i)))\" sheetId=\"\(i + 1)\" r:id=\"rId\(i + 1)\"/>"
        }.joined()
        add("xl/workbook.xml", """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets>\(sheetsXML)</sheets></workbook>
        """)
        let relsXML = (0..<n).map {
            "<Relationship Id=\"rId\($0 + 1)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet\" Target=\"worksheets/sheet\($0 + 1).xml\"/>"
        }.joined() + "<Relationship Id=\"rId\(n + 1)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles\" Target=\"styles.xml\"/>"
        add("xl/_rels/workbook.xml.rels", """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\(relsXML)</Relationships>
        """)
        add("xl/styles.xml", """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><fonts count="2"><font><sz val="11"/><name val="Calibri"/></font><font><b/><sz val="11"/><name val="Calibri"/></font></fonts><fills count="2"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill></fills><borders count="1"><border/></borders><cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs><cellXfs count="2"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/><xf numFmtId="0" fontId="1" fillId="0" borderId="0" xfId="0" applyFont="1"/></cellXfs><cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles></styleSheet>
        """)
        for (i, t) in tables.enumerated() {
            var rows = "<row r=\"1\">" + t.header.enumerated().map { c, v in cellXML(ref: colName(c) + "1", value: v, style: 1, forceText: true) }.joined() + "</row>"
            for (r, row) in t.rows.enumerated() {
                rows += "<row r=\"\(r + 2)\">" + row.enumerated().compactMap { c, v in
                    v.isEmpty ? nil : cellXML(ref: colName(c) + "\(r + 2)", value: v, style: nil, forceText: false)
                }.joined() + "</row>"
            }
            add("xl/worksheets/sheet\(i + 1).xml", """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetViews><sheetView workbookViewId="0"><pane ySplit="1" topLeftCell="A2" activePane="bottomLeft" state="frozen"/></sheetView></sheetViews><sheetData>\(rows)</sheetData></worksheet>
            """)
        }
        return Zip.write(entries)
    }

    /// Fill `rows` (values by header label) into `sheetName` of the template, starting under its header row.
    /// Cells keep the template's style index; unknown header labels are ignored and reported.
    public static func refill(template: Data, sheetName: String, rows: [[String: String]]) throws -> (data: Data, unmatched: [String]) {
        var entries = try Zip.read(template)
        let sheets = try read(template)
        guard let sheet = sheets.first(where: { $0.name == sheetName }) else { throw XLSXError.sheetNotFound(sheetName) }
        let table = Table.fromGrid(sheet.grid)
        // Locate header row/column offsets in the raw grid.
        guard let headerRow = sheet.grid.firstIndex(where: { r in
            let cells = r.filter { !$0.isEmpty }
            return !cells.isEmpty && cells == table.header
        }) else { throw XLSXError.sheetNotFound(sheetName) }
        let lead = sheet.grid[headerRow].firstIndex { !$0.isEmpty } ?? 0
        let firstDataRow = headerRow + 1 + Table.hintRowsAfterHeader(sheet.grid, headerRow: headerRow)
        var colOf: [String: Int] = [:]
        for (i, h) in table.header.enumerated() { colOf[TextNorm.key(h)] = lead + i }
        var unmatched = Set<String>()

        guard let idx = entries.firstIndex(where: { $0.name == sheet.path }) else { throw XLSXError.notXLSX }
        var xml = String(decoding: entries[idx].data, as: UTF8.self)
        var cells: [(row: Int, col: Int, value: String)] = []
        for (i, values) in rows.enumerated() {
            for (label, v) in values {
                guard let c = colOf[TextNorm.key(label)] else { unmatched.insert(label); continue }
                cells.append((firstDataRow + 1 + i, c, v))   // grid index is 0-based; Excel rows are 1-based
            }
        }
        xml = setCells(xml, cells)
        entries[idx] = ZipEntry(name: sheet.path, data: Data(xml.utf8))
        // Excel recalculates on open; drop a stale calc chain so it never asks to "repair" the file.
        entries.removeAll { $0.name == "xl/calcChain.xml" }
        return (Zip.write(entries), unmatched.sorted())
    }

    // MARK: cell helpers

    public static func colName(_ index: Int) -> String {
        var n = index + 1, s = ""
        while n > 0 { let r = (n - 1) % 26; s = String(UnicodeScalar(65 + r)!) + s; n = (n - 1) / 26 }
        return s
    }

    public static func colIndex(_ name: String) -> Int {
        name.unicodeScalars.reduce(0) { $0 * 26 + Int($1.value) - 64 } - 1
    }

    static func cellXML(ref: String, value: String, style: Int?, forceText: Bool, prefix p: String = "") -> String {
        let s = style.map { " s=\"\($0)\"" } ?? ""
        if !forceText, isPlainNumber(value) { return "<\(p)c r=\"\(ref)\"\(s)><\(p)v>\(value)</\(p)v></\(p)c>" }
        return "<\(p)c r=\"\(ref)\"\(s) t=\"inlineStr\"><\(p)is><\(p)t xml:space=\"preserve\">\(xmlEscape(value))</\(p)t></\(p)is></\(p)c>"
    }

    /// Namespace prefix used by a worksheet ("x:" for Open XML SDK files, "" for Excel).
    static func elementPrefix(_ xml: String) -> String {
        guard let r = xml.range(of: #"<([A-Za-z0-9_]+:)?worksheet\b"#, options: .regularExpression) else { return "" }
        let tag = xml[r].dropFirst()
        return tag.contains(":") ? String(tag.prefix { $0 != ":" }) + ":" : ""
    }

    /// Numbers that Excel would not reformat (no leading zeros like study code "007", no "+").
    static func isPlainNumber(_ v: String) -> Bool {
        guard !v.isEmpty, Double(v) != nil, v.range(of: #"^-?(0|[1-9]\d{0,14})(\.\d+)?$"#, options: .regularExpression) != nil else { return false }
        return true
    }

    static func xmlEscape(_ s: String) -> String {
        var out = ""
        for ch in s.unicodeScalars {
            switch ch {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            default:
                // XML 1.0 forbids most control characters.
                if ch.value < 0x20 && ch != "\n" && ch != "\t" && ch != "\r" { continue }
                out.unicodeScalars.append(ch)
            }
        }
        return out
    }

    static func sheetName(_ raw: String, _ i: Int) -> String {
        let bad = CharacterSet(charactersIn: "[]:*?/\\")
        let cleaned = String(String.UnicodeScalarView(raw.unicodeScalars.filter { !bad.contains($0) }))
        return cleaned.isEmpty ? "Sheet\(i + 1)" : String(cleaned.prefix(31))
    }

    /// Insert / replace cells in a worksheet XML string.
    static func setCells(_ xml: String, _ cells: [(row: Int, col: Int, value: String)]) -> String {
        let p = elementPrefix(xml)
        guard !cells.isEmpty,
              let open = xml.range(of: "<\(p)sheetData>") ?? xml.range(of: "<\(p)sheetData/>"),
              let close = xml.range(of: "</\(p)sheetData>") ?? xml.range(of: "<\(p)sheetData/>") else { return xml }
        let selfClosing = xml[open] == "<\(p)sheetData/>"
        let body = selfClosing ? "" : String(xml[open.upperBound..<close.lowerBound])
        let ep = NSRegularExpression.escapedPattern(for: p)

        // Split rows.
        var rows: [Int: String] = [:]
        var order: [Int] = []
        let ns = body as NSString
        let rowRE = try! NSRegularExpression(pattern: "<\(ep)row\\b[^>]*?\\br=\"(\\d+)\"[^>]*?(/>|>.*?</\(ep)row>)", options: [.dotMatchesLineSeparators])
        for m in rowRE.matches(in: body, range: NSRange(location: 0, length: ns.length)) {
            let r = Int(ns.substring(with: m.range(at: 1)))!
            rows[r] = ns.substring(with: m.range)
            order.append(r)
        }
        let byRow = Dictionary(grouping: cells, by: { $0.row })
        for (r, cs) in byRow {
            var rowXML = rows[r] ?? "<\(p)row r=\"\(r)\"></\(p)row>"
            if rowXML.hasSuffix("/>") { rowXML = String(rowXML.dropLast(2)) + "></\(p)row>" }
            for c in cs.sorted(by: { $0.col < $1.col }) {
                rowXML = setCell(rowXML, ref: colName(c.col) + "\(r)", col: c.col, value: c.value, prefix: p)
            }
            rows[r] = rowXML
            if !order.contains(r) { order.append(r) }
        }
        let newBody = order.sorted().map { rows[$0]! }.joined()
        var out = xml
        if selfClosing {
            out.replaceSubrange(open, with: "<\(p)sheetData>" + newBody + "</\(p)sheetData>")
        } else {
            out.replaceSubrange(open.upperBound..<close.lowerBound, with: newBody)
        }
        return out
    }

    static func setCell(_ rowXML: String, ref: String, col: Int, value: String, prefix p: String = "") -> String {
        let ns = rowXML as NSString
        let ep = NSRegularExpression.escapedPattern(for: p)
        let cellRE = try! NSRegularExpression(pattern: "<\(ep)c\\b[^>]*?\\br=\"([A-Z]+)\\d+\"[^>]*?(/>|>.*?</\(ep)c>)", options: [.dotMatchesLineSeparators])
        let matches = cellRE.matches(in: rowXML, range: NSRange(location: 0, length: ns.length))
        var style: Int?
        for m in matches {
            let cIdx = colIndex(ns.substring(with: m.range(at: 1)))
            if cIdx == col {
                let cell = ns.substring(with: m.range)
                if let sr = cell.range(of: #"\bs="(\d+)""#, options: .regularExpression) {
                    style = Int(cell[sr].filter(\.isNumber))
                }
                let replacement = value.isEmpty ? (style.map { "<\(p)c r=\"\(ref)\" s=\"\($0)\"/>" } ?? "")
                    : cellXML(ref: ref, value: value, style: style, forceText: false, prefix: p)
                return ns.replacingCharacters(in: m.range, with: replacement)
            }
            if cIdx > col {
                // Insert before the first cell to the right (cells must stay in column order).
                return value.isEmpty ? rowXML : ns.replacingCharacters(in: NSRange(location: m.range.location, length: 0),
                                                                        with: cellXML(ref: ref, value: value, style: nil, forceText: false, prefix: p))
            }
        }
        guard !value.isEmpty, let end = rowXML.range(of: "</\(p)row>", options: .backwards) else { return rowXML }
        var out = rowXML
        out.insert(contentsOf: cellXML(ref: ref, value: value, style: nil, forceText: false, prefix: p), at: end.lowerBound)
        return out
    }

    // MARK: XML parsing

    static func parseRels(_ data: Data) -> [String: String] {
        let p = SimpleXML(data)
        var out: [String: String] = [:]
        for e in p.elements where e.name == "Relationship" {
            if let id = e.attrs["Id"], let t = e.attrs["Target"] { out[id] = t }
        }
        return out
    }

    static func parseWorkbookSheets(_ data: Data) -> [(name: String, rid: String)] {
        SimpleXML(data).elements.filter { $0.name == "sheet" }.compactMap { e in
            guard let n = e.attrs["name"], let r = e.attrs["r:id"] ?? e.attrs.first(where: { $0.key.hasSuffix(":id") })?.value else { return nil }
            return (n, r)
        }
    }

    static func parseSharedStrings(_ data: Data) -> [String] {
        let h = SharedStringsHandler()
        let p = XMLParser(data: data)
        p.delegate = h
        _ = p.parse()
        return h.strings
    }

    static func parseSheet(_ data: Data, shared: [String]) -> [[String]] {
        let h = SheetHandler(shared: shared)
        let p = XMLParser(data: data)
        p.delegate = h
        _ = p.parse()
        let maxRow = h.store.keys.map(\.r).max() ?? -1
        let maxCol = h.store.keys.map(\.c).max() ?? -1
        guard maxRow >= 0, maxCol >= 0 else { return [] }
        var grid = Array(repeating: Array(repeating: "", count: maxCol + 1), count: maxRow + 1)
        for (k, v) in h.store { grid[k.r][k.c] = v }
        return grid
    }
}

// MARK: - XMLParser delegates (class-based by API design; used synchronously within one call)

struct CellKey: Hashable { let r: Int; let c: Int }

/// Element name without a namespace prefix ("x:row" → "row"): files written by the Open XML SDK prefix everything.
@inline(__always) func localName(_ name: String) -> Substring { name.split(separator: ":").last ?? Substring(name) }

final class SharedStringsHandler: NSObject, XMLParserDelegate {
    var strings: [String] = []
    private var current = ""
    private var inT = false, inPhonetic = false
    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        switch localName(name) {
        case "si": current = ""
        case "t": inT = true
        case "rPh": inPhonetic = true
        default: break
        }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) { if inT && !inPhonetic { current += string } }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        switch localName(name) {
        case "t": inT = false
        case "rPh": inPhonetic = false
        case "si": strings.append(current)
        default: break
        }
    }
}

final class SheetHandler: NSObject, XMLParserDelegate {
    let shared: [String]
    var store: [CellKey: String] = [:]
    private var ref = "", type = "", text = "", inV = false, inT = false
    private var autoRow = 0, autoCol = 0
    init(shared: [String]) { self.shared = shared }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        switch localName(name) {
        case "row":
            if let r = attributes["r"], let n = Int(r) { autoRow = n - 1 }
            autoCol = 0
        case "c":
            ref = attributes["r"] ?? ""
            type = attributes["t"] ?? ""
            text = ""
        case "v": inV = true
        case "t": inT = true
        default: break
        }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) { if inV || inT { text += string } }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        switch localName(name) {
        case "v": inV = false
        case "t": inT = false
        case "c":
            var r = autoRow, c = autoCol
            if !ref.isEmpty {
                let letters = ref.prefix { $0.isLetter }
                c = XLSX.colIndex(String(letters))
                r = (Int(ref.dropFirst(letters.count)) ?? (autoRow + 1)) - 1
            }
            var value = text
            switch type {
            case "s": value = Int(text).flatMap { $0 < shared.count ? shared[$0] : nil } ?? ""
            case "b": value = text == "1" ? "TRUE" : "FALSE"
            default: break
            }
            if !value.isEmpty { store[CellKey(r: r, c: c)] = value }
            autoCol = c + 1
        case "row": autoRow += 1
        default: break
        }
    }
}

/// Flat element list with attributes — enough for workbook.xml and .rels.
struct SimpleXML {
    struct Element { let name: String; let attrs: [String: String] }
    let elements: [Element]
    init(_ data: Data) {
        let h = Collector()
        let p = XMLParser(data: data)
        p.delegate = h
        _ = p.parse()
        elements = h.elements
    }
    final class Collector: NSObject, XMLParserDelegate {
        var elements: [Element] = []
        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            elements.append(Element(name: String(localName(name)), attrs: attributes))
        }
    }
}
