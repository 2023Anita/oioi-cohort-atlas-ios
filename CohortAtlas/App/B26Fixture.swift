// OiOi Cohort Atlas · b26 UI test fixture (-CA_UITEST with -CA_UITEST_FIXTURE b26 only; in-memory database).
// A 待处理 queue of the size the user saw on build 21 (全部 565 · 待核对 108 · 缺失 441 · 冲突 16), for the bottom-bar
// overlap scan, the 待处理 reminder bar and the segment-switch timing:
//  • 60 synthetic patients S-001…S-060, 12 required number variables (720 slots);
//  • 108 slots hold a model / rule value waiting for review, each taken from a pending lab row of the patient's
//    synthetic report (highlight on page 1) — half of them rule-read at 0.95 (may be batch-confirmed), half at 0.72;
//  • 171 slots hold a value entered by hand (accepted); the other 441 are gaps (缺失);
//  • 16 patients have 胸水乳酸脱氢酶 recorded twice at the same moment with different results (冲突);
//  • every report also carries 50 accepted lab rows no variable uses (3000 rows), so lookups run over a realistic
//    number of facts.
// Synthetic data only.

import UIKit
import CohortCore
import CohortStore

extension AppModel {
    nonisolated static let b26Fields: [(key: String, label: String, unit: String, item: Int)] = [
        ("b26_wbc", "白细胞计数", "10^9/L", 900001),
        ("b26_neut", "中性粒细胞百分比", "%", 900002),
        ("b26_crp", "C反应蛋白", "mg/L", 900042),
        ("b26_ldh", "乳酸脱氢酶", "U/L", 900013),
        ("b26_glu", "葡萄糖", "mmol/L", 900017),
        ("b26_mono", "单核细胞百分比", "%", 900044),
        ("b26_alb", "白蛋白", "g/L", 900003),
        ("b26_tp", "总蛋白", "g/L", 900004),
        ("b26_pct", "降钙素原", "ng/mL", 900005),
        ("b26_cea", "癌胚抗原", "ng/mL", 900006),
        ("b26_ada", "腺苷脱氨酶", "U/L", 900007),
        ("b26_hb", "血红蛋白", "g/L", 900008),
    ]

    /// b26 fix (run 50727048768: two launches stayed blank ~30 s and never loaded accessibility): the 565-item
    /// fixture used to be written synchronously in `AppModel.init`, before the first frame, so on a slow CI simulator
    /// the main thread was busy for tens of seconds. It is now written after the first frame, one patient at a time
    /// with a short pause in between (the run loop keeps drawing and answering accessibility); the project is selected
    /// and 待处理 shown only when everything is in. UI tests wait for "install=" in the b26.perf probe.
    func installB26Fixture() {
        hasSeenIntro = true
        introAcknowledged = true
        Task { @MainActor in await self.installB26FixtureAfterFirstFrame() }
    }

