// OiOi Cohort Atlas · b23 UI test fixture (-CA_UITEST with -CA_UITEST_FIXTURE b23 only): 从文件导入模板.
// One synthetic pleural project that already has 性别 and 白细胞计数 (with a stored value) — so the preview shows
// "已存在 2 个" and the import appends 42 —, and the 2026-12-19 test pack's REDCap data dictionary CSV and its
// CDISC ODM 1.3 equivalent in Documents/示例文件, offered by an in-app file list (the XCUITest cannot drive the
// system Files picker). Synthetic data only.

import SwiftUI
import CohortCore
import CohortStore

enum B23Fixture {
    nonisolated static let inAppPicker = AppModel.isUITest && AppModel.launchValue("-CA_UITEST_FIXTURE") == "b23"
    static let projectName = "合成胸水队列（模板导入）"
    static let files = ["redcap-data-dictionary_pleural-test-44.csv", "odm-1.3_pleural-test-44.xml"]
}

extension AppModel {
    func installB23Fixture() {
        guard let repo = repository else { return }
        hasSeenIntro = true
        introAcknowledged = true
        let fm = FileManager.default
        try? fm.createDirectory(at: StoryMode.folder, withIntermediateDirectories: true)
        for name in B23Fixture.files {
            let parts = (name as NSString)
            guard let src = Bundle.main.url(forResource: parts.deletingPathExtension, withExtension: parts.pathExtension) else { continue }
            let dst = StoryMode.folder.appendingPathComponent(name)
            try? fm.removeItem(at: dst)
            try? fm.copyItem(at: src, to: dst)
        }
        do {
            let p = Project(name: B23Fixture.projectName, centerCode: "T23", dateShiftPolicy: .alreadyShifted)
            let fields = [
                FieldDefinition(projectId: p.id, key: "sex", fieldNumber: 1001, group: "基线", label: "性别", type: .categorical,
                                codingTable: CodingTable(name: "sex", codes: [Code(code: "male", label: "男"), Code(code: "female", label: "女")])),
                FieldDefinition(projectId: p.id, key: "wbc_first", fieldNumber: 1002, group: "检验", label: "白细胞计数", type: .number,
                                unit: "10^9/L", collection: .extracted),
            ]
            try repo.createProject(p, fields: fields, rules: [], qc: QCConfig(), actor: "UI 测试")
            let pt = Patient(projectId: p.id, studyCode: "T23-0001", dateShiftDays: 0)
            try repo.addPatient(pt, actor: "UI 测试")
            try repo.setValue(projectId: p.id, patientId: pt.id, fieldKey: "wbc_first", value: "7.6", missing: nil, actor: "UI 测试")
            reloadProjects()
            select(p.id)
            section = .overview
        } catch {
            errorMessage = AppErrorText.message(error)
        }
    }
}
