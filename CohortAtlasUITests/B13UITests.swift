// b13 UI tests (iPhone + iPad in CI): the P0 screens before real patient data, with the synthetic fixture
// -CA_UITEST_FIXTURE b13, each opened directly with -CA_B13_SCREEN so the screenshots do not depend on navigation:
// 整库备份 (recovery code shown once → 备份已生成), 从备份恢复, the startup failure screen, no device passcode (添加病历
// blocked, warning on the overview, 安全 settings), the lock screen, 导出 with 核对状态, 冻结前检查 + the second
// confirmation, 删除记录与销毁证明, the redacted-PDF preview and a document stored as 文档类型_日期_序号.
// Synthetic data only; screenshots are evidence only.

import XCTest

final class B13UITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor var device: String { UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone" }

    @MainActor private func open(_ screen: String, extra: [String] = []) -> XCUIApplication {
        launch("zh-Hans", locale: "zh_CN", extra: ["-CA_UITEST_FIXTURE", "b13", "-CA_B13_SCREEN", screen] + extra)
    }

    @MainActor
    func testBackupShowsCodeOnceThenMakesBackup() {
        let app = open("backup")
        XCTAssertTrue(containing(app, "整库备份").waitForExistence(timeout: 30), "backup sheet")
        XCTAssertTrue(containing(app, "备份恢复码（只显示这一次）").waitForExistence(timeout: 10), "new recovery code before the first backup")
        XCTAssertTrue(byId(app, "backup.code").exists, "the code itself")
        add(screenshot(app, "b13_backup_code_\(device)"))
        let make = app.buttons["backup.make"]
        XCTAssertTrue(scrollUntil(app, make), "备份整库")
        XCTAssertFalse(make.isEnabled, "disabled until the code is written down")
        let ack = app.switches["backup.code.ack"]
        XCTAssertTrue(scrollUntil(app, ack), "我已抄下恢复码")
        // A SwiftUI Toggle in a Form: tap the switch itself (right edge), not the label.
        ack.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertTrue(scrollUntil(app, make), "备份整库 after the switch")
        XCTAssertTrue(make.isEnabled, "enabled once the code is written down")
        make.tap()
        XCTAssertTrue(containing(app, "备份已生成").waitForExistence(timeout: 60), "backup made")
        add(screenshot(app, "b13_backup_done_\(device)"))
    }

    @MainActor
    func testRestoreAndStartupFailure() {
        var app = open("restore")
        XCTAssertTrue(containing(app, "从备份恢复").waitForExistence(timeout: 30), "restore sheet")
        XCTAssertTrue(byId(app, "restore.chooseFile").exists, "choose the backup file")
        XCTAssertTrue(byId(app, "restore.code").exists, "recovery code field")
        XCTAssertFalse(app.buttons["restore.start"].isEnabled, "no file, no code → cannot start")
        add(screenshot(app, "b13_restore_\(device)"))
        app.terminate()

        app = open("startup")
        XCTAssertTrue(byId(app, "startup.title").waitForExistence(timeout: 30), "startup failure screen, never an empty app")
        XCTAssertTrue(containing(app, "数据库暂时无法打开").exists, "title")
        XCTAssertTrue(containing(app, "删除").exists, "请勿删除 App")
        XCTAssertTrue(app.buttons["startup.retry"].exists, "重试")
        XCTAssertTrue(app.buttons["startup.diagnostics"].exists, "导出诊断信息")
        XCTAssertTrue(app.buttons["startup.restore"].exists, "从备份恢复")
        XCTAssertFalse(app.buttons["projects.new"].exists, "no empty library behind it")
        add(screenshot(app, "b13_startup_failure_\(device)"))
    }

