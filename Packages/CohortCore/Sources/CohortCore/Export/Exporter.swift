// OiOi Cohort Atlas · export: "choose indicators, then the shape the research question needs".
// Every export is a bundle: data (CSV / XLSX / REDCap), Codebook (CSV + Markdown), README with the dataset
// version id, R and Python reader scripts, missing-data report and the recipe itself (re-run with one tap).

import Foundation

public enum ExportShape: String, Codable, Sendable, CaseIterable {
    /// One row per patient; instances > 0 and array slots become suffixed columns.
    case widePerPatient
    /// One row per patient × instance.
    case widePerInstance
    /// One row per measurement (study_code, field, instance, array, value, …).
    case long
    /// One row per admission (encounter): admission columns + fields evaluated within the admission.
    case widePerEncounter
    /// One row per ward stay (transfer): stay columns + fields evaluated within the stay.
    case widePerStay

    public var isStayLevel: Bool { self == .widePerEncounter || self == .widePerStay }
}

public enum ExportFormat: String, Codable, Sendable, CaseIterable { case csv, xlsx, redcap }

public enum MissingStyle: String, Codable, Sendable, CaseIterable {
    /// ND / NR / NA / UV
    case code
    /// −91 … −94
    case numeric
    /// empty cell (codes listed in the missing report only)
    case blank
}

public struct RecipeField: Codable, Sendable, Hashable {
    public var fieldKey: String
    /// Optional time rule: when set, the value is (re)derived with this rule at export time.
    public var rule: DerivationRule?
    public init(fieldKey: String, rule: DerivationRule? = nil) { self.fieldKey = fieldKey; self.rule = rule }
}

public struct ExportRecipe: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var projectId: String
    public var name: String
    public var fields: [RecipeField]
    public var shape: ExportShape
    public var formats: [ExportFormat]
    public var missingStyle: MissingStyle
    /// Include only values that were reviewed (accepted / edited / imported / derived from reviewed facts).
    /// b13 (P0-5): on by default — values waiting for review stay out unless the person turns this off.
    public var reviewedOnly: Bool
    /// Add a second header row with the field labels (CSV / XLSX only; never for REDCap).
    public var labelRow: Bool
    public var createdAt: Date
    /// Prediction export: every field with a derivation rule is re-derived using only facts known (report time) by
    /// anchor + hours. nil = ordinary export.
    public var predictionCutoff: PredictionCutoff?

    public init(id: String = NewID.make(), projectId: String, name: String, fields: [RecipeField], shape: ExportShape = .widePerPatient,
                formats: [ExportFormat] = [.csv], missingStyle: MissingStyle = .code, reviewedOnly: Bool = true,
                labelRow: Bool = false, createdAt: Date = Date(), predictionCutoff: PredictionCutoff? = nil) {
        self.id = id; self.projectId = projectId; self.name = name; self.fields = fields; self.shape = shape
        self.formats = formats; self.missingStyle = missingStyle; self.reviewedOnly = reviewedOnly; self.labelRow = labelRow
        self.createdAt = createdAt; self.predictionCutoff = predictionCutoff
    }

    enum CodingKeys: String, CodingKey {
        case id, projectId, name, fields, shape, formats, missingStyle, reviewedOnly, labelRow, createdAt, predictionCutoff
    }

    /// Tolerant decoding (recipes saved before the prediction cutoff existed).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(String.self, forKey: .id), projectId: try c.decode(String.self, forKey: .projectId),
                  name: try c.decode(String.self, forKey: .name), fields: try c.decode([RecipeField].self, forKey: .fields),
                  shape: try c.decodeIfPresent(ExportShape.self, forKey: .shape) ?? .widePerPatient,
                  formats: try c.decodeIfPresent([ExportFormat].self, forKey: .formats) ?? [.csv],
                  missingStyle: try c.decodeIfPresent(MissingStyle.self, forKey: .missingStyle) ?? .code,
                  reviewedOnly: try c.decodeIfPresent(Bool.self, forKey: .reviewedOnly) ?? false,
                  labelRow: try c.decodeIfPresent(Bool.self, forKey: .labelRow) ?? false,
                  createdAt: try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date(timeIntervalSince1970: 0),
                  predictionCutoff: try c.decodeIfPresent(PredictionCutoff.self, forKey: .predictionCutoff))
    }
}

