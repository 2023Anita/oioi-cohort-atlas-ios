// OiOi Cohort Atlas · b7 test fixtures (UI tests and the CI two-simulator nearby self-test only; never in normal
// use: both need the -CA_UITEST launch argument, which also keeps the database in memory).
//   -CA_UITEST_FIXTURE viewer   → this device joined a synthetic department space as 只读 and received a full package
//   -CA_UITEST_FIXTURE editor   → same as 录入
//   -CA_UITEST_FIXTURE syncfile → joined as 录入; the owner's full package waits as a .cohortsync file to be opened
//   -CA_NEARBY_SELFTEST owner|member (+ -CA_DEVICE_ID) → two simulators sync over real Multipeer Connectivity;
//      the owner writes Documents/nearby-invite.txt (CI copies it to the member), both write nearby-result.json.
// Synthetic data only.

import Foundation
import UIKit
import CohortCore
import CohortStore

extension AppModel {
    /// A remote "owner" device (its own database, identity and PDF folder) with a synthetic perioperative project.
    typealias SyntheticOwner = (repo: CohortRepository, me: DeviceIdentity, files: DirectoryFileStore, project: Project, space: SyncSpace)

    static func makeSyntheticOwner(name: String) throws -> SyntheticOwner {
        let repo = CohortRepository(try AppDatabase.inMemory())
        let me = DeviceIdentity(deviceId: "uitest-owner-\(name)")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("owner-\(NewID.make())")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Files"), withIntermediateDirectories: true)
        let files = DirectoryFileStore(root: root)
        guard let t = TemplateLibrary.builtIn(id: TemplateLibrary.periopId) else { throw SyncError.unknownSpace }
        let p = Project(name: "合成围术期（多设备测试）", centerCode: "A01", dateShiftPolicy: .alreadyShifted)
        let inst = t.instantiate(projectId: p.id)
        try repo.createProject(p, fields: inst.fields, rules: inst.rules, qc: inst.qc, actor: "负责人")
        var first: Patient?
        for i in 1...3 {
            let pt = Patient(projectId: p.id, studyCode: "A01-000\(i)", sex: i == 2 ? .female : .male, dateShiftDays: 10 + i)
            try repo.addPatient(pt, actor: "负责人")
            try repo.setValue(projectId: p.id, patientId: pt.id, fieldKey: "age_years", value: "\(50 + i * 7)", missing: nil, actor: "负责人")
            try repo.setValue(projectId: p.id, patientId: pt.id, fieldKey: "asa_class", value: "\(i + 1)", missing: nil, actor: "负责人")
            if first == nil { first = pt }
        }
        if let pt = first {
            let pdf = Data("%PDF-1.4 synthetic multi-device report ALT 35 U/L".utf8)
            let id = NewID.make()
            try pdf.write(to: root.appendingPathComponent("Files/\(id).pdf"))
            let doc = Document(id: id, projectId: p.id, patientId: pt.id, fileName: "SYN-owner-lab.pdf", storedPath: "Files/\(id).pdf", kind: .labReport,
                               pageCount: 1, sha256: SyncCrypto.sha256Hex(pdf), ocrText: "ALT 35 U/L", textSource: .pdfText)
            try repo.addDocument(doc, actor: "负责人")
            let lab = LabResult(patientId: pt.id, specimen: .serum, itemId: 900060, rawName: "ALT", value: 35, unit: "U/L",
                                sampledAt: Date(timeIntervalSince1970: 1_900_000_000), sourceDocumentId: id)
            try repo.saveExtraction(ExtractionOutput(labs: [lab], engine: "rule"), document: doc, actor: "负责人")
        }
        let space = try repo.createSpace(projectId: p.id, hospital: "合成医院", department: "麻醉科", myName: "负责人", me: me)
        return (repo, me, files, p, space)
    }

