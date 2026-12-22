// b29 UI tests (iPhone; demo-video only=B29UITests for the screenshots, and ci.yml ios-ui). Synthetic data only,
// fixture -CA_UITEST_FIXTURE b29 (twelve patients TEST001-0001 … 0012; 0012 has a name only — no 住院号, no record).
//  1. testSearchFieldsAreNotUnderTheTabBar — build 25 on iOS 26 drew 患者's search field (「编号、姓名或住院号」) at the
//     bottom of the screen, behind the app's own tab bar. Checks by frame, light and dark: the search field of 患者
//     (before and after scrolling the list to its end), 变量目录 and a patient's 时间线 lies above the tab bar and can
//     be tapped; 今天 · 待处理 · 收集 · 分析 have no search field under the bar; the list's last patient ends above it.
//  2. testDeletePatientWithoutAdmissionNumberOrRecords — the user's case: swipe TEST001-0012 → 删除 → the
//     confirmation says 0 records / 0 confirmed values → 删除患者 → hidden at once, undo bar → 撤销 → back → delete
//     again and let the window close → 11 patients, the name gone from the identity table. Then TEST001-0011's
//     confirmation names its record and its confirmed value (cancelled).

import XCTest

final class B29UITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    var demoOut: URL? {
        guard let d = ProcessInfo.processInfo.environment["DEMO_OUT"], !d.isEmpty else { return nil }
        return URL(fileURLWithPath: d)
    }

    /// A screenshot as an attachment and, in demo-video, as a file in $DEMO_OUT/steps (kept even if the xcresult is cut).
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

    func note(_ line: String) {
        print(line)
        guard let f = demoOut?.appendingPathComponent("b29.txt") else { return }
        let data = Data((line + "\n").utf8)
        if let h = try? FileHandle(forWritingTo: f) { h.seekToEndOfFile(); h.write(data); try? h.close() } else { try? data.write(to: f) }
    }

    @MainActor private func launchB29(scheme: String = "light") -> XCUIApplication {
        let app = launch("zh-Hans", locale: "zh_CN", extra: ["-CA_UITEST_FIXTURE", "b29", "-CA_UNDO_SECONDS", "12", "-CA_SCHEME", scheme])
        XCTAssertTrue(waitState(app, "patients", 12, timeout: 40), "fixture loaded")
        return app
    }

    /// The b29.state probe as numbers.
    @MainActor private func state(_ app: XCUIApplication, _ tag: String) -> [String: Int] {
        let probe = byId(app, "b29.state")
        let label = probe.waitForExistence(timeout: 5) ? probe.label : ""
        print("B29STATE \(tag): " + label)
        var out: [String: Int] = [:]
        for part in label.split(separator: " ") {
            let kv = part.split(separator: "=")
            if kv.count == 2, let n = Int(kv[1]) { out[String(kv[0])] = n }
        }
        return out
    }

    @MainActor private func waitState(_ app: XCUIApplication, _ key: String, _ value: Int, timeout: TimeInterval = 10) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if state(app, "wait \(key)")[key] == value { return true }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return false
    }

    @MainActor private func tab(_ app: XCUIApplication, _ id: String) {
        let t = byId(app, "tab.\(id)")
        XCTAssertTrue(t.waitForExistence(timeout: 10), "tab \(id)")
        t.tap()
        Thread.sleep(forTimeInterval: 1.5)
    }

    @MainActor private func barTop(_ app: XCUIApplication) -> CGFloat {
        let bar = byId(app, "tabbar")
        return bar.waitForExistence(timeout: 5) ? bar.frame.minY : app.windows.firstMatch.frame.maxY
    }

    /// Every search field on screen lies above the tab bar and can be tapped. Returns how many there were.
    @MainActor @discardableResult
    private func checkSearch(_ app: XCUIApplication, page: String, expectOne: Bool) -> Int {
        let top = barTop(app)
        let fields = app.searchFields.allElementsBoundByIndex.filter { $0.exists && !$0.frame.isEmpty }
        for f in fields {
            let r = f.frame
            let ok = r.maxY <= top + 0.5 && f.isHittable
            note("B29SEARCH page=\(page) y=\(Int(r.minY)) maxY=\(Int(r.maxY)) barTop=\(Int(top)) hittable=\(f.isHittable) ok=\(ok)")
            XCTAssertLessThanOrEqual(r.maxY, top + 0.5, "\(page): search field (\(Int(r.minY))–\(Int(r.maxY))) under the tab bar (\(Int(top)))")
            XCTAssertTrue(f.isHittable, "\(page): search field can be tapped")
        }
        if fields.isEmpty { note("B29SEARCH page=\(page) none barTop=\(Int(top))") }
        if expectOne { XCTAssertFalse(fields.isEmpty, "\(page): has its search field") }
        return fields.count
    }

    /// Leave the search: iOS 26 shows a round ✕ (取消 / Cancel / 关闭 / Close) beside the field; the keyboard hides the
    /// app's tab bar while it is up (b15).
    @MainActor private func endSearch(_ app: XCUIApplication) {
        let field = app.searchFields.firstMatch
        for label in ["取消", "Cancel", "关闭", "Close"] {
            let b = app.buttons.matching(NSPredicate(format: "label == %@", label)).allElementsBoundByIndex
                .first { $0.exists && $0.isHittable && $0.frame.minY < 200 }
            if let b { b.tap(); Thread.sleep(forTimeInterval: 1); break }
        }
        if app.keyboards.count > 0 {
            // The rightmost button level with the field is its ✕.
            let top = field.exists ? field.frame : .zero
            let near = app.buttons.allElementsBoundByIndex.filter { $0.exists && $0.isHittable && abs($0.frame.midY - top.midY) < 30 && $0.frame.minX > top.maxX - 4 }
            near.max { $0.frame.minX < $1.frame.minX }?.tap()
            Thread.sleep(forTimeInterval: 1)
        }
        print("B29ENDSEARCH keyboard=\(app.keyboards.count) tabbar=\(byId(app, "tabbar").exists)")
    }

    @MainActor private func scrollToEnd(_ app: XCUIApplication) {
        let list = app.collectionViews.firstMatch
        for _ in 0..<6 { (list.exists ? list : app).swipeUp(velocity: .fast) }
        Thread.sleep(forTimeInterval: 1.5)
    }

    @MainActor
    func testSearchFieldsAreNotUnderTheTabBar() throws {
        try XCTSkipIf(isPad, "b29: iPhone only (iPad has no bottom tab bar and is not part of the gate)")
        for scheme in ["light", "dark"] {
            let app = launchB29(scheme: scheme)
            tab(app, "patients")
            XCTAssertTrue(app.staticTexts["TEST001-0001"].waitForExistence(timeout: 10), "patients listed")
            checkSearch(app, page: "patients.top.\(scheme)", expectOne: true)
            shot(app, "b29_10_patients_top_\(scheme)")
            // The list's end: the last patient above the bar, the search field still above it (the reported spot).
            scrollToEnd(app)
            let last = app.staticTexts["TEST001-0012"]
            XCTAssertTrue(last.exists, "last patient")
            let top = barTop(app)
            note("B29BOTTOM page=patients.\(scheme) lastMaxY=\(Int(last.frame.maxY)) barTop=\(Int(top))")
            XCTAssertLessThanOrEqual(last.frame.maxY, top + 0.5, "last patient ends above the tab bar")
            checkSearch(app, page: "patients.bottom.\(scheme)", expectOne: true)
            shot(app, "b29_11_patients_bottom_\(scheme)")
            // The search field works: typing a code narrows the list.
            let field = app.searchFields.firstMatch
            field.tap()
            field.typeText("0012")
            XCTAssertTrue(app.staticTexts["TEST001-0012"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.staticTexts["TEST001-0001"].exists, "narrowed")
            shot(app, "b29_12_patients_search_\(scheme)")
            endSearch(app)
            XCTAssertTrue(byId(app, "tabbar").waitForExistence(timeout: 8), "tab bar back after the search")
            // The other tabs: no search field under the bar.
            for (id, name) in [("today", "today"), ("inbox", "inbox"), ("collect", "collect"), ("analyze", "analyze")] {
                tab(app, id)
                checkSearch(app, page: "\(name).\(scheme)", expectOne: false)
                scrollToEnd(app)
                checkSearch(app, page: "\(name).end.\(scheme)", expectOne: false)
                shot(app, "b29_13_\(name)_\(scheme)")
            }
            // 变量目录 (under 分析) and a patient's 时间线 have list searches of their own.
            openSection(app, "fields", isPad: false)
            Thread.sleep(forTimeInterval: 1.5)
            checkSearch(app, page: "fields.\(scheme)", expectOne: true)
            shot(app, "b29_14_fields_\(scheme)")
            tab(app, "patients")
            let p = app.staticTexts["TEST001-0011"]
            XCTAssertTrue(scrollUntil(app, p), "patient 0011")
            p.tap()
            let chrono = byId(app, "patient.chronology")
            XCTAssertTrue(scrollUntil(app, chrono), "时间线 link")
            chrono.tap()
            Thread.sleep(forTimeInterval: 1.5)
            checkSearch(app, page: "chronology.\(scheme)", expectOne: true)
            shot(app, "b29_15_chronology_\(scheme)")
            app.terminate()
        }
    }

    /// The destructive button of the confirmation dialog (an action sheet on iPhone).
    @MainActor private func dialogButton(_ app: XCUIApplication, _ label: String) -> XCUIElement? {
        for q in [app.sheets.buttons, app.alerts.buttons] {
            let b = q.matching(NSPredicate(format: "label == %@", label)).firstMatch
            if b.waitForExistence(timeout: 3) && b.isHittable { return b }
        }
        let all = app.buttons.matching(NSPredicate(format: "label == %@", label)).allElementsBoundByIndex.filter { $0.exists && $0.isHittable }
        return all.max { $0.frame.minY < $1.frame.minY }
    }

    @MainActor private func swipeDelete(_ app: XCUIApplication, _ code: String, shotName: String?) {
        let row = app.staticTexts[code]
        XCTAssertTrue(scrollUntil(app, row, swipes: 6), "\(code) on screen")
        row.swipeLeft()
        var b = app.buttons["patients.swipeDelete"]
        if !b.waitForExistence(timeout: 4) { b = app.buttons.matching(NSPredicate(format: "label == %@", "删除")).firstMatch }
        XCTAssertTrue(b.waitForExistence(timeout: 4), "swipe action 删除")
        if let shotName { shot(app, shotName) }
        b.tap()
    }

    @MainActor
    func testDeletePatientWithoutAdmissionNumberOrRecords() throws {
        try XCTSkipIf(isPad, "b29: iPhone only (iPad is not part of the gate)")
        let app = launchB29()
        tab(app, "patients")
        let code = "TEST001-0012"
        let row = app.staticTexts[code]
        XCTAssertTrue(app.staticTexts["TEST001-0001"].waitForExistence(timeout: 10), "patients listed")
        XCTAssertTrue(scrollUntil(app, row, swipes: 6), "the patient is listed (end of the list)")
        let start = state(app, "start")
        XCTAssertEqual(start["patients"], 12)
        let identStart = start["ident"] ?? 0
        let idOn = start["idOn"] == 1
        note("B29IDENTITY on=\(idOn) rows=\(identStart)")
        scrollToEnd(app)
        XCTAssertTrue(byId(app, "patients.swipeHint").exists, "the list says how to delete")
        shot(app, "b29_00_patients")

        // Swipe → 删除 → the dialog names the numbers (none here).
        swipeDelete(app, code, shotName: "b29_01_swipe")
        XCTAssertTrue(containing(app, "删除患者“\(code)”").waitForExistence(timeout: 8), "asks first")
        XCTAssertTrue(containing(app, "0 份病历、0 个已确认或已修改的值").exists, "names records and confirmed values")
        if idOn { XCTAssertTrue(containing(app, "姓名、住院号也会从本机加密对照表中删除").exists, "says the identity row goes") }
        shot(app, "b29_02_confirm")
        let yes = dialogButton(app, "删除患者")
        XCTAssertNotNil(yes, "dialog 删除患者")
        yes?.tap()

        // Hidden at once behind the undo bar.
        XCTAssertTrue(row.waitForNonExistence(timeout: 8), "row gone")
        XCTAssertTrue(byId(app, "undo.bar").waitForExistence(timeout: 5), "undo bar")
        XCTAssertEqual(state(app, "hidden")["patients"], 11)
        shot(app, "b29_03_undo_bar")

        // 撤销 → back.
        let undo = byId(app, "undo.button")
        XCTAssertTrue(undo.waitForExistence(timeout: 3)); undo.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 8), "patient back after 撤销")
        XCTAssertTrue(waitState(app, "patients", 12))
        shot(app, "b29_04_undone")

        // Delete again and let the window close.
        swipeDelete(app, code, shotName: nil)
        let yes2 = dialogButton(app, "删除患者")
        XCTAssertNotNil(yes2); yes2?.tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 8))
        XCTAssertTrue(byId(app, "undo.bar").waitForNonExistence(timeout: 30), "undo window closed → deleted")
        XCTAssertTrue(waitState(app, "patients", 11, timeout: 10))
        let end = state(app, "end")
        XCTAssertEqual(end["records"], 1, "the other patient's record stays")
        XCTAssertEqual(end["files"], 1)
        if idOn { XCTAssertEqual(end["ident"], identStart - 1, "the name left the identity table") }
        XCTAssertFalse(app.staticTexts[code].exists)
        XCTAssertTrue(app.staticTexts["TEST001-0011"].exists, "the others stay")
        shot(app, "b29_05_after_delete")

        // The patient with a record: the dialog names 1 record and 1 confirmed value (cancelled).
        swipeDelete(app, "TEST001-0011", shotName: nil)
        XCTAssertTrue(containing(app, "1 份病历、1 个已确认或已修改的值").waitForExistence(timeout: 8), "names the record and the confirmed value")
        shot(app, "b29_06_confirm_with_record")
        if let cancel = dialogButton(app, "取消") { cancel.tap() } else { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)).tap() }
        XCTAssertTrue(waitState(app, "patients", 11))
        XCTAssertEqual(state(app, "kept")["records"], 1)
    }
}