public struct ExportFile: Sendable, Hashable {
    public var name: String
    public var data: Data
    public init(name: String, data: Data) { self.name = name; self.data = data }
    public init(name: String, text: String) { self.name = name; self.data = Data(text.utf8) }
}

public struct ExportInput: Sendable {
    public var project: Project
    public var fields: [FieldDefinition]
    public var patients: [Patient]
    public var values: [FieldValue]
    /// Frozen version, or nil for a draft export.
    public var version: DatasetVersion?
    public var generatedAt: Date
    public var appVersion: String
    /// Fact layer for admission / stay rows (needed only by `widePerEncounter` / `widePerStay`).
    public var context: DerivationContext?
    /// Project derivation rules; recipe time rules override them per field.
    public var rules: [DerivationRule]
    /// b13 (P0-5): QC issues open at export time (the app's QC run), written into README and export_summary.json.
    public var openQCIssues: Int?
    /// b19 (优化建议 v2 #7): who confirmed how much from the review card, and how much of it with the original page shown.
    public var reviewTrace: ReviewTrace?
    public init(project: Project, fields: [FieldDefinition], patients: [Patient], values: [FieldValue],
                version: DatasetVersion?, generatedAt: Date = Date(), appVersion: String = "",
                context: DerivationContext? = nil, rules: [DerivationRule] = [], openQCIssues: Int? = nil, reviewTrace: ReviewTrace? = nil) {
        self.project = project; self.fields = fields; self.patients = patients; self.values = values
        self.version = version; self.generatedAt = generatedAt; self.appVersion = appVersion
        self.context = context; self.rules = rules; self.openQCIssues = openQCIssues; self.reviewTrace = reviewTrace
    }
}

public enum Exporter {
    // MARK: bundle

    public static func bundle(_ recipe: ExportRecipe, _ input: ExportInput) -> [ExportFile] {
        let fields = recipe.fields.compactMap { rf in input.fields.first { $0.key == rf.fieldKey } }
        var values = input.values.filter { v in fields.contains { $0.key == v.fieldKey } }
        let review = ExportReviewSummary(recipe: recipe, selectedValues: values, openQCIssues: input.openQCIssues,
                                         frozen: input.version?.metadata)
        if recipe.reviewedOnly { values = values.filter { $0.reviewStatus == .accepted || $0.reviewStatus == .edited } }
        let versionId = input.version?.versionId ?? "draft-" + String(Versioning.contentHash(patients: input.patients, values: values).prefix(8))
        let base = safeFileName(input.project.name.isEmpty ? "cohort" : input.project.name) + "_" + versionId
        var files: [ExportFile] = []

        let table: Table
        if recipe.shape.isStayLevel {
            var rules = Dictionary(input.rules.map { ($0.targetFieldKey, $0) }, uniquingKeysWith: { a, _ in a })
            for rf in recipe.fields { if let r = rf.rule { rules[rf.fieldKey] = r } }
            table = StayExport.table(fields: fields, patients: input.patients, values: values, shape: recipe.shape,
                                     missingStyle: recipe.missingStyle, context: input.context, rules: rules)
        } else {
            table = dataTable(fields: fields, patients: input.patients, values: values, shape: recipe.shape,
                              missingStyle: recipe.missingStyle, context: input.context)
        }
        if recipe.formats.contains(.csv) {
            var rows = [table.header]
            if recipe.labelRow { rows.append(labelRow(table.header, fields: fields)) }
            files.append(ExportFile(name: base + ".csv", text: CSV.write(rows + table.rows, bom: true)))
        }
        if recipe.formats.contains(.xlsx) {
            let cb = codebookTable(fields)
            let miss = missingTable(fields: fields, patients: input.patients, values: values)
            files.append(ExportFile(name: base + ".xlsx", data: XLSX.write([
                Table(name: "data", header: table.header, rows: recipe.labelRow ? [labelRow(table.header, fields: fields)] + table.rows : table.rows),
                cb, miss, ColumnReference.table()])))
        }
        if recipe.formats.contains(.redcap) {
            let rc = REDCap.export(fields: fields, patients: input.patients, values: values)
            files.append(ExportFile(name: base + "_redcap_data_dictionary.csv", text: rc.dictionaryCSV))
            files.append(ExportFile(name: base + "_redcap_import.csv", text: rc.dataCSV))
        }
        files.append(ExportFile(name: "codebook.csv", text: CSV.write([codebookTable(fields).header] + codebookTable(fields).rows, bom: true)))
        files.append(ExportFile(name: "codebook_columns.csv", text: CSV.write([ColumnReference.table().header] + ColumnReference.table().rows, bom: true)))
        let times = valueTimesTable(fields: fields, patients: input.patients, values: values)
        files.append(ExportFile(name: "value_times.csv", text: CSV.write([times.header] + times.rows, bom: true)))
        files.append(ExportFile(name: "codebook.md", text: codebookMarkdown(fields, project: input.project, versionId: versionId)))
        files.append(ExportFile(name: "missing_report.csv", text: CSV.write([missingTable(fields: fields, patients: input.patients, values: values).header]
                                                                            + missingTable(fields: fields, patients: input.patients, values: values).rows, bom: true)))
        files.append(ExportFile(name: "read_data.R", text: Scripts.r(dataFile: base + ".csv", shape: recipe.shape, fields: fields, missingStyle: recipe.missingStyle, labelRow: recipe.labelRow)))
        files.append(ExportFile(name: "read_data.py", text: Scripts.python(dataFile: base + ".csv", shape: recipe.shape, fields: fields, missingStyle: recipe.missingStyle, labelRow: recipe.labelRow)))
        files.append(ExportFile(name: "README.md", text: readme(recipe, input, versionId: versionId, fileBase: base, review: review)))
        files.append(ExportFile(name: "export_summary.json", data: review.json(versionId: versionId, generatedAt: input.generatedAt)))
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        if let json = try? enc.encode(recipe) { files.append(ExportFile(name: "recipe.json", data: json)) }
        return files
    }

