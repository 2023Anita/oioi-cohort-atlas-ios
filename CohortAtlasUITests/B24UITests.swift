// b24 UI test (demo-video only=B24UITests; screenshots are evidence; not in the CI ios-ui list) on the b24 fixture
// (-CA_UITEST_FIXTURE b24: one synthetic blood report whose lab rows wait in 待处理 as 化验行 cards):
//  • 单核细胞百分比 78 %: the card shows 修改 next to 不采用 / 确认并下一条; 修改 opens the input prefilled with 78 and
//    the unit %; letters are refused; 80 → 保存并下一条 → 已修改 · 撤销 and the next card;
//  • 葡萄糖 with a second reading on its page (5.6 / 7.8): pick 7.8, change it to 7.9, save;
//  • C反应蛋白 8.2 → the censored <0.5;
//  • 审计日志 lists each edit as old → new.
// Synthetic data only.

import XCTest

final class B24UITests: XCTestCase {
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

    @MainActor private func waitGone(_ e: XCUIElement, timeout: TimeInterval = 8) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while e.exists && Date() < end { Thread.sleep(forTimeInterval: 0.3) }
        return !e.exists
    }

    @MainActor private func startEdit(_ app: XCUIApplication) -> XCUIElement {
        let edit = byId(app, "fix.lab.edit")
        XCTAssertTrue(edit.waitForExistence(timeout: 10), "修改 on the lab card")
        XCTAssertTrue(edit.isHittable, "修改 on the first screen")
        edit.tap()
        let input = byId(app, "fix.lab.input")
        XCTAssertTrue(input.waitForExistence(timeout: 10), "input")
        XCTAssertTrue(byId(app, "fix.lab.save").exists, "保存并下一条")
        XCTAssertFalse(byId(app, "fix.accept").exists, "确认 replaced while editing")
        return input
    }

    @MainActor
    func testEditLabRowFromTheCard() {
        let app = launch("zh-Hans", locale: "zh_CN", extra: ["-CA_UITEST_FIXTURE", "b24"])
        XCTAssertTrue(byId(app, "inbox.row.review.0").waitForExistence(timeout: 40), "review rows")
        Thread.sleep(forTimeInterval: 1)

        // ① 单核细胞百分比 78 %: 修改 beside 不采用 / 确认并下一条.
        open(app, "单核细胞")
        XCTAssertTrue(label(byId(app, "fix.value")).contains("78"), label(byId(app, "fix.value")))
        XCTAssertTrue(byId(app, "fix.reject").exists && byId(app, "fix.accept").exists, "不采用 / 确认")
        XCTAssertTrue(byId(app, "fix.original.highlight").waitForExistence(timeout: 20), "value framed on the original")
        Thread.sleep(forTimeInterval: 1.5)
        add(screenshot(app, "b24_01_lab_card_edit_button_\(device)"))

        // ② the input prefilled with the reading, the unit beside it.
        let input = startEdit(app)
        XCTAssertEqual(value(input), "78", "prefilled")
        XCTAssertEqual(value(byId(app, "fix.lab.unit")), "%", "unit")
        XCTAssertTrue(label(byId(app, "fix.lab.was")).contains("78 %"), label(byId(app, "fix.lab.was")))
        Thread.sleep(forTimeInterval: 1.5)
        add(screenshot(app, "b24_02_lab_edit_prefilled_\(device)"))
        // Letters for a number row are refused.
        replace(app, input, with: "abc")
        byId(app, "fix.lab.save").tap()
        XCTAssertTrue(byId(app, "fix.lab.invalid").waitForExistence(timeout: 5), "value refused")
        XCTAssertTrue(byId(app, "fix.lab.editor").exists, "still editing")
        replace(app, input, with: "80")
        XCTAssertEqual(value(input), "80")
        byId(app, "fix.lab.save").tap()
        // Saved as 已修改 (undo bar) and on to the next card.
        XCTAssertTrue(waitGone(byId(app, "fix.lab.editor")), "editor closed")
        XCTAssertTrue(byId(app, "undo.bar").waitForExistence(timeout: 8), "已修改 · 撤销")
        XCTAssertTrue(label(byId(app, "undo.bar")).contains("已修改") || containing(app, "已修改").exists, "undo bar says 已修改")
        XCTAssertTrue(byId(app, "fix.card").exists, "card stays for the next row")
        let next = label(byId(app, "fix.value"))
        XCTAssertFalse(next.hasPrefix("78") || next.hasPrefix("80"), "next card: \(next)")
        add(screenshot(app, "b24_03_saved_next_card_\(device)"))
        closeCard(app)

        // ③ 葡萄糖: two readings on the page — pick 7.8, then change it to 7.9.
        open(app, "葡萄糖")
        XCTAssertTrue(byId(app, "fix.candidates").waitForExistence(timeout: 10), "candidates listed")
        let gInput = startEdit(app)
        var picked = false
        for i in 0..<3 {
            let c = byId(app, "fix.lab.candidate.\(i)")
            if c.exists && label(c).contains("7.8") { c.tap(); picked = true; break }
        }
        XCTAssertTrue(picked, "candidate 7.8")
        XCTAssertEqual(value(gInput), "7.8", "candidate filled in")
        Thread.sleep(forTimeInterval: 1)
        add(screenshot(app, "b24_04_candidate_picked_\(device)"))
        gInput.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        Thread.sleep(forTimeInterval: 0.5)
        gInput.typeText(XCUIKeyboardKey.delete.rawValue + "9")
        XCTAssertEqual(value(gInput), "7.9")
        byId(app, "fix.lab.save").tap()
        XCTAssertTrue(waitGone(byId(app, "fix.lab.editor")), "editor closed")
        XCTAssertTrue(byId(app, "undo.bar").waitForExistence(timeout: 8), "已修改 · 撤销")
        closeCard(app)

        // ④ C反应蛋白 8.2 → <0.5 (censored values can be typed).
        open(app, "C反应蛋白")
        let cInput = startEdit(app)
        XCTAssertEqual(value(cInput), "8.2")
        replace(app, cInput, with: "<0.5")
        byId(app, "fix.lab.save").tap()
        XCTAssertTrue(waitGone(byId(app, "fix.lab.editor")), "editor closed")
        XCTAssertTrue(byId(app, "undo.bar").waitForExistence(timeout: 8), "已修改 · 撤销")
        XCTAssertFalse(byId(app, "fix.lab.invalid").exists, "censored value accepted")
        closeCard(app)

        // ⑤ 审计日志: old → new for each edit.
        openSection(app, "versions", isPad: isPad)
        let tab = element(app, "审计日志")
        XCTAssertTrue(tab.waitForExistence(timeout: 10), "审计日志 tab")
        tab.tap()
        XCTAssertTrue(containing(app, "78 % → 80 %").waitForExistence(timeout: 10), "audit 78 % → 80 %")
        XCTAssertTrue(containing(app, "→ 7.9 mmol/L").exists, "audit → 7.9")
        XCTAssertTrue(containing(app, "8.2 mg/L → <0.5 mg/L").exists, "audit 8.2 → <0.5")
        Thread.sleep(forTimeInterval: 1)
        add(screenshot(app, "b24_05_audit_log_\(device)"))
    }
}
