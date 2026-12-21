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

    @MainActor func launchB26(_ extra: [String] = []) -> XCUIApplication {
        launch("zh-Hans", locale: "zh_CN", extra: ["-CA_UITEST_FIXTURE", "b26"] + extra)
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

    /// Scrolls the main area to its end and compares its lowest element with the chrome.
    @MainActor @discardableResult
    func checkBottom(_ app: XCUIApplication, page: String, swipes: Int = 10) -> ScanResult {
        Thread.sleep(forTimeInterval: 1)
        guard let scroll = mainScroll(app) else {
            let r = ScanResult(page: page, ok: true, lowest: 0, barTop: chromeTop(app), note: "no scroll area")
            report(r, app)
            return r
        }
        for _ in 0..<swipes { scroll.swipeUp(velocity: .fast) }
        Thread.sleep(forTimeInterval: 1.5)
        let top = chromeTop(app)
        let window = app.windows.firstMatch.frame
        var lowest: CGFloat = 0
        var lowestLabel = ""
        // One snapshot of the scroll area (element by element took minutes on the CI simulator).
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
        let r = ScanResult(page: page, ok: lowest <= top + 1, lowest: lowest, barTop: top, note: lowestLabel)
        report(r, app)
        return r
    }

    @MainActor func report(_ r: ScanResult, _ app: XCUIApplication) {
        print("B26SCAN page=\(r.page) ok=\(r.ok) lowest=\(Int(r.lowest)) chromeTop=\(Int(r.barTop)) last='\(r.note)'")
        add(screenshot(app, "b26_scan_\(r.page)_\(kind)"))
        if strict { XCTAssertTrue(r.ok, "\(r.page): lowest element '\(r.note)' ends at \(Int(r.lowest)), chrome starts at \(Int(r.barTop))") }
    }

    /// iPhone: a section through the sidebar list (全部功能).
    @MainActor func scanSection(_ app: XCUIApplication, _ id: String, tag: String = "") {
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
        print("B26SCAN page=sidebar.settings\(tag) ok=\(ok) lowest=\(Int(settings.frame.maxY)) chromeTop=\(Int(top)) last='设置'")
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
        add(screenshot(app, "b26_00_inbox_\(kind)"))

        // Portrait: the list of every section, then every section, then a patient and a record.
        scanSidebar(app)
        for id in ["today", "inbox", "overview", "patients", "fields", "missing", "documents", "review", "qc", "cohort",
                   "versions", "export", "evaluation", "sharing"] {
            scanSection(app, id)
        }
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
    }

    /// 全部 / 待核对 / 缺失 / 冲突 three times over; the app times each switch (B26Perf).
    @MainActor
    func testSegmentSwitchTiming() throws {
        try XCTSkipIf(isPad, "iPhone layout (tab bar)")
        let app = launchB26()
        let all = byId(app, "inbox.seg.all")
        XCTAssertTrue(all.waitForExistence(timeout: 90), "待处理 segments")
        Thread.sleep(forTimeInterval: 4)
        for id in ["all", "review", "missing", "conflict"] { print("B26SEG \(id) '\(byId(app, "inbox.seg.\(id)").label)'") }
        for round in 0..<3 {
            for id in ["review", "missing", "conflict", "all"] {
                byId(app, "inbox.seg.\(id)").tap()
                Thread.sleep(forTimeInterval: 2.2)
                if round == 0 { add(screenshot(app, "b26_seg_\(id)_\(kind)")) }
            }
        }
        Thread.sleep(forTimeInterval: 1)
        // One more tap closes the last window.
        byId(app, "inbox.seg.review").tap()
        Thread.sleep(forTimeInterval: 2.2)
        let perf = byId(app, "b26.perf")
        XCTAssertTrue(perf.waitForExistence(timeout: 5), "perf probe")
        print("B26PERF \(perf.label)")
        let a = XCTAttachment(string: perf.label)
        a.name = "b26_perf_\(kind)"; a.lifetime = .keepAlways
        add(a)
    }
}
