// OiOi Cohort Atlas · b13 UI test fixture (-CA_UITEST with -CA_UITEST_FIXTURE b13 only; in-memory database).
// Synthetic people and numbers only:
//  • project 合成胸腔积液（b13）: 3 patients, one real PDF per patient carrying a synthetic name / ID / admission
//    number line (for the redacted-PDF preview), values waiting for review (export page, freeze dialog);
//  • a second project made and deleted again, so 删除记录 shows a tombstone with its certificate.
// -CA_B13_SCREEN <name> opens one screen directly for the screenshots (B13ScreenHost).

import SwiftUI
import UIKit
import CohortCore
import CohortStore

extension AppModel {
    static func b13SyntheticPDF(_ lines: [String]) -> Data {
        UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842)).pdfData { ctx in
            ctx.beginPage()
            for (i, l) in lines.enumerated() {
                let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: i == 0 ? 18 : 14)]
                (l as NSString).draw(at: CGPoint(x: CGFloat(48), y: CGFloat(60 + i * 30)), withAttributes: attrs)
            }
        }
    }

    func installB13Fixture() {
        guard let repo = repository, let t = TemplateLibrary.builtIn(id: TemplateLibrary.periopId) else { return }
        do {
            // A project that is deleted again → one tombstone.
            let gone = Project(name: "合成旧项目（已删除）", centerCode: "OLD", templateKey: t.id, dateShiftPolicy: .alreadyShifted)
            let gi = t.instantiate(projectId: gone.id)
            try repo.createProject(gone, fields: gi.fields, rules: gi.rules, qc: gi.qc, actor: "UI 测试")
            try repo.addPatient(Patient(projectId: gone.id, studyCode: "OLD-0001", sex: .female, dateShiftDays: 12), actor: "UI 测试")
            reloadProjects()
            deleteProjectCompletely(id: gone.id)

            let p = Project(name: "合成胸腔积液（b13）", ethicsApprovalRef: "SYN-IRB-2026-013", centerCode: "CS", templateKey: t.id,
                            dateShiftPolicy: .alreadyShifted)
            let inst = t.instantiate(projectId: p.id)
            try repo.createProject(p, fields: inst.fields, rules: inst.rules, qc: inst.qc, actor: "UI 测试")
            let numeric = inst.fields.filter { ($0.type == .number || $0.type == .integer) && $0.collection != .derived }
            let people = [("周沐辰", "男"), ("林若溪", "女"), ("韩思远", "男")]
            for (i, person) in people.enumerated() {
                let pt = Patient(projectId: p.id, studyCode: "CS-000\(i + 1)", sex: person.1 == "男" ? .male : .female, dateShiftDays: 0)
                try repo.addPatient(pt, actor: "UI 测试")
                let nid = Self.syntheticNationalId(birth: "19\(60 + i * 7)0\(3 + i)1\(2 + i)", seq: 120 + i * 13, male: person.1 == "男")
                let lines = ["合成人民医院检验报告单（SYNTHETIC）", "姓名：\(person.0)  性别：\(person.1)  年龄：\(58 - i * 4)岁",
                             "身份证号：\(nid)", "住 院 号 ZY20240\(31_000 + i * 7)", "标本：胸水",
                             "腺苷脱氨酶(ADA)   \(30 + i * 6) U/L", "乳酸脱氢酶(LDH)   \(410 + i * 35) U/L", "总蛋白(TP)   \(41 + i) g/L"]
                let pdf = Self.b13SyntheticPDF(lines)
                let id = NewID.make()
                let dir = files.root.appendingPathComponent("Files")
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try pdf.write(to: dir.appendingPathComponent("\(id).pdf"))
                let doc = Document(id: id, projectId: p.id, patientId: pt.id,
                                   fileName: DocumentNaming.storedName(kind: .labReport, date: Date(), sequence: i + 1, language: AppLanguage.shared.code),
                                   storedPath: "Files/\(id).pdf", kind: .labReport, pageCount: 1, sha256: SyncCrypto.sha256Hex(pdf),
                                   ocrText: lines.map { Deidentifier.scrub($0).text }.joined(separator: "\n"), textSource: .pdfText)
                try repo.addDocument(doc, actor: "UI 测试")
                // Values the model read and nobody has checked yet (待核对), plus one already confirmed.
                var vals: [FieldValue] = []
                for (k, f) in numeric.prefix(3).enumerated() {
                    vals.append(FieldValue(projectId: p.id, patientId: pt.id, fieldKey: f.key, value: "\(40 + i * 3 + k)", origin: .extracted,
                                           sourceDocumentId: doc.id, confidence: 0.72, reviewStatus: k == 0 && i == 0 ? .accepted : .pending))
                }
                _ = try repo.saveExtraction(ExtractionOutput(fieldValues: vals, engine: "rule"), document: doc, actor: "UI 测试")
            }
            reloadProjects()
            select(p.id)
            section = .overview
            hasSeenIntro = true
            introAcknowledged = true
            lastBackupAt = Date().addingTimeInterval(-9 * 86_400)
        } catch {
            errorMessage = AppErrorText.message(error)
        }
    }
}

/// UI tests only: one b13 screen as the whole window (-CA_B13_SCREEN), so the screenshots do not depend on navigation.
struct B13ScreenHost: View {
    @Environment(AppModel.self) private var model
    let screen: String

    var body: some View {
        switch screen {
        case "backup": BackupSheet()
        case "restore": RestoreSheet()
        case "startup": StartupFailureView()
        case "passcode": AddRecordsSheet()
        case "overview": NavigationStack { OverviewView() }
        case "security": NavigationStack { Form { SecuritySettingsSection(); BackupSettingsSection() }.canvas().navigationTitle(L("settings.title")) }
        case "lock": LockScreenView()
        case "export": NavigationStack { ExportView() }
        case "freeze": NavigationStack { VersionsView(openFreezeSheet: true) }
        case "tombstones": NavigationStack { TombstonesView() }
        case "redacted":
            if let d = model.snapshot?.documents.first { RedactedPreviewView(doc: d) } else { Text("—") }
        case "document":
            if let d = model.snapshot?.documents.first { NavigationStack { ReviewWorkspace(documentId: d.id) } } else { Text("—") }
        default: Text(screen)
        }
    }
}