    func installUITestFixture(_ name: String) {
        if name == "b9" { installB9Fixture(); return }
        if name == "b10" { installB10Fixture(); return }
        if name == "b11" { installB11Fixture(); return }
        if name == "b12" { installB12Fixture(); return }
        if name == "b13" { installB13Fixture(); return }
        if name == "b15" { installB15Fixture(); return }
        if name == "b16" { installB16Fixture(); return }
        if name == "b17" { installB17Fixture(); return }
        if name == "b19" { installB19Fixture(); return }
        if name == "b21" { installB21Fixture(); return }
        if name == "b22" { installB22Fixture(); return }
        if name == "b23" { installB23Fixture(); return }
        if name == "b24" { installB24Fixture(); return }
        if name == "b26" { installB26Fixture(); return }
        if name == "b27" { installB27Fixture(); return }
        if name == "b28" { installB28Fixture(); return }
        if name == "b29" { installB29Fixture(); return }
        guard let repo = repository, let owner = try? Self.makeSyntheticOwner(name: name) else { return }
        do {
            let inv = try owner.repo.makeInvite(spaceId: owner.space.id, role: name == "viewer" ? .viewer : .editor, validDays: 1, maxUses: 1, me: owner.me)
            try repo.joinSpace(code: inv.code, myName: "UI 测试", me: device)
            guard let full = try owner.repo.makePackage(spaceId: owner.space.id, full: true, me: owner.me, files: owner.files) else { return }
            reloadProjects()
            if name == "syncfile" {
                // The package as AirDrop / Files would hand it over: a file the app is asked to open.
                let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                let url = dir.appendingPathComponent("fixture.\(SealedPackage.fileExtension)")
                try full.data.write(to: url, options: .atomic)
                uiTestFixtureURL = url
                select(owner.project.id)
                section = .sharing
            } else {
                importSyncPackage(full.data)
                select(owner.project.id)
                section = .patients
            }
            hasSeenIntro = true
            introAcknowledged = true
        } catch {
            errorMessage = AppErrorText.message(error)
        }
    }
}

extension AppModel {
    /// b9 UI test (-CA_UITEST_FIXTURE b9): two local synthetic perioperative projects — A without data (date shift
    /// still editable) and B with one synthetic patient (date shift locked). B is selected.
    func installB9Fixture() {
        guard let repo = repository, let t = TemplateLibrary.builtIn(id: TemplateLibrary.periopId) else { return }
        do {
            let a = Project(name: "合成队列 A（未导入）", centerCode: "A01", templateKey: t.id, dateShiftPolicy: .applyOnImport)
            let ia = t.instantiate(projectId: a.id)
            try repo.createProject(a, fields: ia.fields, rules: ia.rules, qc: ia.qc, actor: "UI 测试")
            let b = Project(name: "合成队列 B（已导入）", centerCode: "B01", templateKey: t.id, dateShiftPolicy: .applyOnImport)
            let ib = t.instantiate(projectId: b.id)
            try repo.createProject(b, fields: ib.fields, rules: ib.rules, qc: ib.qc, actor: "UI 测试")
            let pt = Patient(projectId: b.id, studyCode: "B01-0001", sex: .female, dateShiftDays: 37)
            try repo.addPatient(pt, actor: "UI 测试")
            try repo.setValue(projectId: b.id, patientId: pt.id, fieldKey: "age_years", value: "61", missing: nil, actor: "UI 测试")
            reloadProjects()
            select(b.id)
            section = .overview
            hasSeenIntro = true
            introAcknowledged = true
        } catch {
            errorMessage = AppErrorText.message(error)
        }
    }
}

