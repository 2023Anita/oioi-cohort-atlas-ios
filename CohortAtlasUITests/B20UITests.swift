// b20 UI tests (iPhone + iPad in CI). A4: a new patient needs 姓名, 住院号 or 身份证号 (an empty form cannot be created —
// such a patient could never be found or filed again); typing a 住院号 lets it through. A1 / A3 / A8 / A10 are checked in
// B19UITests (read-only record page, disabled button that says what to choose, batch without a competing reading) and
// B15UITests (missing reasons not covered by the button bar). Fixture -CA_UITEST_FIXTURE b12 (synthetic).

import XCTest

final class B20UITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor var device: String { UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone" }

    @MainActor
    func testNewPatientNeedsNameOrAdmissionNumber() {
        let app = launch("zh-Hans", locale: "zh_CN", extra: ["-CA_UITEST_FIXTURE", "b12", "-CA_B12_SCREEN", "newpatient"])
        let name = byId(app, "patients.add.name")
        XCTAssertTrue(name.waitForExistence(timeout: 30), "姓名 on the new-patient form")
        let number = app.textFields["patients.add.number"]
        XCTAssertTrue(number.exists, "住院号 on the new-patient form")
        XCTAssertTrue(byId(app, "patients.add.needIdentifier").exists, "asks for one identifier")
        let create = app.buttons["patients.add.create"]
        XCTAssertTrue(create.exists)
        XCTAssertFalse(create.isEnabled, "an empty form cannot be created")
        add(screenshot(app, "b20_new_patient_empty_\(device)"))
        number.tap()
        number.typeText("ZY2026999")
        let deadline = Date().addingTimeInterval(8)
        while !create.isEnabled && Date() < deadline { Thread.sleep(forTimeInterval: 0.3) }
        XCTAssertTrue(create.isEnabled, "a 住院号 is enough")
        XCTAssertFalse(byId(app, "patients.add.needIdentifier").exists, "the hint goes away")
        add(screenshot(app, "b20_new_patient_number_\(device)"))
    }
}
