// b23 UI test (demo-video.yml only=B23UITests; screenshots are evidence for the user): 从文件导入模板.
// b23 fixture (-CA_UITEST_FIXTURE b23): a synthetic pleural project that already has 性别 and 白细胞计数 (one stored
// value), plus the 2026-12-19 test pack's REDCap data dictionary CSV and its CDISC ODM 1.3 equivalent in an in-app
// file list. 概览 → 项目设置 → 起点模板 → 从文件导入模板… → the REDCap CSV → preview (44 fields, 已存在 2,
// 将追加 42) → 追加 42 个字段 → 变量目录 lists the new fields with their units; the ODM file previews the same 44.
// Synthetic data only.

import XCTest

final class B23UITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    @MainActor private func openImport(_ app: XCUIApplication) {
        openSection(app, "overview", isPad: isPad)
        let entry = app.buttons["overview.projectSettings"]
        XCTAssertTrue(scrollUntil(app, entry), "项目设置 on 概览")
        entry.tap()
        let importRow = byId(app, "projectSettings.template.importFile")
        XCTAssertTrue(importRow.waitForExistence(timeout: 10), "从文件导入模板… in 起点模板")
        _ = scrollUntil(app, importRow, swipes: 3)
        add(screenshot(app, "b23_1_entry_project_settings"))
        importRow.tap()
        XCTAssertTrue(byId(app, "templateImport.pick").waitForExistence(timeout: 10), "import sheet")
    }

    @MainActor private func pick(_ app: XCUIApplication, _ file: String) {
        let pickButton = byId(app, "templateImport.pick")
        if pickButton.exists { pickButton.tap() } else { byId(app, "templateImport.chooseOther").tap() }
        let row = byId(app, "story.file.\(file)")
        XCTAssertTrue(row.waitForExistence(timeout: 10), "file \(file) in the list")
        row.tap()
        XCTAssertTrue(byId(app, "templateImport.fieldCount").waitForExistence(timeout: 15), "preview of \(file)")
    }

    @MainActor
    func testImportREDCapAndODMIntoProject() {
        let app = launch("zh-Hans", locale: "zh_CN", extra: ["-CA_UITEST_FIXTURE", "b23"])
        if !isPad { toSidebar(app) }
        openImport(app)
        add(screenshot(app, "b23_2_import_start"))

        // ODM first: same 44 fields, five groups.
        pick(app, "odm-1.3_pleural-test-44.xml")
        XCTAssertTrue(byId(app, "templateImport.fieldCount").label.contains("44"), "ODM: 44 fields")
        XCTAssertTrue(containing(app, "CDISC ODM").exists, "ODM recognised")
        add(screenshot(app, "b23_3_preview_odm"))

        // REDCap CSV: 44 fields, 2 already in the project, 42 to add.
        pick(app, "redcap-data-dictionary_pleural-test-44.csv")
        XCTAssertTrue(byId(app, "templateImport.fieldCount").label.contains("44"), "REDCap: 44 fields")
        XCTAssertTrue(containing(app, "REDCap").exists, "REDCap recognised")
        // The 将追加 row is a Label: its identifier also lands on the icon and the text, so take the first match.
        let planAdd = byId(app, "templateImport.plan.add").firstMatch
        XCTAssertTrue(planAdd.label.contains("42") || containing(app, "将追加 42").exists, "42 to add: \(planAdd.label)")
        XCTAssertTrue(containing(app, "2 个已存在").exists, "2 already present")
        add(screenshot(app, "b23_4_preview_redcap"))
        for _ in 0..<3 { app.swipeUp(velocity: .slow) }
        add(screenshot(app, "b23_5_preview_redcap_fields"))

        // A toolbar button shows up more than once in the tree (button + its glass container): take the button's first match.
        let confirm = app.buttons.matching(identifier: "templateImport.confirm").firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5) && confirm.isEnabled && confirm.label.contains("42"), "追加 42 个字段: \(confirm.label)")
        confirm.tap()
        XCTAssertTrue(byId(app, "templateImport.fieldCount").firstMatch.waitForNonExistence(timeout: 10), "sheet closed")
        add(screenshot(app, "b23_6_after_append_settings"))
        let cancel = app.buttons.matching(identifier: "projectSettings.cancel").firstMatch
        if cancel.waitForExistence(timeout: 5) { cancel.tap() }

        // 变量目录 lists the imported fields with their units; the stored value's field is untouched.
        openSection(app, "fields", isPad: isPad)
        let wbcExisting = containing(app, "白细胞计数")
        XCTAssertTrue(wbcExisting.waitForExistence(timeout: 15), "existing 白细胞计数 kept")
        let crp = containing(app, "C反应蛋白")
        XCTAssertTrue(scrollUntil(app, crp, swipes: 10), "imported C反应蛋白 listed")
        add(screenshot(app, "b23_7_fields_after_import"))
    }
}
