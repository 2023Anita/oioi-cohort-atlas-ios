// b24 → b25 UI test (demo-video only=B24UITests; screenshots are evidence; not in the CI ios-ui list) on the b24 fixture
// (-CA_UITEST_FIXTURE b24: one synthetic blood report whose lab rows wait in 待处理 as 化验行 cards). b25: the lab card
// has no 修改 button any more — the result is an input on the card, as on a 字段卡:
//  • 单核细胞百分比 78 %: the input already holds 78 and the unit %; 不采用 · 确认并下一条 only; letters are refused;
//    80 → the button reads 保存并下一条 and the old reading shows; the keyboard can be closed; saved → 已修改 · 撤销, next card;
//  • 葡萄糖 with a second reading on its page (5.6 / 7.8): tap 7.8 in the candidate list → the input, change to 7.9, save;
//  • C反应蛋白 8.2 → the censored <0.5;
//  • 审计日志 lists each edit as old → new.
// Synthetic data only.

import XCTest

class B24UITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor var device: String { UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone" }
    @MainActor var isPad: Bool { device == "ipad" }

    @MainActor private func label(_ e: XCUIElement) -> String { e.exists ? e.label : "" }
    @MainActor private func value(_ e: XCUIElement) -> String { e.exists ? (e.value as? String ?? "") : "" }

    @MainActor private func closeCard(_ app: XCUIApplication) {
        let close = byId(app, "fix.close")
        if close.waitForExistence(timeout: 5) { close.tap() }
        Thread.sleep(forTimeInterval: 1.5)
    }

    @MainActor private func open(_ app: XCUIApplication, _ text: String) {
        let row = containing(app, text)
        XCTAssertTrue(scrollUntil(app, row), "row \(text)")
        row.tap()
        XCTAssertTrue(byId(app, "fix.card").waitForExistence(timeout: 20), "card \(text)")
    }