    private func installB26FixtureAfterFirstFrame() async {
        guard let repo = repository else { return }
        try? await Task.sleep(for: .milliseconds(300))
        let t0 = Date()
        do {
            let p = Project(name: "合成胸腔积液队列（待处理 565 条）", centerCode: "S", dateShiftPolicy: .alreadyShifted)
            let fields = Self.b26Fields.enumerated().map { i, f in
                FieldDefinition(projectId: p.id, key: f.key, fieldNumber: 2601 + i, group: "检验", label: f.label, type: .number, unit: f.unit,
                                requirement: .required, collection: .extracted, labItemId: f.item)
            }
            try repo.createProject(p, fields: fields, actor: "UI 测试")

            // One small synthetic report page, written once per document.
            let pdf = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842)).pdfData { ctx in
                ctx.beginPage()
                let big: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 18, weight: .semibold)]
                let body: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 14)]
                ("合成人民医院 检验报告单（SYNTHETIC）" as NSString).draw(at: CGPoint(x: 48, y: 50), withAttributes: big)
                for (i, f) in Self.b26Fields.enumerated() {
                    let y = 150 + CGFloat(i) * 32
                    (f.label as NSString).draw(at: CGPoint(x: 48, y: y), withAttributes: body)
                    ("12.3" as NSString).draw(at: CGPoint(x: 300, y: y), withAttributes: body)
                    (f.unit as NSString).draw(at: CGPoint(x: 370, y: y), withAttributes: body)
                }
            }
            let dir = files.root.appendingPathComponent("Files")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let at = Date(timeIntervalSince1970: 1_796_000_000)
            let nPatients = 60, nFields = Self.b26Fields.count
            // Slot k = patient * 12 + field: a fixed spread of 108 pending values and 171 entered values.
            func kind(_ k: Int) -> Int { let r = (k * 37) % 720; return r < 108 ? 1 : (r < 279 ? 2 : 0) }   // 1 pending, 2 entered, 0 gap
            for pi in 0..<nPatients {
                // Let the run loop draw and answer accessibility between patients.
                try? await Task.sleep(for: .milliseconds(4))
                let pt = Patient(projectId: p.id, studyCode: String(format: "S-%03d", pi + 1), sex: pi % 2 == 0 ? .female : .male, dateShiftDays: 0)
                try repo.addPatient(pt, actor: "UI 测试")
                let id = NewID.make()
                try pdf.write(to: dir.appendingPathComponent("\(id).pdf"))
                let doc = Document(id: id, projectId: p.id, patientId: pt.id, fileName: String(format: "检验_S-%03d.pdf", pi + 1),
                                   storedPath: "Files/\(id).pdf", kind: .labReport, pageCount: 1, sha256: SyncCrypto.sha256Hex(pdf) + String(pi),
                                   ocrText: Self.b26Fields.map { "\($0.label)   12.3   \($0.unit)" }.joined(separator: "\n"), textSource: .pdfText)
                try repo.addDocument(doc, actor: "UI 测试")
                var labs: [LabResult] = (0..<50).map { j in
                    LabResult(patientId: pt.id, specimen: .serum, itemId: 901000 + j, rawName: "合成项目\(j + 1)", value: Double(j % 9 + 1),
                              unit: "U/L", sampledAt: at, sourceDocumentId: id, sourcePage: 1, method: .rule, confidence: 0.95,
                              reviewStatus: .accepted, valueRaw: "\(j % 9 + 1)")
                }
                var values: [FieldValue] = []
                for fi in 0..<nFields {
                    let k = pi * nFields + fi
                    let f = Self.b26Fields[fi]
                    let v = 10 + Double((k * 7) % 50) / 10
                    switch kind(k) {
                    case 1:
                        let rule = k % 2 == 0
                        let lab = LabResult(patientId: pt.id, specimen: .serum, itemId: f.item, rawName: f.label, value: v, unit: f.unit,
                                            sampledAt: at, sourceDocumentId: id, sourcePage: 1, sourceBox: Self.b19Box(row: fi),
                                            method: rule ? .rule : .model, confidence: rule ? 0.95 : 0.72, valueRaw: Num.text(v))
                        labs.append(lab)
                        values.append(FieldValue(projectId: p.id, patientId: pt.id, fieldKey: f.key, value: Num.text(v), origin: .extracted,
                                                 sourceFactId: lab.id, sourceDocumentId: id, confidence: rule ? 0.95 : 0.72,
                                                 reviewStatus: .pending, updatedBy: rule ? "rule" : "medgemma"))
                    case 2:
                        values.append(FieldValue(projectId: p.id, patientId: pt.id, fieldKey: f.key, value: Num.text(v), origin: .manual,
                                                 reviewStatus: .accepted, updatedBy: "UI 测试"))
                    default:
                        break
                    }
                }
                try repo.saveExtraction(ExtractionOutput(labs: labs, fieldValues: values, engine: "rule+medgemma"), document: doc, actor: "UI 测试")
                // 冲突: 胸水乳酸脱氢酶 twice at the same moment with different results (16 patients).
                if pi < 16 {
                    let pfAt = Date(timeIntervalSince1970: 1_741_053_600 + Double(pi) * 86_400)
                    for v in [268.0, 612.0] {
                        try repo.addMissedLab(LabResult(patientId: pt.id, specimen: .pleuralFluid, itemId: 900012, rawName: "胸水乳酸脱氢酶(LDH)",
                                                        value: v, unit: "U/L", refLow: 0, refHigh: 245, refText: "0-245", sampledAt: pfAt,
                                                        confidence: 0.95, valueRaw: Num.text(v)),
                                              projectId: p.id, actor: "UI 测试")
                    }
                }
            }
            let t1 = Date()
            reloadProjects()
            select(p.id)   // the one reload of the finished fixture
            B26Perf.shared.noteLaunch(String(format: "install=%.0fms reload=%.0fms", t1.timeIntervalSince(t0) * 1000, Date().timeIntervalSince(t1) * 1000))
            section = Self.launchValue("-CA_SECTION").flatMap(ProjectSection.init(rawValue:)) ?? .inbox
            // The launch reminder (RootView asks 1.2 s after the first frame) had nothing loaded yet: ask now.
            startNudgeSession()
        } catch {
            errorMessage = AppErrorText.message(error)
        }
    }
}
