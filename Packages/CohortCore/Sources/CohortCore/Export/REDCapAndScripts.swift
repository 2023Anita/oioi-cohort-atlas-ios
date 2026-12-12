// OiOi Cohort Atlas · REDCap-compatible export and R / Python reader scripts.

import Foundation

public enum REDCap {
    /// REDCap import needs numeric choice codes for radio/dropdown fields: codes are numbered 1…n in the coding
    /// table's order and the original code is kept in the label ("1, 男" …). Missing codes are exported as
    /// REDCap "Missing Data Codes" (enable them in Project Setup → Additional customizations: ND, NR, NA, UV).
    public static func export(fields: [FieldDefinition], patients: [Patient], values: [FieldValue]) -> (dictionaryCSV: String, dataCSV: String) {
        var dict: [[String]] = [["Variable / Field Name", "Form Name", "Section Header", "Field Type", "Field Label",
                                 "Choices, Calculations, OR Slider Labels", "Field Note", "Text Validation Type OR Show Slider Number",
                                 "Text Validation Min", "Text Validation Max", "Identifier?", "Branching Logic (Show field only if...)",
                                 "Required Field?", "Custom Alignment", "Question Number (surveys only)", "Matrix Group Name",
                                 "Matrix Ranking?", "Field Annotation"]]
        func row(_ name: String, _ form: String, _ type: String, _ label: String, choices: String = "", note: String = "",
                 validation: String = "", min: String = "", max: String = "", required: Bool = false, annotation: String = "") -> [String] {
            [name, form, "", type, label, choices, note, validation, min, max, "", "", required ? "y" : "", "", "", "", "", annotation]
        }
        dict.append(row("record_id", "cohort", "text", "Study code"))
        // Variables: one per (field, instance, slot) that occurs.
        var columns: [(FieldDefinition, Int, Int, String)] = []
        for f in fields {
            var pairs = Set(values.filter { $0.fieldKey == f.key }.map { [$0.instance, $0.arrayIndex] })
            pairs.insert([0, 0])
            for p in pairs.sorted(by: { ($0[0], $0[1]) < ($1[0], $1[1]) }) {
                let name = String(Exporter.columnName(f, instance: p[0], array: p[1]).replacingOccurrences(of: "__", with: "_").prefix(100))
                columns.append((f, p[0], p[1], name))
            }
        }
        for (f, i, a, name) in columns {
            let suffix = (i > 0 ? " [instance \(i)]" : "") + (a > 0 ? " [#\(a)]" : "")
            let form = f.group.isEmpty ? "cohort" : FieldDictionaryLoader.sanitizeKey(f.group)
            switch f.type {
            case .categorical:
                let choices = (f.codingTable?.codes ?? []).enumerated().map { "\($0.offset + 1), \($0.element.label)" }.joined(separator: " | ")
                dict.append(row(name, form, "dropdown", f.label + suffix, choices: choices, note: f.unit, required: f.requirement == .required,
                                annotation: "\(f.displayId)"))
            case .integer:
                dict.append(row(name, form, "text", f.label + suffix, note: f.unit, validation: "integer",
                                min: f.minValue.map(Num.text) ?? "", max: f.maxValue.map(Num.text) ?? "", required: f.requirement == .required, annotation: f.displayId))
            case .number:
                dict.append(row(name, form, "text", f.label + suffix, note: f.unit, validation: "number",
                                min: f.minValue.map(Num.text) ?? "", max: f.maxValue.map(Num.text) ?? "", required: f.requirement == .required, annotation: f.displayId))
            case .date:
                dict.append(row(name, form, "text", f.label + suffix, validation: "date_ymd", annotation: f.displayId))
            case .datetime:
                dict.append(row(name, form, "text", f.label + suffix, validation: "datetime_ymd", annotation: f.displayId))
            case .boolean:
                dict.append(row(name, form, "yesno", f.label + suffix, annotation: f.displayId))
            case .text:
                dict.append(row(name, form, "text", f.label + suffix, note: f.unit, annotation: f.displayId))
            }
        }
        // Data.
        let byPF = Dictionary(grouping: values, by: { "\($0.patientId)|\($0.fieldKey)" })
        var data: [[String]] = [["record_id"] + columns.map(\.3)]
        for p in patients.sorted(by: { $0.studyCode < $1.studyCode }) {
            var r = [p.studyCode]
            for (f, i, a, _) in columns {
                let c = (byPF["\(p.id)|\(f.key)"] ?? []).filter { $0.instance == i && $0.arrayIndex == a }
                guard let v = c.first(where: \.isPresent) ?? c.first else { r.append(""); continue }
                if let m = v.missing { r.append(m.rawValue); continue }
                var text = v.value ?? ""
                if f.type == .categorical, let i = f.codingTable?.codes.firstIndex(where: { $0.code == text }) { text = String(i + 1) }
                if f.type == .number || f.type == .integer {
                    // REDCap number validation rejects "<0.5": export the limit, flagged in the README.
                    text = String(text.drop { "<>≤≥= ".contains($0) })
                }
                r.append(text)
            }
            data.append(r)
        }
        return (CSV.write(dict), CSV.write(data))
    }
}

