// App Store screenshots for build 12 (v5 step 1 UI: 今天 / 待处理 / 修正卡 / 患者深链 / bottom tab bar on iPhone).
// Branch asc-store only; manual workflow demo-video.yml with only=StoreShotsUITests and lang = zh-Hans / en / ja / de.
// Each screen starts from a fresh launch of the b15 fixture (synthetic demo project, 24 patients; DEMO-007 has a
// 胸水 LDH gap with a synthetic report, DEMO-011 a 胸水 ADA conflict) with -CA_SECTION, so one stuck screen never
// spoils the rest. Soft: a missing element is logged (STOREMISS) and the run goes on. Raw PNGs go to
// $DEMO_OUT/steps/<name>.png; captions and framing are added off-device. Synthetic data only.

import XCTest

final class StoreShotsUITests: XCTestCase {

    var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    var outDir: URL?
    var misses: [String] = []
    var lang = "zh-Hans"
    var locale = "zh_CN"
    let started = Date()

    @MainActor
    func testStoreShots() {
        continueAfterFailure = true
        let env = ProcessInfo.processInfo.environment
        lang = env["TOUR_LANG"].flatMap { $0.isEmpty ? nil : $0 } ?? "zh-Hans"
        locale = ["zh-Hans": "zh_CN", "en": "en_US", "ja": "ja_JP", "de": "de_DE", "zh-Hant": "zh_TW"][lang] ?? "zh_CN"
        if let d = env["DEMO_OUT"], !d.isEmpty {
            let u = URL(fileURLWithPath: d).appendingPathComponent("steps", isDirectory: true)
            try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
            outDir = u
        }
        if isPad { XCUIDevice.shared.orientation = .landscapeLeft }

        // 1. 今天 → 待处理 → 修正卡 (缺失 胸水 LDH, DEMO-007) → 去患者页 (banner + highlighted row).
        var app = start("today")
        if byId(app, "today.total").waitForExistence(timeout: 30) { settle(); shot(app, "01_today") } else { miss("today") }
        openInbox(app)
        if byId(app, "inbox.seg.all").waitForExistence(timeout: 12) { settle(); shot(app, "02_inbox") } else { miss("inbox") }
        if openLDHCard(app) {
            settle(); shot(app, "03_fixcard")
            if let p = hittable(app, "fix.openPatient") {
                p.tap()
                if byId(app, "patient.focus.banner").waitForExistence(timeout: 15) { settle(2); shot(app, "04_patient_focus") }
                else { miss("patient focus") }
            } else { miss("fix.openPatient") }
        }
        app.terminate()

        // 2. 冲突: the same item at one time with two values (DEMO-011 胸水 ADA) opened as a card.
        if timeLeft() {
            app = start("inbox")
            let seg = byId(app, "inbox.seg.conflict")
            if seg.waitForExistence(timeout: 20) {
                seg.tap(); sleep(1)
                let row = byId(app, "inbox.row.conflict.0")
                if row.waitForExistence(timeout: 8) {
                    row.tap()
                    if byId(app, "fix.position").waitForExistence(timeout: 10) { settle(); shot(app, "05_conflict") }
                    else { settle(); shot(app, "05_conflict_list") }
                } else { miss("conflict row") }
            } else { miss("conflict seg") }
            app.terminate()
        }

        // 3. 核对: a document's values beside the original page.
        if timeLeft() {
            app = start("review")
            sleep(4)
            if tapFirstRow(app) {
                settle(3); shot(app, "06_review")
                let pending = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "lab.row.")).firstMatch
                if pending.exists && pending.isHittable {
                    pending.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.2)).tap(); settle(2)
                    shot(app, "07_review_source")
                }
            }
            app.terminate()
        }

        // 4. 患者: list, then one patient's chronology.
        if timeLeft() {
            app = start("patients")
            sleep(4); shot(app, "08_patients")
            if tapFirstRow(app) { settle(3); shot(app, "09_patient_detail") }
            app.terminate()
        }

        // 5. Project and analysis screens, one launch each (priority order; stops when time runs short).
        for (s, name) in [("overview", "10_overview"), ("fields", "11_fields"), ("cohort", "12_cohort"), ("export", "13_export"),
                          ("missing", "14_missing"), ("qc", "15_qc"), ("documents", "16_documents"), ("versions", "17_versions")] {
            guard timeLeft() else { miss("time: skipped \(name)"); continue }
            app = start(s)
            sleep(5); shot(app, name)
            app.terminate()
        }
        finish()
    }

    // MARK: helpers

    @MainActor
    private func start(_ section: String) -> XCUIApplication {
        if isPad { XCUIDevice.shared.orientation = .landscapeLeft }
        return launch(lang, locale: locale, extra: ["-CA_UITEST_FIXTURE", "b15", "-CA_SECTION", section, "-CA_SCHEME", "light",
                                                     "-CA_UNDO_SECONDS", "45"])
    }

    /// 38 of the 45 minutes the workflow allows.
    private func timeLeft() -> Bool { Date().timeIntervalSince(started) < 38 * 60 }

    private func settle(_ s: UInt32 = 1) { sleep(s) }

    @MainActor
    private func openInbox(_ app: XCUIApplication) {
        let tab = byId(app, "tab.inbox")
        if tab.waitForExistence(timeout: 3) && tab.isHittable { tab.tap(); return }
        let cell = byId(app, "section.inbox")
        if cell.waitForExistence(timeout: 3) && cell.isHittable { cell.tap(); return }
        miss("inbox entry")
    }

    @MainActor
    private func hittable(_ app: XCUIApplication, _ id: String, timeout: TimeInterval = 8) -> XCUIElement? {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            for e in app.buttons.matching(identifier: id).allElementsBoundByIndex where e.exists && e.isHittable { return e }
            Thread.sleep(forTimeInterval: 0.3)
        } while Date() < deadline
        return nil
    }

    /// 待处理 → 缺失 → 胸水 LDH → DEMO-007 (same path as B15UITests).
    @MainActor
    private func openLDHCard(_ app: XCUIApplication) -> Bool {
        let seg = byId(app, "inbox.seg.missing")
        guard seg.waitForExistence(timeout: 10) else { miss("seg missing"); return false }
        seg.tap()
        let group = byId(app, "inbox.group.pf_ldh")
        guard scrollUntil(app, group, swipes: 12) else { miss("group pf_ldh"); return false }
        group.tap()
        let chip = byId(app, "inbox.chip.DEMO-007")
        guard scrollUntil(app, chip, swipes: 4) else { miss("chip DEMO-007"); return false }
        chip.tap()
        guard byId(app, "fix.position").waitForExistence(timeout: 10) else { miss("fix card"); return false }
        return true
    }

    @MainActor
    private func finish() {
        if !misses.isEmpty { print("STOREMISS \(misses.joined(separator: " | "))") }
    }

    @MainActor
    private func tapFirstRow(_ app: XCUIApplication) -> Bool {
        let minX: CGFloat = isPad ? 300 : 0
        guard let row = app.cells.allElementsBoundByIndex.prefix(40).first(where: { $0.isHittable && $0.frame.minX >= minX
            && $0.frame.height > 30 && !$0.identifier.hasPrefix("section.") }) else { miss("first row"); return false }
        row.tap()
        return true
    }

    @MainActor
    private func shot(_ app: XCUIApplication, _ name: String) {
        add(screenshot(app, "store_" + name))
        guard let outDir else { return }
        let s = XCUIScreen.main.screenshot()
        try? s.pngRepresentation.write(to: outDir.appendingPathComponent("\(name).png"))
        print("STORESHOT\t\(name)")
    }

    private func miss(_ what: String) {
        misses.append(what)
        print("STOREMISS\t\(what)")
    }
}
