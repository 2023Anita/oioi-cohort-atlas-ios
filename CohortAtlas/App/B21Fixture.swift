// OiOi Cohort Atlas · b21 UI test fixture (-CA_UITEST with -CA_UITEST_FIXTURE b21 only; in-memory database).
// One synthetic pleural-effusion project, one patient and one 2-page record (出院小结 + a 血清 lab page), queued for
// extraction right after launch. With -CA_B17_SIM -CA_B21_SIM the stand-in model answers like MedGemma did in the
// eval (work/eval-cn): values with a leading colon, some also marked "ND", a 未记录 word, a pure ND, and a serum ADA put
// into the 胸水 ADA field — so the review cards show the recovered numbers with their highlight and the b21 notes.
// The field labels are not printed in the record, so the rules leave these fields to the model. Synthetic data only.

import SwiftUI
import UIKit
import CohortCore
import CohortStore

extension AppModel {
    func installB21Fixture() {
        guard let repo = repository else { return }
        do {
            let p = Project(name: "合成胸腔积液队列（缺失标记）", centerCode: "M", dateShiftPolicy: .alreadyShifted)
            func f(_ key: String, _ n: Int, _ label: String, _ en: String, _ unit: String, sp: SpecimenType? = nil) -> FieldDefinition {
                FieldDefinition(projectId: p.id, key: key, fieldNumber: n, group: "检验", label: label, labelEn: en, type: .number, unit: unit,
                                collection: .extracted, specimen: sp)
            }
            let fields = [
                f("wbc", 2101, "血白细胞计数", "WBC", "10^9/L"), f("hgb", 2102, "血红蛋白浓度", "Hb", "g/L"),
                f("crp", 2103, "C-反应蛋白定量", "CRP", "mg/L"), f("esr", 2104, "血沉速率", "ESR", "mm/h"),
                f("pf_ada", 2105, "胸水腺苷脱氨酶", "ADA", "U/L", sp: .pleuralFluid), f("pf_tp", 2106, "胸水总蛋白", "Pleural TP", "g/L", sp: .pleuralFluid),
            ]
            try repo.createProject(p, fields: fields, actor: "UI 测试")
            let patient = Patient(projectId: p.id, studyCode: "M-0001", sex: .male, dateShiftDays: 0)
            try repo.addPatient(patient, actor: "UI 测试")
            let dir = try StorageLocation.filesDirectory()
            let id = NewID.make()
            try B21Synthetic.record().write(to: dir.appendingPathComponent("\(id).pdf"), options: .atomic)
            try repo.addDocument(Document(id: id, projectId: p.id, patientId: patient.id, fileName: "出院小结_合成_b21.pdf",
                                          storedPath: "Files/\(id).pdf", kind: .inpatientRecord, pageCount: 2, sha256: "b21-\(id)",
                                          ocrText: "", textSource: .pdfText), actor: "UI 测试")
            reloadProjects()
            select(p.id)
            section = .inbox
            hasSeenIntro = true
            introAcknowledged = true
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(2))
                if let docs = self.snapshot?.documents { DocumentActions.extract(docs, model: self) }
            }
        } catch {
            errorMessage = AppErrorText.message(error)
        }
    }
}

enum B21Synthetic {
    static func record() -> Data {
        let pages: [[String]] = [
            ["合成数据 SYNTHETIC", "合成演示医院", "出 院 小 结", "性别：男 年龄：64岁 科室：呼吸与危重症医学科",
             "入院诊断：右侧胸腔积液 性质待查（合成）", "诊疗经过：血常规：WBC 7.15*10^9/L，N% 56.9%，Hb 155g/l；",
             "CRP 11.9mg/L↑；血沉未记录；胸水生化：胸水TP 未查。", "出院诊断：恶性胸腔积液（右侧，合成）"],
            ["合成数据 SYNTHETIC", "合成演示医院", "检 验 报 告 单", "临床诊断：右侧胸腔积液 性质待查（合成）", "标本类型：血清",
             "项目          结果     单位    参考值", "腺苷脱氨酶 ADA   17.5   U/L   0-25", "乳酸脱氢酶 LDH   183   U/L   120-250"],
        ]
        return UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842)).pdfData { ctx in
            for p in pages { B16Synthetic.page(ctx, p) }
        }
    }

    /// What MedGemma wrote for such records in the eval (leading colon, "ND" next to a value …), per field key.
    static let answers: [String: String] = [
        "wbc": #"{"k":"wbc","v":":7.15","m":"ND","e":"WBC 7.15*10^9/L","c":1.0}"#,
        "hgb": #"{"k":"hgb","v":":155","m":"ND","e":"Hb 155g/l","c":1.0}"#,
        "crp": #"{"k":"crp","v":":11.9","m":null,"e":"CRP 11.9mg/L↑","c":0.9}"#,
        "esr": #"{"k":"esr","v":"未记录","m":null,"e":"血沉未记录","c":0.8}"#,
        "pf_ada": #"{"k":"pf_ada","v":":17.5","m":null,"e":"腺苷脱氨酶 ADA 17.5","c":1.0}"#,
        "pf_tp": #"{"k":"pf_tp","v":null,"m":"ND","e":"胸水TP 未查","c":0.9}"#,
    ]

    static func fieldsAnswer(_ keys: [String]) -> String {
        "[" + keys.compactMap { answers[$0] }.joined(separator: ",") + "]"
    }
}
