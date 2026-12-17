// b18 UI tests (demo-video.yml only=B18UITests; screenshots are evidence): the model watchdog on the b17 fixture
// (-CA_UITEST_FIXTURE b17, one synthetic patient with 5 admission segments) with the stand-in model (-CA_B17_SIM).
//  • -CA_B18_HANG 1: the first model call never answers. The record shows its part live (phase · 已等 n 秒); the
//    diagnostics show the running part with its time limit; after the limit (-ca.model.timeoutCeiling 12) the part
//    is skipped, the other records finish, and the diagnostics list 超时，已跳过;
//  • -CA_B18_HANG_ALL: every call hangs; 全部跳过大模型 ends the model step at once and keeps the quick results.
// Synthetic data only.

import XCTest

final class B18UITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor var device: String { UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone" }

    @MainActor private func label(_ e: XCUIElement) -> String { e.exists ? e.label : "" }

    @MainActor private func waitLabel(_ e: XCUIElement, contains text: String, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !label(e).contains(text) && Date() < deadline { Thread.sleep(forTimeInterval: 0.5) }
        return label(e).contains(text)
    }

    @MainActor private func hittableButton(_ app: XCUIApplication, _ id: String, swipes: Int) -> XCUIElement? {
        for n in 0...swipes {
            for e in app.buttons.matching(identifier: id).allElementsBoundByIndex where e.exists && e.isHittable { return e }
            if n < swipes { app.swipeUp(velocity: .slow); Thread.sleep(forTimeInterval: 0.5) }
        }
        return nil
    }

    @MainActor private func launchB18(_ extra: [String]) -> XCUIApplication {
        // Value pairs first (UserDefaults argument domain), flags last.
        launch("zh-Hans", locale: "zh_CN", extra: extra + ["-CA_UITEST_FIXTURE", "b17", "-CA_B17_SIM", "-CA_B17_AUTOSTART"])
    }

    @MainActor
    func testHungPartShowsPhaseThenTimesOutAndOthersFinish() {
        let app = launchB18(["-ca.model.timeoutFloor", "12", "-ca.model.timeoutCeiling", "12", "-CA_B18_HANG", "1"])
        let bar = byId(app, "extract.bar")
        XCTAssertTrue(bar.waitForExistence(timeout: 60), "extraction bar")
        bar.tap()
        XCTAssertTrue(byId(app, "extract.overall").waitForExistence(timeout: 25), "detail sheet")

        // The hung part: 大模型 第 1/N 块 · 生成 · 已等 n 秒 (ticks every half second).
        let live = containing(app, "已等")
        XCTAssertTrue(live.waitForExistence(timeout: 90), "running part shows its phase and seconds waited")
        Thread.sleep(forTimeInterval: 3)
        add(screenshot(app, "b18_01_part_live_\(device)"))
        XCTAssertTrue(byId(app, "extract.skip.all").exists, "跳过大模型 buttons while the model step runs")

        // Diagnostics: the running part with its limit.
        if let diag = hittableButton(app, "extract.diag", swipes: 10) {
            diag.tap()
            let row = byId(app, "extract.diag.live")
            if row.waitForExistence(timeout: 5) {
                XCTAssertTrue(label(row).contains("上限 12 秒"), "limit shown: \(label(row))")
                add(screenshot(app, "b18_02_diagnostics_live_\(device)"))
            }
        } else {
            XCTFail("diagnostics row")
        }

        // After 12 s the part is skipped; the other records finish.
        app.buttons.matching(identifier: "extract.detail.done").firstMatch.tap()
        XCTAssertTrue(waitLabel(bar, contains: "抽取完成", timeout: 300), "all five finished: \(label(bar))")
        bar.tap()
        XCTAssertTrue(byId(app, "extract.overall").waitForExistence(timeout: 25))
        let first = byId(app, "extract.job.0")
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        XCTAssertTrue(first.label.contains("超时") || containing(app, "超时").exists, "first record: part timed out (\(first.label))")
        XCTAssertTrue(containing(app, "完成（规则 + 大模型）").exists, "later records full")
        add(screenshot(app, "b18_03_done_with_timeout_\(device)"))
        guard let diag = hittableButton(app, "extract.diag", swipes: 10) else { return XCTFail("diagnostics row") }
        diag.tap()
        Thread.sleep(forTimeInterval: 1)
        // The finished stage tables are newest first; the timed-out record is the last one.
        let timed = containing(app, "超时，已跳过")
        XCTAssertTrue(scrollUntil(app, timed, swipes: 12) || timed.exists, "diagnostics list the timed-out part")
        add(screenshot(app, "b18_04_diagnostics_timeout_\(device)"))
    }

    @MainActor
    func testSkipAllModelKeepsQuickResults() {
        let app = launchB18(["-ca.model.timeoutFloor", "600", "-ca.model.timeoutCeiling", "600", "-CA_B18_HANG_ALL"])
        let bar = byId(app, "extract.bar")
        XCTAssertTrue(bar.waitForExistence(timeout: 60), "extraction bar")
        bar.tap()
        XCTAssertTrue(byId(app, "extract.overall").waitForExistence(timeout: 25), "detail sheet")
        XCTAssertTrue(containing(app, "已等").waitForExistence(timeout: 90), "model step running")
        let all = byId(app, "extract.skip.all")
        XCTAssertTrue(all.waitForExistence(timeout: 10), "全部跳过大模型")
        XCTAssertTrue(byId(app, "extract.skip.current").exists, "跳过这份病历的大模型")
        Thread.sleep(forTimeInterval: 2)
        add(screenshot(app, "b18_05_skip_buttons_\(device)"))
        all.tap()
        XCTAssertTrue(containing(app, "已保留快速结果（已跳过大模型）").waitForExistence(timeout: 30), "records keep the quick result")
        XCTAssertTrue(waitLabel(bar, contains: "抽取完成", timeout: 30) || containing(app, "抽取完成").exists, "extraction finished at once")
        XCTAssertFalse(byId(app, "extract.skip.all").exists, "no skip buttons once finished")
        add(screenshot(app, "b18_06_skipped_\(device)"))
    }
}
