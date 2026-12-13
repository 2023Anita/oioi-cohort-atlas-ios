// Shared XCUITest helpers (P1UITests, B7UITests). Synthetic data only; the app runs with -CA_UITEST.

import XCTest

extension XCTestCase {
    @MainActor
    func launch(_ lang: String, locale: String, extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-CA_UITEST", "-AppleLanguages", "(\(lang))", "-AppleLocale", locale] + extra
        app.launch()
        return app
    }

    @MainActor func element(_ app: XCUIApplication, _ label: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    @MainActor func containing(_ app: XCUIApplication, _ text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    @MainActor func byId(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id]
    }

    @MainActor func scrollUntil(_ app: XCUIApplication, _ e: XCUIElement, swipes: Int = 8) -> Bool {
        if e.waitForExistence(timeout: 5) && e.isHittable { return true }
        for _ in 0..<swipes {
            app.swipeUp(velocity: .slow)
            if e.exists && e.isHittable { return true }
        }
        return e.exists && e.isHittable
    }

    @MainActor func revealSidebar(_ app: XCUIApplication) {
        for _ in 0..<3 {
            // Never the sidebar's own gear button: tapping it opened the settings sheet on iPhone and left it on
            // top, so the later swipes scrolled the sheet instead of the sidebar (b7 "section sharing" failures).
            let back = app.navigationBars.buttons.element(boundBy: 0)
            guard back.exists && back.isHittable, back.identifier != "settings.open" else { break }
            back.tap()
        }
    }

    /// iPhone: back to the sidebar root. The app's test-only control clears the section selection (the same
    /// state change as the back button); the bar's back button is the fallback.
    @MainActor func toSidebar(_ app: XCUIApplication) {
        let hook = app.buttons["uitest.sidebar"]
        if hook.waitForExistence(timeout: 2) && hook.isHittable {
            hook.tap()
            Thread.sleep(forTimeInterval: 1)
        }
        for _ in 0..<4 {
            if app.buttons["projects.new"].exists && app.buttons["projects.new"].isHittable { return }
            let back = app.navigationBars.buttons["BackButton"].exists ? app.navigationBars.buttons["BackButton"]
                                                                         : app.navigationBars.buttons.element(boundBy: 0)
            guard back.exists && back.isHittable, back.identifier != "settings.open" else { return }
            back.tap()
            Thread.sleep(forTimeInterval: 1)
        }
    }

    @MainActor func openSection(_ app: XCUIApplication, _ id: String, isPad: Bool) {
        let cell = app.descendants(matching: .any)["section.\(id)"]
        if !isPad { toSidebar(app) }
        if isPad && !cell.waitForExistence(timeout: 5) { revealSidebar(app) }
        // iPhone: the sidebar list is lazy, so the last rows (协作) exist only after scrolling the list itself.
        let list = app.collectionViews.firstMatch
        if !isPad && !cell.exists && list.exists {
            for _ in 0..<8 { list.swipeUp(velocity: .slow); if cell.exists && cell.isHittable { break } }
        }
        if !scrollUntil(app, cell) {
            // The section list sits below the projects; scroll back up once in case we overshot.
            for _ in 0..<4 { app.swipeDown(velocity: .slow); if cell.exists && cell.isHittable { break } }
        }
        XCTAssertTrue(cell.exists && cell.isHittable, "section \(id) in sidebar")
        cell.tap()
    }

    @MainActor func screenshot(_ app: XCUIApplication, _ name: String) -> XCTAttachment {
        // Screenshots are evidence only. On the CI simulator a screenshot request can time out after every assertion
        // of the test has passed (8ce72cb, iPhone, cohort search); that must not fail the test.
        let options = XCTExpectedFailure.Options()
        options.isStrict = false
        let shot = XCTExpectFailure("CI simulator screenshot may time out", options: options) { app.screenshot() }
        let a = XCTAttachment(screenshot: shot)
        a.name = name; a.lifetime = .keepAlways
        return a
    }
}
