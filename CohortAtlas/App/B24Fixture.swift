// OiOi Cohort Atlas · b24 UI test fixture (-CA_UITEST with -CA_UITEST_FIXTURE b24 only; in-memory database).
// One synthetic project whose variables use 单核细胞百分比 / C反应蛋白 / 葡萄糖 but hold no values yet, so the lab rows
// of one synthetic blood report wait in 待处理 as 化验行 cards (核对卡 with 不采用 · 修改 · 确认并下一条):
//  • 单核细胞百分比(MN%) 78 % (model) — the card the person edits to 80 %;
//  • C反应蛋白(CRP) 8.2 mg/L (rule) — edited to the censored <0.5;
//  • 葡萄糖(GLU) 5.6 and 葡萄糖(复测) 7.8 mmol/L on the same page — two candidates, pick one, then change it.
// b25: the same report also has 乳酸脱氢酶(LDH) 210 U/L taken into the variable 乳酸脱氢酶 (a 字段卡, for comparing the two
// cards side by side), and a second patient L-0002 whose 胸水乳酸脱氢酶 was recorded three times at the same moment —
// 268 (手动) / 612 (胸水生化 report) / 268 (手动) — a 冲突 card (同一时间有不同结果) whose rows can be edited on the card —
// and 胸水总蛋白 45 (report) / 68 (手动), a second 冲突 card (保留这个、其余不采用).
// Synthetic data only.

import UIKit
import CohortCore
import CohortStore

extension AppModel {
    /// Rows of the synthetic report: (label, value, unit, reference, item id); drawn at x 48 / 300 / 370 / 470, y = 150 + 32·i.
    nonisolated static let b24Rows: [(String, String, String, String, Int)] = [
        ("单核细胞百分比(MN%)", "78", "%", "3-10", 900044),
        ("C反应蛋白(CRP)", "8.2", "mg/L", "0-10", 900042),
        ("葡萄糖(GLU)", "5.6", "mmol/L", "3.9-6.1", 900017),
        ("葡萄糖(复测)", "7.8", "mmol/L", "3.9-6.1", 900017),
        ("乳酸脱氢酶(LDH)", "210", "U/L", "120-250", 900013),
    ]

