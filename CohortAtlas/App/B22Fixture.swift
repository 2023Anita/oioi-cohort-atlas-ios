// OiOi Cohort Atlas · b22 UI test fixture (-CA_UITEST with -CA_UITEST_FIXTURE b22 only). Build 16 on an iPhone: six
// admission records uploaded at once, two of them queued later — they stayed 排队中 behind a stuck model part; the
// part showed "准备中 · 已等 1 秒" for good and 跳过 did nothing (work/proposal-b22-multi-upload-hang.md).
// One synthetic oncology project (the b17 field dictionary), one patient, six records (the b17 segments; 第 5、6 份 are
// the "补充" records). -CA_B17_AUTOSTART queues all six 2 s after launch; with -CA_B22_SPLIT_ENQUEUE four are queued
// first and the two 补充 records 10 s later (a second upload). With -CA_B22_DISKDB the database is kept on disk (and
// -CA_B22_RESET starts it empty), so a terminate + launch finds the same records and the queue's journal
// (ExtractionJournal) — the relaunch test. The 补充 records read their pages slowly (-CA_B22_SLOW_PAGES seconds per
// page) so a terminate can catch them before their quick result. Synthetic data only.

import SwiftUI
import UIKit
import CohortCore
import CohortStore

enum B22Fixture {
    static let args = ProcessInfo.processInfo.arguments
    /// The relaunch test keeps its database and the queue's journal across launches.
    static let keepsJournal = AppModel.isUITest && args.contains("-CA_B22_DISKDB")
    static let lateMark = "补充"

    static func diskDatabase() throws -> AppDatabase {
        let dir = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let url = dir.appendingPathComponent("b22-uitest.sqlite")
        if args.contains("-CA_B22_RESET") {
            for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) }
            ExtractionJournal.save([])
        }
        return try AppDatabase.open(at: url)
    }

    /// Simulated page reading (UI tests): the 补充 records read slowly when -CA_B22_SLOW_PAGES is given.
    static func secondsPerPage(_ fileName: String, default d: Double) -> Double {
        guard AppModel.isUITest, fileName.contains(lateMark), let v = AppModel.launchValue("-CA_B22_SLOW_PAGES").flatMap(Double.init) else { return d }
        return v
    }
}

extension AppModel {
    func installB22Fixture() {
        guard let repo = repository else { return }
        hasSeenIntro = true
        introAcknowledged = true
        // Relaunch (disk database): the project is there already — open it; the queue recovers on select.
        if let existing = projects.first(where: { $0.name == B22Synthetic.projectName }) {
            select(existing.id)
            section = .documents
            return
        }
        do {
            let p = Project(name: B22Synthetic.projectName, centerCode: "Q", dateShiftPolicy: .alreadyShifted)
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
            let patient = Patient(projectId: p.id, studyCode: "Q-0022", sex: .male, dateShiftDays: 0)
            try repo.addPatient(patient, actor: "UI 测试")
            let dir = try StorageLocation.filesDirectory()
            for k in 0..<6 {
                let id = NewID.make()
                let data = B17Synthetic.segment(k % B16Synthetic.admissions.count)
                try data.write(to: dir.appendingPathComponent("\(id).pdf"), options: .atomic)
                try repo.addDocument(Document(id: id, projectId: p.id, patientId: patient.id, fileName: B22Synthetic.fileName(k),
                                              storedPath: "Files/\(id).pdf", kind: .inpatientRecord, pageCount: 6, sha256: "b22-\(k)-\(id)",
                                              ocrText: "", textSource: .pdfText), actor: "UI 测试")
            }
            reloadProjects()
            select(p.id)
            section = .documents
            guard ProcessInfo.processInfo.arguments.contains("-CA_B17_AUTOSTART") else { return }
            let split = ProcessInfo.processInfo.arguments.contains("-CA_B22_SPLIT_ENQUEUE")
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(2))
                guard let docs = self.snapshot?.documents.sorted(by: { $0.fileName < $1.fileName }) else { return }
                if !split { DocumentActions.extract(docs, model: self); return }
                DocumentActions.extract(docs.filter { !$0.fileName.contains(B22Fixture.lateMark) }, model: self)
                // A second upload while the first records are in their model step.
                try? await Task.sleep(for: .seconds(10))
                let late = self.snapshot?.documents.filter { $0.fileName.contains(B22Fixture.lateMark) }.sorted { $0.fileName < $1.fileName } ?? []
                DocumentActions.extract(late, model: self)
            }
        } catch {
            errorMessage = AppErrorText.message(error)
        }
    }
}

enum B22Synthetic {
    static let projectName = "合成肿瘤队列（多份上传）"
    /// 住院病历_1 … _4, then 住院病历_补充_5 / _6 (the second upload).
    static func fileName(_ k: Int) -> String {
        k < 4 ? "住院病历_\(k + 1)_合成.pdf" : "住院病历_\(B22Fixture.lateMark)_\(k + 1)_合成.pdf"
    }
}
