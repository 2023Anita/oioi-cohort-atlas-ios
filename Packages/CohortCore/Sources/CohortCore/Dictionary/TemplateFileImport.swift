// OiOi Cohort Atlas · b23 从文件导入模板 (项目设置 → 起点模板 / 新建项目 / 模板库).
//
// One entry reads three kinds of file, recognised by their content (not the extension):
//   ① REDCap Data Dictionary CSV (standard column names): form → group, field type, "1, 男 | 2, 女" choices,
//      text validation (integer / number* / date_* / datetime_* / time), min / max, required, branching logic →
//      condition, Field Note → definition. Units: "单位：…" / "Unit: …" in the Field Note, a Field Note that is a
//      bare unit (what this app's own REDCap export writes), or a unit in brackets at the end of the Field Label
//      ("白细胞计数（10^9/L）" → 白细胞计数 + 10^9/L).
//   ② CDISC ODM 1.3 XML: ItemGroupDef → group (FormDef order), ItemDef DataType / Question TranslatedText
//      (zh → label, en → English label) / Description / MeasurementUnitRef / RangeCheck / CodeListRef,
//      CodeList CodeListItem + Decode (zh / en) and EnumeratedItem, ItemRef Mandatory="Yes" → required.
//   ③ this app's project template JSON (ProjectTemplate.decode, with its own checks) — and, as before, a plain
//      field-dictionary JSON.
// The result is a ProjectTemplate plus a preview (groups, type counts, units, code lists, items not imported and
// why). Applying it uses the same rule as switching 起点模板: only variables the project lacks are appended
// (ProjectAdjust.missingFields — same variable name or same zh / English label counts as present); nothing is
// deleted or changed and stored values stay as they are. FHIR is not supported.

import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

public enum TemplateFileFormat: String, Sendable, Hashable, CaseIterable {
    case appTemplate, fieldDictionaryJSON, redcapCSV, odmXML
}

/// An item of the file that was not imported as it stands, with the reason (a key the app localises).
public struct TemplateImportIssue: Sendable, Hashable {
    public enum Reason: String, Sendable, Hashable, CaseIterable {
        /// REDCap "descriptive": text shown on the form, no value.
        case descriptive
        /// REDCap "file" upload / signature: no value to extract.
        case fileUpload
        /// REDCap "calc" / ODM MethodOID: re-create it as a derivation rule in the app.
        case calculated
        /// REDCap checkbox: several answers allowed; imported with the same code list as one answer.
        case checkboxAsSingle
        /// No variable name.
        case noName
        /// The variable name occurs twice; the later one was left out.
        case duplicate
        /// A code list reference that the file does not define (imported as text).
        case missingCodeList
        /// A field type the app does not know (imported as text).
        case unknownType
        /// ItemRef pointing at an ItemDef that the file does not define.
        case missingItem
    }
    /// Row number ("第 12 行") for CSV, OID for ODM.
    public var item: String
    public var name: String
    public var reason: Reason
    /// The original value that caused it (the type, the OID…).
    public var detail: String
    /// True when the item was still imported (as text / single choice); false when it was left out.
    public var imported: Bool
    public init(item: String, name: String, reason: Reason, detail: String = "", imported: Bool) {
        self.item = item; self.name = name; self.reason = reason; self.detail = detail; self.imported = imported
    }
}

public struct TemplateImportPreview: Sendable {
    public var format: TemplateFileFormat
    public var template: ProjectTemplate
    public var issues: [TemplateImportIssue]

    public var fieldCount: Int { template.fields.count }
    /// Groups in file order with their number of fields ("" = no group).
    public var groups: [(name: String, count: Int)] {
        var order: [String] = []
        var n: [String: Int] = [:]
        for f in template.fields {
            if n[f.group] == nil { order.append(f.group) }
            n[f.group, default: 0] += 1
        }
        return order.map { ($0, n[$0]!) }
    }
    /// Field types in FieldType order, only those present.
    public var typeCounts: [(type: FieldType, count: Int)] {
        FieldType.allCases.compactMap { t in
            let c = template.fields.filter { $0.type == t }.count
            return c > 0 ? (t, c) : nil
        }
    }
    public var withUnit: Int { template.fields.filter { !$0.unit.isEmpty }.count }
    public var withCodes: Int { template.fields.filter { !($0.codingTable?.codes.isEmpty ?? true) }.count }
    public var skipped: [TemplateImportIssue] { issues.filter { !$0.imported } }
    public var notes: [TemplateImportIssue] { issues.filter { $0.imported } }

