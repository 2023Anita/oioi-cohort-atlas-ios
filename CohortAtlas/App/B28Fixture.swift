// OiOi Cohort Atlas · b28 UI test fixture (-CA_UITEST with -CA_UITEST_FIXTURE b28 only; in-memory database).
// 合成队列（病历删除）: two patients, three records stored as files on the simulator.
//   • 住院病历_1_合成.pdf (K-0001): extracted — ASA confirmed, 入院日期 changed by hand (2 decided values), CEA with its
//     lab row and PCT still waiting for review → the confirmation names "2 个已确认或已修改的值";
//   • 住院病历_2_合成.pdf (K-0002): extracted, values waiting for review;
//   • 住院病历_3_合成.pdf (K-0001): not extracted yet (一键抽取 1 份 stays 1 after the delete).
// The b28.state probe (UI tests only) reports records, 待核对, 一键抽取 N and how many fixture files are still on disk.
// Synthetic data only.

import Foundation
import CohortCore
import CohortStore

enum B28Synthetic {
    static let projectName = "合成队列（病历删除）"
    static func fileName(_ k: Int) -> String { "住院病历_\(k + 1)_合成.pdf" }
    @MainActor static var storedPaths: [String] = []
}

extension AppModel {
    nonisolated static var b28Probe: Bool { isUITest && launchValue("-CA_UITEST_FIXTURE") == "b28" }

    func installB28Fixture() {
        guard let repo = repository else { return }
        hasSeenIntro = true
        introAcknowledged = true
        do {
            let p = Project(name: B28Synthetic.projectName, centerCode: "K", dateShiftPolicy: .alreadyShifted)
            let asa = CodingTable(name: "ASA", codes: (1...5).map { Code(code: "\($0)", label: ["Ⅰ", "Ⅱ", "Ⅲ", "Ⅳ", "Ⅴ"][$0 - 1] + "级") })
            let fields = [
                FieldDefinition(projectId: p.id, key: "admission_date", fieldNumber: 2801, group: "住院", label: "入院日期", type: .date, collection: .extracted),
                FieldDefinition(projectId: p.id, key: "asa_class", fieldNumber: 2802, group: "麻醉", label: "ASA分级", type: .categorical,
                                codingTable: asa, collection: .extracted),
                FieldDefinition(projectId: p.id, key: "serum_cea", fieldNumber: 2803, group: "检验", label: "CEA", type: .number, unit: "ng/mL",
                                collection: .extracted, labItemId: 900001),
            ]
            _ = try repo.createProject(p, fields: fields, actor: "UI 测试")
            let pts = [Patient(projectId: p.id, studyCode: "K-0001", sex: .male, dateShiftDays: 0),
                       Patient(projectId: p.id, studyCode: "K-0002", sex: .female, dateShiftDays: 0)]
            for pt in pts { try repo.addPatient(pt, actor: "UI 测试") }
            let dir = try StorageLocation.filesDirectory()
            var docs: [Document] = []
            B28Synthetic.storedPaths = []
            for k in 0..<3 {
                let id = NewID.make()
                try B17Synthetic.segment(k % B16Synthetic.admissions.count).write(to: dir.appendingPathComponent("\(id).pdf"), options: .atomic)
                let d = Document(id: id, projectId: p.id, patientId: pts[k == 1 ? 1 : 0].id, fileName: B28Synthetic.fileName(k),
                                 storedPath: "Files/\(id).pdf", kind: .inpatientRecord, pageCount: 6, sha256: "b28-\(k)-\(id)",
                                 ocrText: "", textSource: .pdfText)
                try repo.addDocument(d, actor: "UI 测试")
                docs.append(d)
                B28Synthetic.storedPaths.append(d.storedPath)
            }
            // Records 1 and 2 extracted (synthetic values).
            for k in 0..<2 {
                let d = docs[k], pt = pts[k == 1 ? 1 : 0]
                let cea = LabResult(patientId: pt.id, specimen: .serum, itemId: 900001, rawName: "癌胚抗原(CEA)", value: 6.1 + Double(k),
                                    unit: "ng/mL", sampledAt: Date(timeIntervalSince1970: 1_790_000_000), sourceDocumentId: d.id, sourcePage: 2,
                                    method: .rule, confidence: 0.9, valueRaw: Num.text(6.1 + Double(k)))
                let pct = LabResult(patientId: pt.id, specimen: .serum, itemId: nil, rawName: "PCT", value: 0.4, unit: "ng/mL",
                                    sampledAt: Date(timeIntervalSince1970: 1_790_000_000), sourceDocumentId: d.id, sourcePage: 2,
                                    method: .rule, confidence: 0.9, valueRaw: "0.4")
                func v(_ key: String, _ value: String, fact: String? = nil) -> FieldValue {
                    FieldValue(projectId: p.id, patientId: pt.id, fieldKey: key, value: value, origin: .extracted, sourceFactId: fact,
                               sourceDocumentId: d.id, confidence: 0.8, reviewStatus: .pending)
                }
                try repo.saveExtraction(ExtractionOutput(labs: [cea, pct], fieldValues: [v("admission_date", "2026-03-0\(k + 1)"), v("asa_class", "2"),
                                                                                         v("serum_cea", Num.text(6.1 + Double(k)), fact: cea.id)], engine: "rule"),
                                        document: d, actor: "UI 测试")
            }
            // Record 1: ASA confirmed, 入院日期 changed by hand.
            let s = try repo.snapshot(projectId: p.id)
            if let asaValue = s.values.first(where: { $0.patientId == pts[0].id && $0.fieldKey == "asa_class" }) {
                try repo.confirmReview([.value(asaValue.id)], projectId: p.id, actor: "UI 测试", sawOriginal: true, batch: false)
            }
            try repo.setValue(projectId: p.id, patientId: pts[0].id, fieldKey: "admission_date", value: "2026-03-02", missing: nil, actor: "UI 测试")
            reloadProjects()
            select(p.id)
            section = .documents
        } catch {
            errorMessage = AppErrorText.message(error)
        }
    }

    /// UI tests: records=… review=… onetap=… files=… (fixture files still on disk) last=facts/values of the last delete.
    var b28StateProbe: String {
        let root = (try? StorageLocation.root())
        let files = B28Synthetic.storedPaths.filter { p in root.map { FileManager.default.fileExists(atPath: $0.appendingPathComponent(p).path) } ?? false }.count
        let docs = (snapshot?.documents ?? []).filter { !isPendingDelete($0.id) }.count
        let last = B28Probe.shared.lastDeletion.map { "\($0.impact.facts)/\($0.impact.values)/\($0.impact.decided)" } ?? "-"
        return "records=\(docs) review=\(workQueue.count(.review)) badge=\(workQueue.badgeCount) onetap=\(oneTapPlan.toExtract.count) files=\(files) last=\(last)"
    }
}
