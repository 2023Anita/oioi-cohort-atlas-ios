// OiOi Cohort Atlas · b27 UI test fixture (-CA_UITEST with -CA_UITEST_FIXTURE b27 only; in-memory database).
//  • 模板删除: one template saved on this device, 合成心内科模板（可删除）, and a project made from it earlier
//    (合成队列（来自模板）, one patient with one value) — deleting the template must leave that project as it is;
//  • 一键抽取: the selected project 合成肿瘤队列（一键抽取） (the b22 field dictionary) with two patients and four
//    admission records not extracted yet (the b17 synthetic segments), plus one record still waiting for a patient
//    (待归档). With -CA_B17_SIM pages are read slowly (-CA_B27_SLOW_PAGES seconds per page, for 取消 and the progress
//    screenshots) and a stand-in model answers. Synthetic data only.

import Foundation
import CohortCore
import CohortStore

enum B27Synthetic {
    static let templateName = "合成心内科模板（可删除）"
    static let secondTemplateName = "合成随访模板（可删除）"
    static let fromTemplateProject = "合成队列（来自模板）"
    static let projectName = "合成肿瘤队列（一键抽取）"
    static let unfiled = "待归档_外院病历_合成.pdf"
    static func fileName(_ k: Int) -> String { "住院病历_\(k + 1)_合成.pdf" }

    /// Simulated page reading for the b27 fixture (-CA_B27_SLOW_PAGES s per page), nil = the default.
    static var slowPages: Double? {
        guard AppModel.isUITest else { return nil }
        return AppModel.launchValue("-CA_B27_SLOW_PAGES").flatMap(Double.init)
    }
}

extension AppModel {
    func installB27Fixture() {
        guard let repo = repository else { return }
        hasSeenIntro = true
        introAcknowledged = true
        do {
            // 模板删除: a template of this device and a project made from it.
            var mine = TemplateLibrary.builtIn.first!
            mine.id = NewID.make(); mine.source = .user; mine.name = B27Synthetic.templateName; mine.names = [:]
            mine.summary = "合成示例：从内置模板另存，用于演示删除（SYNTHETIC）"; mine.summaries = [:]
            try repo.saveTemplate(mine)
            // A second one for 新建项目 (left swipe there; the chosen one falls back to 空白).
            var other = mine
            other.id = NewID.make(); other.name = B27Synthetic.secondTemplateName; other.createdAt = Date().addingTimeInterval(1)
            try repo.saveTemplate(other)
            let fromT = Project(name: B27Synthetic.fromTemplateProject, centerCode: "T", templateKey: mine.id, dateShiftPolicy: .alreadyShifted)
            let inst = mine.instantiate(projectId: fromT.id)
            _ = try repo.createProject(fromT, fields: inst.fields, rules: inst.rules, qc: inst.qc, actor: "UI 测试")
            let tp = Patient(projectId: fromT.id, studyCode: "T-0001", sex: .female, dateShiftDays: 0)
            try repo.addPatient(tp, actor: "UI 测试")
            if let f = inst.fields.first(where: { $0.type == .number }) {
                try repo.setValue(projectId: fromT.id, patientId: tp.id, fieldKey: f.key, value: "42", missing: nil, actor: "UI 测试")
            }

            // 一键抽取: four records not extracted yet + one 待归档.
            let p = Project(name: B27Synthetic.projectName, centerCode: "K", dateShiftPolicy: .alreadyShifted)
            let asa = CodingTable(name: "ASA", codes: (1...5).map { Code(code: "\($0)", label: ["Ⅰ", "Ⅱ", "Ⅲ", "Ⅳ", "Ⅴ"][$0 - 1] + "级") })
            let fields = [
                FieldDefinition(projectId: p.id, key: "admission_date", fieldNumber: 2701, group: "住院", label: "入院日期", type: .date, collection: .extracted),
                FieldDefinition(projectId: p.id, key: "discharge_date", fieldNumber: 2702, group: "住院", label: "出院日期", type: .date, collection: .extracted),
                FieldDefinition(projectId: p.id, key: "asa_class", fieldNumber: 2703, group: "麻醉", label: "ASA分级", type: .categorical,
                                codingTable: asa, collection: .extracted),
                FieldDefinition(projectId: p.id, key: "serum_cea", fieldNumber: 2704, group: "检验", label: "CEA", type: .number, unit: "ng/mL",
                                collection: .extracted, labItemId: 900001),
            ]
            _ = try repo.createProject(p, fields: fields, actor: "UI 测试")
            let pts = [Patient(projectId: p.id, studyCode: "K-0001", sex: .male, dateShiftDays: 0),
                       Patient(projectId: p.id, studyCode: "K-0002", sex: .female, dateShiftDays: 0)]
            for pt in pts { try repo.addPatient(pt, actor: "UI 测试") }
            let dir = try StorageLocation.filesDirectory()
            for k in 0..<5 {
                let id = NewID.make()
                let data = B17Synthetic.segment(k % B16Synthetic.admissions.count)
                try data.write(to: dir.appendingPathComponent("\(id).pdf"), options: .atomic)
                let filed = k < 4
                try repo.addDocument(Document(id: id, projectId: p.id, patientId: filed ? pts[k % 2].id : nil,
                                              fileName: filed ? B27Synthetic.fileName(k) : B27Synthetic.unfiled,
                                              storedPath: "Files/\(id).pdf", kind: .inpatientRecord, pageCount: 6, sha256: "b27-\(k)-\(id)",
                                              ocrText: "", textSource: .pdfText), actor: "UI 测试")
            }
            reloadProjects()
            select(p.id)
            section = .today
        } catch {
            errorMessage = AppErrorText.message(error)
        }
    }
}
