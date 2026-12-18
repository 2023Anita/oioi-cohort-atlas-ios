// b19 UI tests (CI ios-ui on main, demo-video only=B19UITests; screenshots are evidence) on the b19 fixture
// (-CA_UITEST_FIXTURE b19: one synthetic patient 周沐阳 on an identity-admin device, one lab report page):
//  • 待处理: 一键确认 2 项 (CEA, ALT: rule-read, located, agreeing; b20 A8: 入院体温 has a second reading on its page) — 抽检 1/2 … 2/2 on the usual card first; the 肌酐 row is yellow and its
//    card shows 原文 77 / 抽取 7.7 and keeps 保存 off until one is chosen; the CEA card shows the original with the
//    value framed and 来自化验项：癌胚抗原;
//  • the patient page is read-only: N 项待核对 → opens 待处理 narrowed to the patient; full name + 住院号 by default,
//    隐私模式 masks them; the admission shows its records and what is missing;
//  • the record page shows N 项待核对 →; the designer shows phase · time and stops after the watchdog with 重试;
//  • extraction progress is a row on 收集 (and a badge on the 收集 tab), never a floating bar.
// Synthetic data only.

import XCTest

final class B19UITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor var device: String { UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone" }
    @MainActor var isPad: Bool { device == "ipad" }

    @MainActor private func label(_ e: XCUIElement) -> String { e.exists ? e.label : "" }

    @MainActor private func start(_ extra: [String] = []) -> XCUIApplication {
        launch("zh-Hans", locale: "zh_CN", extra: extra + ["-CA_UITEST_FIXTURE", "b19"])
    }

    @MainActor private func closeCard(_ app: XCUIApplication) {
        let close = byId(app, "fix.close")
        if close.waitForExistence(timeout: 5) { close.tap() }
        Thread.sleep(forTimeInterval: 1)
    }

