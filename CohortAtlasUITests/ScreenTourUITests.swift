// b8 polish: a screenshot tour of every screen, used to inspect the UI in one language / appearance / text size per
// run (manual workflow demo-video.yml with only=ScreenTourUITests; the simulator's appearance and text size are set
// by the workflow, the language by TOUR_LANG). Writes PNGs to $DEMO_OUT/steps. Soft: a missing element is logged
// and the tour goes on. The app runs with -CA_UITEST (in-memory database). Synthetic data only.

import XCTest

final class ScreenTourUITests: XCTestCase {

    var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    var n = 0
    var outDir: URL?
    var misses: [String] = []

    @MainActor
    func testScreenTour() {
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

        // 1. First run, empty start: empty states.
        var app = launch(lang, locale: locale)
        if app.switches["intro.ack"].waitForExistence(timeout: 30) {
            shot(app, "intro")
            app.swipeUp(velocity: .slow); shot(app, "intro_bottom")
            let ack = app.switches["intro.ack"]
            ack.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
            if (ack.value as? String) != "1" { ack.tap() }
            app.buttons["intro.startEmpty"].tap()
            sleep(2)
            shot(app, "empty_home")
            let newProject = app.buttons["projects.new"]
            if !newProject.waitForExistence(timeout: 5) { revealSidebar(app) }
            if newProject.waitForExistence(timeout: 5) {
                newProject.tap(); sleep(2); shot(app, "new_project")
                app.swipeUp(velocity: .slow); shot(app, "new_project_templates")
                let cancel = app.buttons["newProject.cancel"]
                if cancel.exists { cancel.tap() } else { app.swipeDown(velocity: .fast) }
            } else { miss("projects.new") }
        } else { miss("intro") }
        app.terminate()

        // 2. Demo project: every section, first row's detail.
        app = launch(lang, locale: locale)
        let ack = app.switches["intro.ack"]
        guard ack.waitForExistence(timeout: 30) else { miss("intro 2"); return }
        ack.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        if (ack.value as? String) != "1" { ack.tap() }
        let demo = app.buttons["intro.startDemo"]
        guard demo.waitForExistence(timeout: 5) else { miss("intro.startDemo"); return }
        demo.tap()
        sleep(4)
        if !isPad { toSidebar(app); shot(app, "sidebar") }
        for s in ["overview", "patients", "fields", "missing", "documents", "review", "qc", "cohort", "versions",
                  "export", "evaluation", "sharing"] {
            visit(app, s)
        }
        // Settings and model setup.
        if !isPad { toSidebar(app) }
        let gear = app.buttons["settings.open"]
        if gear.waitForExistence(timeout: 5) {
            gear.tap(); sleep(2); shot(app, "settings")
            app.swipeUp(velocity: .slow); shot(app, "settings_2")
            app.swipeUp(velocity: .slow); shot(app, "settings_3")
            let model = app.buttons["settings.modelSetup"]
            if model.exists && model.isHittable {
                model.tap(); sleep(2); shot(app, "model_setup")
                app.swipeUp(velocity: .slow); shot(app, "model_setup_2")
            }
        } else { miss("settings.open") }
        app.terminate()

        // 3. Joined a department space as 录入 (fixture): the 协作 page with members.
        app = launch(lang, locale: locale, extra: ["-CA_UITEST_FIXTURE", "editor"])
        sleep(4)
        visit(app, "sharing", prefix: "space_")
        visit(app, "patients", prefix: "space_", detail: false)
        if !misses.isEmpty { print("TOURMISS \(misses.joined(separator: " | "))") }
    }

    @MainActor
    private func visit(_ app: XCUIApplication, _ id: String, prefix: String = "", detail: Bool = true) {
        let cell = app.descendants(matching: .any)["section.\(id)"]
        if !isPad { toSidebar(app) }
        if !cell.waitForExistence(timeout: 4) && isPad { revealSidebar(app) }
        if !isPad && !cell.exists {
            let list = app.collectionViews.firstMatch
            for _ in 0..<8 { list.swipeUp(velocity: .slow); if cell.exists && cell.isHittable { break } }
        }
        if cell.exists && !cell.isHittable { for _ in 0..<4 { app.swipeUp(velocity: .slow); if cell.isHittable { break } } }
        guard cell.exists && cell.isHittable else { miss("section \(id)"); return }
        cell.tap()
        sleep(2)
        shot(app, prefix + id)
        app.swipeUp(velocity: .slow); sleep(1)
        shot(app, prefix + id + "_2")
        guard detail, ["patients", "fields", "missing", "documents", "review", "qc"].contains(id) else { return }
        for _ in 0..<2 { app.swipeDown(velocity: .fast) }
        // First row of the section's own list (iPad: right of the sidebar).
        let cells = app.cells.allElementsBoundByIndex.prefix(40)
        let minX: CGFloat = isPad ? 300 : 0
        guard let row = cells.first(where: { $0.isHittable && $0.frame.minX >= minX && $0.frame.height > 30
                                             && !$0.identifier.hasPrefix("section.") }) else { miss("row in \(id)"); return }
        row.tap()
        sleep(2)
        shot(app, prefix + id + "_detail")
        app.swipeUp(velocity: .slow); sleep(1)
        shot(app, prefix + id + "_detail_2")
        if !isPad {
            let back = app.navigationBars.buttons.element(boundBy: 0)
            if back.exists && back.isHittable { back.tap() }
        }
    }

    @MainActor
    private func shot(_ app: XCUIApplication, _ name: String) {
        n += 1
        let a = screenshot(app, String(format: "%02d_%@", n, name))
        add(a)
        guard let outDir else { return }
        let shot = XCUIScreen.main.screenshot()
        try? shot.pngRepresentation.write(to: outDir.appendingPathComponent(String(format: "%02d_%@.png", n, name)))
    }

    private func miss(_ what: String) {
        misses.append(what)
        print("TOURMISS\t\(n)\t\(what)")
    }
}
