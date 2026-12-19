// b22 UI tests (demo-video.yml only=B22UITests; screenshots are evidence): build 16 on an iPhone — six records
// uploaded at once, two queued later stayed 排队中 behind a stuck model part; that part showed "准备中 · 已等 1 秒" for
// good and 跳过 did nothing (work/proposal-b22-multi-upload-hang.md). b22 fixture (one synthetic patient, six records,
// 第 5、6 份 = 补充) with the stand-in model (-CA_B17_SIM) and its b22 真阻塞 switches:
//  ① two uploads (-CA_B22_SPLIT_ENQUEUE): all six quick results are out while the first model part still hangs;
//  ② a part that blocks its thread in 准备中 (-CA_B22_HANG_PREPARE 1): the seconds keep moving, 大模型无响应 · 强制跳过
//     appears, and tapping it ends that record at once while the next one starts;
//  ③ 跳过这份 then 全部跳过 while the cancelled call's teardown holds the engine actor (-CA_B22_BLOCK_ACTOR);
//  ④ terminate while the 补充 records still read their pages, launch again: they get their quick results on their own,
//     the rest are 待补全 and 补跑大模型 finishes them.
// Synthetic data only.

import XCTest

final class B22UITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor var device: String { UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone" }

    @MainActor private func label(_ e: XCUIElement) -> String { e.exists ? e.label : "" }

    @MainActor private func waitLabel(_ e: XCUIElement, contains text: String, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !label(e).contains(text) && Date() < deadline { Thread.sleep(forTimeInterval: 0.5) }
        return label(e).contains(text)
    }

    /// A record row's text: the row is a `.contain` container (its own label is empty), so read its static texts.
    @MainActor private func rowText(_ app: XCUIApplication, _ id: String) -> String {
        // One snapshot of the row (enumerating staticTexts element by element failed when the row changed in between:
        // demo-video 50476930450 iPad "No matches found for Element at index 4").
        let e = byId(app, id)
        guard e.exists, let snap = try? e.snapshot() else { return "" }
        func texts(_ s: XCUIElementSnapshot) -> [String] {
            (s.elementType == .staticText ? [s.label] : []) + s.children.flatMap { texts($0) }
        }
        return texts(snap).joined(separator: " ")
    }

    @MainActor private func waitRow(_ app: XCUIApplication, _ id: String, contains text: String, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !rowText(app, id).contains(text) && Date() < deadline { Thread.sleep(forTimeInterval: 0.3) }
        return rowText(app, id).contains(text)
    }

    @MainActor private func launchB22(_ extra: [String], flags: [String] = ["-CA_B17_AUTOSTART"]) -> XCUIApplication {
        // Value pairs first (UserDefaults argument domain), flags last.
        launch("zh-Hans", locale: "zh_CN", extra: extra + ["-CA_UITEST_FIXTURE", "b22", "-CA_B17_SIM"] + flags)
    }

    @MainActor private func openDetail(_ app: XCUIApplication) {
        let bar = byId(app, "extract.bar")
        XCTAssertTrue(bar.waitForExistence(timeout: 60), "extraction bar")
        bar.tap()
        XCTAssertTrue(byId(app, "extract.overall").waitForExistence(timeout: 25), "detail sheet")
    }

    /// The queue's inner state and the main-thread probe (hidden text, b22 fixture only), also written to the log.
    @MainActor @discardableResult private func probe(_ app: XCUIApplication, _ at: String) -> String {
        let e = byId(app, "extract.debug")
        let text = e.exists ? e.label : "(no extract.debug)"
        print("B22PROBE [\(device)] \(at): \(text)")
        let a = XCTAttachment(string: text)
        a.name = "b22_probe_\(at)_\(device)"
        a.lifetime = .keepAlways
        add(a)
        return text
    }

    /// Waits for all six quick results. On a miss it records what every row shows (rows 5–6 sit below the fold on a
    /// phone, so the sheet is scrolled once) before failing — demo-video 50490365875 iPhone stayed at 4/6 for > 2 min.
    @MainActor private func waitAllQuick(_ app: XCUIApplication, timeout: TimeInterval, _ what: String) -> Bool {
        if containing(app, "快速结果 6/6 份").waitForExistence(timeout: timeout) { return true }
        let overall = containing(app, "快速结果").exists ? containing(app, "快速结果").label : "?"
        var rows = (0..<6).map { "#\($0): \(rowText(app, "extract.job.\($0)"))" }
        add(screenshot(app, "b22_diag_top_\(device)"))
        let inSheet = byId(app, "extract.overall")      // a swipe from inside the sheet scrolls the sheet
        if inSheet.exists { inSheet.swipeUp(); Thread.sleep(forTimeInterval: 1) }
        rows += (0..<6).map { "after scroll #\($0): \(rowText(app, "extract.job.\($0)"))" }
        add(screenshot(app, "b22_diag_rows_\(device)"))
        let state = probe(app, "quickMiss")
        XCTFail("\(what): \(overall) | " + rows.joined(separator: " | ") + " || " + state)
        return false
    }

