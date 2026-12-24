// OiOi Cohort Atlas · b12 UI test fixture (-CA_UITEST with -CA_UITEST_FIXTURE b12 only; in-memory database, identity
// table in a temporary folder with an in-memory key store). Synthetic people and synthetic ID numbers only:
//  • CS-0001 … CS-0004 linked from their first admission notes (ID fingerprint), one admission each;
//  • CS-0001's second admission note was linked automatically and its new admission waits for confirmation;
//  • 待归档: a scan whose ID has one misread digit (suggestion CS-0002 by name + sex + birth date), an outpatient note
//    nobody matches (新建患者 — 性别 / 出生年 taken from its valid ID);
//  • a lab report with CS-0003's admission number, filed automatically (通过住院号指纹自动归档, shown above 待归档);
//  • a lab report whose 住院号 hits CS-0004 but whose name differs (name check) → 待归档, 可能是 CS-0004 + reason;
//  • a second identity admin (a resident's device).
// -CA_B12_SCREEN <name> opens one screen directly for the screenshots (B12ScreenHost); -CA_B12_TYPED_ID puts a
// synthetic ID into the new-patient sheet.

import SwiftUI
import UIKit
import CohortCore
import CohortStore

extension AppModel {
    /// Synthetic GB 11643 ID (area + birth date + sequence with sex parity + check character).
    static func syntheticNationalId(area: String = "320281", birth: String, seq: Int, male: Bool) -> String {
        var s = seq % 1000
        if (s % 2 == 1) != male { s = (s + 1) % 1000 }
        let body = area + birth + String(format: "%03d", s)
        let w = [7, 9, 10, 5, 8, 4, 2, 1, 6, 3, 7, 9, 10, 5, 8, 4, 2]
        var sum = 0
        for (c, x) in zip(body, w) { sum += Int(String(c))! * x }
        return body + String(Array("10X98765432")[sum % 11])
    }