    // MARK: data tables

    /// Column name for a (field, instance, array slot): key, key__i1, key__a2, key__i1_a2.
    public static func columnName(_ f: FieldDefinition, instance: Int, array: Int, arrayLabel: String? = nil) -> String {
        var s = f.key
        if instance > 0 { s += "__i\(instance)" }
        if array > 0 || arrayLabel != nil {
            s += instance > 0 ? "_" : "__"
            s += arrayLabel.map { FieldDictionaryLoader.sanitizeKey($0) } ?? "a\(array)"
        }
        return s
    }

    static func cellText(_ v: FieldValue?, _ style: MissingStyle) -> String {
        guard let v else { return "" }
        if let m = v.missing {
            switch style { case .code: return m.rawValue; case .numeric: return String(m.numeric); case .blank: return "" }
        }
        return v.value ?? ""
    }

    /// Where each value's source fact sits: admission, ward stay, its department and care-unit type.
    public struct FactPlacement: Sendable, Hashable {
        public var encounterId: String?
        public var stayId: String?
        public var department: String
        public var careUnit: String
    }

    /// Placement of the fact a value came from (by its source fact id, else by its fact time).
    public static func placement(_ v: FieldValue, context ctx: DerivationContext?) -> FactPlacement? {
        guard let ctx else { return nil }
        var enc: String?, stay: String?
        if let fid = v.sourceFactId {
            if let l = ctx.labs.first(where: { $0.id == fid }) { enc = l.encounterId; stay = l.transferId }
            else if let o = ctx.observations.first(where: { $0.id == fid }) { enc = o.encounterId; stay = o.transferId }
            else if let e = ctx.events.first(where: { $0.id == fid }) { enc = e.encounterId; stay = e.transferId }
            else if let t = ctx.transfers.first(where: { $0.id == fid }) { enc = t.encounterId; stay = t.id }
            else if let e = ctx.encounters.first(where: { $0.id == fid }) { enc = e.id }
        }
        if enc == nil, stay == nil, let t = v.factTime {
            let r = ctx.stays.resolve(patientId: v.patientId, at: t, precision: v.timePrecision)
            enc = r.encounterId; stay = r.transferId
        }
        let s = stay.flatMap { ctx.stays.stay(id: $0) }
        return FactPlacement(encounterId: enc, stayId: stay, department: s?.transfer.department ?? "",
                             careUnit: s?.transfer.careUnitType.rawValue ?? "")
    }

