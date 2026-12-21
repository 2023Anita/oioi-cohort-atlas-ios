// b27 UI tests (iPhone; demo-video only=B27UITests for the screenshots the user looks at, and ci.yml ios-ui):
//  • 模板删除 — 模板库: a template of this device is deleted with a left swipe (asks first, then the undo bar); a built-in
//    example offers no delete. 新建项目: the chosen template is deleted with a left swipe, the choice falls back to 空白.
//    The project made from the deleted template keeps its variables and says the template was deleted.
//  • 一键抽取 — 今天 card and 病历 top: 一键抽取 4 份 (one more waits for a patient); while it runs the button is grey and
//    the card shows 第 n/4 份 with 取消抽取; after 取消 the rest is still 未抽取; the next tap reads the rest → 全部已抽取;
//    全部重新抽取… asks first (what happens to reviewed values) and runs again.
// b27 fixture (-CA_UITEST_FIXTURE b27). Synthetic data only.

import XCTest

final class B27UITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    /// The destructive button of the confirmation dialog (an action sheet on iPhone), not the swipe action behind it.
    @MainActor private func confirmDialogButton(_ app: XCUIApplication, _ label: String) -> XCUIElement? {
        for q in [app.sheets.buttons, app.alerts.buttons] {
            let b = q.matching(NSPredicate(format: "label == %@", label)).firstMatch
            if b.waitForExistence(timeout: 3) && b.isHittable { return b }
        }
        // iOS 26 may draw the dialog as a popover-like sheet: the lowest hittable button with this label.
        let all = app.buttons.matching(NSPredicate(format: "label == %@", label)).allElementsBoundByIndex.filter { $0.exists && $0.isHittable }
        return all.max { $0.frame.minY < $1.frame.minY }
    }

    @MainActor private func swipeDeleteButton(_ app: XCUIApplication, id: String) -> XCUIElement {
        let byIdent = app.buttons[id]
        if byIdent.waitForExistence(timeout: 3) { return byIdent }
        return app.buttons.matching(NSPredicate(format: "label == %@", "删除")).firstMatch
    }

    /// iPhone: the sidebar keeps its scroll position (openSection scrolled down to 变量目录 / 概览): back to the top,
    /// where 新建项目 and the projects are.
    @MainActor private func topOfSidebar(_ app: XCUIApplication) {
        let list = sidebarList(app, isPad: isPad)
        if list.exists { for _ in 0..<4 { list.swipeDown(velocity: .fast) } }
        Thread.sleep(forTimeInterval: 0.5)
    }

    /// Logs what 待处理 holds (b27.queue probe) and returns its 待核对 count.
    @discardableResult
    @MainActor private func logQueue(_ app: XCUIApplication, _ tag: String) -> Int? {
        let probe = byId(app, "b27.queue")
        let label = probe.waitForExistence(timeout: 3) ? probe.label : "(no probe)"
        print("B27QUEUE \(tag): " + label)
        guard let r = label.range(of: #"review=(\d+)"#, options: .regularExpression) else { return nil }
        return Int(label[r].dropFirst("review=".count))
    }

    // MARK: 模板删除

    @MainActor
    func testTemplateDeleteBySwipe() throws {
        try XCTSkipIf(isPad, "b27: iPhone only (iPad is not part of the gate)")
        let app = launch("zh-Hans", locale: "zh_CN", extra: ["-CA_UITEST_FIXTURE", "b27", "-CA_UNDO_SECONDS", "8"])

        // 变量目录 → 模板库.
        openSection(app, "fields", isPad: isPad)
        let menu = app.buttons["变量目录操作"]
        XCTAssertTrue(menu.waitForExistence(timeout: 15))
        menu.tap()
        let item = element(app, "模板库")
        if !item.waitForExistence(timeout: 8) { Thread.sleep(forTimeInterval: 2); menu.tap() }
        XCTAssertTrue(item.waitForExistence(timeout: 8)); Thread.sleep(forTimeInterval: 1)
        item.tap()
        let mine = app.staticTexts["合成心内科模板（可删除）"]
        XCTAssertTrue(scrollUntil(app, mine, swipes: 10), "my template listed")
        let hint = containing(app, "向左滑动")
        _ = scrollUntil(app, hint, swipes: 4)
        add(screenshot(app, "b27_01_template_library"))

        // A built-in example offers no delete.
        let builtIn = app.staticTexts["围术期 / 麻醉（通用）"]
        if builtIn.exists && builtIn.isHittable {
            builtIn.swipeLeft()
            XCTAssertFalse(app.buttons["templates.swipeDelete"].waitForExistence(timeout: 2), "built-in template cannot be deleted")
            builtIn.swipeRight()
        }

        // Left swipe → 删除 → the dialog → 删除.
        XCTAssertTrue(scrollUntil(app, mine, swipes: 6))
        mine.swipeLeft()
        let swipe = swipeDeleteButton(app, id: "templates.swipeDelete")
        XCTAssertTrue(swipe.waitForExistence(timeout: 5), "swipe action 删除")
        add(screenshot(app, "b27_02_template_library_swipe"))
        swipe.tap()
        XCTAssertTrue(containing(app, "删除模板“合成心内科模板（可删除）”").waitForExistence(timeout: 8), "asks first")
        XCTAssertTrue(containing(app, "不受影响").exists, "says projects made from it are not affected")
        add(screenshot(app, "b27_03_template_confirm"))
        let yes = confirmDialogButton(app, "删除")
        XCTAssertNotNil(yes, "dialog 删除")
        yes?.tap()
        XCTAssertTrue(mine.waitForNonExistence(timeout: 8), "row gone")
        XCTAssertTrue(byId(app, "undo.bar").waitForExistence(timeout: 5), "undo bar in the sheet")
        add(screenshot(app, "b27_04_template_deleted_undo"))
        XCTAssertTrue(byId(app, "undo.bar").waitForNonExistence(timeout: 20), "undo window closed → deleted")
        let done = app.buttons["完成"].firstMatch
        if done.waitForExistence(timeout: 3) { done.tap() } else { app.swipeDown(velocity: .fast) }

        // 新建项目: choose the other template, delete it with a left swipe → back to 空白.
        toSidebar(app)
        topOfSidebar(app)
        let newProject = app.buttons["projects.new"]
        if !newProject.waitForExistence(timeout: 8) { revealSidebar(app) }
        XCTAssertTrue(newProject.waitForExistence(timeout: 8))
        newProject.tap()
        let name = app.textFields["newProject.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        name.tap(); name.typeText("合成新项目")
        app.swipeUp(velocity: .slow)   // keyboard away (scrollDismissesKeyboard)
        let other = app.buttons.matching(NSPredicate(format: "label == %@", "合成随访模板（可删除）")).firstMatch
        XCTAssertTrue(scrollUntil(app, other, swipes: 8), "my template in the starting points")
        XCTAssertFalse(app.buttons["合成心内科模板（可删除）"].exists, "the deleted one is gone here too")
        other.tap()
        XCTAssertTrue(other.isSelected, "chosen")
        add(screenshot(app, "b27_05_newproject_chosen"))
        other.swipeLeft()
        let swipe2 = swipeDeleteButton(app, id: "newProject.template.swipeDelete")
        XCTAssertTrue(swipe2.waitForExistence(timeout: 5), "swipe action 删除 in 新建项目")
        add(screenshot(app, "b27_06_newproject_swipe"))
        swipe2.tap()
        XCTAssertTrue(containing(app, "删除模板“合成随访模板（可删除）”").waitForExistence(timeout: 8), "asks first")
        add(screenshot(app, "b27_07_newproject_confirm"))
        let yes2 = confirmDialogButton(app, "删除")
        XCTAssertNotNil(yes2)
        yes2?.tap()
        XCTAssertTrue(other.waitForNonExistence(timeout: 8), "row gone")
        let blank = byId(app, "newProject.template.empty")
        XCTAssertTrue(scrollUntil(app, blank, swipes: 4))
        XCTAssertTrue(blank.isSelected, "the choice falls back to 空白")
        add(screenshot(app, "b27_08_newproject_fallback"))
        Thread.sleep(forTimeInterval: 10)   // let the undo window close (the delete is carried out)
        app.buttons["newProject.cancel"].firstMatch.tap()

        // The project made from the deleted template is unchanged.
        toSidebar(app)
        topOfSidebar(app)
        let proj = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "合成队列（来自模板）")).firstMatch
        XCTAssertTrue(scrollSidebarUntil(app, proj, isPad: isPad), "project in the sidebar")
        proj.tap()
        Thread.sleep(forTimeInterval: 1)
        openSection(app, "fields", isPad: isPad)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "F[0-9]{3,6}")).firstMatch.waitForExistence(timeout: 10),
                      "its variables are still there")
        add(screenshot(app, "b27_09_project_fields_kept"))
        openSection(app, "overview", isPad: isPad)
        let settings = app.buttons["overview.projectSettings"]
        XCTAssertTrue(scrollUntil(app, settings))
        settings.tap()
        XCTAssertTrue(containing(app, "已从模板库删除").waitForExistence(timeout: 10), "project settings: template deleted, project not affected")
        add(screenshot(app, "b27_10_project_settings_deleted_template"))
    }

    // MARK: 一键抽取

    @MainActor private func card(_ app: XCUIApplication) -> XCUIElement {
        let c = byId(app, "oneTap.button")
        XCTAssertTrue(scrollUntil(app, c, swipes: 4), "一键抽取 button")
        return c
    }

    @MainActor
    func testOneTapExtract() throws {
        try XCTSkipIf(isPad, "b27: iPhone only (iPad is not part of the gate)")
        let app = launch("zh-Hans", locale: "zh_CN", extra: ["-CA_UITEST_FIXTURE", "b27", "-CA_B17_SIM", "-CA_B27_SLOW_PAGES", "1.2"])

        // 今天: 一键抽取 4 份, one more waits for a patient.
        openSection(app, "today", isPad: isPad)
        var button = card(app)
        XCTAssertTrue(button.label.contains("一键抽取 4 份"), "label: \(button.label)")
        XCTAssertTrue(button.isEnabled)
        XCTAssertTrue(byId(app, "oneTap.waiting").exists, "另有 1 份待归档")
        add(screenshot(app, "b27_11_today_onetap_pending"))

        // 病历: the same button at the top.
        openSection(app, "documents", isPad: isPad)
        XCTAssertTrue(byId(app, "oneTap.button").waitForExistence(timeout: 10), "button on 病历")
        add(screenshot(app, "b27_12_documents_onetap_pending"))

        // Run, see 第 n/4 份 with the button greyed out, then cancel.
        openSection(app, "today", isPad: isPad)
        button = card(app)
        button.tap()
        let progress = byId(app, "oneTap.progress")
        XCTAssertTrue(progress.waitForExistence(timeout: 15), "第 n/N 份")
        XCTAssertTrue(progress.label.contains("/4"), "progress: \(progress.label)")
        XCTAssertFalse(byId(app, "oneTap.button").isEnabled, "greyed out while it runs (no second run)")
        add(screenshot(app, "b27_13_progress"))
        let second = containing(app, "第 2/4 份")
        if second.waitForExistence(timeout: 40) { add(screenshot(app, "b27_14_progress_2of4")) }
        let cancel = byId(app, "oneTap.cancel")
        XCTAssertTrue(cancel.exists && cancel.isHittable)
        cancel.tap()
        XCTAssertTrue(progress.waitForNonExistence(timeout: 60), "run ends after 取消")
        button = card(app)
        XCTAssertTrue(button.isEnabled, "button back after 取消")
        let left = button.label
        XCTAssertTrue(left.contains("一键抽取") && !left.contains("4 份"), "fewer left after 取消: \(left)")
        add(screenshot(app, "b27_15_after_cancel"))

        // Read the rest → 全部已抽取.
        button.tap()
        let allDone = NSPredicate(format: "label CONTAINS %@", "全部已抽取")
        expectation(for: allDone, evaluatedWith: byId(app, "oneTap.button"))
        waitForExpectations(timeout: 240)
        XCTAssertFalse(byId(app, "oneTap.button").isEnabled, "全部已抽取 is not a button to press")
        _ = scrollUntil(app, byId(app, "oneTap.reextract"), swipes: 3)
        add(screenshot(app, "b27_16_all_extracted"))

        let reviewBefore = logQueue(app, "before re-extraction")
        // 全部重新抽取… asks first.
        byId(app, "oneTap.reextract").tap()
        XCTAssertTrue(containing(app, "重新抽取全部 4 份病历").waitForExistence(timeout: 8), "dialog")
        XCTAssertTrue(containing(app, "已确认、已修改的值不会被覆盖").exists, "says what happens to reviewed values")
        add(screenshot(app, "b27_17_reextract_confirm"))
        let go = try XCTUnwrap(confirmDialogButton(app, "重新抽取 4 份"), "重新抽取 4 份")
        go.tap()
        XCTAssertTrue(byId(app, "oneTap.progress").waitForExistence(timeout: 15), "re-extraction runs")
        add(screenshot(app, "b27_18_reextract_progress"))
        expectation(for: allDone, evaluatedWith: byId(app, "oneTap.button"))
        waitForExpectations(timeout: 240)
        add(screenshot(app, "b27_19_reextract_done"))
        let reviewAfter = logQueue(app, "after re-extraction")
        XCTAssertNotNil(reviewBefore)
        XCTAssertEqual(reviewAfter, reviewBefore, "全部重新抽取 of the same records adds no 待核对 item")
        openSection(app, "documents", isPad: isPad)
        XCTAssertTrue(byId(app, "oneTap.button").waitForExistence(timeout: 10))
        add(screenshot(app, "b27_20_documents_all_extracted"))
    }
}
