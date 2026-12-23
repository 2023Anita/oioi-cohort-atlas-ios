// OiOi Cohort Atlas · b29 UI test fixture (-CA_UITEST with -CA_UITEST_FIXTURE b29 only; in-memory database).
// 合成队列（患者删除）, centre TEST001, like the build 25 report: twelve patients TEST001-0001 … 0012 on the
// identity-admin device. 0001–0011 have a synthetic name and 住院号; 0011 also has one record (a file on the simulator)
// with a confirmed value; 0012 (合成亥) has a name only — no 住院号, no record, 0 %. The list is long enough that its
// bottom reaches the tab bar (the search field used to sit there, behind the bar).
// The b29.state probe (UI tests only) reports patients, records, fixture files on disk, identity rows and whether
// the identity table is on. Synthetic data only.

import Foundation
import CohortCore
import CohortStore

enum B29Synthetic {
    static let projectName = "合成队列（患者删除）"
    static let names = ["合成子", "合成丑", "合成寅", "合成卯", "合成辰", "合成巳", "合成午", "合成未", "合成申", "合成酉", "合成戌", "合成亥"]
    @MainActor static var storedPaths: [String] = []
    @MainActor static var identityOn = false
}

extension AppModel {
    nonisolated static var b29Probe: Bool { isUITest && launchValue("-CA_UITEST_FIXTURE") == "b29" }

    func installB29Fixture() {
        guard let repo = repository else { return }
        hasSeenIntro = true
        introAcknowledged = true
        do {
            let p = Project(name: B29Synthetic.projectName, centerCode: "TEST001", dateShiftPolicy: .alreadyShifted)
            let fields = [
                FieldDefinition(projectId: p.id, key: "asa_class", fieldNumber: 2901, group: "麻醉", label: "ASA分级", type: .text, requirement: .required, collection: .extracted),
                FieldDefinition(projectId: p.id, key: "admission_date", fieldNumber: 2902, group: "住院", label: "入院日期", type: .date, requirement: .required, collection: .extracted),
            ]
            try repo.createProject(p, fields: fields, actor: "UI 测试")
            reloadProjects()
            select(p.id)
            let store = IdentityVaults.store
            let linker = IdentityLinker(repository: repo, vaults: store, projectId: p.id)
            if !linker.isActive {
                _ = try? store.create(projectId: p.id, owner: IdentityAdmin(deviceId: device.deviceId, displayName: "负责人（本机）", isOwner: true))
            }
            UserDefaults.standard.set(true, forKey: "ca.identity.autoEnabled.\(p.id)")
            B29Synthetic.identityOn = linker.isActive
            var patients: [Patient] = []
            for (i, name) in B29Synthetic.names.enumerated() {
                let number: String? = i == 11 ? nil : "ZY25\(String(format: "%05d", 37600 + i * 7))"
                // Unsigned runs without a keychain: the patients are added without the identity table.
                if B29Synthetic.identityOn,
                   let pt = try? linker.createPatient(typedNationalId: nil, name: name, hospitalNumber: number, requireIdentifier: true,
                                                      sex: i % 2 == 0 ? Sex.male : Sex.female, actor: "UI 测试") {
                    patients.append(pt)
                } else {
                    let pt = Patient(projectId: p.id, studyCode: String(format: "TEST001-%04d", i + 1), sex: i % 2 == 0 ? Sex.male : Sex.female,
                                     dateShiftDays: 0)
                    try repo.addPatient(pt, actor: "UI 测试")
                    patients.append(pt)
                }
            }
            B29Synthetic.identityOn = B29Synthetic.identityOn && !linker.displays().isEmpty
            // 0011: one record with a confirmed value (the confirmation then says 1 份病历、1 个已确认).
            let pt = patients[10]
            let dir = try StorageLocation.filesDirectory()
            let id = NewID.make()
            try B17Synthetic.segment(0).write(to: dir.appendingPathComponent("\(id).pdf"), options: .atomic)
            let d = Document(id: id, projectId: p.id, patientId: pt.id, fileName: "住院病历_合成.pdf", storedPath: "Files/\(id).pdf",
                             kind: .inpatientRecord, pageCount: 6, sha256: "b29-\(id)", ocrText: "", textSource: .pdfText)
            try repo.addDocument(d, actor: "UI 测试")
            B29Synthetic.storedPaths = [d.storedPath]
            let v = FieldValue(projectId: p.id, patientId: pt.id, fieldKey: "asa_class", value: "2", origin: .extracted,
                               sourceDocumentId: d.id, confidence: 0.8, reviewStatus: .pending)
            try repo.saveExtraction(ExtractionOutput(labs: [], fieldValues: [v], engine: "rule"), document: d, actor: "UI 测试")
            if let asa = try repo.snapshot(projectId: p.id).values.first(where: { $0.patientId == pt.id && $0.fieldKey == "asa_class" }) {
                try repo.confirmReview([.value(asa.id)], projectId: p.id, actor: "UI 测试", sawOriginal: true, batch: false)
            }
            identityRevision += 1
            reloadProjects()
            select(p.id)
            section = .patients
        } catch {
            errorMessage = AppErrorText.message(error)
        }
    }

    /// UI tests: patients=… records=… files=… ident=… (identity rows) idOn=0/1 last=code/records/values of the last delete.
    var b29StateProbe: String {
        let root = (try? StorageLocation.root())
        let files = B29Synthetic.storedPaths.filter { p in root.map { FileManager.default.fileExists(atPath: $0.appendingPathComponent(p).path) } ?? false }.count
        let ident = identityDisplays.count
        let last = B29Probe.shared.lastDeletion.map { "\($0.impact.studyCode)/\($0.impact.documents)/\($0.impact.values)" } ?? "-"
        return "patients=\(snapshot?.patients.count ?? -1) records=\(snapshot?.documents.count ?? -1) files=\(files) ident=\(ident) "
            + "idOn=\(B29Synthetic.identityOn ? 1 : 0) review=\(workQueue.count(.review)) last=\(last)"
    }
}
