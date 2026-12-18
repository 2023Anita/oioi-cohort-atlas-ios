// Audit tour part 2 (branch audit-b15 only; readmission filing, model setup, iPad samples). Part 1 header:
// Audit tour (branch audit-b15 only; demo-video.yml only=AuditTourUITests): one screenshot per step of the whole
// user journey, for a UX review — first run → new project (template designer) → fields / project settings → add records
// (zip import, long PDF split) → extraction progress → 待处理 / review card (batch spot check, undo bar) → patients
// (new patient, patient page, readmission filing) → missing / QC → export → department space → settings → versions,
// plus a few dark-mode samples. Soft: a missing element is logged (AUDITMISS + steps/misses.txt) and the tour goes on;
// nothing is asserted except that the app launched. Models are the deterministic stand-ins of the fixtures (the
// simulator cannot run MedGemma). Synthetic data only.

import XCTest

final class AuditTour2UITests: XCTestCase {

    @MainActor static var n = 0

    @MainActor var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    override func setUp() { continueAfterFailure = true }

    // MARK: helpers

    @MainActor private var outDir: URL? {
        let env = ProcessInfo.processInfo.environment
        guard let d = env["DEMO_OUT"], !d.isEmpty else { return nil }
        let u = URL(fileURLWithPath: d).appendingPathComponent("steps", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    @MainActor private func start(_ extra: [String]) -> XCUIApplication {
        if isPad { XCUIDevice.shared.orientation = .landscapeLeft }
        return launch("zh-Hans", locale: "zh_CN", extra: extra)
    }

    @MainActor private func shot(_ app: XCUIApplication, _ name: String) {
        Self.n += 1
        let fname = String(format: "%03d_%@", Self.n, name)
        let options = XCTExpectedFailure.Options()
        options.isStrict = false
        let s = XCTExpectFailure("CI simulator screenshot may time out", options: options) { XCUIScreen.main.screenshot() }
        let a = XCTAttachment(screenshot: s)
        a.name = fname; a.lifetime = .keepAlways
        add(a)
        print("AUDITSHOT\t\(fname)\t\(Date().timeIntervalSince1970)")
        guard let outDir else { return }
        try? s.pngRepresentation.write(to: outDir.appendingPathComponent(fname + ".png"))
    }

    @MainActor private func miss(_ what: String) {
        let line = "AUDITMISS\t\(Self.n)\t\(what)"
        print(line)
        guard let outDir else { return }
        let f = outDir.appendingPathComponent("misses.txt")
        let old = (try? String(contentsOf: f, encoding: .utf8)) ?? ""
        try? (old + line + "\n").write(to: f, atomically: true, encoding: .utf8)
    }

    @MainActor private func note(_ what: String) {
        print("AUDITNOTE\t\(Self.n)\t\(what)")
        guard let outDir else { return }
        let f = outDir.appendingPathComponent("notes.txt")
        let old = (try? String(contentsOf: f, encoding: .utf8)) ?? ""
        try? (old + "\(Self.n)\t\(what)\n").write(to: f, atomically: true, encoding: .utf8)
    }

    @MainActor private func el(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    @MainActor private func label(_ e: XCUIElement) -> String { e.exists ? e.label : "" }

    /// Tap an element by identifier (scrolling to it when asked). Logs a miss and returns false when it is not there.
    @discardableResult
    @MainActor private func tap(_ app: XCUIApplication, _ id: String, wait: TimeInterval = 10, scroll: Int = 0) -> Bool {
        let e = el(app, id)
        let there = e.waitForExistence(timeout: wait)
        if scroll > 0 && !(e.exists && e.isHittable) { _ = scrollUntil(app, e, swipes: scroll) }
        guard (there || e.exists) && e.isHittable else { miss(id); return false }
        e.tap()
        return true
    }

    @MainActor private func wait(_ app: XCUIApplication, _ id: String, _ t: TimeInterval) -> Bool {
        let ok = el(app, id).waitForExistence(timeout: t)
        if !ok { miss("wait \(id)") }
        return ok
    }

    @MainActor private func gone(_ e: XCUIElement, within t: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(t)
        while e.exists && Date() < deadline { Thread.sleep(forTimeInterval: 0.3) }
        return !e.exists
    }

    @MainActor private func top(_ app: XCUIApplication) { for _ in 0..<4 { app.swipeDown(velocity: .fast) } }

    /// Shot, then up to `more` extra shots while scrolling down.
    @MainActor private func shotScroll(_ app: XCUIApplication, _ name: String, more: Int = 1) {
        shot(app, name)
        for i in 0..<more {
            app.swipeUp(velocity: .slow)
            Thread.sleep(forTimeInterval: 0.8)
            shot(app, "\(name)_\(i + 2)")
        }
    }

    @MainActor private func acceptIntro(_ app: XCUIApplication) -> Bool {
        let ack = app.switches["intro.ack"]
        guard ack.waitForExistence(timeout: 40) else { miss("intro.ack"); return false }
        ack.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        if (ack.value as? String) != "1" { ack.tap() }
        return true
    }

    @MainActor private func demo(_ extra: [String] = []) -> XCUIApplication? {
        let app = start(extra)
        guard acceptIntro(app), tap(app, "intro.startDemo", wait: 5) else { return nil }
        Thread.sleep(forTimeInterval: 4)
        return app
    }

    /// A sidebar section (iPhone: via the sidebar root), its page, and optionally the first row's detail.
    @MainActor private func visit(_ app: XCUIApplication, _ id: String, _ name: String, more: Int = 1, detail: Bool = false) {
        let cell = app.descendants(matching: .any)["section.\(id)"]
        if !isPad { toSidebar(app) }
        if !cell.waitForExistence(timeout: 4) && isPad { revealSidebar(app) }
        if !(cell.exists && cell.isHittable) {
            let list = sidebarList(app, isPad: isPad)
            for _ in 0..<3 { list.swipeDown(velocity: .fast) }
            _ = scrollSidebarUntil(app, cell, isPad: isPad)
        }
        guard cell.exists && cell.isHittable else { miss("section \(id)"); return }
        cell.tap()
        Thread.sleep(forTimeInterval: 2)
        shotScroll(app, name, more: more)
        guard detail else { return }
        top(app)
        let minX: CGFloat = isPad ? 300 : 0
        let cells = app.cells.allElementsBoundByIndex.prefix(40)
        guard let row = cells.first(where: { $0.isHittable && $0.frame.minX >= minX && $0.frame.height > 30
                                             && !$0.identifier.hasPrefix("section.") }) else { miss("row in \(id)"); return }
        row.tap()
        Thread.sleep(forTimeInterval: 2)
        shotScroll(app, name + "_详情", more: 1)
        if !isPad {
            let back = app.navigationBars.buttons.element(boundBy: 0)
            if back.exists && back.isHittable { back.tap() }
        }
    }


    // MARK: A · new patient from a record → the other admissions are filed to the same patient

    @MainActor
    func testA_ReadmissionFiling() {
        let app = start(["-CA_UITEST_FIXTURE", "b16", "-CA_B16_SCREEN", "import-result"])
        Thread.sleep(forTimeInterval: isPad ? 20 : 8)
        guard wait(app, "addRecords.summary", 120) else { return }
        _ = gone(el(app, "addRecords.progress"), within: 180)
        Thread.sleep(forTimeInterval: 1)
        top(app)
        let make = app.buttons.matching(identifier: "addRecords.newPatientFromRecord").firstMatch
        guard scrollUntil(app, make, swipes: 8) else { miss("addRecords.newPatientFromRecord"); shot(app, "导入结果_未找到新建患者按钮"); return }
        shot(app, "导入结果_待归档_用这份病历新建患者")
        make.tap()
        guard wait(app, "record.newPatient.confirm", 60) else { return }
        Thread.sleep(forTimeInterval: 1)
        shotScroll(app, "用病历新建患者_确认身份", more: 1)
        let confirm = app.buttons.matching(identifier: "record.newPatient.confirm").firstMatch
        guard scrollUntil(app, confirm, swipes: 4) else { miss("record.newPatient.confirm"); return }
        confirm.tap()
        _ = gone(confirm, within: 30)
        Thread.sleep(forTimeInterval: 4)
        top(app)
        shotScroll(app, "其余住院自动归到同一患者", more: 2)
    }

    // MARK: B · model download / setup page

    @MainActor
    func testB_ModelSetup() {
        guard let app = demo() else { return }
        if !isPad { toSidebar(app) }
        guard tap(app, "settings.open", wait: 8) else { return }
        Thread.sleep(forTimeInterval: 2)
        let get = containing(app, "获取模型")
        if scrollUntil(app, get, swipes: 6) {
            get.tap()
            Thread.sleep(forTimeInterval: 3)
            shotScroll(app, "模型下载页", more: 2)
        } else { miss("获取模型") }
    }

    // MARK: C · iPad samples (also run on iPhone)

    @MainActor
    func testC_Samples() {
        guard isPad else { return }
        // b20: no sidebar walk here (the 边栏 swipe failed on the iPad runner and ended the test, run 50242113800);
        // the review card in landscape (side by side) and portrait (one column, A31).
        var app = start(["-CA_UITEST_FIXTURE", "b19"])
        if wait(app, "inbox.row.review.0", 45) {
            Thread.sleep(forTimeInterval: 1)
            shot(app, "iPad_待处理")
            let cr = containing(app, "肌酐")
            if cr.waitForExistence(timeout: 10) {
                cr.tap()
                if wait(app, "fix.card", 15) {
                    _ = el(app, "fix.original.highlight").waitForExistence(timeout: 15)
                    Thread.sleep(forTimeInterval: 2); shot(app, "iPad_核对卡_不一致_横屏")
                    XCUIDevice.shared.orientation = .portrait
                    Thread.sleep(forTimeInterval: 3); shot(app, "iPad_核对卡_不一致_竖屏")
                    XCUIDevice.shared.orientation = .landscapeLeft
                }
            }
        }
        app.terminate()
        app = start(["-CA_UITEST_FIXTURE", "b19", "-CA_B19_SCREEN", "patient"])
        if wait(app, "patient.identity.line", 40) { Thread.sleep(forTimeInterval: 1); shot(app, "iPad_患者详情") }
        app.terminate()
        app = start(["-CA_UITEST_FIXTURE", "b19", "-CA_B19_SCREEN", "document"])
        if wait(app, "detail.pending", 40) { Thread.sleep(forTimeInterval: 1); shot(app, "iPad_病历详情") }
        app.terminate()
        app = start(["-CA_UITEST_FIXTURE", "b16", "-CA_B16_SCREEN", "designer-diff"])
        if wait(app, "designer.changes.apply", 30) { Thread.sleep(forTimeInterval: 1); shot(app, "iPad_模板设计修改清单") }
        app.terminate()
        app = start(["-CA_UITEST_FIXTURE", "b17", "-CA_B17_SIM", "-CA_B17_AUTOSTART"])
        if tap(app, "extract.bar", wait: 60), wait(app, "extract.overall", 25) { Thread.sleep(forTimeInterval: 2); shot(app, "iPad_抽取进度") }
    }
}
