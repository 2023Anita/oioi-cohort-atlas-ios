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

    /// The number of a count tile ("6, 共" → 6).
    @MainActor private func num(_ e: XCUIElement) -> Int? {
        let l = label(e)
        guard let r = l.range(of: #"\d+"#, options: .regularExpression) else { return nil }
        return Int(l[r])
    }

    @MainActor private func waitLabel(_ e: XCUIElement, contains text: String, timeout: TimeInterval = 20) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !label(e).contains(text) && Date() < deadline { Thread.sleep(forTimeInterval: 0.2) }
        return label(e).contains(text)
    }

    /// Exists and hittable within the timeout (polls; a single isHittable right after appearing was flaky on iPad).
    @MainActor private func hittable(_ e: XCUIElement, within timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if e.exists && e.isHittable { return true }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return e.exists && e.isHittable
    }

    @MainActor private func titleShown(_ app: XCUIApplication) -> Bool {
        app.navigationBars.staticTexts["设计项目模板"].exists || app.staticTexts["设计项目模板"].exists
    }

    /// The fixture unpacks and reads the archive right after launch; on the slower iPad simulator an accessibility
    /// query sent meanwhile timed out ("Failed to get matching snapshots") — give the import a head start.
    @MainActor private func settle() { Thread.sleep(forTimeInterval: device == "ipad" ? 25 : 8) }

    /// Back to the top of a list (the count tiles live in its first section; List cells off screen do not exist).
    @MainActor private func toTop(_ app: XCUIApplication) {
        for _ in 0..<5 { app.swipeDown(velocity: .fast) }
    }

    @MainActor
    func testZipImportSplitAndNewPatientFromRecord() {
        let app = open("import-result")
        settle()
        // The result page opens at its top: the count tiles. 完成 is the last section (off screen, lazily made).
        let found = byId(app, "addRecords.count.found")
        // The reading page carries the running summary under the same id: wait until reading is over (the result page),
        // not just for the id (CI 50051428274 read the counts while the archive was still being read: 已存入 0).
        XCTAssertTrue(byId(app, "addRecords.summary").waitForExistence(timeout: 120), "import started")
        XCTAssertTrue(byId(app, "addRecords.progress").gone(within: 150), "reading finished")
        XCTAssertTrue(byId(app, "addRecords.summary").waitForExistence(timeout: 30), "result page after unpacking + reading")
        XCTAssertEqual(num(found), 6, "共 = every file in the archive, skipped included (2 PDFs + 4 skipped): \(label(found))")
        XCTAssertEqual(num(byId(app, "addRecords.count.skipped")), 4, label(byId(app, "addRecords.count.skipped")))
        XCTAssertEqual(num(byId(app, "addRecords.count.stored")), 6, "5 admissions + 1 lab report: \(label(byId(app, "addRecords.count.stored")))")
        XCTAssertEqual(num(byId(app, "addRecords.count.waiting")), 6, "empty project: all wait")
        XCTAssertTrue(containing(app, "共 6 份文件").exists, "summary uses the same 共: \(label(byId(app, "addRecords.summary")))")
        XCTAssertTrue(containing(app, "跳过的文件及原因").exists || scrollUntil(app, containing(app, "跳过的文件及原因"), swipes: 3))
        add(screenshot(app, "b16_01_import_result_\(device)"))
        // Skip reasons: open one to see the files it left out.
        let macRow = containing(app, "苹果系统附带的 __MACOSX 文件")
        if scrollUntil(app, macRow, swipes: 3) {
            macRow.tap()
            _ = containing(app, "._住院病历合订本").waitForExistence(timeout: 20)
            add(screenshot(app, "b16_02_import_skipped_\(device)"))
        }
        XCTAssertTrue(scrollUntil(app, containing(app, "第 1/5 段"), swipes: 4), "segment caption")
        XCTAssertTrue(containing(app, "住院病历_").exists, "named per segment as 住院病历")
        let make = app.buttons.matching(identifier: "addRecords.newPatientFromRecord").firstMatch
        XCTAssertTrue(scrollUntil(app, make, swipes: 6), "用这份病历新建患者 on a waiting record")
        make.tap()
        XCTAssertTrue(byId(app, "record.newPatient.tableOn").waitForExistence(timeout: 60), "identity table turned on here")
        XCTAssertTrue(containing(app, "0536").exists, "ID shown masked (last 4 only)")
        XCTAssertFalse(containing(app, "999999196408170536").exists, "never the full ID")
        add(screenshot(app, "b16_03_new_patient_from_record_\(device)"))
        let confirm = app.buttons.matching(identifier: "record.newPatient.confirm").firstMatch
        XCTAssertTrue(scrollUntil(app, confirm, swipes: 4))
        confirm.tap()
        XCTAssertTrue(confirm.gone(within: 30), "sheet closed")
        toTop(app)
        let waiting = byId(app, "addRecords.count.waiting")
        XCTAssertTrue(waiting.waitForExistence(timeout: 25))
        let deadline = Date().addingTimeInterval(20)
        while num(waiting) != 0 && Date() < deadline { Thread.sleep(forTimeInterval: 0.5) }
        XCTAssertEqual(num(byId(app, "addRecords.count.filed")), 6, "all six filed to one patient: \(label(byId(app, "addRecords.count.filed")))")
        XCTAssertEqual(num(waiting), 0, label(waiting))
        add(screenshot(app, "b16_04_import_all_filed_\(device)"))
        // Footer wording and 完成 at the very end: scroll to it first, then tap.
        let done = app.buttons.matching(identifier: "addRecords.done").firstMatch
        XCTAssertTrue(scrollUntil(app, done, swipes: 12), "完成 reached by scrolling")
        XCTAssertTrue(containing(app, "研究编号").exists, "footer: 研究编号 is not the 住院号")
        add(screenshot(app, "b16_12_import_footer_\(device)"))
        done.tap()
    }

    @MainActor
    func testDoubtfulCutAsksFirst() {
        let app = open("split-confirm")
        settle()
        XCTAssertTrue(byId(app, "split.confirm").waitForExistence(timeout: 120), "切分确认")
        XCTAssertTrue(containing(app, "切分处有一页没有页眉").exists, "the doubt is named")
        XCTAssertTrue(byId(app, "split.segment.0").exists, "suggested segments listed")
        add(screenshot(app, "b16_05_split_confirm_\(device)"))
        let apply = app.buttons.matching(identifier: "split.apply").firstMatch
        XCTAssertTrue(scrollUntil(app, apply, swipes: 10), "按此切分 reached by scrolling")
        XCTAssertTrue(byId(app, "split.keepWhole").exists)
        XCTAssertTrue(apply.label.contains("5"), apply.label)
        apply.tap()
        XCTAssertTrue(byId(app, "addRecords.summary").waitForExistence(timeout: 60), "result after the person confirmed")
        XCTAssertEqual(num(byId(app, "addRecords.count.stored")), 6, label(byId(app, "addRecords.count.stored")))
        XCTAssertTrue(scrollUntil(app, containing(app, "/5 段"), swipes: 6))
    }

    @MainActor
    func testImportProgress() {
        let app = open("import-progress")
        XCTAssertTrue(byId(app, "addRecords.background").waitForExistence(timeout: 30), "在后台继续")
        XCTAssertEqual(num(byId(app, "addRecords.count.found")), 15, "12 to read + 1 duplicate + 2 left out")
        XCTAssertEqual(num(byId(app, "addRecords.count.skipped")), 3)
        XCTAssertTrue(containing(app, "共 15 份文件").exists, "same definition as the result page")
        XCTAssertTrue(byId(app, "addRecords.progress.skipped").exists, "skipped files listed on their own")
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
        // b19: the draft starts from the common base (基本信息 first), so the EGFR field sits further down the list.
        XCTAssertTrue(byId(app, "designer.version").waitForExistence(timeout: 30), "draft shown")
        XCTAssertTrue(titleShown(app), "title visible next to the toolbar")
        XCTAssertTrue(scrollUntil(app, byId(app, "designer.field.egfr_mutation"), swipes: 10), "draft grouped by form")
        XCTAssertTrue(containing(app, "病理与分子").exists)
        add(screenshot(app, "b16_08_designer_draft_\(device)"))
        app.terminate()

        app = open("designer-diff")
        XCTAssertTrue(byId(app, "designer.change.add.asa_class").waitForExistence(timeout: 30), "change list")
        XCTAssertTrue(byId(app, "designer.change.modify.smoking_status").exists)
        XCTAssertTrue(byId(app, "designer.change.remove.pdl1_tps").exists)
        let apply = app.buttons.matching(identifier: "designer.changes.apply").firstMatch
        // b13: the slow iPad simulator (main CI 49828223661 a2) needed longer than 5 s to settle the bottom bar.
        XCTAssertTrue(hittable(apply, within: 25), "应用所选 visible, not under the input bar")
        XCTAssertTrue(hittable(app.buttons.matching(identifier: "designer.changes.discard").firstMatch, within: 20))
        XCTAssertTrue(titleShown(app), "title visible")
        add(screenshot(app, "b16_09_designer_changes_\(device)"))
        // Reject the removal with its own switch, apply the rest.
        let removal = app.switches.matching(identifier: "designer.change.remove.pdl1_tps.toggle").firstMatch
        if !removal.isHittable { _ = scrollUntil(app, removal, swipes: 3) }
        XCTAssertEqual(removal.value as? String, "1")
        removal.tap()
        let off = Date().addingTimeInterval(20)
        while (removal.value as? String) != "0" && Date() < off { Thread.sleep(forTimeInterval: 0.2) }
        XCTAssertEqual(removal.value as? String, "0", "switch off")
        XCTAssertTrue(apply.label.contains("3"), "3 of 4 ticked: \(apply.label)")
        apply.tap()
        let version = byId(app, "designer.version")
        XCTAssertTrue(version.waitForExistence(timeout: 25))
        XCTAssertTrue(waitLabel(version, contains: "22 "), "20 + 2 added, removal rejected: \(label(version))")
        XCTAssertTrue(scrollUntil(app, byId(app, "designer.field.pdl1_tps"), swipes: 10), "rejected removal not applied")
        XCTAssertTrue(scrollUntil(app, byId(app, "designer.field.asa_class"), swipes: 10), "accepted add applied")
        toTop(app)
        byId(app, "designer.undo").tap()
        XCTAssertTrue(waitLabel(version, contains: "20 "), "undo: \(label(version))")
        byId(app, "designer.redo").tap()
        XCTAssertTrue(waitLabel(version, contains: "22 "), "redo: \(label(version))")
        app.terminate()

        app = open("designer-history")
        XCTAssertTrue(byId(app, "designer.history.restore.1").waitForExistence(timeout: 30), "version history")
        // Version 2 = accepted changes with the PD-L1 removal switched off: its note must not name PD-L1.
        let note2 = byId(app, "designer.history.note.2")
        XCTAssertTrue(note2.waitForExistence(timeout: 20), "version 2 note")
        XCTAssertFalse(label(note2).contains("PD-L1"), "rejected removal not in the history note: \(label(note2))")
        add(screenshot(app, "b16_10_designer_history_\(device)"))
        app.terminate()

        app = open("designer-manual")
        // The unit sits in a text field (its value, not its label).
        let packYears = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "包年", "包年")).firstMatch
        XCTAssertTrue(packYears.waitForExistence(timeout: 30), "manual editor shows the changed field")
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
