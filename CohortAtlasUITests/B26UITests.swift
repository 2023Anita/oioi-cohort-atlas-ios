// b26 UI tests (CI ios-ui gate, iPhone; demo-video only=B26UITests for the screenshots) on the b26 fixture (全部 565 ·
// 待核对 108 · 缺失 441 · 冲突 16, synthetic):
//  • the bottom-overlap scan of B26ScanUITests, asserted (every page ends above the tab bar, portrait / landscape /
//    largest text) and the segment-switch timing (inherited);
//  • 分析 → 全部功能: the last row 设置 is above the tab bar and opens Settings;
//  • the 待处理 reminder: shown at launch while values wait, × closes it and it stays closed this session (tab switches),
//    back from the background it shows once more, a swipe down closes it, after a relaunch it shows again, a tap opens
//    待处理; never on top of 待处理 itself;
//  • 待处理 segments: counts add up, a switch starts the segment at its top, the place in 待核对 is kept after the
//    核对卡 and after a tab switch, and 确认并下一条 walks the segment's own order (全部: 冲突 → 缺失 → 待核对).
// Synthetic data only.

import XCTest

final class B26UITests: B26ScanUITests {
    override var strict: Bool { true }

    @MainActor private func label(_ e: XCUIElement) -> String { e.exists ? e.label : "" }

    /// The last number in a label ("待核对 108" → 108).
    @MainActor private func count(_ e: XCUIElement) -> Int {
        let digits = label(e).split(whereSeparator: { !$0.isNumber }).last.map(String.init) ?? ""
        return Int(digits) ?? -1
    }

    /// "第 3 / 108 条" → (3, 108).
    @MainActor private func position(_ app: XCUIApplication) -> (Int, Int) {
        let nums = label(byId(app, "fix.position")).split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        return nums.count >= 2 ? (nums[0], nums[1]) : (-1, -1)
    }

    @MainActor private func closeCard(_ app: XCUIApplication) {
        let close = byId(app, "fix.close")
        if close.waitForExistence(timeout: 5) { close.tap() }
        XCTAssertTrue(byId(app, "fix.card").gone(within: 10), "card closed")
        Thread.sleep(forTimeInterval: 1)
    }

    /// The first review row fully on screen below the pinned segments (index, element).
    @MainActor private func firstVisibleReviewRow(_ app: XCUIApplication, from: Int = 0, to: Int = 60) -> (Int, XCUIElement)? {
        let segBottom = byId(app, "inbox.seg.all").frame.maxY
        for i in from..<to {
            let r = byId(app, "inbox.row.review.\(i)")
            if r.exists && r.isHittable && r.frame.minY > segBottom + 4 { return (i, r) }
        }
        return nil
    }

    @MainActor private func isSelected(_ app: XCUIApplication, _ seg: String) -> Bool { byId(app, "inbox.seg.\(seg)").isSelected }

    // MARK: 分析 → 设置

    @MainActor
    func testAnalyzeListLastRowIsReachable() throws {
        try XCTSkipIf(isPad, "iPhone layout (tab bar)")
        XCUIDevice.shared.orientation = .portrait
        let app = launchB26(["-CA_SECTION", "cohort"])
        XCTAssertTrue(byId(app, "tab.analyze").waitForExistence(timeout: 90), "tab bar")
        Thread.sleep(forTimeInterval: 2)
        toSidebar(app)
        let list = sidebarList(app, isPad: false)
        for _ in 0..<12 { list.swipeUp(velocity: .fast) }
        Thread.sleep(forTimeInterval: 1.5)
        let settings = byId(app, "sidebar.settings")
        let bar = byId(app, "tabbar")
        XCTAssertTrue(settings.exists && bar.exists, "设置 row and tab bar")
        XCTAssertLessThanOrEqual(settings.frame.maxY, bar.frame.minY + 1, "设置 ends above the tab bar")
        let sharing = byId(app, "section.sharing")
        if sharing.exists { XCTAssertLessThanOrEqual(sharing.frame.maxY, bar.frame.minY + 1, "协作 above the tab bar") }
        add(screenshot(app, "b26_01_analyze_bottom_\(kind)"))
        XCTAssertTrue(settings.isHittable, "设置 hittable")
        settings.tap()
        // The sheet's 完成 button (top of Settings; a row further down may be off screen).
        XCTAssertTrue(byId(app, "settings.done").waitForExistence(timeout: 15), "Settings opened from the last row")
        add(screenshot(app, "b26_02_settings_opened_\(kind)"))
    }

