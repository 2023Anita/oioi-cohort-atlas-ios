// b16 UI tests (iPhone + iPad; also the screenshot run in demo-video.yml only=B16UITests): fixture -CA_UITEST_FIXTURE b16
// (empty synthetic oncology project, no identity table) and -CA_B16_SCREEN for each screen.
//  • 压缩包导入: a real 添加病历 run on a synthetic .zip — counts, skip reasons, the bound 20-page chart cut into 5
//    admissions (原第 n–m 页), all in 待归档 → 用这份病历新建患者 (table turned on, ID / 住院号 masked, name / sex /
//    birth date to confirm) → the other 4 admissions and the lab report follow (待归档 0).
//  • 切分确认: a doubtful cut → suggestion with movable cuts → 按此切分.
//  • 大模型设计模板 with the deterministic stand-in model: input → draft by form → change list (accept / reject) →
//    apply → undo / redo → history; the manual field editor in draft mode.
// Synthetic data only; screenshots are evidence (exported from the xcresult).

import XCTest

final class B16UITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor var device: String { UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone" }

    @MainActor private func open(_ screen: String) -> XCUIApplication {
        launch("zh-Hans", locale: "zh_CN", extra: ["-CA_UITEST_FIXTURE", "b16", "-CA_B16_SCREEN", screen])
    }

    @MainActor private func label(_ e: XCUIElement) -> String { e.exists ? e.label : "" }

    @MainActor
    func testZipImportSplitAndNewPatientFromRecord() {
        let app = open("import-result")
        let done = byId(app, "addRecords.done")
        XCTAssertTrue(done.waitForExistence(timeout: 120), "result page after unpacking + reading")
        XCTAssertTrue(byId(app, "addRecords.count.found").exists)
        XCTAssertTrue(label(byId(app, "addRecords.count.stored")).contains("6"), "5 admissions + 1 lab report: \(label(byId(app, "addRecords.count.stored")))")
        XCTAssertTrue(label(byId(app, "addRecords.count.waiting")).contains("6"), "empty project: all wait")
        XCTAssertTrue(containing(app, "第 1/5 段").exists, "segment caption")
        XCTAssertTrue(containing(app, "住院病历_").exists, "named per segment as 住院病历")
        XCTAssertTrue(containing(app, "跳过的文件及原因").exists || scrollUntil(app, containing(app, "跳过的文件及原因"), swipes: 3))
        add(screenshot(app, "b16_01_import_result_\(device)"))
        // Skip reasons further down.
        if scrollUntil(app, containing(app, "苹果系统附带的 __MACOSX 文件"), swipes: 4) {
            add(screenshot(app, "b16_02_import_skipped_\(device)"))
        }
        for _ in 0..<4 { app.swipeDown(velocity: .fast) }
        let make = app.buttons.matching(identifier: "addRecords.newPatientFromRecord").firstMatch
        XCTAssertTrue(scrollUntil(app, make, swipes: 6), "用这份病历新建患者 on a waiting record")
        make.tap()
        let confirm = byId(app, "record.newPatient.confirm")
        XCTAssertTrue(byId(app, "record.newPatient.tableOn").waitForExistence(timeout: 60), "identity table turned on here")
        XCTAssertTrue(containing(app, "0536").exists, "ID shown masked (last 4 only)")
        XCTAssertFalse(containing(app, "999999196408170536").exists, "never the full ID")
        add(screenshot(app, "b16_03_new_patient_from_record_\(device)"))
        confirm.tap()
        XCTAssertTrue(done.waitForExistence(timeout: 30))
        let waiting = byId(app, "addRecords.count.waiting")
        let deadline = Date().addingTimeInterval(20)
        while label(waiting).contains("6") && Date() < deadline { Thread.sleep(forTimeInterval: 0.5) }
        XCTAssertTrue(label(byId(app, "addRecords.count.filed")).contains("6"), "all six filed to one patient: \(label(byId(app, "addRecords.count.filed")))")
        XCTAssertTrue(label(waiting).contains("0"))
        add(screenshot(app, "b16_04_import_all_filed_\(device)"))
    }

