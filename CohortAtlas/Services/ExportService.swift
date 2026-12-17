// OiOi Cohort Atlas · write an export bundle to a protected temporary folder as one .zip for the share sheet.
// Recipe fields with a time rule are re-derived at export time (without touching the stored values).

import Foundation
import CohortCore
import CohortStore

enum ExportService {
    static func export(recipe: ExportRecipe, snapshot s: ProjectSnapshot, useVersion: Bool, dictionary: LabDictionary,
                       openQCIssues: Int? = nil, reviewTrace: ReviewTrace? = nil) throws -> URL {
        let ctx = s.derivationContext(dictionary: dictionary)
        let version = useVersion ? s.versions.first : nil
        let values = ExportPreparation.values(recipe: recipe, patients: s.patients, current: s.values, context: ctx,
                                              version: version, projectId: s.project.id, rules: s.rules)
        let input = ExportInput(project: s.project, fields: s.fields, patients: s.patients, values: values, version: version,
                                appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "",
                                context: ctx, rules: s.rules, openQCIssues: openQCIssues, reviewTrace: reviewTrace)
        let files = Exporter.bundle(recipe, input)
        let base = Exporter.safeFileName(s.project.name) + "_" + (version?.versionId ?? "draft")
        let zip = Zip.write(files.map { ZipEntry(name: base + "/" + $0.name, data: $0.data) })
        return try write(zip, name: base + ".zip")
    }

    static func refill(template: Data, fileName: String, snapshot s: ProjectSnapshot, missingStyle: MissingStyle) throws -> URL {
        var data = template
        let sheets = Set(s.fields.map(\.group)).filter { !$0.isEmpty }
        for sheet in sheets.sorted() {
            // Long sheet: has a categorical "item" field (指标 / 项目).
            let item = s.fields.first { $0.group == sheet && $0.type == .categorical && ["指标", "项目", "检验项目"].contains($0.label) }
            let rows = TemplateRefill.rows(sheet: sheet, fields: s.fields, patients: s.patients, values: s.values,
                                           itemFieldKey: item?.key, missingStyle: missingStyle)
            guard !rows.isEmpty else { continue }
            if let r = try? XLSX.refill(template: data, sheetName: sheet, rows: rows) { data = r.data }
        }
        let name = (fileName as NSString).deletingPathExtension + "_" + DayMath.iso(Date(), time: false) + ".xlsx"
        return try write(data, name: name)
    }

    static func write(_ data: Data, name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("exports", isDirectory: true)
        try? FileManager.default.removeItem(at: dir)          // keep only the latest export on disk
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        return url
    }
}