    static func timeText(_ v: FieldValue) -> String { v.factTime.map { DayMath.iso($0, precision: v.timePrecision) } ?? "" }

    /// One row per exported value: when its fact happened, which time that is, how precise, and which rule version made it.
    public static func valueTimesTable(fields: [FieldDefinition], patients: [Patient], values: [FieldValue]) -> Table {
        let code = Dictionary(patients.map { ($0.id, $0.studyCode) }, uniquingKeysWith: { a, _ in a })
        let keys = Set(fields.map(\.key))
        let rows = values.filter { keys.contains($0.fieldKey) && ($0.isPresent || $0.missing != nil) }.compactMap { v -> [String]? in
            guard let c = code[v.patientId] else { return nil }
            var row = [c, v.fieldKey, String(v.instance), String(v.arrayIndex), v.origin.rawValue, timeText(v)]
            row += [v.timeBasis?.rawValue ?? "", v.timePrecision?.rawValue ?? "", v.derivedByRuleKey ?? ""]
            row += [v.derivedByRuleVersion.map(String.init) ?? "", v.sourceFactId ?? "", v.reviewStatus.rawValue]
            return row
        }.sorted { $0.lexicographicallyPrecedes($1) }
        return Table(name: "value_times", header: ["study_code", "field_key", "instance", "array_index", "origin", "fact_time", "time_basis",
                                                   "time_precision", "rule_key", "rule_version", "source_fact_id", "review_status"], rows: rows)
    }

    public static func dataTable(fields: [FieldDefinition], patients: [Patient], values: [FieldValue], shape: ExportShape,
                                 missingStyle: MissingStyle, context: DerivationContext? = nil) -> Table {
        let pts = patients.sorted { $0.studyCode < $1.studyCode }
        let byPF = Dictionary(grouping: values, by: { "\($0.patientId)|\($0.fieldKey)" })
        func pick(_ p: Patient, _ f: FieldDefinition, _ i: Int, _ a: Int) -> FieldValue? {
            let c = (byPF["\(p.id)|\(f.key)"] ?? []).filter { $0.instance == i && $0.arrayIndex == a }
            return c.first(where: \.isPresent) ?? c.first
        }
        switch shape {
        case .long:
            var rows: [[String]] = []
            for p in pts {
                for f in fields {
                    for v in (byPF["\(p.id)|\(f.key)"] ?? []).sorted(by: { ($0.instance, $0.arrayIndex) < ($1.instance, $1.arrayIndex) }) {
                        let place = placement(v, context: context)
                        var row = [p.studyCode, f.displayId, f.key, String(v.instance), String(v.arrayIndex), cellText(v, missingStyle)]
                        row += [v.missing?.rawValue ?? "", f.unit, v.origin.rawValue, v.reviewStatus.rawValue]
                        row += [timeText(v), v.timeBasis?.rawValue ?? "", v.timePrecision?.rawValue ?? ""]
                        row += [v.derivedByRuleKey ?? "", v.derivedByRuleVersion.map(String.init) ?? ""]
                        row += [place?.encounterId ?? "", place?.stayId ?? "", place?.department ?? "", place?.careUnit ?? ""]
                        rows.append(row)
                    }
                }
            }
            return Table(name: "data", header: ["study_code", "field_id", "field_key", "instance", "array_index", "value",
                                                "missing_code", "unit", "origin", "review_status", "fact_time", "time_basis",
                                                "time_precision", "rule_key", "rule_version", "encounter_id", "stay_id", "department",
                                                "care_unit"], rows: rows)
        case .widePerPatient, .widePerInstance, .widePerEncounter, .widePerStay:
            // (Admission / stay rows are built by StayExport; without a fact layer they fall back to one row per patient.)
            // Columns: every (field, instance, slot) that occurs, in field order.
            var slots: [(FieldDefinition, Int, Int)] = []
            for f in fields {
                let vs = values.filter { $0.fieldKey == f.key }
                var pairs = Set(vs.map { [$0.instance, $0.arrayIndex] })
                pairs.insert([0, 0])
                for pr in pairs.sorted(by: { ($0[0], $0[1]) < ($1[0], $1[1]) }) {
                    if shape == .widePerInstance, pr[0] != 0, pairs.contains([0, pr[1]]) { continue }
                    slots.append((f, pr[0], pr[1]))
                }
            }
            if shape == .widePerInstance {
                let instances = Set(values.map(\.instance)).union([0]).sorted()
                let cols = slots.filter { $0.1 == 0 }
                let header = ["study_code", "instance"] + cols.map { f, _, a in columnName(f, instance: 0, array: a, arrayLabel: arrayLabel(f, a)) }
                var rows: [[String]] = []
                for p in pts {
                    for i in instances {
                        let cells = cols.map { f, _, a in cellText(pick(p, f, i, a), missingStyle) }
                        if i > 0 && cells.allSatisfy(\.isEmpty) { continue }
                        rows.append([p.studyCode, String(i)] + cells)
                    }
                }
                return Table(name: "data", header: header, rows: rows)
            }
            let header = ["study_code"] + slots.map { f, i, a in columnName(f, instance: i, array: a, arrayLabel: arrayLabel(f, a)) }
            let rows = pts.map { p in [p.studyCode] + slots.map { f, i, a in cellText(pick(p, f, i, a), missingStyle) } }
            return Table(name: "data", header: header, rows: rows)
        }
    }

