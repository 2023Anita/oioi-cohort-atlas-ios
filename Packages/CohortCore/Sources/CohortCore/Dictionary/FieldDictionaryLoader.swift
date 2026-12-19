// OiOi Cohort Atlas · field dictionary loader.
// Accepts
//  (1) the "oioi-cohort-atlas/field-dictionary" JSON written from an Excel 补录模板 (字段字典 sheet + each
//      sheet's drop-down validations): { schema, version, tables{…}, conventions{…}, fields:[{table, sheet_zh,
//      field_id, label_zh, type, unit, allowed_codes, required, condition_zh}] };
//  (2) a generic JSON array / {fields:[…]} using common key spellings (name|key|field_id|variable,
//      label|label_zh|field_label, type|field_type, unit|units, codes|choices|allowed_codes, required);
//  (3) a REDCap data dictionary CSV (Variable / Field Name, Form Name, Field Type, Field Label,
//      Choices, Calculations, OR Slider Labels, Text Validation Min/Max, Required Field?) — b23: parsed by
//      TemplateFileImport.redcap, which reads units too.
// Field numbers are assigned 1001, 1002 … in file order; existing numbers are kept by key on re-import.

import Foundation

public struct FieldDictionary: Sendable {
    public var name: String
    public var version: String
    public var source: String
    /// Table / sheet groups in file order with their grain ("一条筛查记录一行").
    public var groups: [(key: String, label: String, grain: String)]
    public var conventions: [String: String]
    public var fields: [FieldDefinition]
}

public enum FieldDictionaryError: Error, Equatable {
    case unreadable
    case noFields
    case duplicateKey(String)
}

public enum FieldDictionaryLoader {
    public static func load(json data: Data, projectId: String, existing: [FieldDefinition] = []) throws -> FieldDictionary {
        guard let root = try? JSONSerialization.jsonObject(with: data) else { throw FieldDictionaryError.unreadable }
        var meta: [String: Any] = [:]
        let rawFields: [[String: Any]]
        if let arr = root as? [[String: Any]] {
            rawFields = arr
        } else if let obj = root as? [String: Any], let arr = (obj["fields"] ?? obj["variables"]) as? [[String: Any]] {
            meta = obj
            rawFields = arr
        } else {
            throw FieldDictionaryError.unreadable
        }
        guard !rawFields.isEmpty else { throw FieldDictionaryError.noFields }

        var groups: [(String, String, String)] = []
        if let tables = meta["tables"] as? [String: Any] {
            // JSON objects are unordered: keep the order in which tables first appear in fields.
            var order: [String] = []
            for f in rawFields { if let t = f["table"] as? String, !order.contains(t) { order.append(t) } }
            for t in order {
                let info = tables[t] as? [String: Any]
                groups.append((t, (info?["sheet_zh"] as? String) ?? t, (info?["grain"] as? String) ?? ""))
            }
        }
        let conventions = (meta["conventions"] as? [String: Any])?.compactMapValues { $0 as? String } ?? [:]

        var fields: [FieldDefinition] = []
        var seen = Set<String>()
        var nextNumber = (existing.map(\.fieldNumber).max() ?? 1000) + 1
        for (i, f) in rawFields.enumerated() {
            func str(_ keys: String...) -> String {
                for k in keys { if let v = f[k] as? String, !v.isEmpty { return v }; if let v = f[k] as? NSNumber { return v.stringValue } }
                return ""
            }
            let table = str("table", "form", "form_name", "group")
            let rawKey = str("field_id", "key", "name", "variable", "field_name")
            guard !rawKey.isEmpty else { continue }
            // The same column (e.g. center_code) appears in several tables of a template: qualify it
            // ("score_tests_center_code"; "__" is reserved for instance / array suffixes in exports).
            var key = sanitizeKey(rawKey)
            if seen.contains(key), !table.isEmpty { key = sanitizeKey(table + "__" + rawKey) }
            guard !seen.contains(key) else { throw FieldDictionaryError.duplicateKey(key) }
            seen.insert(key)

            var type = FieldType.parse(str("type", "field_type", "datatype"))
            let codes = (f["allowed_codes"] ?? f["codes"] ?? f["choices"]).map(parseCodes) ?? []
            if !codes.isEmpty { type = .categorical }
            let reqRaw = str("required", "required_zh")
            var requirement = Requirement.parse(reqRaw)
            if reqRaw.isEmpty, let b = f["is_required"] as? Bool { requirement = b ? .required : .optional }

            let number = existing.first(where: { $0.key == key })?.fieldNumber ?? { defer { nextNumber += 1 }; return nextNumber }()
            let label = str("label_zh", "label", "field_label", "title")
            fields.append(FieldDefinition(
                projectId: projectId, key: key, fieldNumber: number,
                group: str("sheet_zh", "table", "form", "form_name", "group"),
                label: label.isEmpty ? rawKey : label, labelEn: str("label_en"),
                type: type, unit: str("unit", "units"),
                codingTable: codes.isEmpty ? nil : CodingTable(name: key, codes: codes),
                requirement: requirement, condition: str("condition_zh", "condition", "branching_logic", "note"),
                definition: str("definition", "description", "field_note"),
                collection: .manual,
                minValue: (f["min"] as? NSNumber)?.doubleValue, maxValue: (f["max"] as? NSNumber)?.doubleValue,
                sortOrder: i))
        }
        guard !fields.isEmpty else { throw FieldDictionaryError.noFields }
        let tablesHaveMeta = !groups.isEmpty
        return FieldDictionary(
            name: (meta["name"] as? String) ?? (meta["source"] as? String) ?? "",
            version: (meta["version"] as? String) ?? "",
            source: (meta["source"] as? String) ?? "",
            groups: tablesHaveMeta ? groups.map { (key: $0.0, label: $0.1, grain: $0.2) } : [],
            conventions: conventions,
            fields: fields)
    }

