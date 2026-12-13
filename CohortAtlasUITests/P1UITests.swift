// P1 + P2 UI smoke tests on simulators (b6), run by CI on an iPhone and an iPad: launch in the 5 UI languages;
// create a project from the 围术期 / 麻醉 template through the screens; open the variable catalog menu (new
// variable editor, template library, synonym table, Codebook export); create a department space and an invite.
// The app starts with -CA_UITEST: fresh in-memory database, first-run screen, system language from the
// command line. Synthetic data only; nothing leaves the simulator.

import XCTest

final class P1UITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor
    func launch(_ lang: String, locale: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-CA_UITEST", "-AppleLanguages", "(\(lang))", "-AppleLocale", locale]
        app.launch()
        return app
    }

    @MainActor
    func testLaunchesInFiveLanguages() {
        let cases: [(String, String, String)] = [
            ("zh-Hans", "zh_CN", "看演示（合成数据）"),
            ("en", "en_US", "Try the demo (synthetic)"),
            ("ja", "ja_JP", "デモを見る（合成データ）"),
            ("de", "de_DE", "Demo ansehen (synthetisch)"),
            ("zh-Hant", "zh_TW", "看演示（合成數據）"),
        ]
        for (lang, locale, demo) in cases {
            let app = launch(lang, locale: locale)
            let button = app.buttons[demo]
            XCTAssertTrue(button.waitForExistence(timeout: 30), "\(lang): first-run screen shows “\(demo)”")
            add(screenshot(app, "launch_\(lang)"))
            app.terminate()
        }
    }

    @MainActor
    func testPerioperativeProjectCatalogAndSpaceFlow() {
        let app = launch("zh-Hans", locale: "zh_CN")
        let isPad = UIDevice.current.userInterfaceIdiom == .pad

        // First run: acknowledge, start empty.
        let ack = app.switches["intro.ack"]
        XCTAssertTrue(ack.waitForExistence(timeout: 30))
        ack.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        if (ack.value as? String) != "1" { ack.tap() }
        app.buttons["intro.startEmpty"].tap()

        // New project from the perioperative template.
        let newProject = app.buttons["projects.new"]
        if !newProject.waitForExistence(timeout: 10) { revealSidebar(app) }
        XCTAssertTrue(newProject.waitForExistence(timeout: 10), "sidebar shows New project")
        newProject.tap()
        let name = app.textFields["newProject.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        name.tap(); name.typeText("UI 围术期测试")
        let template = element(app, "围术期 / 麻醉（通用）")
        XCTAssertTrue(scrollUntil(app, template), "perioperative template listed")
        template.tap()
        app.buttons["newProject.create"].tap()
        add(screenshot(app, "project_created"))

        // Variable catalog: 27 template variables, menu actions.
        openSection(app, "fields", isPad: isPad)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "F[0-9]{3,6}")).firstMatch.waitForExistence(timeout: 10),
                      "catalog lists template variables with Field IDs")
        let menu = app.buttons["变量目录操作"]
        XCTAssertTrue(menu.waitForExistence(timeout: 10))
        menu.tap()
        for item in ["新建变量", "模板库", "同义词表", "导出 Codebook（变量说明页）"] {
            XCTAssertTrue(element(app, item).waitForExistence(timeout: 5), "menu item \(item)")
        }
        element(app, "导出 Codebook（变量说明页）").tap()
        let share = app.descendants(matching: .any)["catalog.codebookShare"]
        if !share.waitForExistence(timeout: 10) { app.swipeDown(velocity: .slow) }
        XCTAssertTrue(share.waitForExistence(timeout: 10), "codebook zip ready to share (top of the catalog)")
        menu.tap()
        element(app, "新建变量").tap()
        XCTAssertTrue(app.navigationBars.firstMatch.waitForExistence(timeout: 5))
        add(screenshot(app, "field_editor"))
        let cancel = app.buttons["取消"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 5)); cancel.tap()
        menu.tap()
        element(app, "模板库").tap()
        XCTAssertTrue(element(app, "围术期 / 麻醉（通用）").waitForExistence(timeout: 5), "template library lists bundled templates")
        add(screenshot(app, "template_library"))
        let done = app.buttons["完成"]
        if done.waitForExistence(timeout: 3) { done.tap() } else { app.swipeDown(velocity: .fast) }

        // Sharing: create a department space, make an invite (QR + code).
        openSection(app, "sharing", isPad: isPad)
        let create = app.buttons["sharing.create"]
        XCTAssertTrue(scrollUntil(app, create), "create space button")
        create.tap()
        let hospital = app.textFields["space.hospital"]
        XCTAssertTrue(hospital.waitForExistence(timeout: 5))
        hospital.tap(); hospital.typeText("合成医院")
        let dept = app.textFields["space.department"]
        dept.tap(); dept.typeText("麻醉科")
        app.buttons["space.createConfirm"].tap()
        let invite = app.buttons["sharing.invite"]
        XCTAssertTrue(scrollUntil(app, invite), "owner can invite")
        invite.tap()
        let make = app.buttons["invite.make"]
        XCTAssertTrue(make.waitForExistence(timeout: 5)); make.tap()
        XCTAssertTrue(app.staticTexts["invite.code"].waitForExistence(timeout: 5), "invite code shown")
        add(screenshot(app, "invite"))
    }

    // MARK: helpers

    @MainActor func element(_ app: XCUIApplication, _ label: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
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
            let back = app.navigationBars.buttons.element(boundBy: 0)
            if back.exists && back.isHittable { back.tap() } else { break }
        }
    }

    @MainActor func goBack(_ app: XCUIApplication) {
        let back = app.navigationBars.buttons.element(boundBy: 0)
        if back.waitForExistence(timeout: 3) && back.isHittable { back.tap() }
    }

    /// iPhone: pop until the sidebar root is on screen (its rows stay in the hierarchy behind pushed pages).
    @MainActor func toSidebar(_ app: XCUIApplication) {
        for _ in 0..<5 {
            if app.buttons["projects.new"].exists && app.buttons["projects.new"].isHittable { return }
            let back = app.navigationBars.buttons.element(boundBy: 0)
            guard back.exists && back.isHittable else { return }
            back.tap()
            Thread.sleep(forTimeInterval: 1)
        }
    }

    @MainActor func openSection(_ app: XCUIApplication, _ id: String, isPad: Bool) {
        let cell = app.descendants(matching: .any)["section.\(id)"]
        if !isPad { toSidebar(app) }
        if !cell.waitForExistence(timeout: 5) { revealSidebar(app) }
        XCTAssertTrue(scrollUntil(app, cell), "section \(id) in sidebar")
        cell.tap()
    }

    @MainActor func screenshot(_ app: XCUIApplication, _ name: String) -> XCTAttachment {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name; a.lifetime = .keepAlways
        return a
    }
}