    /// Slot names for long-template fields whose slots are items of a sibling "item" field are not known
    /// here; slots stay a1, a2 … unless the field itself is the item field.
    static func arrayLabel(_ f: FieldDefinition, _ a: Int) -> String? { nil }

    static func labelRow(_ header: [String], fields: [FieldDefinition]) -> [String] {
        header.map { h in
            if h == "study_code" { return "研究编号 / Study code" }
            if h == "instance" { return "随访次 / Instance" }
            let key = h.components(separatedBy: "__").first ?? h
            return fields.first { $0.key == key }?.label ?? h
        }
    }

    // MARK: codebook

    public static func codebookTable(_ fields: [FieldDefinition]) -> Table {
        let rows = fields.map { f -> [String] in
            let codes = (f.codingTable?.codes ?? []).map { "\($0.code)=\($0.label)" }.joined(separator: " | ")
            let missing = MissingCode.allCases.map { "\($0.rawValue)(\($0.numeric))=\($0.labelZh)/\($0.labelEn)" }.joined(separator: " | ")
            return [f.displayId, f.key, f.label, f.labelEn, f.group, f.type.rawValue, f.unit, codes, missing,
                    f.requirement.rawValue, f.condition, f.definition, f.collection.rawValue,
                    f.minValue.map(Num.text) ?? "", f.maxValue.map(Num.text) ?? ""]
        }
        return Table(name: "codebook", header: ["field_id", "field_key", "label", "label_en", "group", "type", "unit", "codes",
                                                "missing_codes", "requirement", "condition", "definition", "collection", "min", "max"],
                     rows: rows)
    }

    static func codebookMarkdown(_ fields: [FieldDefinition], project: Project, versionId: String) -> String {
        var md = "# Codebook — \(project.name)\n\nDataset version: `\(versionId)`\n\n"
        md += "Missing codes (all fields): " + MissingCode.allCases.map { "`\($0.rawValue)` / `\($0.numeric)` \($0.labelZh) (\($0.labelEn))" }.joined(separator: " · ") + "\n\n"
        for f in fields {
            md += "## \(f.displayId) · \(f.label)\n\n"
            md += "- Key: `\(f.key)`\n- Type: \(f.type.rawValue)" + (f.unit.isEmpty ? "" : "\n- Unit: \(f.unit)") + "\n"
            md += "- Requirement: \(f.requirement.rawValue)" + (f.condition.isEmpty ? "" : " — \(f.condition)") + "\n"
            md += "- Collection: \(f.collection.rawValue)\n"
            if !f.definition.isEmpty { md += "- Definition: \(f.definition)\n" }
            if let t = f.codingTable, !t.codes.isEmpty {
                md += "\n| Code | Label |\n|---|---|\n" + t.codes.map { "| \($0.code) | \($0.label)\($0.labelEn.isEmpty ? "" : " / " + $0.labelEn) |" }.joined(separator: "\n") + "\n"
            }
            md += "\n"
        }
        md += ColumnReference.markdown()
        return md
    }