    // MARK: 待处理 reminder

    @MainActor
    func testInboxReminderClosesAndComesBackNextSession() throws {
        try XCTSkipIf(isPad, "iPhone layout (tab bar)")
        XCUIDevice.shared.orientation = .portrait
        // On 待处理 itself: no reminder.
        var app = launchB26(["-CA_NUDGE"])
        XCTAssertTrue(byId(app, "inbox.seg.all").waitForExistence(timeout: 90))
        Thread.sleep(forTimeInterval: 4)
        XCTAssertFalse(byId(app, "inbox.nudge").exists, "no reminder over 待处理")
        app.terminate()

        // Launch on 今天: the reminder, with the number waiting.
        app = launchB26(["-CA_NUDGE", "-CA_SECTION", "today"])
        let nudge = byId(app, "inbox.nudge")
        XCTAssertTrue(nudge.waitForExistence(timeout: 90), "reminder at launch")
        XCTAssertTrue(containing(app, "还有").exists, "says how many wait")
        add(screenshot(app, "b26_10_nudge_launch_\(kind)"))
        // It sits above the tab bar and the page keeps room for it.
        XCTAssertLessThanOrEqual(nudge.frame.maxY, byId(app, "tabbar").frame.minY + 1, "reminder above the tab bar")
        checkBottom(app, page: "today.withNudge")

        // × closes it; it stays closed this session (tab switches).
        byId(app, "inbox.nudge.close").tap()
        XCTAssertTrue(nudge.gone(within: 5), "× closes the reminder")
        byId(app, "tab.patients").tap(); Thread.sleep(forTimeInterval: 1.5)
        byId(app, "tab.today").tap(); Thread.sleep(forTimeInterval: 3)
        XCTAssertFalse(nudge.exists, "closed for this session")
        add(screenshot(app, "b26_11_nudge_closed_\(kind)"))

        // Back from the background: a new session, shown once more; a swipe down closes it.
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 3)
        app.activate()
        XCTAssertTrue(nudge.waitForExistence(timeout: 20), "shown again after coming back from the background")
        add(screenshot(app, "b26_12_nudge_back_from_background_\(kind)"))
        nudge.swipeDown(velocity: .fast)
        XCTAssertTrue(nudge.gone(within: 5), "a swipe down closes it")
        Thread.sleep(forTimeInterval: 3)
        XCTAssertFalse(nudge.exists, "does not come back by itself")