    @MainActor
    func testNoPasscodeBlocksRealRecordsAndSecuritySettings() {
        var app = open("passcode", extra: ["-CA_NO_PASSCODE"])
        XCTAssertTrue(byId(app, "passcode.required").waitForExistence(timeout: 30), "添加病历 blocked without a device passcode")
        XCTAssertFalse(byId(app, "addRecords.autoExtract").exists, "no import choices")
        add(screenshot(app, "b13_passcode_required_\(device)"))
        app.terminate()

        app = open("overview", extra: ["-CA_NO_PASSCODE"])
        XCTAssertTrue(byId(app, "passcode.warning").waitForExistence(timeout: 30), "warning on the project overview")
        add(screenshot(app, "b13_passcode_warning_\(device)"))
        let backupRow = byId(app, "next.backup.row")
        XCTAssertTrue(scrollUntil(app, backupRow), "距上次备份 on the 下一步 board")
        XCTAssertTrue(containing(app, "9 天").exists, "days since the last backup (fixture: 9)")
        add(screenshot(app, "b13_next_backup_\(device)"))
        app.terminate()

        app = open("security", extra: ["-CA_NO_PASSCODE"])
        XCTAssertTrue(byId(app, "security.passcode").waitForExistence(timeout: 30), "安全 section")
        XCTAssertTrue(containing(app, "未设置").exists, "passcode 未设置")
        XCTAssertFalse(app.switches["lock.toggle"].isEnabled, "app lock needs a device passcode")
        XCTAssertTrue(scrollUntil(app, byId(app, "backup.open")), "备份与恢复 section")
        add(screenshot(app, "b13_security_\(device)"))
        app.terminate()

        app = open("lock")
        XCTAssertTrue(containing(app, "队列图谱已锁定").waitForExistence(timeout: 30), "lock screen")
        XCTAssertTrue(app.buttons["lock.unlock"].exists || app.buttons["解锁"].exists, "解锁")
        add(screenshot(app, "b13_lock_\(device)"))
    }

    @MainActor
    func testExportReviewStateAndFreezeConfirmation() {
        var app = open("export")
        let counts = byId(app, "export.review.counts")
        XCTAssertTrue(counts.waitForExistence(timeout: 30), "核对状态 on the export page")
        XCTAssertTrue(counts.label.contains("待核对"), "pending count: \(counts.label)")
        XCTAssertTrue(app.switches["export.reviewedOnly"].waitForExistence(timeout: 5) || scrollUntil(app, app.switches["export.reviewedOnly"]),
                      "只导出已核对 switch")
        XCTAssertEqual(app.switches["export.reviewedOnly"].value as? String, "1", "reviewed values only by default")
        app.swipeDown(velocity: .fast)
        add(screenshot(app, "b13_export_review_\(device)"))
        app.terminate()

        app = open("freeze")
        XCTAssertTrue(containing(app, "冻结前检查").waitForExistence(timeout: 30), "check before freezing")
        XCTAssertTrue(containing(app, "待核对的值").exists, "pending review row")
        add(screenshot(app, "b13_freeze_check_\(device)"))
        let confirm = app.buttons["versions.freezeConfirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "冻结")
        confirm.tap()
        XCTAssertTrue(containing(app, "确认冻结这个版本").waitForExistence(timeout: 10), "second confirmation")
        add(screenshot(app, "b13_freeze_confirm_\(device)"))
        // iPad: the alert's button shows up twice in the hierarchy; take the alert's own first match.
        let again = app.alerts.buttons["仍要冻结"].exists ? app.alerts.buttons["仍要冻结"].firstMatch : app.buttons["仍要冻结"].firstMatch
        XCTAssertTrue(again.exists, "仍要冻结")
        again.tap()
        XCTAssertTrue(containing(app, "冻结时：待核对").waitForExistence(timeout: 15), "frozen version shows the counts at freeze")
        add(screenshot(app, "b13_frozen_counts_\(device)"))
    }

    @MainActor
    func testTombstonesRedactedPreviewAndStoredName() {
        var app = open("tombstones")
        XCTAssertTrue(containing(app, "合成旧项目（已删除）").waitForExistence(timeout: 30), "tombstone of the deleted project")
        XCTAssertTrue(containing(app, "原件已删").exists, "file counts")
        XCTAssertTrue(app.buttons["tombstones.certificate"].exists, "导出销毁证明")
        add(screenshot(app, "b13_tombstones_\(device)"))
        app.buttons["tombstones.certificate"].tap()
        XCTAssertTrue(containing(app, "destruction-certificate").waitForExistence(timeout: 15), "certificate zip ready to share")
        add(screenshot(app, "b13_tombstone_certificate_\(device)"))
        app.terminate()

        app = open("redacted")
        XCTAssertTrue(containing(app, "涂黑").waitForExistence(timeout: 30), "what a package carries")
        Thread.sleep(forTimeInterval: 6)
        XCTAssertFalse(containing(app, "无法生成遮盖版").exists, "the redacted copy can be made")
        add(screenshot(app, "b13_redacted_preview_\(device)"))
        app.terminate()

        app = open("document")
        XCTAssertTrue(containing(app, "化验单_").waitForExistence(timeout: 30), "stored as 文档类型_日期_序号")
        add(screenshot(app, "b13_document_\(device)"))
    }
}