    /// Replace what the input holds (cursor put at the end first).
    @MainActor private func replace(_ app: XCUIApplication, _ field: XCUIElement, with text: String) {
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        Thread.sleep(forTimeInterval: 0.5)
        let n = value(field).count + 2
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: n))
        if !text.isEmpty { field.typeText(text) }
    }

    /// The lab card: the input is there and prefilled, no 修改 button.
    @MainActor private func labInput(_ app: XCUIApplication) -> XCUIElement {
        let input = byId(app, "fix.lab.input")
        XCTAssertTrue(input.waitForExistence(timeout: 10), "input on the lab card without pressing anything")
        XCTAssertFalse(byId(app, "fix.lab.edit").exists, "no 修改 button")
        XCTAssertTrue(byId(app, "fix.reject").exists && byId(app, "fix.accept").exists, "不采用 / 确认并下一条")
        return input
    }

    @MainActor private func hideKeyboard(_ app: XCUIApplication) {
        let hide = byId(app, "fix.hideKeyboard")
        if hide.waitForExistence(timeout: 3) { hide.tap() }
        let end = Date().addingTimeInterval(5)
        while app.keyboards.count > 0 && Date() < end { Thread.sleep(forTimeInterval: 0.3) }
    }

    @MainActor
    func testEditLabRowFromTheCard() {
        let app = launch("zh-Hans", locale: "zh_CN", extra: ["-CA_UITEST_FIXTURE", "b24"])
        XCTAssertTrue(byId(app, "inbox.row.review.0").waitForExistence(timeout: 40), "review rows")
        Thread.sleep(forTimeInterval: 1)

        // ① 单核细胞百分比 78 %: the input with 78 and %, as on a value card.
        open(app, "单核细胞")
        let input = labInput(app)
        XCTAssertEqual(value(input), "78", "prefilled")
        XCTAssertEqual(value(byId(app, "fix.lab.unit")), "%", "unit")
        XCTAssertTrue(label(byId(app, "fix.accept")).contains("确认"), label(byId(app, "fix.accept")))
        XCTAssertTrue(byId(app, "fix.original.highlight").waitForExistence(timeout: 20), "value framed on the original")
        Thread.sleep(forTimeInterval: 1.5)
        add(screenshot(app, "b25_01_lab_card_inline_\(device)"))

        // Letters for a number row are refused.
        replace(app, input, with: "abc")
        hideKeyboard(app)
        byId(app, "fix.accept").tap()
        XCTAssertTrue(byId(app, "fix.lab.invalid").waitForExistence(timeout: 5), "value refused")
        XCTAssertTrue(byId(app, "fix.card").exists, "still on the card")
        // 80: the button now saves, the old reading shows.
        replace(app, input, with: "80")
        XCTAssertEqual(value(input), "80")
        XCTAssertTrue(label(byId(app, "fix.accept")).contains("保存"), label(byId(app, "fix.accept")))
        XCTAssertTrue(label(byId(app, "fix.lab.was")).contains("78 %"), label(byId(app, "fix.lab.was")))
        XCTAssertTrue(byId(app, "fix.accept").isHittable, "button above the keyboard")
        Thread.sleep(forTimeInterval: 1)
        add(screenshot(app, "b25_02_lab_changed_keyboard_\(device)"))
        hideKeyboard(app)
        XCTAssertEqual(app.keyboards.count, 0, "keyboard closed")
        let before = label(byId(app, "fix.position"))
        byId(app, "fix.accept").tap()
        // Saved as 已修改 (the undo bar runs 5 s — the screenshot first), then the next card.
        add(screenshot(app, "b25_03_lab_saved_edited_\(device)"))
        let deadline = Date().addingTimeInterval(10)
        while label(byId(app, "fix.position")) == before && Date() < deadline { Thread.sleep(forTimeInterval: 0.4) }
        XCTAssertTrue(byId(app, "fix.card").exists, "card stays for the next row")
        XCTAssertNotEqual(label(byId(app, "fix.position")), before, "moved on from \(before)")
        closeCard(app)

        // ② 葡萄糖: two readings on the page — tap 7.8 in the list, then change it to 7.9.
        open(app, "葡萄糖")
        XCTAssertTrue(byId(app, "fix.candidates").waitForExistence(timeout: 10), "candidates listed")
        let gInput = labInput(app)
        var picked = false
        for i in 0..<3 {
            let c = byId(app, "fix.lab.candidate.\(i)")
            if c.exists && label(c).contains("7.8") { c.tap(); picked = true; break }
        }
        XCTAssertTrue(picked, "candidate 7.8")
        XCTAssertEqual(value(gInput), "7.8", "candidate filled in")
        Thread.sleep(forTimeInterval: 1)
        add(screenshot(app, "b25_04_lab_candidate_picked_\(device)"))
        gInput.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        Thread.sleep(forTimeInterval: 0.5)
        gInput.typeText(XCUIKeyboardKey.delete.rawValue + "9")
        XCTAssertEqual(value(gInput), "7.9")
        hideKeyboard(app)
        byId(app, "fix.accept").tap()
        Thread.sleep(forTimeInterval: 1.5)
        closeCard(app)

        // ③ C反应蛋白 8.2 → <0.5 (censored values can be typed).
        open(app, "C反应蛋白")
        let cInput = labInput(app)
        XCTAssertEqual(value(cInput), "8.2")
        replace(app, cInput, with: "<0.5")
        hideKeyboard(app)
        byId(app, "fix.accept").tap()
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertFalse(byId(app, "fix.lab.invalid").exists, "censored value accepted")
        closeCard(app)

        // ④ 审计日志: old → new for each edit.
        openSection(app, "versions", isPad: isPad)
        let tab = element(app, "审计日志")
        XCTAssertTrue(tab.waitForExistence(timeout: 10), "审计日志 tab")
        tab.tap()
        XCTAssertTrue(containing(app, "78 % → 80 %").waitForExistence(timeout: 10), "audit 78 % → 80 %")
        XCTAssertTrue(containing(app, "→ 7.9 mmol/L").exists, "audit → 7.9")
        XCTAssertTrue(containing(app, "8.2 mg/L → <0.5 mg/L").exists, "audit 8.2 → <0.5")
        Thread.sleep(forTimeInterval: 1)
        add(screenshot(app, "b25_08_audit_log_\(device)"))
    }
}