    /// "已等 12 秒" → 12 (the first number after 已等).
    @MainActor private func waited(_ app: XCUIApplication) -> Int? {
        let e = containing(app, "已等")
        guard e.exists, let r = e.label.range(of: "已等") else { return nil }
        let digits = e.label[r.upperBound...].drop { !$0.isNumber }.prefix { $0.isNumber }
        return Int(digits)
    }

    /// "大模型 第 1/2 块 · 准备中 · 已等 12 秒" → ("1/2", 12), both from the same label.
    @MainActor private func waitedInPart(_ app: XCUIApplication) -> (String, Int) {
        let e = containing(app, "已等")
        guard e.exists else { return ("", 0) }
        let l = e.label
        var part = ""
        if let a = l.range(of: "第 "), let b = l.range(of: " 块", range: a.upperBound..<l.endIndex) {
            part = String(l[a.upperBound..<b.lowerBound])
        }
        var secs = 0
        if let r = l.range(of: "已等") {
            secs = Int(String(l[r.upperBound...].drop { !$0.isNumber }.prefix { $0.isNumber })) ?? 0
        }
        return (part, secs)
    }

    // ① two uploads
    @MainActor
    func testLateUploadGetsQuickResultsWhileTheModelHangs() {
        let app = launchB22(["-ca.model.timeoutFloor", "600", "-ca.model.timeoutCeiling", "600", "-CA_B18_HANG", "1"],
                            flags: ["-CA_B17_AUTOSTART", "-CA_B22_SPLIT_ENQUEUE"])
        openDetail(app)
        XCTAssertTrue(containing(app, "已等").waitForExistence(timeout: 90), "first model part running (it never answers)")
        // The second upload arrives 10 s after the first (on a slow CI simulator often before this sheet opens, so no
        // "4/4" snapshot): the total becomes six and all six quick results come although the model part still hangs.
        XCTAssertTrue(containing(app, "/6 份").waitForExistence(timeout: 60), "second upload counted (six records)")
        XCTAssertTrue(waitAllQuick(app, timeout: 180, "all six quick results"))
        XCTAssertTrue(containing(app, "已等").exists, "the first model part is still running")
        XCTAssertFalse(containing(app, "排队中").exists, "nothing left 排队中 behind the model")
        probe(app, "t1_quickAll")
        Thread.sleep(forTimeInterval: 1)
        add(screenshot(app, "b22_01_quick_all_first_\(device)"))
    }

    // ② 准备中 blocks a thread
    @MainActor
    func testPreparingHangKeepsCountingAndForceSkipWorks() {
        let app = launchB22(["-ca.model.timeoutFloor", "600", "-ca.model.timeoutCeiling", "600", "-ca.model.stallSeconds", "3",
                             "-ca.model.unresponsiveSeconds", "600", "-CA_B22_HANG_PREPARE", "1", "-CA_B22_HANG_SECONDS", "180"])
        openDetail(app)
        XCTAssertTrue(containing(app, "准备中").waitForExistence(timeout: 90), "first part in 准备中")
        // 准备中 has its own 30 s limit (ModelWatchdog.prepareLimit, b20 design): on a slow CI simulator the first
        // reading can come at 已等 2x 秒 and the next one after part 1 ran over that limit, in 第 2/2 块 at 已等 4 秒
        // (demo-video 50473568396, iPad). So compare the seconds within one part: if the part changed in between,
        // take two fresh readings in the new part.
        var (p1, w1) = waitedInPart(app)
        Thread.sleep(forTimeInterval: 3)
        var (p2, w2) = waitedInPart(app)
        if p2 != p1 {
            (p1, w1) = (p2, w2)
            Thread.sleep(forTimeInterval: 3)
            (p2, w2) = waitedInPart(app)
        }
        XCTAssertEqual(p2, p1, "same part for both readings")
        XCTAssertGreaterThan(w2, w1, "the seconds keep moving within \(p1) (\(w1) → \(w2))")
        let force = byId(app, "extract.forceSkip")
        XCTAssertTrue(force.waitForExistence(timeout: 10), "大模型无响应 · 强制跳过 after 3 s in 准备中")
        add(screenshot(app, "b22_02_force_skip_\(device)"))
        // "At once" = the text is there by the first check (wait ≤ 2 s) after the tap is delivered. The wall clock around
        // it measures XCUITest itself on a slow CI simulator (one tree snapshot of this sheet took ~6 s on the iPad,
        // demo-video 50476930450; the tap's own find/idle checks ~6 s before that), so it only has to stay far below the
        // stand-in's 180 s hang in 准备中.
        force.tap()
        let t0 = Date()
        XCTAssertTrue(containing(app, "已保留快速结果（已跳过大模型）").waitForExistence(timeout: 2), "the record ends at once")
        XCTAssertLessThan(Date().timeIntervalSince(t0), 30, "ended long before the 180 s hang would have")
        // The next record starts its model step (waiting for the engine the stuck call still holds).
        XCTAssertTrue(waitRow(app, "extract.job.1", contains: "大模型", timeout: 15),
                      "next record in its model step: \(rowText(app, "extract.job.1"))")
        Thread.sleep(forTimeInterval: 2)
        add(screenshot(app, "b22_03_after_force_skip_\(device)"))
    }

