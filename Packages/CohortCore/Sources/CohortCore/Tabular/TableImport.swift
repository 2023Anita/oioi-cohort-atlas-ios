// OiOi Cohort Atlas · import an existing spreadsheet (总表 / 补录模板 sheet) into the research layer.
// 1. Identifier columns are detected and dropped (Deidentifier) — they are never stored.
// 2. Columns are mapped to fields by label / key / Field ID (the user can correct the mapping in the app).
// 3. Each row becomes (or joins) a patient by the record-id column; cells are normalised by field type:
//    categorical → code from the coding table, numbers parsed, dates → ISO, missing markers → MissingCode.
// 4. Long tables (one row per patient × item, like 评分检验) put each item in its own array slot.

import Foundation

public struct ColumnMapping: Sendable, Hashable {
    public var column: Int
    public var header: String
    public var fieldKey: String?
    public init(column: Int, header: String, fieldKey: String?) {
        self.column = column; self.header = header; self.fieldKey = fieldKey
    }
}

public struct ImportPlan: Sendable {
    public var table: Table
    public var recordIdColumn: Int?
    public var itemColumn: Int?
    public var mappings: [ColumnMapping]
    public var droppedIdentifierColumns: [(header: String, kind: IdentifierKind)]
}

public struct ImportIssue: Sendable, Hashable {
    public enum Kind: String, Sendable { case notInCodingTable, notANumber, notADate, emptyRecordId }
    public var row: Int
    public var header: String
    public var raw: String
    public var kind: Kind
}

public struct ImportResult: Sendable {
    public var newPatients: [Patient]
    public var values: [FieldValue]
    public var issues: [ImportIssue]
    public var rowsRead: Int
}

public enum TableImporter {
    static let recordIdHints = ["原表或筛查记录编号", "记录编号", "研究编号", "编号", "序号", "record_id", "source_record_id", "study_id", "id"]

    public static func plan(_ table: Table, fields: [FieldDefinition]) -> ImportPlan {
        let idCols = Deidentifier.identifierColumns(table)
        let dropped = Set(idCols.map(\.column))
        var mappings: [ColumnMapping] = []
        let byGroup = fields.filter { !$0.group.isEmpty && TextNorm.key($0.group) == TextNorm.key(table.name) }
        for (c, h) in table.header.enumerated() where !dropped.contains(c) {
            let k = TextNorm.key(h)
            // Prefer fields of the sheet with the same name (template sheets reuse labels like 中心编码).
            let pool = byGroup.isEmpty ? fields : byGroup + fields
            let f = pool.first { TextNorm.key($0.label) == k || TextNorm.key($0.key) == k || TextNorm.key($0.displayId) == k
                || (!$0.labelEn.isEmpty && TextNorm.key($0.labelEn) == k) }
            mappings.append(ColumnMapping(column: c, header: h, fieldKey: f?.key))
        }
        let recordCol = table.header.enumerated().first { _, h in recordIdHints.contains { TextNorm.key(h) == TextNorm.key($0) } }?.offset
            ?? table.header.enumerated().first { _, h in TextNorm.key(h).contains("编号") }?.offset
        // Long table: a categorical "指标/项目/item" column whose value repeats per record.
        let itemCol = table.header.enumerated().first { _, h in ["指标", "项目", "检验项目", "item", "test_item"].contains(TextNorm.key(h)) }?.offset
        return ImportPlan(table: table, recordIdColumn: recordCol, itemColumn: itemCol, mappings: mappings,
                          droppedIdentifierColumns: idCols.map { (header: table.header[$0.column], kind: $0.kind) })
    }