    private func b12Document(_ repo: CohortRepository, projectId: String, name: String, kind: DocumentKind, lines: [String]) throws -> Document {
        let pdf = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842)).pdfData { ctx in
            ctx.beginPage()
            for (i, l) in lines.enumerated() {
                let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: i == 0 ? 18 : 14)]
                (l as NSString).draw(at: CGPoint(x: CGFloat(48), y: CGFloat(60 + i * 30)), withAttributes: attrs)
            }
        }
        let id = NewID.make()
        let dir = files.root.appendingPathComponent("Files")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try pdf.write(to: dir.appendingPathComponent("\(id).pdf"))
        let doc = Document(id: id, projectId: projectId, fileName: name, storedPath: "Files/\(id).pdf", kind: kind, pageCount: 1,
                           sha256: SyncCrypto.sha256Hex(pdf), ocrText: lines.map { Deidentifier.scrub($0).text }.joined(separator: "\n"),
                           textSource: .pdfText)
        try repo.addDocument(doc, actor: "UI 测试")
        return doc
    }

    func installB12Fixture() {
        guard let repo = repository, let t = TemplateLibrary.builtIn(id: TemplateLibrary.periopId) else { return }
        do {
            let p = Project(name: "合成胸腔积液（身份对照）", centerCode: "CS", templateKey: t.id, dateShiftPolicy: .applyOnImport)
            let inst = t.instantiate(projectId: p.id)
            try repo.createProject(p, fields: inst.fields, rules: inst.rules, qc: inst.qc, actor: "UI 测试")
            reloadProjects()
            select(p.id)
            let store = IdentityVaults.store
            try store.create(projectId: p.id, owner: IdentityAdmin(deviceId: device.deviceId, displayName: "负责人（本机）", isOwner: true))
            try store.update(projectId: p.id) {
                try $0.addAdmin(IdentityAdmin(deviceId: "dev-resident", displayName: "住院医 · 王医生", isOwner: false))
            }
            let linker = IdentityLinker(repository: repo, vaults: store, projectId: p.id)
            let people: [(name: String, male: Bool, birth: String)] = [("周沐辰", true, "19580312"), ("林若溪", false, "19640927"),
                                                                       ("韩思远", true, "19710105"), ("许嘉怡", false, "19830618")]
            var ids: [String] = []
            for (i, person) in people.enumerated() {
                let nid = Self.syntheticNationalId(birth: person.birth, seq: 100 + i * 11, male: person.male)
                ids.append(nid)
                let patient = try linker.createPatient(typedNationalId: nid, actor: "UI 测试")
                _ = patient
                let birth = "\(person.birth.prefix(4))-\(person.birth.dropFirst(4).prefix(2))-\(person.birth.suffix(2))"
                let lines = ["合成人民医院 入院记录（SYNTHETIC）", "姓名：\(person.name)  性别：\(person.male ? "男" : "女")", "出生日期：\(birth)",
                             "身份证号：\(nid)", "住院号：ZY2024\(String(format: "%05d", 3100 + i * 7))", "入院日期：2024-0\(3 + i)-0\(2 + i)"]
                let doc = try b12Document(repo, projectId: p.id, name: "CS-000\(i + 1)_入院记录_第1次.pdf", kind: .admissionNote, lines: lines)
                _ = try linker.link(documentId: doc.id, probe: try linker.probe(lines: lines), actor: "UI 测试")
                for (docId, _, _) in try linker.admissionsToConfirm() { _ = try linker.confirmNewAdmission(documentId: docId, actor: "UI 测试") }
            }
            // CS-0001 comes back: a new admission number, linked by ID; the new admission waits for a person.
            let back = ["合成人民医院 入院记录（SYNTHETIC）", "姓名：周沐辰  性别：男", "出生日期：1958-03-12", "身份证号：\(ids[0])",
                        "住院号：ZY202509876", "入院日期：2025-01-15"]
            let backDoc = try b12Document(repo, projectId: p.id, name: "入院记录_2025-01.pdf", kind: .admissionNote, lines: back)
            let backOut = try linker.link(documentId: backDoc.id, probe: try linker.probe(lines: back), actor: "UI 测试")
            // 待归档.
            var misread = Array(ids[1])
            misread[9] = Character(String((Int(String(misread[9]))! + 3) % 10))
            let scan = ["合成人民医院 出院小结（扫描件 SYNTHETIC）", "姓名：林 若溪  性别：女", "出生日期：1964-09-27", "身份证号：\(String(misread))",
                        "住院号：ZY202507711", "入院日期：2025-02-03", "出院日期：2025-02-14"]
            let scanDoc = try b12Document(repo, projectId: p.id, name: "IMG_2031.HEIC", kind: .dischargeSummary, lines: scan)
            let scanOut = try linker.link(documentId: scanDoc.id, probe: try linker.probe(lines: scan), actor: "UI 测试")
            let lab = ["合成人民医院检验报告单", "姓名：韩思远  性别：男  年龄：53岁  住院号：ZY202403114", "标本：胸水", "腺苷脱氨酶(ADA) 38 U/L"]
            let labDoc = try b12Document(repo, projectId: p.id, name: "胸水生化_合成.pdf", kind: .labReport, lines: lab)
            _ = try linker.link(documentId: labDoc.id, probe: try linker.probe(lines: lab), actor: "UI 测试")
            let other = ["合成人民医院 门诊病历（SYNTHETIC）", "姓名：顾清扬  性别：男", "出生日期：1969-11-30",
                         "身份证号：\(Self.syntheticNationalId(area: "321088", birth: "19691130", seq: 501, male: true))"]
            let otherDoc = try b12Document(repo, projectId: p.id, name: "门诊病历_合成.pdf", kind: .other, lines: other)
            let otherOut = try linker.link(documentId: otherDoc.id, probe: try linker.probe(lines: other), actor: "UI 测试")
            // Name check (2026-12-14): a lab report whose 住院号 was misread into CS-0004's admission number but carries
            // another name → not filed, waits in 待归档 as 可能是 CS-0004 with the name-mismatch reason.
            let misreadLab = ["合成人民医院检验报告单", "姓名：顾明轩  性别：男  年龄：61岁  住院号：ZY202403121", "标本：血清",
                              "C 反应蛋白(CRP) 12 mg/L"]
            let misreadDoc = try b12Document(repo, projectId: p.id, name: "血清生化_住院号误读_合成.pdf", kind: .labReport, lines: misreadLab)
            _ = try linker.link(documentId: misreadDoc.id, probe: try linker.probe(lines: misreadLab), actor: "UI 测试")

            identityRevision += 1
            reload()
            // The import result as the 添加病历 sheet shows it right after these three files.
            importRun = ImportRun(phase: .review, sources: [], skipped: 0, patientId: nil, autoExtract: false, done: 3, failed: 0, items: [
                ImportRunItem(id: backDoc.id, fileName: backDoc.fileName, assignedPatientId: backOut.decision.patientId, suggestion: nil,
                              acceptSuggestion: false, identity: backOut.decision),
                ImportRunItem(id: scanDoc.id, fileName: scanDoc.fileName, assignedPatientId: nil, suggestion: nil,
                              acceptSuggestion: true, identity: scanOut.decision),
                ImportRunItem(id: otherDoc.id, fileName: otherDoc.fileName, assignedPatientId: nil, suggestion: nil,
                              acceptSuggestion: false, identity: otherOut.decision),
            ])
            section = .overview
            hasSeenIntro = true
            introAcknowledged = true
        } catch {
            errorMessage = AppErrorText.message(error)
        }
    }
}