    static func missingTable(fields: [FieldDefinition], patients: [Patient], values: [FieldValue]) -> Table {
        let rows = MissingAnalysis.reportRows(MissingAnalysis.analyze(fields: fields, patients: patients, values: values))
        return Table(name: "missing", header: rows[0], rows: Array(rows.dropFirst()))
    }

    static func readme(_ recipe: ExportRecipe, _ input: ExportInput, versionId: String, fileBase: String,
                       review: ExportReviewSummary? = nil) -> String {
        let shape: String = switch recipe.shape {
        case .widePerPatient: "wide, one row per patient"
        case .widePerInstance: "wide, one row per patient × instance"
        case .long: "long, one row per measurement"
        case .widePerEncounter: "wide, one row per admission (encounter)"
        case .widePerStay: "wide, one row per ward stay (transfer)"
        }
        let stayNote = recipe.shape.isStayLevel ? """

        ## Admission / ward-stay rows

        - `encounter_id` is the admission (hadm-like), `stay_id` the ward stay (transfer); `encounter_seq` / `stay_seq` count from 1 per patient / per admission. Join the two files on `encounter_id`.
        - Fields with a derivation rule are evaluated inside each row's interval (admission or stay): the rule's anchor window is dropped, "nearest" becomes "first in the interval", the stay scope (ICU / department) still applies. ICU variables count ICU stays that start in the interval.
        - Other fields are patient-level and repeat on every row of the patient.
        - Facts outside every stay are not in any stay row; the app's QC lists them.
        - Placement (rule `stay.dateOnly` v1): facts with a clock time are placed by timestamp. Date-only facts (`time_precision` = day, e.g. a height or weight recorded as a date) belong to an admission when their date is any day from the admit day to the discharge day inclusive, so an admission at 00:40 still takes a weight dated that day. On a day shared by two admissions (discharge day = next admit day) or two stays (transfer day), the admission / stay that begins that day wins.
        """ : ""

        let cutoffNote: String = recipe.predictionCutoff.map { c in
            let anchor: String = switch c.anchor {
            case .admission: "admission"; case .indexEvent: "index event"; case .icuAdmission, .transferIn(.icu): "first ICU admission"
            case .field(let k): "field \(k)"; case .transferIn(let u): "first \(u.rawValue) stay"; case .encounterAdmit(let n): "admission #\(n)"
            case .encounterDischarge: "first discharge"; case .none: "none"
            }
            return """
            - **Prediction cutoff:** every field with a derivation rule was re-derived using only facts *known* by \(anchor) + \(c.hours) h (report time; end of day for date-only times; facts without any time are left out). Stay / outcome measures count only what started before the cutoff. Hand-entered and imported values are exported as they are.

            """
        } ?? ""
        return """
        # \(input.project.name)

        - Dataset version: `\(versionId)`\(input.version == nil ? " (draft — not frozen)" : "")
        - Generated: \(DayMath.iso(input.generatedAt)) UTC · OiOi Cohort Atlas \(input.appVersion)
        - Recipe: \(recipe.name) · \(shape) · \(recipe.fields.count) fields · \(input.patients.count) patients
        - Ethics approval (as entered by the project owner): \(input.project.ethicsApprovalRef.isEmpty ? "not entered" : input.project.ethicsApprovalRef)
        \(review?.readmeLines ?? "")
        \(input.reviewTrace?.readmeLine ?? "")
        - Identity: no names, ID numbers, medical record or admission numbers are in this export (study codes only).

        ## Files

        - `\(fileBase).csv` / `.xlsx` — data (UTF-8 with BOM)
        - `codebook.csv`, `codebook.md` — field definitions, units and coding tables; `codebook_columns.csv` — every other column
        - `value_times.csv` — per value: fact time, which time it is (sample / report / …), its precision, rule key and version, review status
        - `export_summary.json` — review state of this export (reviewed-only, values waiting for review, open QC issues)
        - `missing_report.csv` — per-field missing rates and missing-code counts
        - `read_data.R`, `read_data.py` — readers that apply missing codes and value labels
        - `recipe.json` — the export recipe (import it in the app to reproduce this file)

        ## Conventions

        - Patients are identified only by study code. Dates are shifted per patient; intervals within a patient are exact.
        - Missing codes: ND = not done (−91), NR = not recorded (−92), NA = not applicable (−93), UV = unverifiable (−94).
        - Censored results keep their comparator (e.g. `<0.5`) unless the recipe's time rule says otherwise.
        - Times: lab values are placed by sample time (MIMIC charttime) and fall back to report time (storetime) only when no sample time is printed; `time_basis` says which. A time with precision `day` is a date only.
        \(cutoffNote)\(stayNote)

        This dataset was prepared with a research data curation tool. It is not a medical record and must not be used
        for diagnosis or treatment decisions.
        """
    }