extension AppModel {
    /// b10 UI test (-CA_UITEST_FIXTURE b10): one synthetic project with two patients and three documents waiting
    /// in 待归档 (one named after a research ID, two camera-roll names). Rows only; no real files.
    func installB10Fixture() {
        guard let repo = repository, let t = TemplateLibrary.builtIn(id: TemplateLibrary.periopId) else { return }
        do {
            let p = Project(name: "合成队列（上手）", centerCode: "S01", templateKey: t.id, dateShiftPolicy: .alreadyShifted)
            let inst = t.instantiate(projectId: p.id)
            try repo.createProject(p, fields: inst.fields, rules: inst.rules, qc: inst.qc, actor: "UI 测试")
            for i in 1...2 { try repo.addPatient(Patient(projectId: p.id, studyCode: "S01-000\(i)", dateShiftDays: 0), actor: "UI 测试") }
            for (i, name) in ["S01-0002_血常规_合成.pdf", "IMG_0001.HEIC", "IMG_0002.HEIC"].enumerated() {
                try repo.addDocument(Document(projectId: p.id, fileName: name, storedPath: "Files/b10-\(i).pdf", kind: .labReport,
                                              pageCount: 1, sha256: "b10synthetic\(i)"), actor: "UI 测试")
            }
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

/// CI two-simulator test of real Multipeer discovery + exchange (see .github/workflows/ci.yml, job ios-nearby).
@MainActor
enum NearbySelfTest {
    static var role: String? { AppModel.isUITest ? AppModel.launchValue("-CA_NEARBY_SELFTEST") : nil }
    static var documents: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    private static var started = false

    static func start(_ model: AppModel) {
        guard let role, !started else { return }
        started = true
        NearbySyncService.resyncInterval = 8
        model.hasSeenIntro = true
        Task { @MainActor in
            if role == "owner" { await runOwner(model) } else { await runMember(model) }
        }
    }

    static func write(_ name: String, _ obj: [String: Any]) {
        if let d = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) {
            try? d.write(to: documents.appendingPathComponent(name), options: .atomic)
        }
    }

    static func log(_ s: String) {
        let line = "\(DayMath.iso(Date())) \(s)\n"
        let url = documents.appendingPathComponent("nearby-log.txt")
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
        else { try? Data(line.utf8).write(to: url) }
    }

    static func runOwner(_ model: AppModel) async {
        guard let repo = model.repository else { return }
        do {
            // This device is the owner: it creates the project and the space itself, as in real use.
            guard let t = TemplateLibrary.builtIn(id: TemplateLibrary.periopId) else { return }
            let p = Project(name: "合成围术期（附近同步自测）", centerCode: "A01", dateShiftPolicy: .alreadyShifted)
            let inst = t.instantiate(projectId: p.id)
            try repo.createProject(p, fields: inst.fields, rules: inst.rules, qc: inst.qc, actor: "负责人")
            var pts: [Patient] = []
            for i in 1...3 {
                let pt = Patient(projectId: p.id, studyCode: "A01-000\(i)", sex: .male, dateShiftDays: 5 + i)
                try repo.addPatient(pt, actor: "负责人"); pts.append(pt)
                try repo.setValue(projectId: p.id, patientId: pt.id, fieldKey: "age_years", value: "\(60 + i)", missing: nil, actor: "负责人")
            }
            // b13: a real PDF with a (synthetic) name line, so the package carries a redacted copy (P0-4).
            let pdf = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842)).pdfData { ctx in
                ctx.beginPage()
                for (i, l) in ["合成人民医院检验报告单（SYNTHETIC）", "姓名：周合成  性别：男  住院号：ZY2024000001", "丙氨酸氨基转移酶 ALT 35 U/L"].enumerated() {
                    (l as NSString).draw(at: CGPoint(x: CGFloat(48), y: CGFloat(60 + i * 30)), withAttributes: [.font: UIFont.systemFont(ofSize: 14)])
                }
            }
            let id = NewID.make()
            try FileManager.default.createDirectory(at: model.files.root.appendingPathComponent("Files"), withIntermediateDirectories: true)
            try pdf.write(to: model.files.root.appendingPathComponent("Files/\(id).pdf"))
            let doc = Document(id: id, projectId: p.id, patientId: pts[0].id, fileName: "SYN-nearby.pdf", storedPath: "Files/\(id).pdf",
                               kind: .labReport, pageCount: 1, sha256: SyncCrypto.sha256Hex(pdf))
            try repo.addDocument(doc, actor: "负责人")
            let space = try repo.createSpace(projectId: p.id, hospital: "合成医院", department: "麻醉科", myName: "负责人", me: model.device)
            let inv = try repo.makeInvite(spaceId: space.id, role: .editor, validDays: 1, maxUses: 1, me: model.device)
            try inv.code.write(to: documents.appendingPathComponent("nearby-invite.txt"), atomically: true, encoding: .utf8)
            model.reloadProjects(); model.select(p.id); model.section = .sharing
            model.nearby.refresh()
            log("owner: space \(space.id.prefix(8)) advertising, running=\(model.nearby.running)")
            let started = Date()
            while Date().timeIntervalSince(started) < 300 {
                try? await Task.sleep(for: .seconds(2))
                let info = try repo.spaceInfo(spaceId: space.id, me: model.device)
                let member = info.members.first { $0.deviceId != model.device.deviceId }
                let synced = member.flatMap { info.lastSynced($0.deviceId) } != nil
                let bmi = try repo.snapshot(projectId: p.id).values.first { $0.patientId == pts[0].id && $0.fieldKey == "bmi" }?.value
                write("nearby-result.json", ["role": "owner", "members": info.members.count, "synced": synced, "memberValue": bmi ?? "",
                                             "peers": model.nearby.peers.values.map { "\($0.name):\($0.phase)" }, "seconds": Int(Date().timeIntervalSince(started)),
                                             "done": synced && bmi == "23.4", "fieldBlock": member?.fieldBlock ?? -1])
                if synced && bmi == "23.4" { log("owner: received the member's value; done"); return }
            }
            log("owner: timed out")
        } catch {
            log("owner error: \(error)")
            write("nearby-result.json", ["role": "owner", "error": "\(error)", "done": false])
        }
    }

