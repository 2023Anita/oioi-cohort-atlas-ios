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
    /// b29 fix (CI 51139335140): right after a slow launch the control existed but was not hittable yet (the page had
    /// not drawn: B27 one-tap, blank screen until t≈112 s), and on 患者 with its pinned search drawer (b29) it was not
    /// hittable either (B7 viewer). The old fallback then tapped the bar's first button, which was 更多 / 本页说明 (not a
    /// back button), and the sidebar never came. Now: wait for the control; if it stays covered, go to 今天 by the tab
    /// bar first and try again; the fallback taps only a real back button.
    @MainActor func toSidebar(_ app: XCUIApplication) {
        let hook = app.buttons["uitest.sidebar"]
        func waitHittable(_ seconds: TimeInterval) -> Bool {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end {
                if hook.exists && hook.isHittable { return true }
                Thread.sleep(forTimeInterval: 1)
            }
            return hook.exists && hook.isHittable
        }
        if hook.waitForExistence(timeout: 5) {
            var ok = waitHittable(20)
            if !ok {
                let today = app.buttons["tab.today"]
                print("TOSIDEBAR hook not hittable (frame \(hook.frame)); tab.today exists=\(today.exists)")
                if today.exists && today.isHittable { today.tap(); Thread.sleep(forTimeInterval: 1.5); ok = waitHittable(15) }
            }
            if ok {
                hook.tap()
                Thread.sleep(forTimeInterval: 1)
            } else if hook.exists {
                print("TOSIDEBAR hook still not hittable, tapping its point")
                hook.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                Thread.sleep(forTimeInterval: 1)
            }
        }
        for _ in 0..<4 {
            if app.buttons["projects.new"].exists && app.buttons["projects.new"].isHittable { return }
            var back = app.navigationBars.buttons["BackButton"]
            if !back.exists {
                // Only a button that is a back button: never 更多 (OverflowBarButtonItem), 本页说明 or settings.
                let first = app.navigationBars.buttons.element(boundBy: 0)
                guard first.exists, first.identifier.isEmpty || first.identifier == "BackButton" else { return }
                back = first
            }
            guard back.exists && back.isHittable else { return }
            back.tap()
            Thread.sleep(forTimeInterval: 1)
        }
    }

    /// The sidebar's own list. iPhone: the only list on screen. iPad: the leftmost narrow list (app.swipeUp would
    /// scroll the detail pane in the middle of the screen, never the sidebar; run 49197561314).
    @MainActor func sidebarList(_ app: XCUIApplication, isPad: Bool) -> XCUIElement {
        if !isPad { return app.collectionViews.firstMatch }
        let window = app.windows.firstMatch.frame
        var best: XCUIElement?
        for c in app.collectionViews.allElementsBoundByIndex where c.exists && c.frame.width > 0 && c.frame.width < window.width * 0.5 {
            if best == nil || c.frame.minX < best!.frame.minX { best = c }
        }
        return best ?? app.collectionViews.firstMatch
    }

    /// b11: the grouped sidebar is taller (group headers + pinned search field), so 协作 / 设置 need scrolling on
    /// iPad too. Scroll the sidebar list itself until the row is on screen.
    @MainActor func scrollSidebarUntil(_ app: XCUIApplication, _ e: XCUIElement, isPad: Bool, swipes: Int = 10) -> Bool {
        if e.waitForExistence(timeout: 3) && e.isHittable { return true }
        let list = sidebarList(app, isPad: isPad)
        guard list.exists else { return scrollUntil(app, e) }
        for _ in 0..<swipes {
            list.swipeUp(velocity: .slow)
            if e.exists && e.isHittable { return true }
        }
        return e.exists && e.isHittable
    }

    @MainActor func openSection(_ app: XCUIApplication, _ id: String, isPad: Bool) {
        let cell = app.descendants(matching: .any)["section.\(id)"]
        if !isPad { toSidebar(app) }
        if isPad && !cell.waitForExistence(timeout: 5) { revealSidebar(app) }
        // b11: the sidebar keeps its scroll position. Coming back from a lower section (协作) left 患者 under the
        // pinned search field: "hittable", but the tap landed on the bar (run 49197561314, B7 sync file). Start from
        // the top and scroll down to the row, so it always comes into view from below. (iPhone: the list is lazy,
        // so the last rows exist only after scrolling the list itself.)
        let list = sidebarList(app, isPad: isPad)
        if list.exists {
            for _ in 0..<4 { list.swipeDown(velocity: .fast) }
            Thread.sleep(forTimeInterval: 0.5)
        }
        if !scrollSidebarUntil(app, cell, isPad: isPad) {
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