    // ③ skip one, then all, while the engine actor is held
    @MainActor
    func testSkipOneThenAllWhileTheEngineIsHeld() {
        let app = launchB22(["-ca.model.timeoutFloor", "600", "-ca.model.timeoutCeiling", "600", "-ca.model.unresponsiveSeconds", "600",
                             "-CA_B22_BLOCK_ACTOR", "20"], flags: ["-CA_B17_AUTOSTART", "-CA_B18_HANG_ALL"])
        openDetail(app)
        XCTAssertTrue(containing(app, "已等").waitForExistence(timeout: 90), "model step running")
        // The model call hangs for good (-CA_B18_HANG_ALL), so there is no race here, only a slow CI simulator: the iPad of
        // demo-video 50485093787 needed ~70 s for the six quick results (1/6 → 3/6 → 4/6 → 6/6 at 55/75/100/124 s).
        XCTAssertTrue(waitAllQuick(app, timeout: 180, "quick results of all six (the quick line never waits)"))
        let current = byId(app, "extract.skip.current")
        XCTAssertTrue(current.waitForExistence(timeout: 10))
        current.tap()
        XCTAssertTrue(waitRow(app, "extract.job.0", contains: "已跳过大模型", timeout: 2),
                      "this record skipped within 2 s: \(rowText(app, "extract.job.0"))")
        XCTAssertTrue(waitRow(app, "extract.job.1", contains: "大模型", timeout: 10),
                      "the next record starts: \(rowText(app, "extract.job.1"))")
        Thread.sleep(forTimeInterval: 2)
        add(screenshot(app, "b22_04_skipped_one_\(device)"))
        let all = byId(app, "extract.skip.all")
        XCTAssertTrue(all.waitForExistence(timeout: 5))
        // Time from the delivered tap: the tap's own find / interrupting-element / idle checks took ~8.5 s on the CI iPhone
        // (demo-video 50479979608: 9.75 s in all, 抽取完成 there at the first check). The engine actor is held 20 s
        // (-CA_B22_BLOCK_ACTOR 20), so anything under that proves 全部跳过 does not wait for it.
        all.tap()
        let t0 = Date()
        XCTAssertTrue(containing(app, "抽取完成").waitForExistence(timeout: 5), "everything finished within 5 s although the engine actor is held")
        XCTAssertLessThan(Date().timeIntervalSince(t0), 15, "well before the held actor (20 s) is released")
        XCTAssertTrue(containing(app, "快速结果 6/6 份").exists, "quick results kept")
        probe(app, "t3_skippedAll")
        add(screenshot(app, "b22_05_skipped_all_\(device)"))
    }

    // ④ terminate + launch
    @MainActor
    func testRelaunchRerunsRulesAndOffersTheModel() {
        let first = launchB22(["-ca.model.timeoutFloor", "600", "-ca.model.timeoutCeiling", "600", "-CA_B22_SLOW_PAGES", "6"],
                              flags: ["-CA_B17_AUTOSTART", "-CA_B22_SPLIT_ENQUEUE", "-CA_B18_HANG_ALL", "-CA_B22_DISKDB", "-CA_B22_RESET"])
        openDetail(first)
        XCTAssertTrue(containing(first, "已等").waitForExistence(timeout: 90), "first upload in its model step")
        XCTAssertTrue(containing(first, "/6 份").waitForExistence(timeout: 30), "second upload counted (six records)")
        Thread.sleep(forTimeInterval: 1)
        XCTAssertFalse(containing(first, "快速结果 6/6 份").exists, "补充 records still read their pages")
        add(screenshot(first, "b22_06_before_terminate_\(device)"))
        first.terminate()

        let app = launchB22([], flags: ["-CA_B22_DISKDB"])
        openDetail(app)
        let deferred = byId(app, "extract.deferred")
        XCTAssertTrue(deferred.waitForExistence(timeout: 60), "待补全 listed after the relaunch")
        let done = containing(app, "抽取完成").waitForExistence(timeout: 60)
        probe(app, "t4_afterRelaunchDone")
        XCTAssertTrue(done, "补充 records re-read (rules only)")
        XCTAssertTrue(waitLabel(deferred, contains: "6 份病历待补全", timeout: 30), "all six wait for the model: \(label(deferred))")
        XCTAssertTrue(containing(app, "已保留快速结果 · 待补全大模型").exists)
        add(screenshot(app, "b22_07_after_relaunch_\(device)"))
        let resume = byId(app, "extract.resume")
        XCTAssertTrue(resume.waitForExistence(timeout: 5), "补跑大模型")
        resume.tap()
        XCTAssertTrue(containing(app, "完成（规则 + 大模型）").waitForExistence(timeout: 240), "补跑 finishes with the model")
        probe(app, "t4_resumed")
        add(screenshot(app, "b22_08_resumed_\(device)"))
    }
}
