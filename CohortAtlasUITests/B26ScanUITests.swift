// b26 UI test: bottom-bar overlap scan and 待处理 segment-switch timing on the b26 fixture (全部 565 · 待核对 108 ·
// 缺失 441 · 冲突 16, synthetic). Every page of the iPhone app is scrolled to its end; the lowest element of its main
// scroll area must end above the floating tab bar (今天 · 待处理 · 患者 · 收集 · 分析) and above the bars stacked on it.
// Portrait, landscape and the largest accessibility text size. Lines "B26SCAN …" / "B26PERF …" go to the test log.
// This base class only records (it also runs on the pre-fix build for the before / after comparison:
// demo-video only=B26ScanUITests); B26UITests subclasses it and asserts. Synthetic data only.

import XCTest

class B26ScanUITests: XCTestCase {
    /// B26UITests asserts what this class records.
    var strict: Bool { false }
    @MainActor var kind: String { UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone" }
    @MainActor var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    override func setUp() { continueAfterFailure = true }

    /// Launch with the b26 fixture. On the CI simulator a launch now and then never gets accessibility ("has not
    /// loaded accessibility" after 60 s, the app's window blank or gone; run 50727048768, two tests in a row after
    /// the overlap scan). That first attempt is tolerated once: the app is quit and launched again, and the second
    /// attempt counts as usual.
    @MainActor func launchB26(_ extra: [String] = []) -> XCUIApplication {
        let args = ["-CA_UITEST_FIXTURE", "b26"] + extra
        var app: XCUIApplication?
        var ready = false
        let options = XCTExpectedFailure.Options()
        options.isStrict = false
        XCTExpectFailure("CI simulator: the first launch may not load accessibility", options: options) {
            let a = launch("zh-Hans", locale: "zh_CN", extra: args)
            app = a
            ready = a.state == .runningForeground && a.windows.firstMatch.waitForExistence(timeout: 30)
        }
        if let app, ready { return waitForFixture(app) }
        print("B26LAUNCH retry (first launch did not come up)")
        app?.terminate()
        Thread.sleep(forTimeInterval: 3)
        return waitForFixture(launch("zh-Hans", locale: "zh_CN", extra: args))
    }

    /// b26 fix: the fixture is written after the first frame; wait until the probe says it is in ("install=…"),
    /// and log the launch timings (firstFrame = process start → first frame of the root view).
    @MainActor func waitForFixture(_ app: XCUIApplication) -> XCUIApplication {
        let perf = byId(app, "b26.perf")
        let deadline = Date().addingTimeInterval(150)
        var label = ""
        while Date() < deadline {
            label = perf.exists ? perf.label : ""
            if label.contains("install=") { break }
            Thread.sleep(forTimeInterval: 1)
        }
        let line = "B26LAUNCHPERF \(label.components(separatedBy: "; ").first ?? label)"
        print(line); note(line)
        XCTAssertTrue(label.contains("install="), "b26 fixture loaded")
        return app
    }

    // MARK: evidence files (demo-video: $DEMO_OUT, kept even when the xcresult is cut short)

    var demoOut: URL? {
        guard let d = ProcessInfo.processInfo.environment["DEMO_OUT"], !d.isEmpty else { return nil }
        return URL(fileURLWithPath: d)
    }

    /// Full overlap scan (every page, landscape, largest text) in demo-video; in CI the pages the build-21 report
    /// was about (side list → 设置, 今天, 待处理 and its four segments, 概览), portrait only.
    var fullScan: Bool { demoOut != nil }

    @MainActor func shot(_ app: XCUIApplication, _ name: String) {
        let options = XCTExpectedFailure.Options()
        options.isStrict = false
        let s = XCTExpectFailure("CI simulator screenshot may time out", options: options) { app.screenshot() }
        let a = XCTAttachment(screenshot: s)
        a.name = name; a.lifetime = .keepAlways
        add(a)
        guard let dir = demoOut?.appendingPathComponent("steps") else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? s.pngRepresentation.write(to: dir.appendingPathComponent(name + ".png"))
    }

    /// One line to $DEMO_OUT/b26.txt.
    func note(_ line: String) {
        guard let f = demoOut?.appendingPathComponent("b26.txt") else { return }
        let data = Data((line + "\n").utf8)
        if let h = try? FileHandle(forWritingTo: f) { h.seekToEndOfFile(); h.write(data); try? h.close() } else { try? data.write(to: f) }
    }

    // MARK: overlap check

    struct ScanResult { let page: String; let ok: Bool; let lowest: CGFloat; let barTop: CGFloat; let note: String }

    /// The page's main scroll area: the largest list / scroll view on screen.
    @MainActor func mainScroll(_ app: XCUIApplication) -> XCUIElement? {
        let window = app.windows.firstMatch.frame
        var best: XCUIElement?
        var bestArea: CGFloat = 0
        for q in [app.collectionViews, app.scrollViews, app.tables] {
            for e in q.allElementsBoundByIndex where e.exists {
                let f = e.frame.intersection(window)
                let area = f.isNull ? 0 : f.width * f.height
                if area > bestArea { bestArea = area; best = e }
            }
        }
        return best
    }

    /// Top of the floating chrome (tab bar, or the reminder / toast / undo bar stacked on it).
    @MainActor func chromeTop(_ app: XCUIApplication) -> CGFloat {
        var top = app.windows.firstMatch.frame.maxY
        for id in ["tabbar", "inbox.nudge", "undo.bar", "toast"] {
            let e = byId(app, id)
            if e.exists, !e.frame.isEmpty, e.frame.minY < top { top = e.frame.minY }
        }
        return top
    }

    /// The lowest on-screen element of the scroll area, from one accessibility snapshot (element by element took
    /// minutes on the CI simulator).
    @MainActor func lowestElement(_ scroll: XCUIElement, _ app: XCUIApplication) -> (CGFloat, String) {
        let window = app.windows.firstMatch.frame
        var lowest: CGFloat = 0
        var lowestLabel = ""
        let kinds: Set<XCUIElement.ElementType> = [.cell, .button, .staticText, .textField, .switch, .link, .image]
        var stack: [XCUIElementSnapshot] = []
        if let snap = try? scroll.snapshot() { stack = snap.children }
        while let s = stack.popLast() {
            stack.append(contentsOf: s.children)
            guard kinds.contains(s.elementType) else { continue }
            let f = s.frame
            guard !f.isEmpty, f.height > 4, f.minY < window.maxY, f.maxY > window.minY else { continue }
            if f.maxY > lowest { lowest = f.maxY; lowestLabel = String(s.label.prefix(24)) }
        }
        return (lowest, lowestLabel)
    }

    /// Scrolls the main area to its very end — swipes until the lowest element no longer changes (a long lazy list,
    /// 待处理 · 全部 with 565 items, needs many more than one round) — and compares that element with the chrome.
    @MainActor @discardableResult
    func checkBottom(_ app: XCUIApplication, page: String, swipes: Int = 10, maxRounds: Int = 14) -> ScanResult {
        Thread.sleep(forTimeInterval: 1)
        guard let scroll = mainScroll(app) else {
            let r = ScanResult(page: page, ok: true, lowest: 0, barTop: chromeTop(app), note: "no scroll area")
            report(r, app)
            return r
        }
        var last: (CGFloat, String) = (-1, "")
        var rounds = 0
        var settled = false
        while rounds < maxRounds {
            for _ in 0..<swipes { scroll.swipeUp(velocity: .fast) }
            Thread.sleep(forTimeInterval: 1.5)
            rounds += 1
            let now = lowestElement(scroll, app)
            if abs(now.0 - last.0) < 1 && now.1 == last.1 { settled = true; break }
            last = now
        }
        let top = chromeTop(app)
        let r = ScanResult(page: page, ok: last.0 <= top + 1, lowest: last.0, barTop: top,
                           note: last.1 + (settled ? "" : " (end not reached in \(rounds) rounds)"))
        print("B26SCAN-ROUNDS page=\(page) rounds=\(rounds) settled=\(settled)")
        report(r, app)
        if strict { XCTAssertTrue(settled, "\(page): scrolled to its end") }
        return r
    }

    @MainActor func report(_ r: ScanResult, _ app: XCUIApplication) {
        let line = "B26SCAN page=\(r.page) ok=\(r.ok) lowest=\(Int(r.lowest)) chromeTop=\(Int(r.barTop)) last='\(r.note)'"
        print(line); note(line)
        shot(app, "b26_scan_\(r.page)_\(kind)")
        if strict { XCTAssertTrue(r.ok, "\(r.page): lowest element '\(r.note)' ends at \(Int(r.lowest)), chrome starts at \(Int(r.barTop))") }
    }

    /// Sections the sidebar lists (b20 A12: 核对 / 缺失 are folded into 待处理's segments and only open from links).
    static let folded: Set<String> = ["review", "missing"]

    /// iPhone: a section through the sidebar list (全部功能). A section the sidebar does not list is skipped.
    @MainActor func scanSection(_ app: XCUIApplication, _ id: String, tag: String = "") {
        if Self.folded.contains(id) {
            print("B26SCAN page=\(id)\(tag) skipped (not in the sidebar; its content is a 待处理 segment)")
            return
        }
        openSection(app, id, isPad: isPad)
        Thread.sleep(forTimeInterval: 2)
        checkBottom(app, page: id + tag)
    }

    @MainActor func scanSidebar(_ app: XCUIApplication, tag: String = "") {
        toSidebar(app)
        Thread.sleep(forTimeInterval: 1)
        checkBottom(app, page: "sidebar" + tag, swipes: 12)
        // The last row (设置) on its own: fully above the bar and tappable.
        let settings = byId(app, "sidebar.settings")
        let top = chromeTop(app)
        let ok = settings.exists && settings.frame.maxY <= top + 1
        let line = "B26SCAN page=sidebar.settings\(tag) ok=\(ok) lowest=\(Int(settings.frame.maxY)) chromeTop=\(Int(top)) last='设置'"
        print(line); note(line)
        if strict { XCTAssertTrue(ok, "设置 row ends at \(Int(settings.frame.maxY)), bar starts at \(Int(top))") }
    }

    // MARK: tests

    @MainActor
    func testScanBottomOverlap() throws {
        try XCTSkipIf(isPad, "iPhone layout (tab bar)")
        XCUIDevice.shared.orientation = .portrait
        let app = launchB26()
        XCTAssertTrue(byId(app, "inbox.seg.all").waitForExistence(timeout: 90), "待处理 segments")
        Thread.sleep(forTimeInterval: 2)
        shot(app, "b26_00_inbox_\(kind)")

        // Portrait: the list of every section, then every section, then a patient and a record.
        scanSidebar(app)
        let sections = fullScan
            ? ["today", "inbox", "overview", "patients", "fields", "missing", "documents", "review", "qc", "cohort",
               "versions", "export", "evaluation", "sharing"]
            : ["today", "inbox", "overview"]
        for id in sections {
            scanSection(app, id)
            // 待处理: each segment to its own end too (待核对 = the folded 核对, 缺失 = the folded 缺失).
            if id == "inbox" {
                for seg in ["review", "missing", "conflict", "all"] {
                    byId(app, "inbox.seg.\(seg)").tap()
                    Thread.sleep(forTimeInterval: 1.5)
                    checkBottom(app, page: "inbox.\(seg)")
                }
            }
        }
        // CI: the pages of the build-21 report only (the full scan takes ~45 min on the CI simulator).
        guard fullScan else { app.terminate(); return }
        openSection(app, "patients", isPad: isPad)
        let patient = containing(app, "S-001")
        if scrollUntil(app, patient) {
            patient.tap()
            Thread.sleep(forTimeInterval: 3)
            checkBottom(app, page: "patientDetail", swipes: 14)
        }
        openSection(app, "documents", isPad: isPad)
        let record = containing(app, "检验_S-001")
        if scrollUntil(app, record) {
            record.tap()
            Thread.sleep(forTimeInterval: 3)
            checkBottom(app, page: "recordDetail", swipes: 10)
        }

        // Landscape.
        XCUIDevice.shared.orientation = .landscapeLeft
        Thread.sleep(forTimeInterval: 2)
        scanSidebar(app, tag: ".landscape")
        for id in ["inbox", "patients", "cohort", "today"] { scanSection(app, id, tag: ".landscape") }
        XCUIDevice.shared.orientation = .portrait
        Thread.sleep(forTimeInterval: 2)
        app.terminate()

        // Largest accessibility text size.
        let big = launchB26(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        XCTAssertTrue(byId(big, "inbox.seg.all").waitForExistence(timeout: 90), "待处理 segments (AX XXXL)")
        Thread.sleep(forTimeInterval: 2)
        scanSidebar(big, tag: ".axxxxl")
        for id in ["inbox", "today", "patients", "cohort", "export"] { scanSection(big, id, tag: ".axxxxl") }
        big.terminate()
    }

    /// 全部 / 待核对 / 缺失 / 冲突 three times over; the app times each switch (B26Perf).
    @MainActor
    func testSegmentSwitchTiming() throws {
        try XCTSkipIf(isPad, "iPhone layout (tab bar)")
        let app = launchB26()
        let all = byId(app, "inbox.seg.all")
        XCTAssertTrue(all.waitForExistence(timeout: 90), "待处理 segments")
        Thread.sleep(forTimeInterval: 4)
        for id in ["all", "review", "missing", "conflict"] { let l = "B26SEG \(id) '\(byId(app, "inbox.seg.\(id)").label)'"; print(l); note(l) }
        for round in 0..<3 {
            for id in ["review", "missing", "conflict", "all"] {
                byId(app, "inbox.seg.\(id)").tap()
                Thread.sleep(forTimeInterval: 2.2)
                if round == 0 { shot(app, "b26_seg_\(id)_\(kind)") }
            }
        }
        Thread.sleep(forTimeInterval: 1)
        // One more tap closes the last window.
        byId(app, "inbox.seg.review").tap()
        Thread.sleep(forTimeInterval: 2.2)
        let perf = byId(app, "b26.perf")
        XCTAssertTrue(perf.waitForExistence(timeout: 5), "perf probe")
        print("B26PERF \(perf.label)"); note("B26PERF \(perf.label)")
        let a = XCTAttachment(string: perf.label)
        a.name = "b26_perf_\(kind)"; a.lifetime = .keepAlways
        add(a)
    }
}
