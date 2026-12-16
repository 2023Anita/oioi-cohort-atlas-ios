// OiOi Cohort Atlas · b17 UI test fixture (-CA_UITEST with -CA_UITEST_FIXTURE b17 only; in-memory database).
// One synthetic oncology project with one patient and the 5 admission segments of the b16 bound chart already filed
// (each 6 pages: 首页 / 入院记录 · 病程 · 检验报告单 · 护理记录 · 知情同意 · 出院小结) and a small field dictionary
// (入院/出院日期, ASA, 血清 CEA, PD-L1 TPS). -CA_B17_AUTOSTART queues all five for extraction right after launch;
// with -CA_B17_SIM pages read slowly and a stand-in model answers each planned call after a pause, so the progress bar,
// the per-segment steps and the quick → full switch can be seen and screenshotted. Synthetic data only.

import SwiftUI
import UIKit
import CohortCore
import CohortStore

extension AppModel {
    func installB17Fixture() {
        guard let repo = repository else { return }
        do {
            let p = Project(name: "合成肿瘤队列（抽取提速）", centerCode: "Q", dateShiftPolicy: .alreadyShifted)
            let asa = CodingTable(name: "ASA", codes: (1...5).map { Code(code: "\($0)", label: ["Ⅰ", "Ⅱ", "Ⅲ", "Ⅳ", "Ⅴ"][$0 - 1] + "级") })
            let fields = [
                FieldDefinition(projectId: p.id, key: "admission_date", fieldNumber: 1001, group: "住院", label: "入院日期", type: .date, collection: .extracted),
                FieldDefinition(projectId: p.id, key: "discharge_date", fieldNumber: 1002, group: "住院", label: "出院日期", type: .date, collection: .extracted),
                FieldDefinition(projectId: p.id, key: "asa_class", fieldNumber: 1003, group: "麻醉", label: "ASA分级", type: .categorical,
                                codingTable: asa, collection: .extracted),
                FieldDefinition(projectId: p.id, key: "serum_cea", fieldNumber: 1004, group: "检验", label: "CEA", type: .number, unit: "ng/mL",
                                collection: .extracted, labItemId: 900001),
                FieldDefinition(projectId: p.id, key: "pdl1_tps", fieldNumber: 1005, group: "病理", label: "PD-L1 TPS", type: .number, unit: "%",
                                collection: .extracted, extractionHint: "病理报告 PD-L1（22C3）"),
            ]
            try repo.createProject(p, fields: fields, actor: "UI 测试")
            let patient = Patient(projectId: p.id, studyCode: "Q-0001", sex: .male, dateShiftDays: 0)
            try repo.addPatient(patient, actor: "UI 测试")
            let dir = try StorageLocation.filesDirectory()
            for k in 0..<B16Synthetic.admissions.count {
                let id = NewID.make()
                let data = B17Synthetic.segment(k)
                let url = dir.appendingPathComponent("\(id).pdf")
                try data.write(to: url, options: .atomic)
                let a = B16Synthetic.admissions[k]
                try repo.addDocument(Document(id: id, projectId: p.id, patientId: patient.id, fileName: "住院病历_第\(k + 1)次_\(a.admit).pdf",
                                              storedPath: "Files/\(id).pdf", kind: .inpatientRecord, pageCount: 6, sha256: "b17-\(k)-\(id)",
                                              ocrText: "", textSource: .pdfText), actor: "UI 测试")
            }
            reloadProjects()
            select(p.id)
            section = .documents
            hasSeenIntro = true
            introAcknowledged = true
            if ProcessInfo.processInfo.arguments.contains("-CA_B17_AUTOSTART") {
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(2))
                    if let docs = self.snapshot?.documents.sorted(by: { $0.fileName < $1.fileName }) { DocumentActions.extract(docs, model: self) }
                }
            }
        } catch {
            errorMessage = AppErrorText.message(error)
        }
    }
}

enum B17Synthetic {
    /// One admission as its own record: 6 pages, with a nursing page and a consent page the router skips.
    static func segment(_ k: Int) -> Data {
        let a = B16Synthetic.admissions[k]
        let head = B16Synthetic.header(k)
        let pages: [(String, [String])] = [
            (k == 0 || k == 2 ? "住院病案首页" : "入 院 记 录", ["入院日期 \(a.admit)", "主诉：咳嗽、气促（合成病例）", "入院诊断：右肺腺癌（合成）"]),
            ("首次病程记录", ["病例特点：合成数据", k == 1 ? "麻醉术前访视：ASA分级：Ⅲ级" : "诊疗计划：完善检查", "PD-L1（22C3）：TPS 5%（合成）"]),
            ("检 验 报 告 单", ["癌胚抗原 CEA   26.4   ng/mL   0-5", "肌酐 Cr   77   μmol/L   57-111"]),
            ("护 理 记 录 单", ["体温 36.5℃ 脉搏 78 次/分（合成）", "二级护理"]),
            ("手术知情同意书", ["患者已知情并签字（合成）"]),
            ("出 院 小 结", ["入院日期 \(a.admit)   出院日期 \(a.discharge)", "出院诊断：1. 右肺腺癌 ⅣB期（合成）"]),
        ]
        return UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842)).pdfData { ctx in
            for p in pages { B16Synthetic.page(ctx, ["合成数据 SYNTHETIC", "合成演示医院", p.0] + head + p.1) }
        }
    }
}
