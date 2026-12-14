// App Store screenshots (branch asc-store only; manual workflow demo-video.yml with only=StoreShotsUITests and
// lang = zh-Hans / en / ja / de). A short curated set per language: the demo project (synthetic, 24 patients) and the
// b11 fixture (one synthetic lab report waiting for review, original page beside the values). Soft: a missing
// element is logged (STOREMISS) and the run goes on. Writes PNGs to $DEMO_OUT/steps. Synthetic data only.

import XCTest

final class StoreShotsUITests: XCTestCase {

    var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    var outDir: URL?
    var misses: [String] = []

    @MainActor
    func testStoreShots() {
        continueAfterFailure = true
        let env = ProcessInfo.processInfo.environment
        let lang = env["TOUR_LANG"].flatMap { $0.isEmpty ? nil : $0 } ?? "zh-Hans"
        let locale = ["zh-Hans": "zh_CN", "en": "en_US", "ja": "ja_JP", "de": "de_DE", "zh-Hant": "zh_TW"][lang] ?? "zh_CN"
        if let d = env["DEMO_OUT"], !d.isEmpty {
            let u = URL(fileURLWithPath: d).appendingPathComponent("steps", isDirectory: true)
            try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
            outDir = u
        }
        if isPad { XCUIDevice.shared.orientation = .landscapeLeft }

        // 1. Review: the b11 fixture's synthetic lab report, original page beside the values waiting for review.
        var app = launch(lang, locale: locale, extra: ["-CA_UITEST_FIXTURE", "b11", "-CA_UNDO_SECONDS", "45"])
        sleep(4)
        if open(app, "overview") {
            for _ in 0..<3 { app.swipeDown(velocity: .fast) }
            sleep(1); shot(app, "B_overview_board")
        }
        if open(app, "review") {
            sleep(2)
            let s01 = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "S01-0001")).firstMatch
            let minX: CGFloat = isPad ? 300 : 0
            var row: XCUIElement? = (s01.waitForExistence(timeout: 6) && s01.isHittable) ? s01 : nil
            if row == nil {
                row = app.cells.allElementsBoundByIndex.prefix(30).first(where: { $0.isHittable && $0.frame.minX >= minX
                    && $0.frame.height > 30 && !$0.identifier.hasPrefix("section.") })
            }
            if let row {
                row.tap(); sleep(3)
                shot(app, "A_review")
                let pending = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "lab.row.")).firstMatch
                if pending.exists && pending.isHittable {
                    pending.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.2)).tap(); sleep(2)
                    shot(app, "A_review_source")
                }
            } else { miss("review row") }
        }
        app.terminate()

        // 2. Demo project (synthetic): overview, patients, patient detail, missing data, QC, variables, versions, export.
        app = launch(lang, locale: locale)
        let ack = app.switches["intro.ack"]
        guard ack.waitForExistence(timeout: 30) else { miss("intro"); finish(); return }
        shot(app, "Z_intro")
        ack.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        if (ack.value as? String) != "1" { ack.tap() }
        let demo = app.buttons["intro.startDemo"]
        guard demo.waitForExistence(timeout: 5) else { miss("intro.startDemo"); finish(); return }
        demo.tap()
        sleep(4)
        if open(app, "overview") { sleep(1); shot(app, "C_overview") }
        if open(app, "patients") {
            sleep(1); shot(app, "D_patients")
            if tapFirstRow(app) { sleep(2); shot(app, "D_patient_detail"); app.swipeUp(velocity: .slow); sleep(1); shot(app, "D_patient_detail_2") }
        }
        for s in ["missing", "qc", "fields", "cohort", "versions", "export"] {
            if open(app, s) { sleep(2); shot(app, "E_" + s) }
        }
        app.terminate()
        finish()
    }

    @MainActor
    private func finish() {
        if !misses.isEmpty { print("STOREMISS \(misses.joined(separator: " | "))") }
    }

    /// Section in the sidebar (iPhone: back to the sidebar first; iPad: the sidebar stays visible in landscape).
    @MainActor
    private func open(_ app: XCUIApplication, _ id: String) -> Bool {
        let cell = app.descendants(matching: .any)["section.\(id)"]
        if !isPad { toSidebar(app) }
        if isPad && !cell.waitForExistence(timeout: 4) { revealSidebar(app) }
        let list = sidebarList(app, isPad: isPad)
        if list.exists { for _ in 0..<3 { list.swipeDown(velocity: .fast) } }
        if !scrollSidebarUntil(app, cell, isPad: isPad) {
            for _ in 0..<4 { app.swipeDown(velocity: .slow); if cell.exists && cell.isHittable { break } }
        }
        guard cell.exists && cell.isHittable else { miss("section \(id)"); return false }
        cell.tap()
        return true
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
    }

    private func miss(_ what: String) {
        misses.append(what)
        print("STOREMISS\t\(what)")
    }
}