    @MainActor
    func testDoubtfulCutAsksFirst() {
        let app = open("split-confirm")
        XCTAssertTrue(byId(app, "split.confirm").waitForExistence(timeout: 120), "切分确认")
        XCTAssertTrue(containing(app, "切分处有一页没有页眉").exists, "the doubt is named")
        XCTAssertTrue(byId(app, "split.apply").exists && byId(app, "split.keepWhole").exists)
        add(screenshot(app, "b16_05_split_confirm_\(device)"))
        app.buttons.matching(identifier: "split.apply").firstMatch.tap()
        XCTAssertTrue(byId(app, "addRecords.done").waitForExistence(timeout: 60), "result after the person confirmed")
        XCTAssertTrue(containing(app, "/5 段").exists)
    }

    @MainActor
    func testImportProgress() {
        let app = open("import-progress")
        XCTAssertTrue(byId(app, "addRecords.background").waitForExistence(timeout: 30), "在后台继续")
        XCTAssertTrue(byId(app, "addRecords.count.skipped").exists)
        add(screenshot(app, "b16_06_import_progress_\(device)"))
    }

    @MainActor
    func testDesignerDraftChangesUndoAndHistory() {
        var app = open("designer-input")
        let generate = byId(app, "designer.generate")
        XCTAssertTrue(generate.waitForExistence(timeout: 30))
        XCTAssertTrue(byId(app, "designer.disclaimer").exists, "建议仅供参考，需人工确认")
        add(screenshot(app, "b16_07_designer_input_\(device)"))
        generate.tap()
        XCTAssertTrue(byId(app, "designer.field.egfr_mutation").waitForExistence(timeout: 30), "draft grouped by form")
        XCTAssertTrue(containing(app, "病理与分子").exists)
        add(screenshot(app, "b16_08_designer_draft_\(device)"))
        app.terminate()

        app = open("designer-diff")
        XCTAssertTrue(byId(app, "designer.change.add.asa_class").waitForExistence(timeout: 30), "change list")
        XCTAssertTrue(byId(app, "designer.change.modify.smoking_status").exists)
        XCTAssertTrue(byId(app, "designer.change.remove.pdl1_tps").exists)
        add(screenshot(app, "b16_09_designer_changes_\(device)"))
        // Reject the removal, apply the rest.
        let removal = byId(app, "designer.change.remove.pdl1_tps")
        removal.switches.firstMatch.exists ? removal.switches.firstMatch.tap() : removal.tap()
        app.buttons.matching(identifier: "designer.changes.apply").firstMatch.tap()
        XCTAssertTrue(byId(app, "designer.field.asa_class").waitForExistence(timeout: 10), "accepted add applied")
        XCTAssertTrue(byId(app, "designer.field.pdl1_tps").exists, "rejected removal not applied")
        byId(app, "designer.undo").tap()
        XCTAssertTrue(byId(app, "designer.field.asa_class").gone(within: 5), "undo")
        byId(app, "designer.redo").tap()
        XCTAssertTrue(byId(app, "designer.field.asa_class").waitForExistence(timeout: 5), "redo")
        app.terminate()

        app = open("designer-history")
        XCTAssertTrue(byId(app, "designer.history.restore.1").waitForExistence(timeout: 30), "version history")
        add(screenshot(app, "b16_10_designer_history_\(device)"))
        app.terminate()

        app = open("designer-manual")
        XCTAssertTrue(containing(app, "包年").waitForExistence(timeout: 30), "manual editor shows the changed field")
        add(screenshot(app, "b16_11_designer_manual_\(device)"))
    }
}

private extension XCUIElement {
    func gone(within timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while exists && Date() < deadline { Thread.sleep(forTimeInterval: 0.2) }
        return !exists
    }
}