    /// Run a plan. `existing` patients are matched by sourceRecordId; new ones get study codes `prefix-0001…`.
    public static func run(_ plan: ImportPlan, fields: [FieldDefinition], projectId: String, existing: [Patient],
                           studyCodePrefix: String, actor: String, shiftSeed: (() -> UInt64)? = nil) -> ImportResult {
        let fieldByKey = Dictionary(fields.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        var patients = Dictionary(existing.map { ($0.sourceRecordId, $0) }, uniquingKeysWith: { a, _ in a })
        var newPatients: [Patient] = []
        var values: [FieldValue] = []
        var issues: [ImportIssue] = []
        var nextIndex = existing.count + 1
        let itemField = plan.itemColumn.flatMap { c in plan.mappings.first { $0.column == c }?.fieldKey }.flatMap { fieldByKey[$0] }

        for (r, row) in plan.table.rows.enumerated() {
            let recordId = plan.recordIdColumn.map { $0 < row.count ? row[$0].trimmingCharacters(in: .whitespaces) : "" } ?? String(r + 1)
            guard !recordId.isEmpty else {
                issues.append(ImportIssue(row: r + 1, header: plan.recordIdColumn.map { plan.table.header[$0] } ?? "", raw: "", kind: .emptyRecordId))
                continue
            }
            var patient: Patient
            if let p = patients[recordId] {
                patient = p
            } else {
                let seed = shiftSeed?() ?? Deidentifier.randomSeed()
                patient = Patient(projectId: projectId, studyCode: Deidentifier.studyCode(prefix: studyCodePrefix, index: nextIndex),
                                  dateShiftDays: Deidentifier.dateShift(seed: seed), sourceRecordId: recordId)
                nextIndex += 1
                patients[recordId] = patient
                newPatients.append(patient)
            }
            // Array slot for long tables: index of the item code in the item field's coding table.
            var arrayIndex = 0
            if let ic = plan.itemColumn, ic < row.count, let itf = itemField, let codes = itf.codingTable?.codes,
               let m = itf.codingTable?.match(row[ic]), let i = codes.firstIndex(of: m) {
                arrayIndex = i
            }
            for m in plan.mappings {
                guard let key = m.fieldKey, let field = fieldByKey[key], m.column < row.count else { continue }
                let raw = row[m.column].trimmingCharacters(in: .whitespacesAndNewlines)
                guard !raw.isEmpty else { continue }
                let (value, missing, issue) = normalize(raw, for: field)
                if let k = issue { issues.append(ImportIssue(row: r + 1, header: m.header, raw: raw, kind: k)) }
                // Sex / birth year also live on the patient record.
                if key.hasSuffix("sex"), let v = value { patient.sex = Sex.parse(v); patients[recordId] = patient; updateNew(&newPatients, patient) }
                // Long tables: every column except the record id belongs to the row's item slot.
                let slot = (plan.itemColumn != nil && m.column != plan.recordIdColumn) ? arrayIndex : 0
                values.append(FieldValue(projectId: projectId, patientId: patient.id, fieldKey: key, instance: 0,
                                         arrayIndex: slot,
                                         value: value, missing: missing, origin: .imported, confidence: 1,
                                         reviewStatus: .accepted, updatedBy: actor))
            }
        }
        return ImportResult(newPatients: newPatients, values: values, issues: issues, rowsRead: plan.table.rows.count)
    }

    private static func updateNew(_ list: inout [Patient], _ p: Patient) {
        if let i = list.firstIndex(where: { $0.id == p.id }) { list[i] = p }
    }

    /// Normalise one cell for a field: (canonical value, missing code, issue).
    public static func normalize(_ raw: String, for field: FieldDefinition) -> (String?, MissingCode?, ImportIssue.Kind?) {
        if let m = MissingCode.parse(raw), field.codingTable?.match(raw) == nil { return (nil, m, nil) }
        switch field.type {
        case .categorical:
            if let code = field.codingTable?.match(raw) { return (code.code, nil, nil) }
            return (raw, nil, .notInCodingTable)
        case .integer, .number:
            let cleaned = TextNorm.halfWidth(raw).trimmingCharacters(in: .whitespaces)
            // Keep a censored value as written ("<0.5"): the comparator is part of the observation.
            if let first = cleaned.first, "<>≤≥".contains(first) {
                let rest = cleaned.drop { "<>=≤≥ ".contains($0) }
                if Num.parse(String(rest)) != nil { return (cleaned.replacingOccurrences(of: " ", with: ""), nil, nil) }
            }
            if let v = Num.parse(cleaned) { return (field.type == .integer && v == v.rounded() ? String(Int(v)) : Num.text(v), nil, nil) }
            return (raw, nil, .notANumber)
        case .date, .datetime:
            if let d = DayMath.parse(raw) { return (DayMath.iso(d, time: field.type == .datetime), nil, nil) }
            return (raw, nil, .notADate)
        case .boolean:
            switch TextNorm.key(raw) {
            case "是", "yes", "y", "true", "1", "有": return ("1", nil, nil)
            case "否", "no", "n", "false", "0", "无": return ("0", nil, nil)
            default: return (raw, nil, .notInCodingTable)
            }
        case .text:
            return (raw, nil, nil)
        }
    }
}