    func installB24Fixture() {
        guard let repo = repository else { return }
        do {
            let p = Project(name: "合成血常规队列（化验行修改）", centerCode: "L", dateShiftPolicy: .alreadyShifted)
            let fields = [
                FieldDefinition(projectId: p.id, key: "mono_pct", fieldNumber: 2401, group: "检验", label: "单核细胞百分比", type: .number, unit: "%",
                                collection: .extracted, labItemId: 900044),
                FieldDefinition(projectId: p.id, key: "crp", fieldNumber: 2402, group: "检验", label: "C反应蛋白", type: .number, unit: "mg/L",
                                collection: .extracted, labItemId: 900042),
                FieldDefinition(projectId: p.id, key: "glucose", fieldNumber: 2403, group: "检验", label: "血糖", type: .number, unit: "mmol/L",
                                collection: .extracted, labItemId: 900017),
                FieldDefinition(projectId: p.id, key: "ldh", fieldNumber: 2404, group: "检验", label: "乳酸脱氢酶", type: .number, unit: "U/L",
                                collection: .extracted, labItemId: 900013),
            ]
            try repo.createProject(p, fields: fields, actor: "UI 测试")
            let pt = Patient(projectId: p.id, studyCode: "L-0001", sex: .female, dateShiftDays: 0)
            try repo.addPatient(pt, actor: "UI 测试")
            reloadProjects()
            select(p.id)

            let header = ["合成人民医院 检验报告单（SYNTHETIC）", "研究编号：L-0001  性别：女", "标本：全血 / 血清"]
            let pdf = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842)).pdfData { ctx in
                ctx.beginPage()
                let big: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 18, weight: .semibold)]
                let body: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 14)]
                (header[0] as NSString).draw(at: CGPoint(x: 48, y: 50), withAttributes: big)
                (header[1] as NSString).draw(at: CGPoint(x: 48, y: 84), withAttributes: body)
                (header[2] as NSString).draw(at: CGPoint(x: 48, y: 108), withAttributes: body)
                for (i, r) in Self.b24Rows.enumerated() {
                    let y = 150 + CGFloat(i) * 32
                    (r.0 as NSString).draw(at: CGPoint(x: 48, y: y), withAttributes: body)
                    (r.1 as NSString).draw(at: CGPoint(x: 300, y: y), withAttributes: body)
                    (r.2 as NSString).draw(at: CGPoint(x: 370, y: y), withAttributes: body)
                    (r.3 as NSString).draw(at: CGPoint(x: 470, y: y), withAttributes: body)
                }
            }
            let id = NewID.make()
            let dir = files.root.appendingPathComponent("Files")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try pdf.write(to: dir.appendingPathComponent("\(id).pdf"))
            let lines = header + Self.b24Rows.map { "\($0.0)   \($0.1)   \($0.2)   \($0.3)" }
            let doc = Document(id: id, projectId: p.id, patientId: pt.id, fileName: "血常规_2026-12-01.pdf", storedPath: "Files/\(id).pdf",
                               kind: .labReport, pageCount: 1, sha256: SyncCrypto.sha256Hex(pdf), ocrText: lines.joined(separator: "\n"),
                               textSource: .pdfText)
            try repo.addDocument(doc, actor: "UI 测试")
            let at = Date(timeIntervalSince1970: 1_796_000_000)
            let labs: [LabResult] = Self.b24Rows.enumerated().map { i, r in
                let v = Double(r.1) ?? 0
                let ref = r.3.split(separator: "-").compactMap { Double($0) }
                return LabResult(patientId: pt.id, specimen: i == 0 ? .wholeBlood : .serum, itemId: r.4, rawName: r.0, value: v, unit: r.2,
                                 refLow: ref.first, refHigh: ref.last, refText: r.3, sampledAt: at, sourceDocumentId: id, sourcePage: 1,
                                 sourceBox: Self.b19Box(row: i), method: i == 1 ? .rule : .model, confidence: i == 1 ? 0.95 : 0.72, valueRaw: r.1)
            }
            // b25: LDH taken into its variable → a value card (字段卡) with 来自化验项.
            let ldhLab = labs[4]
            let ldh = FieldValue(projectId: p.id, patientId: pt.id, fieldKey: "ldh", value: "210", origin: .extracted, sourceFactId: ldhLab.id,
                                 sourceDocumentId: id, confidence: 0.72, reviewStatus: .pending, updatedBy: "medgemma")
            try repo.saveExtraction(ExtractionOutput(labs: labs, fieldValues: [ldh], engine: "rule+medgemma"), document: doc, actor: "UI 测试")

            // b25: 冲突 — L-0002 胸水乳酸脱氢酶 268 / 612 / 268 U/L at the same moment.
            let pt2 = Patient(projectId: p.id, studyCode: "L-0002", sex: .male, dateShiftDays: 0)
            try repo.addPatient(pt2, actor: "UI 测试")
            let pfAt = Date(timeIntervalSince1970: 1_741_053_600)   // 2025-03-04
            let pfLines = ["合成人民医院 胸水生化（SYNTHETIC）", "研究编号：L-0002  性别：男", "标本：胸水", "胸水乳酸脱氢酶(LDH)   612   U/L   0-245", "胸水总蛋白(TP)   45   g/L   —"]
            let pfPdf = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842)).pdfData { ctx in
                ctx.beginPage()
                let big: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 18, weight: .semibold)]
                let body: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 14)]
                (pfLines[0] as NSString).draw(at: CGPoint(x: 48, y: 50), withAttributes: big)
                (pfLines[1] as NSString).draw(at: CGPoint(x: 48, y: 84), withAttributes: body)
                (pfLines[2] as NSString).draw(at: CGPoint(x: 48, y: 108), withAttributes: body)
                ("胸水乳酸脱氢酶(LDH)" as NSString).draw(at: CGPoint(x: 48, y: 150), withAttributes: body)
                ("612" as NSString).draw(at: CGPoint(x: 300, y: 150), withAttributes: body)
                ("U/L" as NSString).draw(at: CGPoint(x: 370, y: 150), withAttributes: body)
                ("0-245" as NSString).draw(at: CGPoint(x: 470, y: 150), withAttributes: body)
                ("胸水总蛋白(TP)" as NSString).draw(at: CGPoint(x: 48, y: 182), withAttributes: body)
                ("45" as NSString).draw(at: CGPoint(x: 300, y: 182), withAttributes: body)
                ("g/L" as NSString).draw(at: CGPoint(x: 370, y: 182), withAttributes: body)
            }
            let pfId = NewID.make()
            try pfPdf.write(to: dir.appendingPathComponent("\(pfId).pdf"))
            let pfDoc = Document(id: pfId, projectId: p.id, patientId: pt2.id, fileName: "胸水生化_2025-03-04.pdf", storedPath: "Files/\(pfId).pdf",
                                 kind: .labReport, pageCount: 1, sha256: SyncCrypto.sha256Hex(pfPdf), ocrText: pfLines.joined(separator: "\n"),
                                 textSource: .pdfText)
            try repo.addDocument(pfDoc, actor: "UI 测试")
            func pf(_ v: Double, doc: String?) -> LabResult {
                LabResult(patientId: pt2.id, specimen: .pleuralFluid, itemId: 900012, rawName: "胸水乳酸脱氢酶(LDH)", value: v, unit: "U/L",
                          refLow: 0, refHigh: 245, refText: "0-245", sampledAt: pfAt, sourceDocumentId: doc, sourcePage: doc == nil ? nil : 1,
                          sourceBox: doc == nil ? nil : Self.b19Box(row: 0), method: doc == nil ? .manual : .rule, confidence: 0.95, valueRaw: Num.text(v))
            }
            let mid = pf(612, doc: pfId)
            func tp(_ v: Double, doc: String?) -> LabResult {
                LabResult(patientId: pt2.id, specimen: .pleuralFluid, itemId: 900014, rawName: "胸水总蛋白(TP)", value: v, unit: "g/L",
                          sampledAt: pfAt, sourceDocumentId: doc, sourcePage: doc == nil ? nil : 1,
                          sourceBox: doc == nil ? nil : Self.b19Box(row: 1), method: doc == nil ? .manual : .rule, confidence: 0.95, valueRaw: Num.text(v))
            }
            let tp45 = tp(45, doc: pfId)
            try repo.saveExtraction(ExtractionOutput(labs: [mid, tp45], engine: "rule"), document: pfDoc, actor: "UI 测试")
            try repo.review(labId: mid.id, decision: .accept, actor: "UI 测试", projectId: p.id)
            try repo.review(labId: tp45.id, decision: .accept, actor: "UI 测试", projectId: p.id)
            try repo.addMissedLab(tp(68, doc: nil), projectId: p.id, actor: "UI 测试")
            try repo.addMissedLab(pf(268, doc: nil), projectId: p.id, actor: "UI 测试")
            try repo.addMissedLab(pf(268, doc: nil), projectId: p.id, actor: "UI 测试")
            reload()
            hasSeenIntro = true
            introAcknowledged = true
            section = .inbox
        } catch {
            errorMessage = AppErrorText.message(error)
        }
    }
}
