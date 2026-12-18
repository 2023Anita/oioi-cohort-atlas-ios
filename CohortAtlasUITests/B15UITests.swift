// b15 UI tests (v5 step 1; iPhone + iPad in CI): 今天 and 待处理 show the same one number as the tab / sidebar badge;
// the 修正卡 fills a gap, the ~5 s 已保存 · 撤销 bar puts it back; 去患者页 scrolls to the variable with the
// 来自待处理 · 第 n / N 条 banner and 回到队列 reopens the card. Fixture -CA_UITEST_FIXTURE b15 (synthetic demo).
// Screenshots (light and dark) are evidence only.

import XCTest

final class B15UITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    @MainActor var device: String { isPad ? "ipad" : "iphone" }

    @MainActor private func start(_ section: String, scheme: String = "light") -> XCUIApplication {
        launch("zh-Hans", locale: "zh_CN", extra: ["-CA_UITEST_FIXTURE", "b15", "-CA_SECTION", section, "-CA_SCHEME", scheme,
                                                   "-CA_UNDO_SECONDS", "45"])
    }

    @MainActor private func number(_ e: XCUIElement) -> Int? {
        Int(e.label.filter(\.isNumber))
    }

    @MainActor private func openInbox(_ app: XCUIApplication) {
        let tab = byId(app, "tab.inbox")
        if tab.waitForExistence(timeout: 3) && tab.isHittable { tab.tap(); return }
        openSection(app, "inbox", isPad: isPad)
    }

    /// The hittable one of several elements with one identifier (the undo bar exists under the sheet too).
    @MainActor private func hittable(_ app: XCUIApplication, _ id: String, timeout: TimeInterval = 8) -> XCUIElement? {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            // Buttons only (all three callers look for one): a query over every descendant made the runner snapshot
            // the whole tree and time out with "main thread busy for 30 s" on the Intel iPhone simulator (CI 49447051793).
            for e in app.buttons.matching(identifier: id).allElementsBoundByIndex where e.exists && e.isHittable { return e }
            Thread.sleep(forTimeInterval: 0.3)
        } while Date() < deadline
        return nil
    }

    /// 待处理 → 缺失 → 胸水 LDH → DEMO-007: the 修正卡 for that gap.
    @MainActor private func openLDHCard(_ app: XCUIApplication) {
        let seg = byId(app, "inbox.seg.missing")
        XCTAssertTrue(seg.waitForExistence(timeout: 15), "缺失 segment")
        seg.tap()
        let group = byId(app, "inbox.group.pf_ldh")
        XCTAssertTrue(scrollUntil(app, group, swipes: 12), "胸水 LDH grouped under 缺失")
        group.tap()
        let chip = byId(app, "inbox.chip.DEMO-007")
        XCTAssertTrue(scrollUntil(app, chip, swipes: 4), "DEMO-007 lacks 胸水 LDH")
        chip.tap()
        XCTAssertTrue(byId(app, "fix.position").waitForExistence(timeout: 10), "修正卡 opened")
        XCTAssertTrue(byId(app, "fix.patient").label.contains("DEMO-007"))
    }

    /// After 撤销 on the last item of a group: back to the top of 缺失, the group is there again (it may still be
    /// expanded from before, so tap it only when the chip is not showing), then the chip opens the card.
    @MainActor private func reopenLDHCard(_ app: XCUIApplication) {
        for _ in 0..<4 { app.swipeDown(velocity: .fast) }
        Thread.sleep(forTimeInterval: 0.5)
        let chip = byId(app, "inbox.chip.DEMO-007")
        if !(chip.exists && chip.isHittable) {
            let group = byId(app, "inbox.group.pf_ldh")
            XCTAssertTrue(scrollUntil(app, group, swipes: 12), "胸水 LDH back under 缺失 after 撤销")
            if !chip.waitForExistence(timeout: 2) { group.tap() }
            XCTAssertTrue(scrollUntil(app, chip, swipes: 4), "DEMO-007 lacks 胸水 LDH again after 撤销")
        }
        chip.tap()
        XCTAssertTrue(byId(app, "fix.position").waitForExistence(timeout: 10), "修正卡 reopened")
    }

    @MainActor
    func testTodayAndInboxShowOneNumber() {
        let app = start("today")
        let total = byId(app, "today.total")
        XCTAssertTrue(total.waitForExistence(timeout: 20), "今天: 待处理 total")
        let n = number(total) ?? -1
        XCTAssertGreaterThan(n, 0, "the demo has work waiting")
        for b in ["review", "missing", "conflict"] { XCTAssertTrue(byId(app, "today.tile.\(b)").exists, "tile \(b)") }
        XCTAssertTrue(byId(app, "today.first").exists, "先处理 row")
        // The badge is read with its tab (iPhone: "待处理, N") or its sidebar row (iPad).
        let tab = byId(app, "tab.inbox")
        if !isPad || tab.exists {
            XCTAssertTrue(tab.waitForExistence(timeout: 5), "待处理 tab")
            // b20 (A11): the badge counts 待核对 + 冲突 (缺失 are shown on their own), so it is at most the total.
            let b = number(tab) ?? -1
            XCTAssertTrue(b >= 0 && b <= n, "tab badge \(b) ≤ 今天 total \(n)")
        } else {
            let row = byId(app, "section.inbox")
            let badge = byId(app, "sidebar.inbox.badge")
            if row.waitForExistence(timeout: 5), let v = (badge.exists ? number(badge) : nil) ?? number(row) {
                XCTAssertTrue(v <= n, "sidebar badge \(v) ≤ 今天 total \(n) (b20 A11: no 缺失 in the badge)")
            }
        }
        add(screenshot(app, "b15_today_light_\(device)"))

        openInbox(app)
        let inboxTotal = byId(app, "inbox.seg.all")
        XCTAssertTrue(inboxTotal.waitForExistence(timeout: 10), "待处理 全部 N")
        XCTAssertEqual(number(inboxTotal), n, "待处理 total = 今天 total")
        XCTAssertTrue(byId(app, "inbox.seg.conflict").exists, "冲突 segment")
        add(screenshot(app, "b15_inbox_light_\(device)"))

        // 冲突 holds the fixture's contradiction (two 胸水 ADA values at one time) once.
        byId(app, "inbox.seg.conflict").tap()
        XCTAssertTrue(byId(app, "inbox.row.conflict.0").waitForExistence(timeout: 5), "a conflict row")
        add(screenshot(app, "b15_inbox_conflict_light_\(device)"))
    }

    @MainActor
    func testFixCardSaveUndoAndDeepLink() {
        let app = start("inbox")
        openLDHCard(app)
        let field = app.textFields["fix.input"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), "value input")
        XCTAssertTrue(byId(app, "fix.missing.ND").exists && byId(app, "fix.missing.UV").exists, "four missing reasons")
        // b19: the card opens on the original page (highlight when located, else the whole page); the recognized
        // text excerpt with the highlighted line is folded below it.
        let original = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier IN %@", ["fix.original.highlight", "fix.original.page"])).firstMatch
        XCTAssertTrue(original.waitForExistence(timeout: 15), "the original page of the LDH report")
        // b20 (A10): the reasons are not under the pinned button bar. On iPhone the loaded page pushes them below the
        // fold, so scroll the card to them first; hittable there means the bar leaves room for them.
        XCTAssertTrue(scrollUntil(app, byId(app, "fix.missing.ND"), swipes: 4), "未查 can be tapped (not covered by the bottom bar)")
        add(screenshot(app, "b15_card_light_\(device)"))
        field.tap()
        // Return saves (onSubmit = 保存并下一条) — no query for the button while the keyboard is up.
        field.typeText("486\n")

        // 已保存 · 撤销, then the value goes back.
        // 25 s (the UI-test window is 45 s): on the Intel iPhone simulator one snapshot of the button query right after
        // the save took ~16 s, so the 8 s default ran out after a single look (main CI 49761166200, line 122).
        guard let undo = hittable(app, "undo.button", timeout: 25) else { return XCTFail("已保存 · 撤销 bar after the save") }
        add(screenshot(app, "b15_card_saved_light_\(device)"))
        undo.tap()
        // The 胸水 LDH group holds one patient (第 1 / 1 条), so the card closed after the save (nothing left to
        // fix there). 撤销 puts the gap back: DEMO-007 is in the queue again and its card opens empty (CI 49432179694).
        if !byId(app, "fix.patient").waitForExistence(timeout: 3) { reopenLDHCard(app) }
        let back = NSPredicate(format: "label CONTAINS %@", "DEMO-007")
        expectation(for: back, evaluatedWith: byId(app, "fix.patient"))
        waitForExpectations(timeout: 8)
        XCTAssertNotEqual(app.textFields["fix.input"].value as? String, "486", "撤销 empties the gap again")

        // 去患者页: scrolled to 胸水 LDH, banner, 回到队列.
        guard let toPatient = hittable(app, "fix.openPatient") else { return XCTFail("去患者页") }
        toPatient.tap()
        XCTAssertTrue(byId(app, "patient.focus.banner").waitForExistence(timeout: 15), "来自待处理 banner")
        XCTAssertTrue(containing(app, "来自待处理").exists)
        let row = byId(app, "patient.focus.row")
        XCTAssertTrue(row.waitForExistence(timeout: 10), "the variable's row is marked")
        let deadline = Date().addingTimeInterval(6)
        while !row.isHittable && Date() < deadline { Thread.sleep(forTimeInterval: 0.3) }
        XCTAssertTrue(row.isHittable, "scrolled into view")
        add(screenshot(app, "b15_patient_focus_light_\(device)"))
        byId(app, "patient.focus.back").tap()
        XCTAssertTrue(byId(app, "fix.position").waitForExistence(timeout: 10), "回到队列 reopens the card")
    }

    @MainActor
    func testDarkScreens() {
        let app = start("today", scheme: "dark")
        XCTAssertTrue(byId(app, "today.total").waitForExistence(timeout: 20))
        add(screenshot(app, "b15_today_dark_\(device)"))
        openInbox(app)
        XCTAssertTrue(byId(app, "inbox.seg.all").waitForExistence(timeout: 10))
        add(screenshot(app, "b15_inbox_dark_\(device)"))
        openLDHCard(app)
        add(screenshot(app, "b15_card_dark_\(device)"))
        guard let toPatient = hittable(app, "fix.openPatient") else { return XCTFail("去患者页") }
        toPatient.tap()
        XCTAssertTrue(byId(app, "patient.focus.banner").waitForExistence(timeout: 15))
        Thread.sleep(forTimeInterval: 1.5)
        add(screenshot(app, "b15_patient_focus_dark_\(device)"))
    }
}
