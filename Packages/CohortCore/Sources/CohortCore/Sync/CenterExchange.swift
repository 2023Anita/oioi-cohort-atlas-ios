// OiOi Cohort Atlas · P2 second centre (多中心): centres exchange only a de-identified analysis table.
//   Export: one row per patient — centre code, research ID (centre-prefixed study code), every active non-text
//   field (instances as key__iN); dates as stored (already shifted per patient, never real dates); no free text,
//   no documents, no facts, no date shifts. Zip = analysis.csv + manifest.json (field dictionary with Field IDs,
//   labels, type, unit, codes, definition fingerprint; SHA-256 of the CSV).
//   Import: columns are matched to the local dictionary by Field ID + key; a mismatch report lists what does
//   not line up (missing / extra fields, Field ID ↔ key disagreements, type, unit, code tables, changed
//   definitions, values outside the local range or coding). Merge = local table + each centre's rows on the
//   local columns.

import Foundation

public struct CenterField: Codable, Sendable, Hashable {
    public var fieldId: Int
    public var key: String
    public var label: String
    public var labelEn: String
    public var type: FieldType
    public var unit: String
    public var codes: [String: String]
    public var fingerprint: String
    public var columns: [String]
}

public struct CenterManifest: Codable, Sendable, Hashable {
    public var format: String
    public var version: Int
    public var centerCode: String
    public var projectName: String
    public var createdAt: Date
    public var appVersion: String
    public var rowCount: Int
    public var csvSHA256: String
    public var fields: [CenterField]
    public var note: String
    public static let formatName = "oioi-cohort-atlas/center-analysis-table"
}

public struct CenterTable: Sendable {
    public var manifest: CenterManifest
    public var header: [String]
    public var rows: [[String]]
}

public enum CenterMismatchKind: String, Codable, Sendable, CaseIterable {
    case missingInRemote, extraInRemote, fieldIdKeyDiffer, keyFieldIdDiffer, typeDiffers, unitDiffers, codesDiffer,
         definitionChanged, outOfRange, unknownCode
}

public struct CenterMismatch: Codable, Sendable, Hashable {
    public var kind: CenterMismatchKind
    public var key: String
    public var remoteKey: String
    public var detail: String
    public var count: Int
}

public struct CenterMatchReport: Codable, Sendable, Hashable {
    public var centerCode: String
    public var rows: Int
    public var matchedFields: Int
    /// remote column → local column
    public var columnMap: [String: String]
    public var mismatches: [CenterMismatch]
    public var blocking: Bool { false }
}

public enum CenterExchangeError: Error, Equatable, Sendable {
    case noCenterCode, badFile, checksum, identifiersFound(String), sameCenter
}

public enum CenterExchange {
    public static let fixedColumns = ["center_code", "research_id"]

    static func isExported(_ f: FieldDefinition) -> Bool { !f.isDeprecated && f.type != .text }

    static func columns(for f: FieldDefinition, maxInstance: Int) -> [String] {
        f.repeated && maxInstance > 0 ? (0...maxInstance).map { $0 == 0 ? f.key : "\(f.key)__i\($0)" } : [f.key]
    }

    public static func researchId(center: String, studyCode: String) -> String {
        studyCode.uppercased().hasPrefix(center.uppercased() + "-") ? studyCode : "\(center)-\(studyCode)"
    }