    public static func safeFileName(_ s: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>| ").union(.newlines)
        let cleaned = String(String.UnicodeScalarView(s.unicodeScalars.map { bad.contains($0) ? "_" : $0 }))
        return String(cleaned.prefix(60))
    }
}

// MARK: - Value preparation for an export

public enum ExportPreparation {
    /// Values to export for a recipe:
    ///  • fields whose recipe entry carries a time rule are re-derived now (stored values are not touched; values a
    ///    reviewer entered by hand win over the rule);
    ///  • when a frozen `version` is given, every other field comes from that version's snapshot, so the export
    ///    matches the cited release exactly.
    public static func values(recipe: ExportRecipe, patients: [Patient], current: [FieldValue], context: DerivationContext,
                              version: DatasetVersion?, projectId: String, rules: [DerivationRule] = []) -> [FieldValue] {
        var context = context
        var ruleFor: [String: DerivationRule] = [:]
        for rf in recipe.fields { if let r = rf.rule { ruleFor[rf.fieldKey] = r } }
        // A prediction cutoff re-derives every field that has a rule (recipe override or project rule).
        if let c = recipe.predictionCutoff {
            context.cutoff = c
            let projectRules = Dictionary(rules.map { ($0.targetFieldKey, $0) }, uniquingKeysWith: { a, _ in a })
            for rf in recipe.fields where ruleFor[rf.fieldKey] == nil { if let r = projectRules[rf.fieldKey] { ruleFor[rf.fieldKey] = r } }
        }
        let overridden = Set(ruleFor.keys)
        var fresh: [FieldValue] = []
        for rf in recipe.fields {
            guard let rule = ruleFor[rf.fieldKey] else { continue }
            let manual = current.filter { $0.fieldKey == rf.fieldKey && $0.origin != .derived }
            let manualPatients = Set(manual.map(\.patientId))
            fresh += manual
            fresh += DerivationEngine.run(rule, context).map(\.value).filter { !manualPatients.contains($0.patientId) }
        }
        guard let v = version else {
            return current.filter { !overridden.contains($0.fieldKey) } + fresh
        }
        let byCode = Dictionary(patients.map { ($0.studyCode, $0.id) }, uniquingKeysWith: { a, _ in a })
        let frozen: [FieldValue] = CSV.parse(v.snapshotCSV).dropFirst().compactMap { r in
            guard r.count >= 6, let pid = byCode[r[0]], !overridden.contains(r[1]) else { return nil }
            return FieldValue(projectId: projectId, patientId: pid, fieldKey: r[1], instance: Int(r[2]) ?? 0, arrayIndex: Int(r[3]) ?? 0,
                              value: r[4].isEmpty ? nil : r[4], missing: MissingCode(rawValue: r[5]), origin: .imported)
        }
        return frozen + fresh
    }
}

// MARK: - Template refill (原 Excel 补录模板)