/// UI tests only: one b12 screen as the whole window (-CA_B12_SCREEN), so the screenshots do not depend on navigation.
struct B12ScreenHost: View {
    @Environment(AppModel.self) private var model
    let screen: String

    private var firstPatientId: String? { model.snapshot?.patients.first { $0.studyCode.hasSuffix("0001") }?.id }
    private var outpatientDocId: String? { model.snapshot?.documents.first { $0.fileName == "门诊病历_合成.pdf" }?.id }

    var body: some View {
        let pid = model.selectedProjectId ?? ""
        switch screen {
        case "addrecords": AddRecordsSheet()
        case "inbox": InboxSheet()
        case "patient":
            NavigationStack {
                if let id = firstPatientId { PatientDetailView(patientId: id) } else { Text("—") }
            }
        case "settings": ProjectSettingsSheet(projectId: pid)
        case "newpatient": NewPatientSheet(documentId: nil)
        case "newpatient-record": NewPatientSheet(documentId: outpatientDocId)
        case "admins": NavigationStack { IdentityAdminsView(projectId: pid) }
        case "recovery": NavigationStack { RecoveryCodeView(projectId: pid) }
        default: NavigationStack { IdentityLinkageView(projectId: pid) }
        }
    }
}

/// The app's root: the normal RootView, or one b12 screen in UI tests.
struct AppRootSwitch: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        Group {
            if AppModel.isUITest, let screen = AppModel.launchValue("-CA_B12_SCREEN") {
                B12ScreenHost(screen: screen)
            } else if AppModel.isUITest, let screen = AppModel.launchValue("-CA_B16_SCREEN") {
                B16ScreenHost(screen: screen)
            } else if AppModel.isUITest, let screen = AppModel.launchValue("-CA_B13_SCREEN") {
                B13ScreenHost(screen: screen)
            } else if model.startupError != nil {
                // b13 (P0-2): never an empty app when the database cannot be opened.
                StartupFailureView()
            } else if InviteGate.shared.state.blocks && !LicenceConfig.paywallEnabled {
                // b30: new install, invite server configured → 输入邀请码 first. b31: not with the paid model (the code
                // is then a department seat entered from the unlock screen / Settings; the app opens for everyone).
                InviteGateView()
            } else {
                RootView()
            }
        }
        .overlay(alignment: .bottomTrailing) { LicenceProbe() }
        // b13 (P0-2): a start while the device was locked (Data Protection) is retried as soon as it is unlocked.
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
            if model.startupError != nil { model.retryOpen() }
        }
    }
}