    @MainActor
    func testReviewCardOriginalMismatchAndBatch() {
        let app = start()
        XCTAssertTrue(byId(app, "inbox.row.review.0").waitForExistence(timeout: 40), "review rows")
        XCTAssertTrue(byId(app, "inbox.row.mismatch").waitForExistence(timeout: 10), "肌酐 row marked yellow")
        XCTAssertTrue(byId(app, "batch.open").exists, "一键确认")
        // b20 (A8): 入院体温 has a second reading on its page (体温（复测）38.2), so it is checked one by one — the batch
        // is CEA + ALT.
        XCTAssertTrue(label(byId(app, "batch.open")).contains("2"), label(byId(app, "batch.open")))
        add(screenshot(app, "b19_01_inbox_batch_mismatch_\(device)"))

        // The mismatch card: both values, no one-tap save until a choice is made.
        let cr = containing(app, "肌酐")
        XCTAssertTrue(cr.waitForExistence(timeout: 10))
        cr.tap()
        XCTAssertTrue(byId(app, "fix.card").waitForExistence(timeout: 15), "card")
        XCTAssertTrue(byId(app, "fix.mismatch").waitForExistence(timeout: 10), "原文与抽取值不一致")
        XCTAssertFalse(byId(app, "fix.save").isEnabled, "no one-tap 采用 while they differ")
        // b20 (A3): the disabled button says what to do first.
        XCTAssertTrue(label(byId(app, "fix.save")).contains("先选"), "disabled button tells to choose: \(label(byId(app, "fix.save")))")
        Thread.sleep(forTimeInterval: 1.5)
        add(screenshot(app, "b19_02_card_mismatch_\(device)"))
        byId(app, "fix.mismatch.printed").tap()
        XCTAssertTrue(byId(app, "fix.save").isEnabled, "chosen → can save")
        closeCard(app)

        // CEA: the original with the value framed, from its lab row.
        let cea = containing(app, "CEA")
        XCTAssertTrue(cea.waitForExistence(timeout: 10))
        cea.tap()
        XCTAssertTrue(byId(app, "fix.card").waitForExistence(timeout: 15))
        XCTAssertTrue(byId(app, "fix.original.highlight").waitForExistence(timeout: 15), "highlighted original")
        XCTAssertTrue(byId(app, "fix.fromFact").exists, "来自化验项")
        XCTAssertTrue(byId(app, "fix.source.tag.rule").exists, "source tag 规则")
        Thread.sleep(forTimeInterval: 1.5)
        add(screenshot(app, "b19_03_card_original_highlight_\(device)"))
        closeCard(app)

        // Batch: 抽检 first (2 of 2 here) on the usual card, then the batch is confirmed.
        let open = byId(app, "batch.open")
        XCTAssertTrue(open.waitForExistence(timeout: 10))
        open.tap()
        let pos = byId(app, "fix.position")
        XCTAssertTrue(pos.waitForExistence(timeout: 15), "spot-check card")
        XCTAssertTrue(label(pos).contains("抽检 1/2"), label(pos))
        Thread.sleep(forTimeInterval: 1.5)
        add(screenshot(app, "b19_04_audit_card_\(device)"))
        for k in 1...2 {
            XCTAssertTrue(label(pos).contains("抽检 \(k)/2"), "card \(k): \(label(pos))")
            let save = byId(app, "fix.save")
            XCTAssertTrue(save.waitForExistence(timeout: 10) && save.isEnabled, "采用 on card \(k)")
            save.tap()
            Thread.sleep(forTimeInterval: 1.2)
        }
        // The last card closes first, then the batch is confirmed (the sheet animation can take a few seconds on CI).
        XCTAssertTrue(byId(app, "fix.card").gone(within: 15), "card closed after the spot check")
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: byId(app, "batch.open"))
        waitForExpectations(timeout: 15)   // the whole batch was confirmed
        add(screenshot(app, "b19_05_batch_done_\(device)"))
    }

    @MainActor
    func testPatientPageIdentityAdmissionPrivacy() {
        let app = start(["-CA_B19_SCREEN", "patient"])
        let line = byId(app, "patient.identity.line")
        XCTAssertTrue(line.waitForExistence(timeout: 40), "identity line on the admin device")
        XCTAssertTrue(label(line).contains("周沐阳"), "full name by default: \(label(line))")
        XCTAssertTrue(label(line).contains("ZY202611023"), "住院号: \(label(line))")
        XCTAssertTrue(byId(app, "detail.pending").exists, "N 项待核对 →")
        add(screenshot(app, "b19_06_patient_identity_\(device)"))

        // Admission with its records.
        let adm = byId(app, "admission.records")
        if scrollUntil(app, adm, swipes: 6) {
            Thread.sleep(forTimeInterval: 1)
            add(screenshot(app, "b19_07_patient_admission_\(device)"))
        }
        for _ in 0..<6 { app.swipeDown(velocity: .fast) }

        // 隐私模式 masks the name.
        let privacy = byId(app, "identity.privacy")
        XCTAssertTrue(privacy.waitForExistence(timeout: 10))
        privacy.switches.firstMatch.exists ? privacy.switches.firstMatch.tap() : privacy.tap()
        Thread.sleep(forTimeInterval: 1)
        XCTAssertFalse(label(byId(app, "patient.identity.line")).contains("周沐阳"), "masked: \(label(byId(app, "patient.identity.line")))")
        add(screenshot(app, "b19_08_privacy_mode_\(device)"))

        // Read-only page → 待处理 narrowed to the patient.
        byId(app, "detail.pending").tap()
        XCTAssertTrue(byId(app, "inbox.filter").waitForExistence(timeout: 15), "只看 R-…")
        Thread.sleep(forTimeInterval: 1)
        add(screenshot(app, "b19_09_inbox_filtered_\(device)"))
    }

    @MainActor
    func testRecordPageBanner() {
        let app = start(["-CA_B19_SCREEN", "document"])
        XCTAssertTrue(byId(app, "detail.pending").waitForExistence(timeout: 40), "record page: N 项待核对 →")
        // b20 (A1): the record page is read-only — no 确认 / 修改 / 不采用 on its rows, no 确认所有高置信度.
        XCTAssertFalse(app.buttons["lab.accept"].exists, "no 确认 on a record row")
        XCTAssertFalse(app.buttons["lab.reject"].exists, "no 不采用 on a record row")
        XCTAssertFalse(containing(app, "确认所有高置信度").exists, "no 确认所有高置信度")
        Thread.sleep(forTimeInterval: 1.5)
        add(screenshot(app, "b19_10_record_banner_\(device)"))
    }

    @MainActor
    func testDesignerPhaseAndWatchdog() {
        var app = launch("zh-Hans", locale: "zh_CN", extra: ["-CA_UITEST_FIXTURE", "b16", "-CA_B16_SCREEN", "designer-input", "-CA_B19_DESIGN_SLOW"])
        let generate = byId(app, "designer.generate")
        XCTAssertTrue(generate.waitForExistence(timeout: 30))
        generate.tap()
        XCTAssertTrue(byId(app, "designer.phase").waitForExistence(timeout: 10), "phase · time used")
        XCTAssertTrue(byId(app, "designer.cancelRun").exists, "取消设计")
        Thread.sleep(forTimeInterval: 3)
        add(screenshot(app, "b19_11_designer_progress_\(device)"))
        app.terminate()

        app = launch("zh-Hans", locale: "zh_CN", extra: ["-CA_UITEST_FIXTURE", "b16", "-CA_B16_SCREEN", "designer-input", "-CA_B19_DESIGN_SLOW",
                                                         "-CA_B19_DESIGN_TIMEOUT"])
        let g2 = byId(app, "designer.generate")
        XCTAssertTrue(g2.waitForExistence(timeout: 30))
        g2.tap()
        XCTAssertTrue(byId(app, "designer.retry").waitForExistence(timeout: 20), "stopped by the watchdog → 重试")
        add(screenshot(app, "b19_12_designer_timeout_\(device)"))
    }

    @MainActor
    func testCollectProgressRowNoFloatingBar() {
        let app = launch("zh-Hans", locale: "zh_CN", extra: ["-CA_UITEST_FIXTURE", "b17", "-CA_B17_SIM", "-CA_B17_AUTOSTART"])
        let row = byId(app, "extract.bar")
        XCTAssertTrue(row.waitForExistence(timeout: 60), "progress row on 收集")
        Thread.sleep(forTimeInterval: 2)
        add(screenshot(app, "b19_13_collect_progress_row_\(device)"))
        if !isPad {
            let tab = byId(app, "tab.patients")
            XCTAssertTrue(tab.waitForExistence(timeout: 15))
            tab.tap()
            Thread.sleep(forTimeInterval: 1)
            XCTAssertFalse(byId(app, "extract.bar").exists, "no floating bar over another section")
            add(screenshot(app, "b19_14_collect_tab_badge_\(device)"))
        }
    }
}

private extension XCUIElement {
    func gone(within timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while exists && Date() < deadline { Thread.sleep(forTimeInterval: 0.2) }
        return !exists
    }
}