        // Relaunch: shown again; a tap opens 待处理 and the reminder goes.
        app.terminate()
        app = launchB26(["-CA_NUDGE", "-CA_SECTION", "today"])
        let again = byId(app, "inbox.nudge")
        XCTAssertTrue(again.waitForExistence(timeout: 90), "shown again after a relaunch")
        byId(app, "inbox.nudge.open").tap()
        XCTAssertTrue(byId(app, "inbox.seg.all").waitForExistence(timeout: 15), "tap opens 待处理")
        XCTAssertTrue(again.gone(within: 5), "gone once 待处理 is open")
        add(screenshot(app, "b26_13_nudge_tapped_inbox_\(kind)"))
    }

    // MARK: 待处理 segments

    @MainActor
    func testSegmentsKeepPlaceAndOrder() throws {
        try XCTSkipIf(isPad, "iPhone layout (tab bar)")
        XCUIDevice.shared.orientation = .portrait
        let app = launchB26()
        let all = byId(app, "inbox.seg.all")
        XCTAssertTrue(all.waitForExistence(timeout: 90))
        Thread.sleep(forTimeInterval: 2)
        let nAll = count(all), nReview = count(byId(app, "inbox.seg.review")), nMissing = count(byId(app, "inbox.seg.missing")),
            nConflict = count(byId(app, "inbox.seg.conflict"))
        print("B26SEG all=\(nAll) review=\(nReview) missing=\(nMissing) conflict=\(nConflict)")
        XCTAssertEqual(nAll, nReview + nMissing + nConflict, "全部 = 待核对 + 缺失 + 冲突")
        XCTAssertGreaterThanOrEqual(nAll, 560, "565-item fixture")

        // 全部: a review row's card counts in the page's order (冲突 → 缺失 → 待核对).
        let first = byId(app, "inbox.row.review.0")
        XCTAssertTrue(scrollUntil(app, first, swipes: 40), "first review row under 全部")
        first.tap()
        XCTAssertTrue(byId(app, "fix.position").waitForExistence(timeout: 20), "card")
        let p0 = position(app)
        XCTAssertEqual(p0.0, nConflict + nMissing + 1, "全部: 第 \(nConflict + nMissing + 1) 条, got \(p0)")
        XCTAssertEqual(p0.1, nAll, "全部: of \(nAll)")
        closeCard(app)

        // 待核对: starts at its top; scroll down, open a row, close → same place, segment kept.
        byId(app, "inbox.seg.review").tap()
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertTrue(isSelected(app, "review"), "待核对 selected")
        XCTAssertTrue(byId(app, "inbox.row.review.0").waitForExistence(timeout: 5) && byId(app, "inbox.row.review.0").isHittable,
                      "a switch starts at the top")
        let scroll: XCUIElement = mainScroll(app) ?? app
        for _ in 0..<4 { scroll.swipeUp(velocity: .slow) }
        Thread.sleep(forTimeInterval: 1.5)
        guard let hit = firstVisibleReviewRow(app) else { return XCTFail("a review row after scrolling") }
        let (i, row) = hit
        XCTAssertGreaterThan(i, 2, "scrolled down the list")
        add(screenshot(app, "b26_20_review_scrolled_\(kind)"))
        row.tap()
        XCTAssertTrue(byId(app, "fix.position").waitForExistence(timeout: 20), "card")
        let pi = position(app)
        XCTAssertEqual(pi.0, i + 1, "待核对: 第 \(i + 1) 条")
        XCTAssertEqual(pi.1, nReview, "待核对: of \(nReview)")
        // 确认并下一条: the next row of the same list.
        let save = byId(app, "fix.save")
        if save.waitForExistence(timeout: 10) && save.isEnabled {
            save.tap()
            let deadline = Date().addingTimeInterval(10)
            while position(app).0 == pi.0 && Date() < deadline { Thread.sleep(forTimeInterval: 0.4) }
            XCTAssertEqual(position(app).0, pi.0 + 1, "确认并下一条 → 第 \(pi.0 + 1) 条")
        }
        closeCard(app)
        XCTAssertTrue(isSelected(app, "review"), "segment kept after the card")
        let back = byId(app, "inbox.row.review.\(i)")
        XCTAssertTrue(back.exists && back.isHittable, "same place after the card (row \(i))")
        add(screenshot(app, "b26_21_review_after_card_\(kind)"))

        // A tab switch and back: segment and place kept.
        byId(app, "tab.patients").tap(); Thread.sleep(forTimeInterval: 2)
        byId(app, "tab.inbox").tap(); Thread.sleep(forTimeInterval: 2.5)
        XCTAssertTrue(byId(app, "inbox.seg.review").waitForExistence(timeout: 10))
        XCTAssertTrue(isSelected(app, "review"), "segment kept after a tab switch")
        let kept = firstVisibleReviewRow(app)
        XCTAssertNotNil(kept, "review rows after a tab switch")
        if let k = kept?.0 { XCTAssertTrue(abs(k - i) <= 2, "place kept after a tab switch: row \(k), was \(i)") }
        add(screenshot(app, "b26_22_review_after_tab_switch_\(kind)"))

        // 冲突: its own order, 第 1 / N.
        byId(app, "inbox.seg.conflict").tap()
        Thread.sleep(forTimeInterval: 1.5)
        let c0 = byId(app, "inbox.row.conflict.0")
        XCTAssertTrue(c0.waitForExistence(timeout: 10) && c0.isHittable, "conflict rows from the top")
        add(screenshot(app, "b26_23_conflict_\(kind)"))
        c0.tap()
        XCTAssertTrue(byId(app, "fix.position").waitForExistence(timeout: 20))
        let pc = position(app)
        XCTAssertEqual(pc.0, 1); XCTAssertEqual(pc.1, nConflict)
        let next = byId(app, "fix.next")
        if next.exists && next.isEnabled {
            next.tap()
            Thread.sleep(forTimeInterval: 1)
            XCTAssertEqual(position(app).0, 2, "下一条 in 冲突")
        }
        closeCard(app)

        // 缺失: grouped by variable, from the top.
        byId(app, "inbox.seg.missing").tap()
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertTrue(isSelected(app, "missing"))
        add(screenshot(app, "b26_24_missing_\(kind)"))
    }
}

private extension XCUIElement {
    func gone(within timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while exists && Date() < deadline { Thread.sleep(forTimeInterval: 0.2) }
        return !exists
    }
}
