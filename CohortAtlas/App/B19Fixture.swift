// OiOi Cohort Atlas · b19 UI test fixture (-CA_UITEST with -CA_UITEST_FIXTURE b19 only; in-memory database).
// One synthetic lung-cancer project (not a demo) whose device is the identity admin, one patient (周沐阳, 住院号
// ZY202611023, one admission) and one lab-report page drawn with known positions, extracted as:
//  • 血清 CEA 1.04 ng/mL, ALT 23 U/L and 入院体温 36.8 — read by the rules, located, agreeing → 一键确认 3 项, each value's
//    card shows the highlighted original and 来自化验项：癌胚抗原 1.04 ng/mL;
//  • 肌酐 77 printed, 7.7 extracted by the model → the row is yellow and the card asks to choose (no one-tap 采用);
//  • PD-L1 TPS 5 from the model with no stored place (looked up on demand);
//  • 钾 4.1 (no variable uses it → 其他化验), 脉搏 78 (unused observation), 体温 38.2 excluded (恢复), 体温 36.8 for a variable.
// -CA_B19_SCREEN patient | document opens that page after install. Synthetic data only.

import UIKit
import CohortCore
import CohortStore

extension AppModel {
    /// Rows of the synthetic report: (label, value, unit, reference); drawn at x 48 / 300 / 370 / 470, y = 150 + 32·i.
    nonisolated static let b19Rows: [(String, String, String, String)] = [
        ("癌胚抗原(CEA)", "1.04", "ng/mL", "0-5"),
        ("丙氨酸氨基转移酶(ALT)", "23", "U/L", "9-50"),
        ("肌酐(Cr)", "77", "μmol/L", "57-111"),
        ("钾(K)", "4.1", "mmol/L", "3.5-5.3"),
    ]

    /// Normalised box of row i's value (or of the extra line j below the table).
    nonisolated static func b19Box(row i: Int, x: CGFloat = 300, width: CGFloat = 54) -> SourceBox {
        let y = 150 + CGFloat(i) * 32
        return SourceBox(x: Double((x - 2) / 595), y: Double((y - 2) / 842), width: Double(width / 595), height: Double(22.0 / 842))
    }

