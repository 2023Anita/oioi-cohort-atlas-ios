// b28 UI test (iPhone; demo-video only=B28UITests for the screenshots, and ci.yml ios-ui): 病历左滑删除 —
// left swipe → 删除 → the confirmation names the 2 confirmed / changed values that go with the record → 删除病历 →
// the row is gone, the undo bar shows, 待核对 drops at once → 撤销 → the record and its counts are back → delete
// again and let the window close → the record and its file are gone, 一键抽取 still counts the other record.
// b28 fixture (-CA_UITEST_FIXTURE b28). Synthetic data only.

import XCTest

final class B28UITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    /// The destructive button of the confirmation dialog (an action sheet on iPhone), not the swipe action behind it.
    @MainActor private func confirmDialogButton(_ app: XCUIApplication, _ label: String) -> XCUIElement? {
        for q in [app.sheets.buttons, app.alerts.buttons] {
            let b = q.matching(NSPredicate(format: "label == %@", label)).firstMatch
            if b.waitForExistence(timeout: 3) && b.isHittable { return b }
        }
        let all = app.buttons.matching(NSPredicate(format: "label == %@", label)).allElementsBoundByIndex.filter { $0.exists && $0.isHittable }
        return all.max { $0.frame.minY < $1.frame.minY }
    }

    @MainActor private func swipeDeleteButton(_ app: XCUIApplication) -> XCUIElement {
        let byIdent = app.buttons["records.swipeDelete"]
        if byIdent.waitForExistence(timeout: 3) { return byIdent }
        return app.buttons.matching(NSPredicate(format: "label == %@", "删除")).firstMatch
    }

    /// The b28.state probe as numbers (records, review, onetap, files).
    @MainActor private func state(_ app: XCUIApplication, _ tag: String) -> [String: Int] {
        let probe = byId(app, "b28.state")
        let label = probe.waitForExistence(timeout: 5) ? probe.label : ""
        print("B28STATE \(tag): " + label)
        var out: [String: Int] = [:]
        for part in label.split(separator: " ") {
            let kv = part.split(separator: "=")
            if kv.count == 2, let n = Int(kv[1]) { out[String(kv[0])] = n }
        }
        return out
    }

    @MainActor private func waitState(_ app: XCUIApplication, _ key: String, _ value: Int, timeout: TimeInterval = 10) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if state(app, "wait \(key)")[key] == value { return true }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return false
    }

    @MainActor private func swipeToDelete(_ app: XCUIApplication, _ row: XCUIElement, shot: String?) {
        XCTAssertTrue(scrollUntil(app, row, swipes: 6), "record row on screen")
        row.swipeLeft()
        let swipe = swipeDeleteButton(app)
        XCTAssertTrue(swipe.waitForExistence(timeout: 5), "swipe action 删除")
        if let shot { add(screenshot(app, shot)) }
        swipe.tap()
    }

    @MainActor
    func testRecordDeleteBySwipe() throws {
        try XCTSkipIf(isPad, "b28: iPhone only (iPad is not part of the gate)")
        let app = launch("zh-Hans", locale: "zh_CN", extra: ["-CA_UITEST_FIXTURE", "b28", "-CA_UNDO_SECONDS", "12"])
        openSection(app, "documents", isPad: isPad)
        let name = "住院病历_1_合成.pdf"
        let row = app.staticTexts[name]
        XCTAssertTrue(row.waitForExistence(timeout: 15), "record listed")
        let start = state(app, "start")
        XCTAssertEqual(start["records"], 3); XCTAssertEqual(start["files"], 3); XCTAssertEqual(start["onetap"], 1)
        let review0 = try XCTUnwrap(start["review"])
        XCTAssertGreaterThan(review0, 0)
        add(screenshot(app, "b28_00_records"))

        // Left swipe → 删除 → the dialog says what goes with it.
        swipeToDelete(app, row, shot: "b28_01_swipe")
        XCTAssertTrue(containing(app, "删除病历“\(name)”").waitForExistence(timeout: 8), "asks first")
        XCTAssertTrue(containing(app, "2 个已确认或已修改的值").exists, "names the confirmed / changed values")
        XCTAssertTrue(containing(app, "来源病历已删除").exists, "says how the audit records it")
        add(screenshot(app, "b28_02_confirm"))
        let yes = confirmDialogButton(app, "删除病历")
        XCTAssertNotNil(yes, "dialog 删除病历")
        yes?.tap()

        // Hidden at once, undo bar, 待核对 already without it.
        XCTAssertTrue(row.waitForNonExistence(timeout: 8), "row gone")
        XCTAssertTrue(byId(app, "undo.bar").waitForExistence(timeout: 5), "undo bar")
        let hidden = state(app, "hidden")
        XCTAssertEqual(hidden["records"], 2)
        XCTAssertLessThan(hidden["review"] ?? review0, review0, "待核对 drops at once")
        XCTAssertEqual(hidden["files"], 3, "nothing removed before the window closes")
        add(screenshot(app, "b28_03_undo_bar"))

        // 撤销 → back as it was.
        let undo = byId(app, "undo.button")
        XCTAssertTrue(undo.waitForExistence(timeout: 3)); undo.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 8), "record back after 撤销")
        XCTAssertTrue(waitState(app, "review", review0), "待核对 back")
        XCTAssertEqual(state(app, "undone")["records"], 3)
        add(screenshot(app, "b28_04_undone"))

        // Delete again and let the window close: record, values and file are gone.
        swipeToDelete(app, row, shot: nil)
        let yes2 = confirmDialogButton(app, "删除病历")
        XCTAssertNotNil(yes2); yes2?.tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 8))
        XCTAssertTrue(byId(app, "undo.bar").waitForNonExistence(timeout: 30), "undo window closed → deleted")
        XCTAssertTrue(waitState(app, "files", 2, timeout: 10), "its file is removed from the device")
        let end = state(app, "end")
        XCTAssertEqual(end["records"], 2)
        XCTAssertEqual(end["onetap"], 1, "一键抽取 still counts the other record not extracted yet")
        XCTAssertLessThan(end["review"] ?? review0, review0)
        XCTAssertFalse(app.staticTexts[name].exists)
        XCTAssertTrue(app.staticTexts["住院病历_2_合成.pdf"].exists && app.staticTexts["住院病历_3_合成.pdf"].exists, "the others stay")
        add(screenshot(app, "b28_05_after_delete"))
    }
}