public enum TemplateRefill {
    /// Rows per sheet of the template, built from the research layer. Long sheets (with an item field) get one
    /// row per patient × filled slot.
    public static func rows(sheet: String, fields: [FieldDefinition], patients: [Patient], values: [FieldValue],
                            itemFieldKey: String? = nil, missingStyle: MissingStyle = .code) -> [[String: String]] {
        let sheetFields = fields.filter { $0.group == sheet }
        guard !sheetFields.isEmpty else { return [] }
        let byPF = Dictionary(grouping: values.filter { $0.instance == 0 }, by: { "\($0.patientId)|\($0.fieldKey)" })
        var out: [[String: String]] = []
        for p in patients.sorted(by: { $0.sourceRecordId.localizedStandardCompare($1.sourceRecordId) == .orderedAscending }) {
            let slots: [Int]
            if let ik = itemFieldKey { slots = Set((byPF["\(p.id)|\(ik)"] ?? []).map(\.arrayIndex)).sorted() } else { slots = [0] }
            for slot in slots {
                var row: [String: String] = [:]
                for f in sheetFields {
                    let c = (byPF["\(p.id)|\(f.key)"] ?? []).filter { $0.arrayIndex == slot || (slot > 0 && $0.arrayIndex == 0 && itemFieldKey != nil && f.key.hasSuffix("source_record_id")) }
                    if let v = c.first(where: \.isPresent) ?? c.first {
                        // Templates use the Chinese labels as codes; write the label of the code.
                        let text = v.missing.map { m in missingStyle == .code ? m.labelZh : "" } ?? (f.codingTable?.codes.first { $0.code == v.value }?.label ?? v.value ?? "")
                        if !text.isEmpty { row[f.label] = text }
                    }
                }
                if !row.isEmpty { out.append(row) }
            }
        }
        return out
    }
}

// MARK: - b13 (P0-5) review state of an export

/// How reviewed an export is: values in the chosen fields still waiting for review (left out when reviewed-only), open QC
/// issues, and — for an export of a frozen release — the counts recorded when it was frozen.
public struct ExportReviewSummary: Sendable, Hashable {
    public var reviewedOnly: Bool
    /// Values (present or coded) in the chosen fields with review status pending.
    public var pendingInSelection: Int
    public var openQCIssues: Int?
    public var frozenPending: Int?
    public var frozenOpenQC: Int?
    public var isFrozenRelease: Bool

    public init(recipe: ExportRecipe, selectedValues: [FieldValue], openQCIssues: Int?, frozen: DatasetMetadata?) {
        reviewedOnly = recipe.reviewedOnly
        pendingInSelection = selectedValues.filter { $0.reviewStatus == .pending && ($0.isPresent || $0.missing != nil) }.count
        self.openQCIssues = openQCIssues
        isFrozenRelease = frozen != nil
        frozenPending = frozen?.pendingReviewValues
        frozenOpenQC = frozen?.openQCIssues
    }

    var readmeLines: String {
        var out: [String] = []
        if isFrozenRelease {
            out.append("- Review state: values come from the frozen release" + (frozenPending.map { p in
                p > 0 ? "; ⚠︎ \(p) of them were still waiting for review when it was frozen" : "; every value was reviewed when it was frozen"
            } ?? " (frozen before review counts were recorded)") + (frozenOpenQC.map { "; \($0) QC issues were open at freeze" } ?? "") + ".")
        } else if reviewedOnly {
            out.append("- Review state: reviewed values only (accepted or edited by a person; imported and hand-entered values count as reviewed)."
                       + (pendingInSelection > 0 ? " \(pendingInSelection) values waiting for review were left out." : " No value was waiting for review."))
        } else {
            out.append(pendingInSelection > 0
                ? "- Review state: ⚠︎ includes \(pendingInSelection) values NOT yet reviewed by a person (review_status = pending in value_times.csv and the long table). Do not describe this dataset as fully reviewed."
                : "- Review state: every exported value was reviewed.")
        }
        if let q = openQCIssues { out.append("- Open QC issues at export: \(q)" + (q > 0 ? " (see the app's QC page)." : ".")) }
        return out.joined(separator: "\n")
    }

    func json(versionId: String, generatedAt: Date) -> Data {
        var o: [String: Any] = ["dataset_version": versionId, "generated_utc": DayMath.iso(generatedAt), "reviewed_only": reviewedOnly,
                                "pending_review_in_selection": pendingInSelection,
                                "pending_review_exported": (reviewedOnly || isFrozenRelease) ? 0 : pendingInSelection,
                                "frozen_release": isFrozenRelease]
        if let q = openQCIssues { o["open_qc_issues"] = q }
        if let p = frozenPending { o["frozen_pending_review_values"] = p }
        if let q = frozenOpenQC { o["frozen_open_qc_issues"] = q }
        return (try? JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys])) ?? Data("{}".utf8)
    }
}
