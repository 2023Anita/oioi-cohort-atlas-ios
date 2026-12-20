// b25 UI test (demo-video only=B25UITests; screenshots are evidence; not in the CI ios-ui list) on the b24 fixture:
//  • 字段卡 (乳酸脱氢酶 210 U/L, a value taken from a lab row) next to the 化验行卡 — both with the input on the card;
//  • 冲突卡 L-0002 胸水乳酸脱氢酶 268 / 612 / 268 U/L: the warning once (not once per result), every result as a row;
//    tap 612 → its original above and an input under it → 268 → 保存修改 → the conflict is gone and the card goes on
//    to the next conflict (胸水总蛋白 45 / 68 g/L) → tap 45 → 保留这个，其余不采用 → no conflict left;
//  • 审计日志: 612 U/L → 268 U/L.
// Runs together with the inherited B24UITests.testEditLabRowFromTheCard (化验行卡直接修改).
// Synthetic data only.

import XCTest

// A subclass of B24UITests, so demo-video only=B25UITests runs the lab-card test (inherited) and this one together.
final class B25UITests: B24UITests {

    @MainActor private func label(_ e: XCUIElement) -> String { e.exists ? e.label : "" }
    @MainActor private func value(_ e: XCUIElement) -> String { e.exists ? (e.value as? String ?? "") : "" }

    @MainActor private func closeCard(_ app: XCUIApplication) {
        let close = byId(app, "fix.close")
        if close.waitForExistence(timeout: 5) { close.tap() }
        Thread.sleep(forTimeInterval: 1.5)
    }

    @MainActor private func hideKeyboard(_ app: XCUIApplication) {
        let hide = byId(app, "fix.hideKeyboard")
        if hide.waitForExistence(timeout: 3) { hide.tap() }
        let end = Date().addingTimeInterval(5)
        while app.keyboards.count > 0 && Date() < end { Thread.sleep(forTimeInterval: 0.3) }
    }

    @MainActor private func replace(_ field: XCUIElement, with text: String) {
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        Thread.sleep(forTimeInterval: 0.5)
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: value(field).count + 2))
        field.typeText(text)
    }

    /// The conflict row whose label holds `text` (rows are fix.dup.row.0…).
    @MainActor private func dupRow(_ app: XCUIApplication, _ text: String) -> XCUIElement? {
        for i in 0..<4 {
            let r = byId(app, "fix.dup.row.\(i)")
            if r.waitForExistence(timeout: i == 0 ? 10 : 1) && label(r).contains(text) { return r }
        }
        return nil
    }

    @MainActor
    func testFieldCardAndConflictCard() {
        let app = launch("zh-Hans", locale: "zh_CN", extra: ["-CA_UITEST_FIXTURE", "b24"])
        XCTAssertTrue(byId(app, "inbox.row.review.0").waitForExistence(timeout: 40), "review rows")
        Thread.sleep(forTimeInterval: 1)

        // ① 字段卡 and 化验行卡 for the side-by-side shot.
        let fieldRow = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'inbox.row.review' AND label CONTAINS '乳酸脱氢酶'")).firstMatch
        XCTAssertTrue(scrollUntil(app, fieldRow), "乳酸脱氢酶 value row")
        fieldRow.tap()
        XCTAssertTrue(byId(app, "fix.input").waitForExistence(timeout: 20), "value card input")
        XCTAssertTrue(byId(app, "fix.fromFact").exists, "来自化验项")
        Thread.sleep(forTimeInterval: 2)
        add(screenshot(app, "b25_10_field_card_\(device)"))
        closeCard(app)
        for _ in 0..<4 { app.swipeDown(velocity: .fast) }
        let labRow = containing(app, "单核细胞")
        XCTAssertTrue(scrollUntil(app, labRow), "lab row")
        labRow.tap()
        XCTAssertTrue(byId(app, "fix.lab.input").waitForExistence(timeout: 20), "lab card input")
        XCTAssertTrue(byId(app, "fix.original.highlight").waitForExistence(timeout: 20))
        Thread.sleep(forTimeInterval: 1.5)
        add(screenshot(app, "b25_11_lab_card_\(device)"))
        closeCard(app)
        for _ in 0..<4 { app.swipeDown(velocity: .fast) }

        // ② 冲突卡.
        let conflict = byId(app, "inbox.row.conflict.0")
        XCTAssertTrue(scrollUntil(app, conflict), "conflict row")
        conflict.tap()
        let card = byId(app, "fix.card")
        XCTAssertTrue(card.waitForExistence(timeout: 20), "card")
        XCTAssertTrue(byId(app, "fix.dup").waitForExistence(timeout: 10), "conflict rows on the card")
        let warnings = card.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS '同一时间有不同结果'"))
        XCTAssertEqual(warnings.count, 1, "the warning once")
        let isLDH = dupRow(app, "612") != nil
        Thread.sleep(forTimeInterval: 1)
        add(screenshot(app, "b25_05_conflict_card_\(device)"))

        func editLDH() {
            guard let row = dupRow(app, "612") else { return XCTFail("612 row") }
            row.tap()
            let input = byId(app, "fix.lab.input")
            XCTAssertTrue(input.waitForExistence(timeout: 10), "input under the row")
            XCTAssertEqual(value(input), "612")
            XCTAssertTrue(byId(app, "fix.original.highlight").waitForExistence(timeout: 15), "its original above")
            Thread.sleep(forTimeInterval: 1)
            add(screenshot(app, "b25_06_conflict_row_open_\(device)"))
            replace(input, with: "268")
            XCTAssertTrue(byId(app, "fix.dup.save").isEnabled, "保存修改")
            hideKeyboard(app)
            byId(app, "fix.dup.save").tap()
            add(screenshot(app, "b25_07_conflict_saved_\(device)"))
        }
        func keepTP() {
            guard let row = dupRow(app, "45") else { return XCTFail("45 row") }
            row.tap()
            XCTAssertTrue(byId(app, "fix.dup.keepOnly").waitForExistence(timeout: 10), "保留这个，其余不采用")
            byId(app, "fix.dup.keepOnly").tap()
            add(screenshot(app, "b25_09_conflict_keep_one_\(device)"))
        }
        if isLDH { editLDH() } else { keepTP() }
        // The card goes on to the other conflict (改完回到冲突队列).
        let deadline = Date().addingTimeInterval(15)
        while (isLDH ? dupRow(app, "45") == nil : dupRow(app, "612") == nil) && Date() < deadline { Thread.sleep(forTimeInterval: 0.5) }
        XCTAssertTrue(byId(app, "fix.dup").exists, "next conflict on the card")
        if isLDH { keepTP() } else { editLDH() }
        XCTAssertTrue(card.gone(within: 20), "no conflict left → card closed")
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertFalse(byId(app, "inbox.row.conflict.0").exists, "冲突 empty")
        add(screenshot(app, "b25_12_conflicts_resolved_\(device)"))

        // ③ 审计日志: 612 U/L → 268 U/L.
        openSection(app, "versions", isPad: isPad)
        let tab = element(app, "审计日志")
        XCTAssertTrue(tab.waitForExistence(timeout: 10), "审计日志 tab")
        tab.tap()
        XCTAssertTrue(containing(app, "612 U/L → 268 U/L").waitForExistence(timeout: 10), "audit 612 → 268")
        Thread.sleep(forTimeInterval: 1)
        add(screenshot(app, "b25_13_audit_conflict_\(device)"))
    }
}

private extension XCUIElement {
    func gone(within timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while exists && Date() < deadline { Thread.sleep(forTimeInterval: 0.2) }
        return !exists
    }
}
