// b17 UI tests (iPhone + iPad; also the screenshot run in demo-video.yml only=B17UITests): fixture -CA_UITEST_FIXTURE b17
// (one synthetic patient, 5 admission segments filed) with -CA_B17_SIM (slow page reading + stand-in model) and
// -CA_B17_AUTOSTART (all five queued right after launch).
//  • no modal "正在抽取…": the extraction bar shows overall progress, the current step and the remaining time;
//  • the detail lists each segment with its step (读页 n/N → 规则 → 大模型 第 k/N 块) and quick → full chips;
//  • the person can open another section while extraction runs; the bar stays and the work continues;
//  • every segment ends 完成（规则 + 大模型）; the diagnostics list the measured stage timings.
// Synthetic data only; screenshots are evidence (exported from the xcresult).

import XCTest

final class B17UITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor var device: String { UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone" }
    @MainActor var isPad: Bool { device == "ipad" }

    @MainActor private func label(_ e: XCUIElement) -> String { e.exists ? e.label : "" }

    @MainActor private func waitLabel(_ e: XCUIElement, contains text: String, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !label(e).contains(text) && Date() < deadline { Thread.sleep(forTimeInterval: 0.5) }
        return label(e).contains(text)
    }

    @MainActor private func waitAny(_ app: XCUIApplication, _ ids: [String], timeout: TimeInterval) -> String? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            for id in ids where byId(app, id).exists { return id }
            Thread.sleep(forTimeInterval: 0.4)
        }
        return nil
    }

    /// The hittable button with this id (several can match), swiping up between looks.
    @MainActor private func hittableButton(_ app: XCUIApplication, _ id: String, swipes: Int) -> XCUIElement? {
        for n in 0...swipes {
            for e in app.buttons.matching(identifier: id).allElementsBoundByIndex where e.exists && e.isHittable { return e }
            if n < swipes { app.swipeUp(velocity: .slow); Thread.sleep(forTimeInterval: 0.5) }
        }
        return nil
    }

    @MainActor
    func testProgressQuickThenFullWhileNavigating() {
        let app = launch("zh-Hans", locale: "zh_CN", extra: ["-CA_UITEST_FIXTURE", "b17", "-CA_B17_SIM", "-CA_B17_AUTOSTART"])
        let bar = byId(app, "extract.bar")
        XCTAssertTrue(bar.waitForExistence(timeout: 60), "extraction bar instead of a modal overlay")
        XCTAssertFalse(app.staticTexts["正在抽取…"].exists, "no modal 正在抽取… overlay")
        XCTAssertTrue(waitLabel(bar, contains: "正在抽取", timeout: 25) || label(bar).contains("抽取完成"), label(bar))
        Thread.sleep(forTimeInterval: 1.5)
        add(screenshot(app, "b17_01_bar_reading_\(device)"))

        // Detail: overall + each segment with its step and the remaining time.
        bar.tap()
        XCTAssertTrue(byId(app, "extract.overall").waitForExistence(timeout: 25), "detail sheet")
        XCTAssertTrue(byId(app, "extract.job.0").waitForExistence(timeout: 25) && byId(app, "extract.job.1").waitForExistence(timeout: 10), "segments listed")
        // b13: wait for the ETA line (remaining time or 估算中). It is shown only while extraction runs; on the slow iPad
        // simulator (main CI 49828223661 a2: 236 s to reach this line) the synthetic run can already be done, then the
        // finished state is accepted instead.
        XCTAssertNotNil(waitAny(app, ["extract.eta", "extract.step.done"], timeout: 25), "remaining time or 估算中 (or already finished)")
        add(screenshot(app, "b17_02_detail_reading_\(device)"))

        // Quick results come first for every segment, then the model step (大模型 第 k/N 块).
        XCTAssertNotNil(waitAny(app, ["extract.step.model", "extract.step.done"], timeout: 90), "full (model) step starts after the quick results")
        XCTAssertTrue(byId(app, "extract.step.quickReady").exists || byId(app, "extract.step.model").exists || byId(app, "extract.step.done").exists)
        add(screenshot(app, "b17_03_detail_quick_then_full_\(device)"))

        // Keep working: close the detail, open another section; the bar stays and extraction continues.
        // The toolbar button is listed twice in the accessibility tree (bar + sheet): take the first.
        app.buttons.matching(identifier: "extract.detail.done").firstMatch.tap()
        XCTAssertTrue(bar.waitForExistence(timeout: 25))
        if isPad {
            openSection(app, "patients", isPad: true)
        } else {
            let tab = byId(app, "tab.patients")
            XCTAssertTrue(tab.waitForExistence(timeout: 25), "tab bar")
            tab.tap()
        }
        Thread.sleep(forTimeInterval: 1)
        // b19 (v2 #6): no floating bar over other sections — the 收集 tab carries the progress, the row is on 收集.
        add(screenshot(app, "b17_04_navigate_while_extracting_\(device)"))
        if isPad {
            openSection(app, "documents", isPad: true)
        } else {
            byId(app, "tab.collect").tap()
        }
        XCTAssertTrue(bar.waitForExistence(timeout: 25), "progress row on 收集")
        let now = label(bar)
        XCTAssertTrue(now.contains("正在抽取") || now.contains("抽取完成"), "row state: \(now)")

        // Done: every segment quick + full.
        XCTAssertTrue(waitLabel(bar, contains: "抽取完成", timeout: 240), "all five finished: \(label(bar))")
        add(screenshot(app, "b17_05_bar_done_\(device)"))
        bar.tap()
        XCTAssertTrue(byId(app, "extract.overall").waitForExistence(timeout: 25))
        XCTAssertTrue(byId(app, "extract.step.done").waitForExistence(timeout: 25), "segments 完成（规则 + 大模型）")
        XCTAssertTrue(containing(app, "完成（规则 + 大模型）").exists)
        XCTAssertTrue(containing(app, "快速结果 5/5 份").exists, "quick results for all five")
        add(screenshot(app, "b17_06_detail_done_\(device)"))

        // Diagnostics: the measured stage timings. The row is a plain button (extract.diag); the sheet's tree can list
        // an element twice (see 完成 above), so take the hittable one and scroll the list until it is on screen.
        guard let diag = hittableButton(app, "extract.diag", swipes: 10) else { return XCTFail("diagnostics section") }
        diag.tap()
        let stages = byId(app, "extract.diag.stages.0")
        XCTAssertTrue(scrollUntil(app, stages, swipes: 4) || stages.exists, "stage timings listed")
        XCTAssertTrue(label(stages).contains("读页"), "stage table: \(label(stages))")
        XCTAssertFalse(byId(app, "extract.diag.none").exists, "timings recorded for the finished segments")
        add(screenshot(app, "b17_07_diagnostics_\(device)"))
    }
}