    /// REDCap data dictionary CSV. b23: read through TemplateFileImport.redcap, which also reads units (Field Note
    /// "单位：…" or a bare unit, else the unit in brackets at the end of the Field Label), branching logic and
    /// yesno / truefalse codes, and leaves out descriptive / file / calc rows.
    public static func load(redcapCSV text: String, projectId: String) throws -> FieldDictionary {
        let r = TemplateFileImport.redcap(text)
        guard !r.fields.isEmpty else {
            throw CSV.parse(text).first == nil ? FieldDictionaryError.unreadable : FieldDictionaryError.noFields
        }
        let fields = r.fields.map { var f = $0; f.projectId = projectId; return f }
        return FieldDictionary(name: "REDCap", version: "", source: "REDCap data dictionary", groups: [], conventions: [:], fields: fields)
    }

    /// ["男","女"] · [{"code":"1","label":"男"}] · "1, 男 | 2, 女" (REDCap) · {"1":"男"} → codes.
    static func parseCodes(_ raw: Any) -> [Code] {
        if let arr = raw as? [String] { return arr.map { Code(code: $0, label: $0) } }
        if let arr = raw as? [[String: Any]] {
            return arr.compactMap { d in
                let code = (d["code"] as? String) ?? (d["code"] as? NSNumber)?.stringValue ?? (d["value"] as? String)
                guard let c = code else { return nil }
                return Code(code: c, label: (d["label"] as? String) ?? (d["label_zh"] as? String) ?? c, labelEn: (d["label_en"] as? String) ?? "")
            }
        }
        if let dict = raw as? [String: String] { return dict.keys.sorted().map { Code(code: $0, label: dict[$0]!) } }
        if let s = raw as? String, !s.isEmpty {
            return s.components(separatedBy: "|").compactMap { part in
                let p = part.trimmingCharacters(in: .whitespaces)
                guard let comma = p.firstIndex(of: ",") else { return p.isEmpty ? nil : Code(code: p, label: p) }
                return Code(code: p[..<comma].trimmingCharacters(in: .whitespaces),
                            label: p[p.index(after: comma)...].trimmingCharacters(in: .whitespaces))
            }
        }
        return []
    }

    /// Lower-case ASCII snake case usable as an R / Python / REDCap variable name (≤ 100 chars, starts with a letter).
    public static func sanitizeKey(_ raw: String) -> String {
        var out = ""
        var lastUnderscore = false
        for ch in TextNorm.halfWidth(raw).lowercased().unicodeScalars {
            if (ch >= "a" && ch <= "z") || (ch >= "0" && ch <= "9") {
                out.unicodeScalars.append(ch); lastUnderscore = false
            } else if ch.value > 0x2E80 {
                // CJK: keep a stable hex token so Chinese-only names stay unique and ASCII.
                out += String(format: "u%04x", ch.value); lastUnderscore = false
            } else if !lastUnderscore, !out.isEmpty {
                out += "_"; lastUnderscore = true
            }
        }
        while out.hasSuffix("_") { out.removeLast() }
        if let f = out.first, f.isNumber { out = "v_" + out }
        return String(out.prefix(100))
    }
}
