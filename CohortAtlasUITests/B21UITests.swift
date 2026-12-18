// b21 UI test (demo-video only=B21UITests; screenshots are evidence; not in the CI ios-ui list): fixture
// -CA_UITEST_FIXTURE b21 with -CA_B17_SIM -CA_B21_SIM — one synthetic record is extracted right after launch and the
// stand-in model answers like MedGemma did in the eval (":7.15" with "ND", a serum ADA for the 胸水 ADA field).
//  • 血白细胞计数: the card shows 7.15 (not 未查), the original with the value framed, and 模型同时标了缺失;
//  • C-反应蛋白定量: ":11.9" → 11.9, framed, no note;
//  • 胸水腺苷脱氨酶: 17.5 with 标本可能不符.
// Synthetic data only.

import XCTest

final class B21UITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor var device: String { UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone" }

    @MainActor private func label(_ e: XCUIElement) -> String { e.exists ? e.label : "" }

    @MainActor private func closeCard(_ app: XCUIApplication) {
        let close = byId(app, "fix.close")
        if close.waitForExistence(timeout: 5) { close.tap() }
        Thread.sleep(forTimeInterval: 1)
    }

    @MainActor private func open(_ app: XCUIApplication, _ text: String) {
        let row = containing(app, text)
        XCTAssertTrue(scrollUntil(app, row), "row \(text)")
        row.tap()
        XCTAssertTrue(byId(app, "fix.card").waitForExistence(timeout: 20), "card \(text)")
    }

    @MainActor
    func testRecoveredValuesAndNotesOnTheCards() {
        let app = launch("zh-Hans", locale: "zh_CN", extra: ["-CA_UITEST_FIXTURE", "b21", "-CA_B17_SIM", "-CA_B21_SIM"])
        // Extraction runs right after launch; the model values arrive in 待处理.
        XCTAssertTrue(containing(app, "血白细胞计数").waitForExistence(timeout: 240), "model values waiting for review")
        Thread.sleep(forTimeInterval: 2)
        add(screenshot(app, "b21_01_inbox_\(device)"))

        open(app, "血白细胞计数")
        XCTAssertTrue(label(byId(app, "fix.value")).contains("7.15"), "value kept, not 未查: \(label(byId(app, "fix.value")))")
        XCTAssertTrue(byId(app, "fix.modelFlag.alsoMissing").waitForExistence(timeout: 10), "模型同时标了缺失")
        XCTAssertTrue(byId(app, "fix.original.highlight").waitForExistence(timeout: 20), "value framed on the original")
        Thread.sleep(forTimeInterval: 1.5)
        add(screenshot(app, "b21_02_card_wbc_also_missing_\(device)"))
        closeCard(app)

        open(app, "C-反应蛋白定量")
        XCTAssertTrue(label(byId(app, "fix.value")).contains("11.9"), label(byId(app, "fix.value")))
        XCTAssertFalse(label(byId(app, "fix.value")).contains(":"), "no leading colon")
        XCTAssertTrue(byId(app, "fix.original.highlight").waitForExistence(timeout: 20), "framed")
        XCTAssertFalse(byId(app, "fix.modelFlag.alsoMissing").exists)
        Thread.sleep(forTimeInterval: 1.5)
        add(screenshot(app, "b21_03_card_crp_clean_\(device)"))
        closeCard(app)

        open(app, "胸水腺苷脱氨酶")
        XCTAssertTrue(label(byId(app, "fix.value")).contains("17.5"), label(byId(app, "fix.value")))
        XCTAssertTrue(byId(app, "fix.modelFlag.specimen").waitForExistence(timeout: 10), "标本可能不符")
        Thread.sleep(forTimeInterval: 1.5)
        add(screenshot(app, "b21_04_card_pf_ada_specimen_\(device)"))
        closeCard(app)
    }
}
