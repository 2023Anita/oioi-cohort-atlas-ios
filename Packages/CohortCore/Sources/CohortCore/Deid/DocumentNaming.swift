// OiOi Cohort Atlas · b13 (P0-4) stored document names.
// A picked file's own name often carries the patient's name ("张三_入院记录.pdf"). The research database stores
// 文档类型_日期_序号 instead (date = import day, sequence = the document's number in the project); the original name is
// kept only in the 身份对照表 on an identity-admin device, and nowhere else.

import Foundation

public enum DocumentNaming {
    /// File-name-safe kind labels (no spaces, no slashes) per app language.
    static let labels: [String: [DocumentKind: String]] = [
        "zh-Hans": [.labReport: "化验单", .admissionNote: "入院记录", .progressNote: "病程记录", .dischargeSummary: "出院小结",
                    .operativeNote: "手术操作记录", .pathologyReport: "病理报告", .imagingReport: "影像报告", .other: "其他文档", .inpatientRecord: "住院病历"],
        "zh-Hant": [.labReport: "化驗單", .admissionNote: "入院記錄", .progressNote: "病程記錄", .dischargeSummary: "出院小結",
                    .operativeNote: "手術操作記錄", .pathologyReport: "病理報告", .imagingReport: "影像報告", .other: "其他文件", .inpatientRecord: "住院病歷"],
        "en": [.labReport: "LabReport", .admissionNote: "AdmissionNote", .progressNote: "ProgressNote", .dischargeSummary: "DischargeSummary",
               .operativeNote: "OperativeNote", .pathologyReport: "PathologyReport", .imagingReport: "ImagingReport", .other: "Document", .inpatientRecord: "InpatientRecord"],
        "ja": [.labReport: "検査報告", .admissionNote: "入院記録", .progressNote: "経過記録", .dischargeSummary: "退院サマリー",
               .operativeNote: "手術処置記録", .pathologyReport: "病理報告", .imagingReport: "画像報告", .other: "その他文書", .inpatientRecord: "入院診療録"],
        "de": [.labReport: "Laborbefund", .admissionNote: "Aufnahmebefund", .progressNote: "Verlaufsnotiz", .dischargeSummary: "Entlassbrief",
               .operativeNote: "OP-Bericht", .pathologyReport: "Pathologiebefund", .imagingReport: "Bildgebungsbefund", .other: "Dokument", .inpatientRecord: "Krankenakte"],
    ]

    public static func kindLabel(_ kind: DocumentKind, language: String) -> String {
        let lang = language.hasPrefix("zh-Hant") || language == "zh-TW" || language == "zh-HK" ? "zh-Hant"
            : language.hasPrefix("zh") ? "zh-Hans" : String(language.prefix(2))
        return (labels[lang] ?? labels["en"]!)[kind] ?? "Document"
    }

    /// 文档类型_日期_序号.pdf, e.g. 化验单_2026-12-14_003.pdf (UTC calendar day of `date`).
    public static func storedName(kind: DocumentKind, date: Date, sequence: Int, language: String) -> String {
        let day = DayMath.iso(date, time: false)
        let seq = String(format: "%03d", max(1, sequence))
        return "\(kindLabel(kind, language: language))_\(day)_\(seq).pdf"
    }

    /// A name made by `storedName` (any language).
    public static func isStoredName(_ name: String) -> Bool {
        name.range(of: #"^[^_/\\]+_\d{4}-\d{2}-\d{2}_\d{3,}\.pdf$"#, options: .regularExpression) != nil
            && labels.values.contains { $0.values.contains { name.hasPrefix($0 + "_") } }
    }
}