public enum Scripts {
    static func missingTokens(_ style: MissingStyle) -> [String] {
        switch style {
        case .code: MissingCode.allCases.map(\.rawValue)
        case .numeric: MissingCode.allCases.map { String($0.numeric) }
        case .blank: []
        }
    }

    public static func r(dataFile: String, shape: ExportShape, fields: [FieldDefinition], missingStyle: MissingStyle, labelRow: Bool) -> String {
        let na = (["\"\""] + missingTokens(missingStyle).map { "\"\($0)\"" }).joined(separator: ", ")
        var factors = ""
        if shape != .long {
            for f in fields where f.type == .categorical {
                guard let codes = f.codingTable?.codes, !codes.isEmpty else { continue }
                let lv = codes.map { "\"\(rEscape($0.code))\"" }.joined(separator: ", ")
                let lb = codes.map { "\"\(rEscape($0.label))\"" }.joined(separator: ", ")
                factors += "for (col in grep(\"^\(f.key)($|__)\", names(d), value = TRUE)) d[[col]] <- factor(d[[col]], levels = c(\(lv)), labels = c(\(lb)))\n"
            }
        }
        return """
        # OiOi Cohort Atlas — reader for \(dataFile)
        # Missing codes (ND/NR/NA/UV or −91…−94) become NA; the reason stays available in the long export.
        # Censored values such as "<0.5" are kept as text in numeric columns: convert them deliberately (see helper).

        d <- read.csv("\(dataFile)", fileEncoding = "UTF-8-BOM", na.strings = c(\(na)),
                      stringsAsFactors = FALSE, check.names = FALSE\(labelRow ? ", skip = 0)[-1, ]  # drop the label row" : ")")

        # Coding tables → factors
        \(factors.isEmpty ? "# (no categorical fields)\n" : factors)
        # Helper: numeric value of a possibly censored result. limit = "limit" uses the bound, "half" uses half of "<" bounds.
        as_lab_number <- function(x, censored = c("limit", "half", "na")) {
          censored <- match.arg(censored)
          x <- as.character(x)
          lt <- grepl("^[<≤]", x); gt <- grepl("^[>≥]", x)
          v <- suppressWarnings(as.numeric(sub("^[<>≤≥=]+", "", x)))
          if (censored == "half") v[lt] <- v[lt] / 2
          if (censored == "na") v[lt | gt] <- NA
          v
        }

        str(d)

        """
    }

    public static func python(dataFile: String, shape: ExportShape, fields: [FieldDefinition], missingStyle: MissingStyle, labelRow: Bool) -> String {
        let na = missingTokens(missingStyle).map { "\"\($0)\"" }.joined(separator: ", ")
        var maps = ""
        if shape != .long {
            for f in fields where f.type == .categorical {
                guard let codes = f.codingTable?.codes, !codes.isEmpty else { continue }
                let m = codes.map { "\"\(pyEscape($0.code))\": \"\(pyEscape($0.label))\"" }.joined(separator: ", ")
                maps += "    \"\(f.key)\": {\(m)},\n"
            }
        }
        return """
        # OiOi Cohort Atlas — reader for \(dataFile)
        # Missing codes (ND/NR/NA/UV or −91…−94) become NaN. Censored values such as "<0.5" stay text; see lab_number().
        import re
        import pandas as pd

        MISSING = [\(na)]
        LABELS = {
        \(maps)}

        d = pd.read_csv("\(dataFile)", encoding="utf-8-sig", na_values=MISSING, keep_default_na=False, dtype=str\(labelRow ? ", skiprows=[1]" : ""))
        d = d.replace({"": None})

        for key, mapping in LABELS.items():
            for col in [c for c in d.columns if c == key or c.startswith(key + "__")]:
                d[col] = pd.Categorical(d[col].map(mapping), categories=list(mapping.values()))


        def lab_number(series, censored="limit"):
            \"\"\"Numeric value of results that may be censored ("<0.5"). censored: limit | half | na\"\"\"
            s = series.astype("string")
            lt = s.str.match(r"^[<≤]").fillna(False)
            gt = s.str.match(r"^[>≥]").fillna(False)
            v = pd.to_numeric(s.str.replace(r"^[<>≤≥=]+", "", regex=True), errors="coerce")
            if censored == "half":
                v[lt] = v[lt] / 2
            elif censored == "na":
                v[lt | gt] = float("nan")
            return v


        if __name__ == "__main__":
            print(d.head())
            print(d.dtypes)

        """
    }

    static func rEscape(_ s: String) -> String { s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") }
    static func pyEscape(_ s: String) -> String { rEscape(s) }
}