    /// The analysis table of one project (de-identified; see header).
    public static func export(project: Project, fields: [FieldDefinition], patients: [Patient], values: [FieldValue],
                              appVersion: String = "", now: Date = Date()) throws -> (zip: Data, table: CenterTable) {
        let center = project.centerCode.trimmingCharacters(in: .whitespaces)
        guard !center.isEmpty else { throw CenterExchangeError.noCenterCode }
        let fs = fields.filter(isExported).sorted { $0.fieldNumber < $1.fieldNumber }
        var byKey: [String: [FieldValue]] = [:]
        for v in values where v.arrayIndex == 0 { byKey[v.patientId + "|" + v.fieldKey, default: []].append(v) }
        var cf: [CenterField] = []
        var header = fixedColumns
        for f in fs {
            let maxI = values.filter { $0.fieldKey == f.key }.map(\.instance).max() ?? 0
            let cols = columns(for: f, maxInstance: maxI)
            header += cols
            var codes: [String: String] = [:]
            for c in f.codingTable?.codes ?? [] { codes[c.code] = c.labelEn.isEmpty ? c.label : c.labelEn }
            cf.append(CenterField(fieldId: f.fieldNumber, key: f.key, label: f.label, labelEn: f.labelEn, type: f.type, unit: f.unit,
                                  codes: codes, fingerprint: SyncCrypto.sha256Hex(Data(f.definitionFingerprint.utf8)).prefix(16).description,
                                  columns: cols))
        }
        var rows: [[String]] = []
        for p in patients.sorted(by: { $0.studyCode < $1.studyCode }) {
            var row = [center, researchId(center: center, studyCode: p.studyCode)]
            for (f, c) in zip(fs, cf) {
                let vs = byKey[p.id + "|" + f.key] ?? []
                for (i, _) in c.columns.enumerated() {
                    let v = vs.first { $0.instance == i }
                    row.append(v?.missing.map { String($0.numeric) } ?? v?.value ?? "")
                }
            }
            rows.append(row)
        }
        let csv = Data(CSV.write([header] + rows).utf8)
        let manifest = CenterManifest(format: CenterManifest.formatName, version: 1, centerCode: center, projectName: project.name,
                                      createdAt: now, appVersion: appVersion, rowCount: rows.count, csvSHA256: SyncCrypto.sha256Hex(csv),
                                      fields: cf, note: "De-identified analysis table: research IDs only; dates shifted per patient; no free text, documents or date shifts.")
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]; e.dateEncodingStrategy = .iso8601
        let zip = Zip.write([ZipEntry(name: "analysis.csv", data: csv), ZipEntry(name: "manifest.json", data: try e.encode(manifest))])
        return (zip, CenterTable(manifest: manifest, header: header, rows: rows))
    }

    /// Read another centre's zip; refuses tables that fail the checksum or look like they carry identifiers.
    public static func read(_ zip: Data) throws -> CenterTable {
        guard let entries = try? Zip.read(zip),
              let csv = entries.first(where: { $0.name.hasSuffix("analysis.csv") })?.data,
              let mj = entries.first(where: { $0.name.hasSuffix("manifest.json") })?.data else { throw CenterExchangeError.badFile }
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        guard let m = try? d.decode(CenterManifest.self, from: mj), m.format == CenterManifest.formatName else { throw CenterExchangeError.badFile }
        guard SyncCrypto.sha256Hex(csv) == m.csvSHA256 else { throw CenterExchangeError.checksum }
        var text = String(decoding: csv, as: UTF8.self)
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        let grid = CSV.parse(text, delimiter: ",")
        guard let header = grid.first, Array(header.prefix(2)) == fixedColumns else { throw CenterExchangeError.badFile }
        let rows = Array(grid.dropFirst()).filter { !$0.allSatisfy(\.isEmpty) }
        for r in rows { for cell in r where Deidentifier.isChineseNationalId(cell) || Deidentifier.isMobilePhone(cell) {
            throw CenterExchangeError.identifiersFound(String(cell.prefix(3)) + "…")
        } }
        return CenterTable(manifest: m, header: header, rows: rows)
    }

    /// Match a centre's table to the local dictionary.
    public static func match(_ t: CenterTable, local fields: [FieldDefinition], mapping: CenterMapping = CenterMapping()) -> CenterMatchReport {
        let active = fields.filter(isExported)
        var map: [String: String] = [:]
        var mm: [CenterMismatch] = []
        var matchedLocal = Set<String>()
        for rf in t.manifest.fields {
            let byId = active.first { $0.fieldNumber == rf.fieldId }
            let byKey = active.first { $0.key == rf.key }
            let local: FieldDefinition?
            if let target = mapping.fieldMap[rf.key], let m = active.first(where: { $0.key == target }) { local = m }   // b7 mapping
            else if let a = byId, a.key == rf.key { local = a }
            else if let a = byId {
                local = a
                mm.append(CenterMismatch(kind: .fieldIdKeyDiffer, key: a.key, remoteKey: rf.key, detail: "F\(rf.fieldId): \(rf.key) → \(a.key)", count: 0))
            } else if let b = byKey {
                local = b
                mm.append(CenterMismatch(kind: .keyFieldIdDiffer, key: b.key, remoteKey: rf.key, detail: "F\(rf.fieldId) ≠ F\(b.fieldNumber)", count: 0))
            } else { local = nil }
            guard let f = local else {
                mm.append(CenterMismatch(kind: .extraInRemote, key: "", remoteKey: rf.key, detail: "F\(rf.fieldId) \(rf.label)", count: 0))
                continue
            }
            matchedLocal.insert(f.key)
            for (i, c) in rf.columns.enumerated() { map[c] = i == 0 ? f.key : "\(f.key)__i\(i)" }
            if f.type != rf.type {
                mm.append(CenterMismatch(kind: .typeDiffers, key: f.key, remoteKey: rf.key, detail: "\(rf.type.rawValue) → \(f.type.rawValue)", count: 0))
            }
            let factor = mapping.unitFactor[f.key]
            let codeMap = mapping.codeMap[f.key] ?? [:]
            if factor == nil, Units.normalize(f.unit).lowercased() != Units.normalize(rf.unit).lowercased() {
                mm.append(CenterMismatch(kind: .unitDiffers, key: f.key, remoteKey: rf.key, detail: "\(rf.unit) → \(f.unit)", count: 0))
            }
            let localCodes = Set((f.codingTable?.codes ?? []).map(\.code))
            let remoteCodes = Set(rf.codes.keys.map { codeMap[$0] ?? $0 })
            if !rf.codes.isEmpty || !localCodes.isEmpty, remoteCodes != localCodes {
                let only = remoteCodes.subtracting(localCodes).sorted()
                mm.append(CenterMismatch(kind: .codesDiffer, key: f.key, remoteKey: rf.key,
                                         detail: only.isEmpty ? "-" : only.joined(separator: ","), count: only.count))
            }
            let fp = SyncCrypto.sha256Hex(Data(f.definitionFingerprint.utf8)).prefix(16).description
            if fp != rf.fingerprint {
                mm.append(CenterMismatch(kind: .definitionChanged, key: f.key, remoteKey: rf.key, detail: "", count: 0))
            }
            // Values outside the local range / coding.
            var out = 0, unknown = 0
            let missingCodes = Set(MissingCode.allCases.map { String($0.numeric) })
            for c in rf.columns {
                guard let idx = t.header.firstIndex(of: c) else { continue }
                for r in t.rows where idx < r.count {
                    let v = codeMap[r[idx]] ?? r[idx]
                    if v.isEmpty || missingCodes.contains(v) { continue }
                    if f.type == .categorical, !localCodes.isEmpty, !localCodes.contains(v) { unknown += 1 }
                    if f.type == .number || f.type == .integer, let x0 = Num.parse(v) {
                        let x = x0 * (factor ?? 1)
                        if let lo = f.minValue, x < lo { out += 1 } else if let hi = f.maxValue, x > hi { out += 1 }
                    }
                }
            }
            if out > 0 { mm.append(CenterMismatch(kind: .outOfRange, key: f.key, remoteKey: rf.key, detail: "", count: out)) }
            if unknown > 0 { mm.append(CenterMismatch(kind: .unknownCode, key: f.key, remoteKey: rf.key, detail: "", count: unknown)) }
        }
        for f in active where !matchedLocal.contains(f.key) {
            mm.append(CenterMismatch(kind: .missingInRemote, key: f.key, remoteKey: "", detail: "F\(f.fieldNumber) \(f.label)", count: 0))
        }
        return CenterMatchReport(centerCode: t.manifest.centerCode, rows: t.rows.count, matchedFields: matchedLocal.count,
                                 columnMap: map, mismatches: mm)
    }

    /// Local table + every imported centre on the local columns (unmatched remote columns dropped; empty where a
    /// centre lacks a column). One row per centre × research ID; a centre's re-import replaces its rows.
    public static func merge(local: CenterTable, others: [(CenterTable, CenterMatchReport)], mappings: [String: CenterMapping] = [:]) -> String {
        CSV.write(mergedGrid(local: local, others: others, mappings: mappings))
    }

    /// Merged table as a grid (header + rows). b7: a centre's mapping recodes its categories and rescales its
    /// numbers (unit factor) on the way in; missing codes are never rescaled.
    public static func mergedGrid(local: CenterTable, others: [(CenterTable, CenterMatchReport)], mappings: [String: CenterMapping] = [:]) -> [[String]] {
        let header = local.header
        var rows = local.rows
        var seen = Set(rows.map { "\($0[0])|\($0[1])" })
        for (t, rep) in others {
            let idx = Dictionary(uniqueKeysWithValues: t.header.enumerated().map { ($1, $0) })
            let inverse = Dictionary(rep.columnMap.map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
            for r in t.rows {
                let k = "\(r.first ?? "")|\(r.count > 1 ? r[1] : "")"
                if seen.contains(k) { continue }
                seen.insert(k)
                var out = [r.first ?? t.manifest.centerCode, r.count > 1 ? r[1] : ""]
                let m = mappings[t.manifest.centerCode] ?? CenterMapping()
                for col in header.dropFirst(2) {
                    if let rc = inverse[col], let i = idx[rc], i < r.count { out.append(m.apply(r[i], localColumn: col)) } else { out.append("") }
                }
                rows.append(out)
            }
        }
        return [header] + rows
    }
}
