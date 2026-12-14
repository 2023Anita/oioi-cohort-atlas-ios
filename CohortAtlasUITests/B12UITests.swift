// b12 UI tests (iPhone + iPad in CI): the 身份对照表 screens with the synthetic fixture -CA_UITEST_FIXTURE b12, each
// opened directly with -CA_B12_SCREEN so the screenshots do not depend on navigation: 添加病历 result with an
// automatic link and a suggestion, 待归档 with 可能是 CS-xxxx + 确认 / 换人 / 新建患者, the patient page (身份对照 已登记,
// 待确认的住院), project settings entry, the table screen, 身份管理员 and 恢复码. Synthetic data only; screenshots are
// evidence only.

import XCTest

final class B12UITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor var device: String { UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone" }

    @MainActor private func open(_ screen: String) -> XCUIApplication {
        launch("zh-Hans", locale: "zh_CN", extra: ["-CA_UITEST_FIXTURE", "b12", "-CA_B12_SCREEN", screen])
    }

    @MainActor
    func testImportResultAndInbox() {
        var app = open("addrecords")
        XCTAssertTrue(containing(app, "已通过身份指纹自动归档到").waitForExistence(timeout: 30), "automatic link by ID fingerprint")
        XCTAssertTrue(containing(app, "可能是").exists, "suggestion that needs a person")
        add(screenshot(app, "b12_import_result_\(device)"))
        app.terminate()

        app = open("inbox")
        XCTAssertTrue(containing(app, "可能是").waitForExistence(timeout: 30), "待归档 row with 可能是 CS-xxxx")
        XCTAssertTrue(containing(app, "姓名+性别+出生日期一致").exists, "basis of the suggestion")
        XCTAssertTrue(containing(app, "换人").exists, "换人")
        XCTAssertTrue(containing(app, "新建患者").exists, "新建患者")
        add(screenshot(app, "b12_inbox_suggestion_\(device)"))
    }

    @MainActor
    func testPatientPageShowsRegistrationAndAdmissionToConfirm() {
        let app = open("patient")
        XCTAssertTrue(containing(app, "已登记 ✓").waitForExistence(timeout: 30), "身份对照 已登记 on the patient page (no value)")
        add(screenshot(app, "b12_patient_identity_\(device)"))
        let admission = containing(app, "新建第 2 次住院")
        XCTAssertTrue(scrollUntil(app, admission), "new admission waiting for confirmation")
        add(screenshot(app, "b12_patient_admission_\(device)"))
    }

    @MainActor
    func testSettingsTableAdminsAndRecoveryCode() {
        var app = open("settings")
        let entry = containing(app, "身份对照表")
        XCTAssertTrue(scrollUntil(app, entry, swipes: 10), "身份对照表 in project settings")
        add(screenshot(app, "b12_project_settings_\(device)"))
        app.terminate()

        app = open("linkage")
        XCTAssertTrue(containing(app, "启用身份对照表").waitForExistence(timeout: 30), "table switch")
        XCTAssertTrue(containing(app, "医院终身病案号").exists, "medical record number switch")
        add(screenshot(app, "b12_identity_table_\(device)"))
        let destroy = containing(app, "销毁对照表")
        XCTAssertTrue(scrollUntil(app, destroy, swipes: 10), "destroy")
        add(screenshot(app, "b12_identity_table_more_\(device)"))
        app.terminate()

        app = open("admins")
        XCTAssertTrue(containing(app, "住院医").waitForExistence(timeout: 30), "second identity admin")
        XCTAssertTrue(containing(app, "最多 3").exists, "owner + at most two")
        add(screenshot(app, "b12_identity_admins_\(device)"))
        app.terminate()

        app = open("recovery")
        XCTAssertTrue(containing(app, "恢复码（只显示一次）").waitForExistence(timeout: 30), "recovery code shown once")
        add(screenshot(app, "b12_recovery_code_\(device)"))
    }
}