    func installB19Fixture() {
        guard let repo = repository else { return }
        do {
            let p = Project(name: "合成肺癌队列（核对）", centerCode: "R", dateShiftPolicy: .alreadyShifted)
            let fields = [
                FieldDefinition(projectId: p.id, key: "serum_cea", fieldNumber: 1008, group: "检验", label: "血清 CEA", type: .number, unit: "ng/mL",
                                collection: .extracted, labItemId: 900001),
                FieldDefinition(projectId: p.id, key: "serum_alt", fieldNumber: 1009, group: "检验", label: "ALT", type: .number, unit: "U/L",
                                collection: .extracted, labItemId: 900060),
                FieldDefinition(projectId: p.id, key: "serum_cr", fieldNumber: 1010, group: "检验", label: "肌酐", type: .number, unit: "μmol/L",
                                collection: .extracted, labItemId: 900019),
                FieldDefinition(projectId: p.id, key: "temp_admission", fieldNumber: 1011, group: "体征", label: "入院体温", type: .number, unit: "℃",
                                collection: .extracted, labItemId: 910001),
                FieldDefinition(projectId: p.id, key: "pdl1_tps", fieldNumber: 1012, group: "病理", label: "PD-L1 TPS", type: .number, unit: "%",
                                collection: .extracted, extractionHint: "病理报告 PD-L1（22C3）"),
            ]
            try repo.createProject(p, fields: fields, actor: "UI 测试")
            reloadProjects()
            select(p.id)

            // Identity admin: this device holds the table; the patient is created from a typed ID, the report is linked.
            let store = IdentityVaults.store
            let linker = IdentityLinker(repository: repo, vaults: store, projectId: p.id)
            // (Outside UI tests selecting the project already made this device the identity admin.)
            if !linker.isActive {
                _ = try? store.create(projectId: p.id, owner: IdentityAdmin(deviceId: device.deviceId, displayName: "负责人（本机）", isOwner: true))
            }
            UserDefaults.standard.set(true, forKey: "ca.identity.autoEnabled.\(p.id)")
            let nid = Self.syntheticNationalId(birth: "19620415", seq: 233, male: true)
            // Unsigned hosted tests have no keychain: then the patient is added without an identity table.
            let withIdentity = (try? linker.createPatient(typedNationalId: nid, actor: "UI 测试")) != nil
            var plainPatient: Patient?
            if !withIdentity {
                let pt = Patient(projectId: p.id, studyCode: "R-0001", sex: .male, dateShiftDays: 0)
                try repo.addPatient(pt, actor: "UI 测试")
                plainPatient = pt
            }

            let header = ["合成人民医院 检验报告单（SYNTHETIC）", "姓名：周沐阳  性别：男  住院号：ZY202611023", "入院日期：2026-11-02   标本：血清"]
            let extra = ["体温 36.8℃   脉搏 78 次/分   体温(复测) 38.2℃", "PD-L1（22C3）：TPS 5%"]
            let pdf = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842)).pdfData { ctx in
                ctx.beginPage()
                let big: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 18, weight: .semibold)]
                let body: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 14)]
                (header[0] as NSString).draw(at: CGPoint(x: 48, y: 50), withAttributes: big)
                (header[1] as NSString).draw(at: CGPoint(x: 48, y: 84), withAttributes: body)
                (header[2] as NSString).draw(at: CGPoint(x: 48, y: 108), withAttributes: body)
                for (i, r) in Self.b19Rows.enumerated() {
                    let y = 150 + CGFloat(i) * 32
                    (r.0 as NSString).draw(at: CGPoint(x: 48, y: y), withAttributes: body)
                    (r.1 as NSString).draw(at: CGPoint(x: 300, y: y), withAttributes: body)
                    (r.2 as NSString).draw(at: CGPoint(x: 370, y: y), withAttributes: body)
                    (r.3 as NSString).draw(at: CGPoint(x: 470, y: y), withAttributes: body)
                }
                for (j, l) in extra.enumerated() {
                    (l as NSString).draw(at: CGPoint(x: 48, y: 150 + CGFloat(Self.b19Rows.count + j) * 32 + 10), withAttributes: body)
                }
            }
            let id = NewID.make()
            let dir = files.root.appendingPathComponent("Files")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try pdf.write(to: dir.appendingPathComponent("\(id).pdf"))
            let lines = header + Self.b19Rows.map { "\($0.0)   \($0.1)   \($0.2)   \($0.3)" } + extra
            let doc0 = Document(id: id, projectId: p.id, patientId: plainPatient?.id, fileName: "检验报告单_2026-11-03.pdf", storedPath: "Files/\(id).pdf", kind: .labReport,
                                pageCount: 1, sha256: SyncCrypto.sha256Hex(pdf), ocrText: lines.map { Deidentifier.scrub($0).text }.joined(separator: "\n"),
                                textSource: .pdfText)
            try repo.addDocument(doc0, actor: "UI 测试")
            let probeLines = lines + ["身份证号：\(nid)"]
            if withIdentity {
                _ = try linker.link(documentId: id, probe: try linker.probe(lines: probeLines), actor: "UI 测试")
                for (docId, _, _) in try linker.admissionsToConfirm() { _ = try linker.confirmNewAdmission(documentId: docId, actor: "UI 测试") }
            }

            reload()
            guard let doc = snapshot?.documents.first(where: { $0.id == id }), let pid = doc.patientId else { return }
            let at = Date(timeIntervalSince1970: 1_793_700_000)
            func lab(_ i: Int, item: Int?, value: Double, method: ExtractionMethod, confidence: Double) -> LabResult {
                let r = Self.b19Rows[i]
                return LabResult(patientId: pid, encounterId: doc.encounterId, specimen: .serum, itemId: item, rawName: r.0, value: value, unit: r.2,
                                 refText: r.3, sampledAt: at, sourceDocumentId: id, sourcePage: 1, sourceBox: Self.b19Box(row: i),
                                 method: method, confidence: confidence, valueRaw: r.1)
            }
            let cea = lab(0, item: 900001, value: 1.04, method: .rule, confidence: 0.96)
            let alt = lab(1, item: 900060, value: 23, method: .rule, confidence: 0.95)
            let cr = lab(2, item: 900019, value: 7.7, method: .model, confidence: 0.71)   // printed 77
            let k = lab(3, item: nil, value: 4.1, method: .rule, confidence: 0.93)
            let ey = 150 + CGFloat(Self.b19Rows.count) * 32 + 10
            func obsBox(_ x: CGFloat, _ w: CGFloat) -> SourceBox {
                SourceBox(x: Double((x - 2) / 595), y: Double((ey - 2) / 842), width: Double(w / 595), height: Double(22.0 / 842))
            }
            let temp = ClinicalObservation(patientId: pid, encounterId: doc.encounterId, itemId: 910001, observedAt: at, valueRaw: "36.8℃", value: 36.8,
                                           unit: "℃", sourceDocumentId: id, sourcePage: 1, sourceBox: obsBox(80, 50), method: .rule, confidence: 0.9)
            let pulse = ClinicalObservation(patientId: pid, encounterId: doc.encounterId, itemId: 910002, observedAt: at, valueRaw: "78", value: 78,
                                            unit: "/min", sourceDocumentId: id, sourcePage: 1, sourceBox: obsBox(190, 30), method: .rule, confidence: 0.9)
            let tempRetest = ClinicalObservation(patientId: pid, encounterId: doc.encounterId, itemId: 910001, observedAt: at.addingTimeInterval(3600),
                                                 valueRaw: "38.2℃", value: 38.2, unit: "℃", sourceDocumentId: id, sourcePage: 1,
                                                 sourceBox: obsBox(340, 50), method: .model, confidence: 0.6)
            func value(_ key: String, _ v: String, fact: String?, confidence: Double, ruleRead: Bool) -> FieldValue {
                FieldValue(projectId: p.id, patientId: pid, fieldKey: key, value: v, origin: .extracted, sourceFactId: fact, sourceDocumentId: id,
                           confidence: confidence, reviewStatus: .pending, updatedBy: ruleRead ? RuleFieldFiller.version : "medgemma")
            }
            let values = [
                value("serum_cea", "1.04", fact: cea.id, confidence: 0.96, ruleRead: true),
                value("serum_alt", "23", fact: alt.id, confidence: 0.95, ruleRead: true),
                value("serum_cr", "7.7", fact: cr.id, confidence: 0.71, ruleRead: false),
                value("temp_admission", "36.8", fact: temp.id, confidence: 0.9, ruleRead: true),
                value("pdl1_tps", "5", fact: nil, confidence: 0.74, ruleRead: false),
            ]
            try repo.saveExtraction(ExtractionOutput(labs: [cea, alt, cr, k], fieldValues: values, engine: "rule+medgemma",
                                                     observations: [temp, pulse, tempRetest]), document: doc, actor: "UI 测试")
            try repo.reviewObservation(id: tempRetest.id, accept: false, actor: "王医生")
            identityRevision += 1
            reload()
            hasSeenIntro = true
            introAcknowledged = true
            switch AppModel.launchValue("-CA_B19_SCREEN") {
            case "patient"?:
                section = .patients
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(400))
                    self.pendingDetail = .patient(pid)
                }
            case "document"?:
                openDocument(id)
            default:
                section = .inbox
            }
        } catch {
            errorMessage = AppErrorText.message(error)
        }
    }
}