    /// Which fields would be appended to a project holding `existing`, and how many are already there.
    public func plan(existing: [FieldDefinition]) -> (add: [FieldDefinition], present: Int) {
        let add = ProjectAdjust.missingFields(of: template, in: existing)
        return (add, template.fields.count - add.count)
    }
}

public enum TemplateFileImportError: Error, Equatable {
    /// Not one of the supported kinds (REDCap CSV, ODM XML, project template JSON).
    case unrecognized
    /// Recognised, but no field could be read.
    case noFields
    /// The XML could not be parsed.
    case badXML(String)
    /// A project template JSON that failed its own checks.
    case template(ProjectTemplate.TemplateError)
}

public enum TemplateFileImport {

    // MARK: detect

    public static func detect(_ data: Data) -> TemplateFileFormat? {
        let head = String(decoding: data.prefix(4096), as: UTF8.self)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}").union(.whitespacesAndNewlines))
        if head.hasPrefix("{") || head.hasPrefix("[") {
            if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               (obj["schema"] as? String) == ProjectTemplate.schema { return .appTemplate }
            return (try? JSONSerialization.jsonObject(with: data)) != nil ? .fieldDictionaryJSON : nil
        }
        if head.hasPrefix("<") {
            return head.range(of: "<ODM", options: .caseInsensitive) != nil
                || head.range(of: ":ODM", options: .caseInsensitive) != nil ? .odmXML : nil
        }
        let firstLine = head.split(whereSeparator: \.isNewline).first.map(String.init)?.lowercased() ?? ""
        if firstLine.contains("variable / field name") || (firstLine.contains("field name") && firstLine.contains("field type")) {
            return .redcapCSV
        }
        return nil
    }

    /// Read a file and build the preview. `fileName` names the template (without its extension).
    public static func preview(_ data: Data, fileName: String) throws -> TemplateImportPreview {
        guard let format = detect(data) else { throw TemplateFileImportError.unrecognized }
        let base = baseName(fileName)
        switch format {
        case .appTemplate:
            do {
                var t = try ProjectTemplate.decode(data)
                t.source = .imported
                return TemplateImportPreview(format: format, template: t, issues: [])
            } catch let e as ProjectTemplate.TemplateError {
                throw TemplateFileImportError.template(e)
            }
        case .fieldDictionaryJSON:
            guard let d = try? FieldDictionaryLoader.load(json: data, projectId: "") else { throw TemplateFileImportError.noFields }
            let name = d.name.isEmpty ? base : d.name
            return TemplateImportPreview(format: format, template: ProjectTemplate(name: name, source: .imported, fields: d.fields), issues: [])
        case .redcapCSV:
            let r = redcap(String(decoding: data, as: UTF8.self))
            guard !r.fields.isEmpty else { throw TemplateFileImportError.noFields }
            return TemplateImportPreview(format: format, template: ProjectTemplate(name: base, summary: "REDCap Data Dictionary",
                                                                                     source: .imported, fields: r.fields),
                                         issues: r.issues)
        case .odmXML:
            let r = try odm(data)
            guard !r.fields.isEmpty else { throw TemplateFileImportError.noFields }
            return TemplateImportPreview(format: format, template: ProjectTemplate(name: r.name.isEmpty ? base : r.name,
                                                                                     summary: r.description.isEmpty ? "CDISC ODM 1.3" : r.description,
                                                                                     source: .imported, fields: r.fields),
                                         issues: r.issues)
        }
    }

    static func baseName(_ fileName: String) -> String {
        var s = (fileName as NSString).lastPathComponent
        for ext in [".cohort-template.json", ".json", ".csv", ".xml", ".odm"] where s.lowercased().hasSuffix(ext) {
            s = String(s.dropLast(ext.count)); break
        }
        return s.isEmpty ? "Imported template" : s
    }

    // MARK: units

    /// Words that are units on their own (岁, 次/分 …); anything else written in CJK inside brackets is a note.
    static let cjkUnitWords = ["小时", "分钟", "毫升", "千克", "公斤", "厘米", "毫米", "包年", "岁", "年", "月", "周", "天", "日",
                               "分", "秒", "次", "个", "支", "包", "升", "克", "米", "倍", "滴", "粒", "片", "人"]

    /// True for a short text that reads as a unit: "10^9/L", "mmHg", "%", "°C", "次/分", "岁", "×10^6/L".
    public static func looksLikeUnit(_ raw: String) -> Bool {
        let s = raw.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty, s.count <= 16 else { return false }
        let lower = s.lowercased()
        for w in ["如", "若", "例", "或", "含", "不", "请", "注", "见", "e.g", "i.e", "if ", "see ", "note", "yes", "no"]
            where lower.contains(w) { return false }
        if lower == "y" || lower == "n" { return false }
        var rest = s
        for w in cjkUnitWords { rest = rest.replacingOccurrences(of: w, with: "") }
        if rest.unicodeScalars.contains(where: { $0.value >= 0x2E80 && $0.value < 0xFF00 }) { return false }
        // Roman numerals / grades ("I–IV", "1-3") are not units.
        if rest == s, s.unicodeScalars.allSatisfy({ CharacterSet(charactersIn: "IVXivx0123456789–—-~/:,. ").contains($0) }) { return false }
        // A bare number or a range ("0-120", "1:80") is not a unit.
        let digitsOnly = rest.unicodeScalars.allSatisfy { CharacterSet(charactersIn: "0123456789.:,- ").contains($0) }
        if digitsOnly && rest == s { return false }
        // At least one letter, %, ° or a CJK unit word.
        return rest != s || s.unicodeScalars.contains { CharacterSet.letters.contains($0) || "%‰°℃".unicodeScalars.contains($0) }
    }

    /// "白细胞计数（10^9/L）" → ("白细胞计数", "10^9/L"); "胸水pH" → ("胸水pH", ""); "年龄（如 65）" → unchanged.
    public static func splitUnit(label raw: String) -> (label: String, unit: String) {
        let s = raw.trimmingCharacters(in: .whitespaces)
        for (open, close) in [("（", "）"), ("(", ")"), ("[", "]"), ("【", "】")] where s.hasSuffix(close) {
            guard let r = s.range(of: open, options: .backwards) else { continue }
            let inner = String(s[r.upperBound..<s.index(before: s.endIndex)])
            let head = String(s[..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
            if !head.isEmpty, looksLikeUnit(inner) { return (head, inner.trimmingCharacters(in: .whitespaces)) }
        }
        return (s, "")
    }

    /// Unit written in a REDCap Field Note: "单位：mg/L", "Unit: mmHg", or a note that is a bare unit.
    static func unit(inNote note: String) -> String {
        let n = note.trimmingCharacters(in: .whitespaces)
        for marker in ["单位：", "单位:", "單位：", "單位:", "Units:", "Unit:", "units:", "unit:", "Einheit:"] {
            if let r = n.range(of: marker) {
                let tail = n[r.upperBound...].trimmingCharacters(in: .whitespaces)
                let end = tail.firstIndex(where: { "；;。，,\n ）)".contains($0) }) ?? tail.endIndex
                let u = String(tail[..<end])
                if !u.isEmpty { return u }
            }
        }
        return looksLikeUnit(n) ? n : ""
    }

    // MARK: ① REDCap data dictionary

    public static func redcap(_ text: String) -> (fields: [FieldDefinition], issues: [TemplateImportIssue]) {
        let rows = CSV.parse(text)
        guard let header = rows.first else { return ([], []) }
        let h = header.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        func col(_ names: String...) -> Int? { h.firstIndex { c in names.contains { c.hasPrefix($0) } } }
        guard let cName = col("variable / field name", "field name", "variable") else { return ([], []) }
        let cForm = col("form name"), cSection = col("section header"), cType = col("field type"), cLabel = col("field label"),
            cChoices = col("choices, calculations", "choices"), cNote = col("field note"),
            cValid = col("text validation type"), cMin = col("text validation min"), cMax = col("text validation max"),
            cBranch = col("branching logic"), cReq = col("required field"), cAnn = col("field annotation")

        var fields: [FieldDefinition] = []
        var issues: [TemplateImportIssue] = []
        var seen = Set<String>()
        var section = ""
        for (i, r) in rows.dropFirst().enumerated() {
            func v(_ c: Int?) -> String { (c.flatMap { $0 < r.count ? r[$0] : nil } ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
            if r.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) { continue }
            let row = "\(i + 2)"   // spreadsheet row number (header = 1)
            if !v(cSection).isEmpty { section = v(cSection) }
            let rawName = v(cName)
            let rType = v(cType).lowercased()
            let rawLabel = stripHTML(v(cLabel))
            guard !rawName.isEmpty else {
                issues.append(.init(item: row, name: rawLabel, reason: .noName, imported: false)); continue
            }
            switch rType {
            case "descriptive": issues.append(.init(item: row, name: rawName, reason: .descriptive, detail: rType, imported: false)); continue
            case "file": issues.append(.init(item: row, name: rawName, reason: .fileUpload, detail: rType, imported: false)); continue
            case "calc", "sql": issues.append(.init(item: row, name: rawName, reason: .calculated, detail: v(cChoices), imported: false)); continue
            default: break
            }
            let key = FieldDictionaryLoader.sanitizeKey(rawName)
            guard !key.isEmpty else { issues.append(.init(item: row, name: rawName, reason: .noName, imported: false)); continue }
            guard seen.insert(key).inserted else {
                issues.append(.init(item: row, name: rawName, reason: .duplicate, imported: false)); continue
            }
            var type: FieldType
            switch rType {
            case "radio", "dropdown", "checkbox": type = .categorical
            case "yesno", "truefalse": type = .boolean
            case "slider": type = .integer
            case "text", "notes", "": type = .text
            default:
                type = .text
                issues.append(.init(item: row, name: rawName, reason: .unknownType, detail: rType, imported: true))
            }
            if rType == "checkbox" { issues.append(.init(item: row, name: rawName, reason: .checkboxAsSingle, imported: true)) }
            let valid = v(cValid).lowercased()
            if type == .text {
                if valid.hasPrefix("integer") { type = .integer }
                else if valid.hasPrefix("number") { type = .number }
                else if valid.hasPrefix("datetime") { type = .datetime }
                else if valid.hasPrefix("date") { type = .date }
            }
            var codes: [Code] = []
            if type == .categorical { codes = FieldDictionaryLoader.parseCodes(v(cChoices)) }
            if rType == "yesno" { codes = [Code(code: "1", label: "是", labelEn: "Yes"), Code(code: "0", label: "否", labelEn: "No")] }
            if rType == "truefalse" { codes = [Code(code: "1", label: "正确", labelEn: "True"), Code(code: "0", label: "错误", labelEn: "False")] }
            let note = stripHTML(v(cNote))
            var (label, unit) = splitUnit(label: rawLabel)
            let noteUnit = Self.unit(inNote: note)
            if !noteUnit.isEmpty { unit = noteUnit }
            if label.isEmpty { label = rawName }
            // Definition: the Field Note, unless it only carried the unit.
            let definition = noteUnit == note ? "" : note
            var f = FieldDefinition(projectId: "", key: key, fieldNumber: 1001 + fields.count,
                                    group: !v(cForm).isEmpty ? prettyForm(v(cForm), section: section) : section,
                                    label: label, type: type, unit: unit,
                                    codingTable: codes.isEmpty ? nil : CodingTable(name: key, codes: codes),
                                    requirement: v(cReq).lowercased().hasPrefix("y") ? .required : .optional,
                                    condition: v(cBranch), definition: definition, collection: .manual,
                                    minValue: number(v(cMin)), maxValue: number(v(cMax)), sortOrder: fields.count + 1)
            if !v(cAnn).isEmpty, f.definition.isEmpty { f.definition = v(cAnn) }
            fields.append(f)
        }
        return (fields, issues)
    }

    /// Form names are machine names ("pleural_test"); keep them, but a section header is the nicer group when the
    /// form only has one.
    static func prettyForm(_ form: String, section: String) -> String { form }

    static func number(_ s: String) -> Double? {
        let t = s.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return nil }
        return Double(t)
    }

    static func stripHTML(_ s: String) -> String {
        guard s.contains("<") else { return s }
        var out = "", inTag = false
        for ch in s {
            if ch == "<" { inTag = true } else if ch == ">" { inTag = false } else if !inTag { out.append(ch) }
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    // MARK: ② CDISC ODM 1.3

    public static func odm(_ data: Data) throws -> (name: String, description: String, fields: [FieldDefinition], issues: [TemplateImportIssue]) {
        let doc = try ODMDocument.parse(data)
        var fields: [FieldDefinition] = []
        var issues: [TemplateImportIssue] = []
        var seen = Set<String>()
        var usedItems = Set<String>()

        // Group order: FormDef → ItemGroupRef order; groups not referenced by a form follow in file order.
        var groupOrder: [String] = []
        for f in doc.forms { for g in f where !groupOrder.contains(g) { groupOrder.append(g) } }
        for g in doc.groups.map(\.oid) where !groupOrder.contains(g) { groupOrder.append(g) }

        for goid in groupOrder {
            guard let g = doc.groups.first(where: { $0.oid == goid }) else { continue }
            let groupName = g.label(preferring: "zh").isEmpty ? g.name : g.label(preferring: "zh")
            for ref in g.items {
                guard let item = doc.items[ref.oid] else {
                    issues.append(.init(item: ref.oid, name: ref.oid, reason: .missingItem, imported: false)); continue
                }
                if usedItems.contains(ref.oid) { continue }
                usedItems.insert(ref.oid)
                if !ref.methodOID.isEmpty {
                    issues.append(.init(item: item.oid, name: item.name, reason: .calculated, detail: ref.methodOID, imported: false)); continue
                }
                let rawName = !item.sasName.isEmpty && item.name.isEmpty ? item.sasName : (item.name.isEmpty ? item.oid : item.name)
                let key = FieldDictionaryLoader.sanitizeKey(rawName)
                guard !key.isEmpty else { issues.append(.init(item: item.oid, name: rawName, reason: .noName, imported: false)); continue }
                guard seen.insert(key).inserted else {
                    issues.append(.init(item: item.oid, name: rawName, reason: .duplicate, imported: false)); continue
                }
                var type: FieldType
                switch item.dataType.lowercased() {
                case "integer": type = .integer
                case "float", "double", "decimal": type = .number
                case "date", "partialdate", "incompletedate": type = .date
                case "datetime", "partialdatetime", "incompletedatetime": type = .datetime
                case "boolean": type = .boolean
                case "text", "string", "time", "partialtime", "uri", "hexbinary", "base64binary", "hexfloat", "base64float", "durationdatetime", "intervaldatetime", "": type = .text
                default:
                    type = .text
                    issues.append(.init(item: item.oid, name: rawName, reason: .unknownType, detail: item.dataType, imported: true))
                }
                var codes: [Code] = []
                if !item.codeListOID.isEmpty {
                    if let cl = doc.codeLists[item.codeListOID] {
                        codes = cl.map { Code(code: $0.value, label: $0.label(preferring: "zh"), labelEn: $0.label(preferring: "en", strict: true)) }
                        type = .categorical
                    } else {
                        issues.append(.init(item: item.oid, name: rawName, reason: .missingCodeList, detail: item.codeListOID, imported: true))
                    }
                }
                let question = item.question.label(preferring: "zh")
                var (label, unitFromLabel) = splitUnit(label: question)
                if label.isEmpty { label = rawName }
                let en = splitUnit(label: item.question.label(preferring: "en", strict: true)).label
                var unit = item.unitOIDs.compactMap { doc.units[$0] }.first ?? ""
                if unit.isEmpty { unit = unitFromLabel }
                unitFromLabel = ""
                var labels: [String: String] = [:]
                for (lang, text) in item.question.texts where !lang.isEmpty && !lang.hasPrefix("zh") && !lang.hasPrefix("en") {
                    labels[String(lang.prefix(2))] = splitUnit(label: text).label
                }
                if let hant = item.question.texts.first(where: { $0.lang.lowercased() == "zh-hant" || $0.lang.lowercased() == "zh-tw" }) {
                    labels["zh-Hant"] = splitUnit(label: hant.text).label
                }
                var f = FieldDefinition(projectId: "", key: key, fieldNumber: 1001 + fields.count, group: groupName,
                                        label: label, labelEn: en, type: type, unit: unit,
                                        codingTable: codes.isEmpty ? nil : CodingTable(name: key, codes: codes),
                                        requirement: ref.mandatory ? .required : .optional,
                                        definition: item.description.label(preferring: "zh"), collection: .manual,
                                        minValue: item.min, maxValue: item.max, sortOrder: fields.count + 1)
                f.labels = labels
                fields.append(f)
            }
        }
        // ItemDefs that no group references.
        for oid in doc.itemOrder where !usedItems.contains(oid) {
            issues.append(.init(item: oid, name: doc.items[oid]?.name ?? oid, reason: .missingItem, detail: "ItemGroupRef", imported: false))
        }
        return (doc.studyName, doc.studyDescription, fields, issues)
    }
}

// MARK: - minimal ODM 1.3 reader (MetaDataVersion only; ClinicalData is ignored)

struct ODMText: Sendable {
    var texts: [(lang: String, text: String)] = []
    func label(preferring lang: String, strict: Bool = false) -> String {
        let l = lang.lowercased()
        if l == "zh", let t = texts.first(where: { let x = $0.lang.lowercased(); return x == "zh" || x == "zh-cn" || x == "zh-hans" }) { return t.text }
        if let t = texts.first(where: { $0.lang.lowercased().hasPrefix(l) }) { return t.text }
        if strict { return "" }
        return texts.first(where: { $0.lang.isEmpty })?.text ?? texts.first?.text ?? ""
    }
}

struct ODMDocument {
    struct ItemRef { var oid: String; var mandatory: Bool; var methodOID: String }
    struct Group { var oid: String; var name: String; var description = ODMText(); var items: [ItemRef] = []
        func label(preferring l: String) -> String { description.label(preferring: l, strict: true) }
    }
    struct Item {
        var oid: String; var name: String; var sasName: String; var dataType: String
        var question = ODMText(); var description = ODMText()
        var codeListOID = ""; var unitOIDs: [String] = []; var min: Double?; var max: Double?
    }
    struct CodeItem { var value: String; var decode = ODMText()
        func label(preferring l: String, strict: Bool = false) -> String {
            let s = decode.label(preferring: l, strict: strict); return s.isEmpty && !strict ? value : s
        }
    }

    var studyName = ""
    var studyDescription = ""
    var forms: [[String]] = []
    var groups: [Group] = []
    var items: [String: Item] = [:]
    var itemOrder: [String] = []
    var codeLists: [String: [CodeItem]] = [:]
    var units: [String: String] = [:]

    static func parse(_ data: Data) throws -> ODMDocument {
        let d = Delegate()
        let p = XMLParser(data: data)
        p.shouldProcessNamespaces = true
        p.delegate = d
        guard p.parse() else { throw TemplateFileImportError.badXML(p.parserError.map { "\($0)" } ?? "") }
        guard d.sawODM else { throw TemplateFileImportError.unrecognized }
        return d.doc
    }

    final class Delegate: NSObject, XMLParserDelegate {
        var doc = ODMDocument()
        var sawODM = false
        var stack: [String] = []
        var text = ""
        var lang = ""
        var curForm: [String]?
        var curGroup: Group?
        var curItem: Item?
        var curCodeList: (oid: String, items: [CodeItem])?
        var curCode: CodeItem?
        var curUnit: (oid: String, symbol: String, name: String)?
        var rangeComparator = ""
        var rangeValues: [String] = []

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                    attributes a: [String: String] = [:]) {
            stack.append(name)
            text = ""
            switch name {
            case "ODM": sawODM = true
            case "FormDef": curForm = []
            case "ItemGroupRef": curForm?.append(a["ItemGroupOID"] ?? "")
            case "ItemGroupDef": curGroup = Group(oid: a["OID"] ?? "", name: a["Name"] ?? a["OID"] ?? "")
            case "ItemRef":
                curGroup?.items.append(ItemRef(oid: a["ItemOID"] ?? "", mandatory: (a["Mandatory"] ?? "").lowercased() == "yes",
                                               methodOID: a["MethodOID"] ?? ""))
            case "ItemDef":
                curItem = Item(oid: a["OID"] ?? "", name: a["Name"] ?? "", sasName: a["SASFieldName"] ?? "", dataType: a["DataType"] ?? "")
                doc.itemOrder.append(a["OID"] ?? "")
            case "CodeListRef": curItem?.codeListOID = a["CodeListOID"] ?? ""
            case "MeasurementUnitRef": curItem?.unitOIDs.append(a["MeasurementUnitOID"] ?? "")
            case "RangeCheck": rangeComparator = a["Comparator"] ?? ""; rangeValues = []
            case "CodeList": curCodeList = (a["OID"] ?? "", [])
            case "CodeListItem", "EnumeratedItem": curCode = CodeItem(value: a["CodedValue"] ?? "")
            case "MeasurementUnit": curUnit = (a["OID"] ?? "", "", a["Name"] ?? "")
            case "TranslatedText": lang = a["lang"] ?? a["xml:lang"] ?? ""
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let parent = stack.count >= 2 ? stack[stack.count - 2] : ""
            let grand = stack.count >= 3 ? stack[stack.count - 3] : ""
            switch name {
            case "StudyName": doc.studyName = t
            case "StudyDescription": doc.studyDescription = t
            case "FormDef": if let f = curForm { doc.forms.append(f) }; curForm = nil
            case "ItemGroupDef": if let g = curGroup { doc.groups.append(g) }; curGroup = nil
            case "ItemDef": if let i = curItem { doc.items[i.oid] = i }; curItem = nil
            case "CheckValue": rangeValues.append(t)
            case "RangeCheck":
                if let v = rangeValues.first.flatMap(Double.init) {
                    switch rangeComparator.uppercased() {
                    case "GE", "GT": curItem?.min = v
                    case "LE", "LT": curItem?.max = v
                    case "IN" where rangeValues.count == 2:
                        curItem?.min = Double(rangeValues[0]); curItem?.max = Double(rangeValues[1])
                    default: break
                    }
                }
            case "CodeListItem", "EnumeratedItem":
                if let c = curCode { curCodeList?.items.append(c) }; curCode = nil
            case "CodeList": if let c = curCodeList { doc.codeLists[c.oid] = c.items }; curCodeList = nil
            case "Symbol": break
            case "MeasurementUnit":
                if let u = curUnit { doc.units[u.oid] = u.symbol.isEmpty ? u.name : u.symbol }; curUnit = nil
            case "TranslatedText":
                let entry = (lang: lang, text: t)
                if grand == "Question" || parent == "Question" { if stack.contains("ItemDef") { curItem?.question.texts.append(entry) } }
                else if parent == "Description" || grand == "Description" {
                    if stack.contains("ItemDef") { curItem?.description.texts.append(entry) }
                    else if stack.contains("ItemGroupDef") { curGroup?.description.texts.append(entry) }
                }
                else if parent == "Decode" { curCode?.decode.texts.append(entry) }
                else if parent == "Symbol" { if curUnit != nil, curUnit!.symbol.isEmpty || lang.isEmpty || lang.hasPrefix("en") { curUnit?.symbol = t } }
                lang = ""
            default: break
            }
            stack.removeLast()
            text = ""
        }
    }
}