    static func runMember(_ model: AppModel) async {
        guard let repo = model.repository else { return }
        let started = Date()
        var code: String?
        while code == nil && Date().timeIntervalSince(started) < 300 {
            code = try? String(contentsOf: documents.appendingPathComponent("nearby-invite.txt"), encoding: .utf8)
            if code == nil { try? await Task.sleep(for: .seconds(1)) }
        }
        guard let code else { log("member: no invite"); write("nearby-result.json", ["role": "member", "error": "no invite", "done": false]); return }
        do {
            let s = try repo.joinSpace(code: code.trimmingCharacters(in: .whitespacesAndNewlines), myName: "录入员", me: model.device)
            model.reloadProjects(); model.select(s.projectId); model.section = .sharing
            model.nearby.refresh()
            log("member: joined \(s.id.prefix(8)), running=\(model.nearby.running)")
            var sent = false
            while Date().timeIntervalSince(started) < 300 {
                try? await Task.sleep(for: .seconds(2))
                let snap = try repo.snapshot(projectId: s.projectId)
                // b13 (P0-4): a member receives the redacted copy, never the original.
                let pdfOK = snap.documents.contains { d in
                    model.files.isRedactedCopy(storedPath: d.storedPath) && model.files.read(storedPath: d.storedPath).map(SyncCrypto.sha256Hex) != d.sha256
                        && model.files.read(storedPath: d.storedPath) != nil
                }
                let block = try repo.access(projectId: s.projectId).fieldRange
                if snap.patients.count == 3, pdfOK, !sent, let p1 = snap.patients.first(where: { $0.studyCode == "A01-0001" }) {
                    try repo.setValue(projectId: s.projectId, patientId: p1.id, fieldKey: "bmi", value: "23.4", missing: nil, actor: "录入员")
                    sent = true
                    log("member: received 3 patients + PDF; wrote bmi")
                }
                let info = try repo.spaceInfo(spaceId: s.id, me: model.device)
                write("nearby-result.json", ["role": "member", "patients": snap.patients.count, "pdf": pdfOK, "wrote": sent,
                                             "fieldRange": block.map { "\($0.lowerBound)-\($0.upperBound)" } ?? "",
                                             "lastSynced": info.peers.compactMap { $0.lastSyncedAt.map { DayMath.iso($0) } },
                                             "peers": model.nearby.peers.values.map { "\($0.name):\($0.phase)" }, "seconds": Int(Date().timeIntervalSince(started)),
                                             "done": sent])
            }
        } catch {
            log("member error: \(error)")
            write("nearby-result.json", ["role": "member", "error": "\(error)", "done": false])
        }
    }
}
