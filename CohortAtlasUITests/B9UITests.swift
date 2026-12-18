// b9 UI test (iPhone + iPad in CI): the selected project is marked in the project list (selected trait, checkmark,
// tint) and project settings open from 概览 → 项目设置 (the long-press menu stays in the app) — date shift locked for the project with data,
// editable for the empty one. Fixture -CA_UITEST_FIXTURE b9 (CohortAtlas/App/UITestFixtures.swift): two
// synthetic perioperative projects. Synthetic data only.

import XCTest

final class B9UITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    @MainActor func projectRow(_ app: XCUIApplication, _ name: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
    }

    /// Project settings through the visible entry on 概览 (overview.projectSettings) for the project whose row is
    /// given: tap the row (selects it), open 概览, tap 项目设置. The long-press menu on the row (项目设置 / 删除项目)
    /// stays in the app, but XCUITest's synthesized long press opened no menu on either CI simulator on b10
    /// (run 49179122406: press landed on the row centre, no menu in the recording), so the test no longer
    /// depends on it.
    @MainActor func openSettings(_ app: XCUIApplication, row: XCUIElement) {
        if !isPad { toSidebar(app) }
        if isPad && !row.waitForExistence(timeout: 5) { revealSidebar(app) }
        XCTAssertTrue(row.waitForExistence(timeout: 10) && row.isHittable, "project row")
        if !row.isSelected { row.tap() }
        XCTAssertTrue(waitSelected(row), "row selected after tap")
        openSection(app, "overview", isPad: isPad)
        let entry = app.buttons["overview.projectSettings"]
        XCTAssertTrue(scrollUntil(app, entry), "项目设置 on 概览")
        entry.tap()
    }

    @MainActor func waitSelected(_ row: XCUIElement) -> Bool {
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline { if row.exists && row.isSelected { return true }; Thread.sleep(forTimeInterval: 0.5) }
        return false
    }

    /// The settings sheet is for the expected project (its editable title holds the project's name).
    @MainActor func settingsName(_ app: XCUIApplication) -> String {
        (app.textFields["projectSettings.name"].value as? String) ?? ""
    }

    @MainActor
    func testSelectedProjectAndSettings() {
        let app = launch("zh-Hans", locale: "zh_CN", extra: ["-CA_UITEST_FIXTURE", "b9"])
        let rowB = projectRow(app, "合成队列 B")
        let rowA = projectRow(app, "合成队列 A")
        if isPad { if !rowB.waitForExistence(timeout: 10) { revealSidebar(app) } } else { toSidebar(app) }
        XCTAssertTrue(rowB.waitForExistence(timeout: 20), "project B listed")
        XCTAssertTrue(rowA.exists, "project A listed")
        XCTAssertTrue(rowB.isSelected, "selected project carries the selected trait")
        XCTAssertFalse(rowA.isSelected, "other project is not marked selected")
        add(screenshot(app, "b9_home_selected"))

        // B holds a synthetic patient: date shift read-only with the explanation.
        openSettings(app, row: rowB)
        // b20 (A24): 中心编码 / 伦理批件号 carry their labels, so 日期平移 starts below the fold of the iPad sheet.
        XCTAssertTrue(byId(app, "projectSettings.name").waitForExistence(timeout: 10))
        XCTAssertTrue(scrollUntil(app, byId(app, "projectSettings.dateShift.locked"), swipes: 4), "date shift locked after import")
        XCTAssertTrue(app.textFields["projectSettings.name"].exists, "title editable")
        XCTAssertTrue(settingsName(app).contains("合成队列 B"), "settings of project B")
        XCTAssertTrue(byId(app, "projectSettings.template.picker").exists, "starting template can be switched")
        add(screenshot(app, "b9_settings_locked"))
        app.buttons["projectSettings.cancel"].tap()

        // A is empty: the date-shift choice is still editable.
        openSettings(app, row: rowA)
        XCTAssertTrue(byId(app, "projectSettings.name").waitForExistence(timeout: 10))
        XCTAssertTrue(settingsName(app).contains("合成队列 A"), "settings of project A")
        XCTAssertTrue(scrollUntil(app, byId(app, "projectSettings.identity"), swipes: 4), "scrolled past 日期平移")
        XCTAssertFalse(byId(app, "projectSettings.dateShift.locked").exists, "no lock without data")
        add(screenshot(app, "b9_settings_unlocked"))
        app.buttons["projectSettings.cancel"].tap()
    }
}
