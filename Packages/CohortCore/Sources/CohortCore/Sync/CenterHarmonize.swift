// OiOi Cohort Atlas · P3 multi-centre merge (b7): per-centre mappings that harmonise another centre's table
// before it joins the merged table, suggestions for them, and a per-centre completeness summary.
//   • field map: remote variable key → local key (for variables named differently at the other centre);
//   • code map: remote category code → local code, per local variable;
//   • unit factor: remote numbers × factor (e.g. 88.4 for creatinine mg/dL → µmol/L), per local variable.
// Mappings are stored with the centre's import and applied to the match report and the merged CSV.

import Foundation

public struct CenterMapping: Codable, Sendable, Hashable {
    public var fieldMap: [String: String] = [:]
    public var codeMap: [String: [String: String]] = [:]
    public var unitFactor: [String: Double] = [:]
    public init(fieldMap: [String: String] = [:], codeMap: [String: [String: String]] = [:], unitFactor: [String: Double] = [:]) {
        self.fieldMap = fieldMap; self.codeMap = codeMap; self.unitFactor = unitFactor
    }
    public var isEmpty: Bool { fieldMap.isEmpty && codeMap.isEmpty && unitFactor.isEmpty }
    public var ruleCount: Int { fieldMap.count + codeMap.values.reduce(0) { $0 + $1.count } + unitFactor.count }

    /// Local variable key of a merged column ("crp_max__i1" → "crp_max").
    public static func baseKey(_ column: String) -> String {
        column.range(of: "__i").map { String(column[..<$0.lowerBound]) } ?? column
    }

    /// One remote cell on its way into a local column.
    public func apply(_ value: String, localColumn: String) -> String {
        let key = Self.baseKey(localColumn)
        if value.isEmpty { return value }
        if let codes = codeMap[key], let v = codes[value] { return v }
        if let f = unitFactor[key], let x = Num.parse(value) {
            if MissingCode.allCases.contains(where: { Double($0.numeric) == x }) { return value }
            return Num.text((x * f * 10_000).rounded() / 10_000)
        }
        return value
    }

    public func merging(_ o: CenterMapping) -> CenterMapping {
        var m = self
        m.fieldMap.merge(o.fieldMap) { a, _ in a }
        for (k, v) in o.codeMap { m.codeMap[k, default: [:]].merge(v) { a, _ in a } }
        m.unitFactor.merge(o.unitFactor) { a, _ in a }
        return m
    }
}

extension CenterExchange {
    /// Mapping suggestions a person confirms: remote variables matched by neither Field ID nor key whose label
    /// (Chinese or English) and type equal a local variable's; remote codes outside the local coding table whose
    /// label equals a local code's label. Units are never guessed (a factor is analyte-specific).
    public static func suggestMapping(_ t: CenterTable, local fields: [FieldDefinition]) -> CenterMapping {
        let active = fields.filter(isExported)
        func norm(_ s: String) -> String { TextNorm.key(s) }
        var m = CenterMapping()
        for rf in t.manifest.fields {
            var f = active.first { $0.fieldNumber == rf.fieldId } ?? active.first { $0.key == rf.key }
            if f == nil {
                f = active.first { $0.type == rf.type && (norm($0.label) == norm(rf.label) || (!rf.labelEn.isEmpty && norm($0.labelEn) == norm(rf.labelEn))) }
                if let f { m.fieldMap[rf.key] = f.key }
            }
            guard let f, f.type == .categorical, let table = f.codingTable else { continue }
            let local = Set(table.codes.map(\.code))
            for (code, label) in rf.codes where !local.contains(code) {
                if let hit = table.codes.first(where: { norm($0.label) == norm(label) || (!$0.labelEn.isEmpty && norm($0.labelEn) == norm(label)) }) {
                    m.codeMap[f.key, default: [:]][code] = hit.code
                }
            }
        }
        return m
    }

    /// Completeness per centre and column of a merged grid (header + rows; first column = centre).
    public static func summary(merged grid: [[String]]) -> CenterSummary {
        guard let header = grid.first, header.count > 2 else { return CenterSummary(columns: [], centres: []) }
        let cols = Array(header.dropFirst(2))
        let missing = Set(MissingCode.allCases.map { String($0.numeric) })
        var by: [String: [[String]]] = [:]
        for r in grid.dropFirst() { by[r.first ?? "", default: []].append(r) }
        var centres: [CenterSummary.Centre] = []
        var overall = [Int](repeating: 0, count: cols.count), total = 0
        for (c, rows) in by.sorted(by: { $0.key < $1.key }) {
            var filled = [Int](repeating: 0, count: cols.count)
            for r in rows { for i in cols.indices where i + 2 < r.count && !r[i + 2].isEmpty && !missing.contains(r[i + 2]) { filled[i] += 1 } }
            for i in cols.indices { overall[i] += filled[i] }
            total += rows.count
            centres.append(.init(code: c, rows: rows.count, completeness: filled.map { rows.isEmpty ? 0 : Double($0) / Double(rows.count) }))
        }
        let all = overall.map { total == 0 ? 0 : Double($0) / Double(total) }
        // A column that one centre fills much less (≥ 30 points below the pooled rate) is worth a look before analysis.
        var flags: [CenterSummary.Flag] = []
        for c in centres { for (i, col) in cols.enumerated() where all[i] - c.completeness[i] >= 0.3 {
            flags.append(.init(centre: c.code, column: col, centreRate: c.completeness[i], pooledRate: all[i]))
        } }
        return CenterSummary(columns: cols, centres: centres, pooled: all, flags: flags)
    }
}

public struct CenterSummary: Sendable, Hashable {
    public struct Centre: Sendable, Hashable { public var code: String; public var rows: Int; public var completeness: [Double] }
    public struct Flag: Sendable, Hashable { public var centre: String; public var column: String; public var centreRate: Double; public var pooledRate: Double }
    public var columns: [String]
    public var centres: [Centre]
    public var pooled: [Double] = []
    public var flags: [Flag] = []

    /// CSV: centre, rows, then one completeness column (0–100 %) per variable column.
    public var csv: String {
        var rows = [["centre", "rows"] + columns]
        for c in centres { rows.append([c.code, String(c.rows)] + c.completeness.map { String(format: "%.0f", $0 * 100) }) }
        rows.append(["ALL", String(centres.reduce(0) { $0 + $1.rows })] + pooled.map { String(format: "%.0f", $0 * 100) })
        return CSV.write(rows)
    }
}
