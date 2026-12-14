// OiOi Cohort Atlas · b11 UI test fixture (-CA_UITEST with -CA_UITEST_FIXTURE b11 only; in-memory database).
// One synthetic perioperative project: three patients, a one-page synthetic lab report PDF with three extracted lab
// values waiting for review (nothing confirmed), and no export yet — for the grouped sidebar, the 下一步 board,
// review with undo and global search. Synthetic data only.

import UIKit
import CohortCore
import CohortStore

extension AppModel {
    func installB11Fixture() {
        guard let repo = repository, let t = TemplateLibrary.builtIn(id: TemplateLibrary.periopId) else { return }
        do {
            let p = Project(name: "合成队列（工作流）", centerCode: "S01", templateKey: t.id, dateShiftPolicy: .alreadyShifted)
            let inst = t.instantiate(projectId: p.id)
            try repo.createProject(p, fields: inst.fields, rules: inst.rules, qc: inst.qc, actor: "UI 测试")
            var pts: [Patient] = []
            for i in 1...3 {
                let pt = Patient(projectId: p.id, studyCode: "S01-000\(i)", sex: i == 2 ? .female : .male, dateShiftDays: 0)
                try repo.addPatient(pt, actor: "UI 测试"); pts.append(pt)
            }
            try repo.setValue(projectId: p.id, patientId: pts[0].id, fieldKey: "age_years", value: "64", missing: nil, actor: "UI 测试")

            // A real one-page PDF so the review page can show the original next to the values.
            let lines = ["合成化验单 · SYNTHETIC", "研究编号 S01-0001", "ALT  丙氨酸氨基转移酶   35   U/L   9-50",
                         "AST  天门冬氨酸氨基转移酶   41   U/L   15-40", "ALB  白蛋白   38.2   g/L   40-55"]
            let pdf = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842)).pdfData { ctx in
                ctx.beginPage()
                for (i, l) in lines.enumerated() {
                    let y: CGFloat = 60 + CGFloat(i) * 34
                    let size: CGFloat = i == 0 ? 20 : 15
                    let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: size)]
                    (l as NSString).draw(at: CGPoint(x: CGFloat(48), y: y), withAttributes: attrs)
                }
            }
            let id = NewID.make()
            let dir = files.root.appendingPathComponent("Files")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try pdf.write(to: dir.appendingPathComponent("\(id).pdf"))
            let doc = Document(id: id, projectId: p.id, patientId: pts[0].id, fileName: "S01-0001_肝功能_合成.pdf", storedPath: "Files/\(id).pdf",
                               kind: .labReport, pageCount: 1, sha256: SyncCrypto.sha256Hex(pdf), ocrText: lines.joined(separator: "\n"), textSource: .pdfText)
            try repo.addDocument(doc, actor: "UI 测试")
            let at = Date(timeIntervalSince1970: 1_900_000_000)
            let labs = [LabResult(patientId: pts[0].id, specimen: .serum, itemId: 900060, rawName: "ALT", value: 35, unit: "U/L", refText: "9-50",
                                  sampledAt: at, sourceDocumentId: id, sourcePage: 1, method: .rule, confidence: 0.62),
                        LabResult(patientId: pts[0].id, specimen: .serum, itemId: 900061, rawName: "AST", value: 41, unit: "U/L", refText: "15-40",
                                  sampledAt: at, sourceDocumentId: id, sourcePage: 1, method: .rule, confidence: 0.7),
                        LabResult(patientId: pts[0].id, specimen: .serum, itemId: 900018, rawName: "ALB", value: 38.2, unit: "g/L", refText: "40-55",
                                  sampledAt: at, sourceDocumentId: id, sourcePage: 1, method: .rule, confidence: 0.75)]
            try repo.saveExtraction(ExtractionOutput(labs: labs, engine: "rule"), document: doc, actor: "UI 测试")
            reloadProjects()
            select(p.id)
            section = .overview
            hasSeenIntro = true
            introAcknowledged = true
        } catch {
            errorMessage = AppErrorText.message(error)
        }
    }
}
