// OiOi Cohort Atlas · b15 UI test fixture (-CA_UITEST with -CA_UITEST_FIXTURE b15 only; in-memory database).
// The synthetic demo project (胸腔积液 Wang 评分, DEMO-001…), plus for the 待处理 / 修正卡 flows:
//  • DEMO-007 has no 胸水 LDH (a 缺失 gap) and a one-page synthetic pleural-fluid report with the LDH line, so the
//    card shows the original text and the purple suggestion. The demo's own 胸水 LDH result for DEMO-007 is marked
//    rejected first, so the synthetic 486 is the only one (b15 fix: before, the two results at one time made DEMO-007
//    a 冲突 too — 1361.11 / 486 — while the same variable was listed as 缺失);
//  • DEMO-011 has two 胸水 ADA results at the same time with different values (a QC contradiction → 冲突).
// Synthetic data only.

import UIKit
import CohortCore
import CohortStore

extension AppModel {
    func installB15Fixture() {
        guard let repo = repository else { return }
        do {
            let p = try repo.installDemo(actor: "UI 测试")
            let snap = try repo.snapshot(projectId: p.id)
            if let pt = snap.patients.first(where: { $0.studyCode == "DEMO-007" }) {
                for l in snap.labs where l.patientId == pt.id && l.itemId == 900012 && l.isUsable {
                    try repo.review(labId: l.id, decision: .reject, actor: "UI 测试", projectId: p.id)
                }
                try repo.undoValueEdit(previous: nil, projectId: p.id, patientId: pt.id, fieldKey: "pf_ldh", actor: "UI 测试")
                let lines = ["OiOi 演示医院 胸水生化（合成数据）", "标本：胸水   采集：第 0 天 10:20",
                             "胸水腺苷脱氨酶   9.6   U/L   0-45", "胸水乳酸脱氢酶   486 ↑   U/L   0-245", "胸水总蛋白   41.2   g/L"]
                let doc = try syntheticReport(repo, projectId: p.id, patientId: pt.id, fileName: "胸水生化_合成.pdf", lines: lines)
                let at = snap.events.first { $0.patientId == pt.id && $0.isIndexEvent }?.startAt ?? Date(timeIntervalSince1970: 1_765_000_000)
                let lab = LabResult(patientId: pt.id, specimen: .pleuralFluid, itemId: 900012, rawName: "胸水乳酸脱氢酶", value: 486, unit: "U/L",
                                    refText: "0-245", sampledAt: at, sourceDocumentId: doc.id, sourcePage: 1, method: .rule, confidence: 0.74,
                                    valueRaw: "486")
                try repo.saveExtraction(ExtractionOutput(labs: [lab], engine: "rule"), document: doc, actor: "UI 测试")
            }
            if let pt = snap.patients.first(where: { $0.studyCode == "DEMO-011" }) {
                let at = Date(timeIntervalSince1970: 1_765_100_000)
                let lines = ["OiOi 演示医院 胸水生化（合成数据，复核）", "胸水腺苷脱氨酶   32.4   U/L", "胸水腺苷脱氨酶   23.4   U/L"]
                let doc = try syntheticReport(repo, projectId: p.id, patientId: pt.id, fileName: "胸水生化_复核_合成.pdf", lines: lines)
                let labs = [32.4, 23.4].map { v in
                    LabResult(patientId: pt.id, specimen: .pleuralFluid, itemId: 900010, rawName: "胸水腺苷脱氨酶", value: v, unit: "U/L",
                              sampledAt: at, sourceDocumentId: doc.id, sourcePage: 1, method: .rule, confidence: 0.95, reviewStatus: .accepted,
                              valueRaw: Num.text(v))
                }
                try repo.saveExtraction(ExtractionOutput(labs: labs, engine: "rule"), document: doc, actor: "UI 测试")
            }
            reloadProjects()
            select(p.id)
            section = .today
            hasSeenIntro = true
            introAcknowledged = true
        } catch {
            errorMessage = AppErrorText.message(error)
        }
    }

    /// A one-page PDF with a text layer (drawn like the demo reports), stored and added as a document.
    private func syntheticReport(_ repo: CohortRepository, projectId: String, patientId: String, fileName: String, lines: [String]) throws -> Document {
        let pdf = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842)).pdfData { ctx in
            ctx.beginPage()
            for (i, l) in lines.enumerated() {
                let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: i == 0 ? 18 : 14)]
                (l as NSString).draw(at: CGPoint(x: 48, y: 60 + CGFloat(i) * 30), withAttributes: attrs)
            }
        }
        let id = NewID.make()
        let dir = files.root.appendingPathComponent("Files")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try pdf.write(to: dir.appendingPathComponent("\(id).pdf"))
        let doc = Document(id: id, projectId: projectId, patientId: patientId, fileName: fileName, storedPath: "Files/\(id).pdf",
                           kind: .labReport, pageCount: 1, sha256: SyncCrypto.sha256Hex(pdf), ocrText: lines.joined(separator: "\n"),
                           textSource: .pdfText)
        try repo.addDocument(doc, actor: "UI 测试")
        return doc
    }
}
