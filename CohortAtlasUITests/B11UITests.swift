// b11 UI tests (iPhone + iPad in CI): the sidebar in four work-order groups (收集 · 整理 · 分析 · 发布, every
// section still there except 核对 / 缺失, folded into 待处理 in b20, 设置 at the end), the 下一步 board on the overview,
// review (b20: in 待处理 only, on the card) with the undo, and the
// global search. Fixture -CA_UITEST_FIXTURE b11 (synthetic). Screenshots are evidence only.

import XCTest

final class B11UITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    @MainActor var device: String { isPad ? "ipad" : "iphone" }
    let docName = "S01-0001_肝功能_合成.pdf"

    @MainActor private func start() -> XCUIApplication {
        launch("zh-Hans", locale: "zh_CN", extra: ["-CA_UITEST_FIXTURE", "b11", "-CA_UNDO_SECONDS", "45"])
    }

    @MainActor private func showSidebar(_ app: XCUIApplication) {
        if isPad {
            if !byId(app, "section.overview").waitForExistence(timeout: 5) { revealSidebar(app) }
        } else {
            toSidebar(app)
        }
    }

    @MainActor
    func testGroupedSidebar() {
        let app = start()
        showSidebar(app)
        let collect = byId(app, "sidebar.group.collect")
        XCTAssertTrue(collect.waitForExistence(timeout: 15), "收集 group header")
        XCTAssertTrue(byId(app, "sidebar.group.organize").exists, "整理 group header")
        XCTAssertTrue(containing(app, "收集").exists && containing(app, "整理").exists)
        add(screenshot(app, "b11_sidebar_\(device)"))
        // Every section is in the sidebar except 核对 / 缺失 (b20 A12: their work is in 待处理), and 设置 sits at the end.
        for id in ["overview", "inbox", "patients", "documents", "qc", "evaluation", "cohort", "fields", "versions", "export", "sharing"] {
            let cell = byId(app, "section.\(id)")
            XCTAssertTrue(scrollSidebarUntil(app, cell, isPad: isPad), "section \(id) in the grouped sidebar")
        }
        XCTAssertTrue(byId(app, "sidebar.group.analyze").exists, "分析 group header")
        XCTAssertTrue(byId(app, "sidebar.group.publish").exists || scrollSidebarUntil(app, byId(app, "sidebar.group.publish"), isPad: isPad), "发布 group header")
        XCTAssertTrue(scrollSidebarUntil(app, byId(app, "sidebar.settings"), isPad: isPad), "设置 row")
        XCTAssertFalse(byId(app, "section.review").exists, "b20 A12: no separate 核对 page in the sidebar")
        XCTAssertFalse(byId(app, "section.missing").exists, "b20 A12: no separate 缺失 page in the sidebar")
        add(screenshot(app, "b11_sidebar_\(device)_end"))
    }

    @MainActor
    func testNextStepBoard() {
        let app = start()
        if !isPad { toSidebar(app); byId(app, "section.overview").tap() }
        let board = byId(app, "next.board")
        XCTAssertTrue(scrollUntil(app, board), "下一步 board on the overview")
        // b20 (A11): one "待核对" number — a value and the lab row folded into it count once (the fixture's 3 pending
        // rows are 2 items in 待处理), the same number as the 待处理 badge.
        XCTAssertTrue(containing(app, "2 项等待核对").exists, "pending review count (same as 待处理)")
        XCTAssertTrue(byId(app, "next.missing").exists && byId(app, "next.export").exists, "missing + export items")
        XCTAssertTrue(containing(app, "还没有导出过").exists, "no export yet")
        XCTAssertTrue(byId(app, "checklist.toggle").exists || scrollUntil(app, byId(app, "checklist.toggle")), "上手清单 kept")
        for _ in 0..<4 { app.swipeDown(velocity: .fast) }
        add(screenshot(app, "b11_next_board_\(device)"))
        let review = app.buttons["next.review"]
        XCTAssertTrue(scrollUntil(app, review))
        review.tap()
        // b20 (A12): 去核对 opens 待处理 on its 待核对 segment (the one place where values are checked).
        XCTAssertTrue(byId(app, "inbox.row.review.0").waitForExistence(timeout: 15), "去核对 opens 待处理 · 待核对")
    }

    /// The hittable one of several elements with one identifier (the undo bar exists under the sheet too).
    @MainActor private func hittable(_ app: XCUIApplication, _ id: String, timeout: TimeInterval = 8) -> XCUIElement? {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            let all = app.descendants(matching: .any).matching(identifier: id).allElementsBoundByIndex
            if let e = all.first(where: { $0.isHittable }) { return e }
            Thread.sleep(forTimeInterval: 0.3)
        } while Date() < deadline
        return nil
    }

    @MainActor private func reviewCount(_ app: XCUIApplication) -> Int? {
        let seg = byId(app, "inbox.seg.review")
        return seg.exists ? Int(seg.label.filter(\.isNumber)) : nil
    }

    /// b20 (A1): values are checked in 待处理 only — a review row opens the card, 确认 then 撤销 puts the value back.
    @MainActor
    func testReviewWithUndo() {
        let app = start()
        let tab = byId(app, "tab.inbox")
        if tab.waitForExistence(timeout: 5) && tab.isHittable { tab.tap() } else { openSection(app, "inbox", isPad: isPad) }
        // 全部 lists 冲突 and 缺失 before 待核对; on an iPhone the review rows are below the fold — use the segment.
        let seg = byId(app, "inbox.seg.review")
        if seg.waitForExistence(timeout: 15) { seg.tap() }
        let row = byId(app, "inbox.row.review.0")
        XCTAssertTrue(row.waitForExistence(timeout: 20), "a value waiting in 待处理 · 待核对")
        let before = reviewCount(app)
        row.tap()
        XCTAssertTrue(byId(app, "fix.position").waitForExistence(timeout: 15), "修正卡 opened")
        guard let accept = hittable(app, "fix.accept", timeout: 15) else { return XCTFail("确认 on the card") }
        accept.tap()
        guard let undo = hittable(app, "undo.button", timeout: 25) else { return XCTFail("已确认 · 撤销 bar after 确认") }
        add(screenshot(app, "b11_review_undo_\(device)"))
        undo.tap()
        let close = byId(app, "fix.close")
        if close.waitForExistence(timeout: 5) && close.isHittable { close.tap() }
        Thread.sleep(forTimeInterval: 1.5)
        if let b = before {
            let deadline = Date().addingTimeInterval(10)
            while reviewCount(app) != b && Date() < deadline { Thread.sleep(forTimeInterval: 0.5) }
            XCTAssertEqual(reviewCount(app), b, "撤销 puts the value back into 待核对")
        }
        add(screenshot(app, "b11_review_after_undo_\(device)"))
    }

    @MainActor
    func testGlobalSearch() {
        let app = start()
        showSidebar(app)
        let field = app.searchFields["搜索研究编号、变量、文档"].exists ? app.searchFields["搜索研究编号、变量、文档"] : app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), "search field in the sidebar")
        field.tap()
        field.typeText("S01-0001")
        let patient = byId(app, "search.hit.patient.S01-0001")
        XCTAssertTrue(patient.waitForExistence(timeout: 10), "patient by research ID")
        let doc = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "search.hit.document.")).firstMatch
        XCTAssertTrue(doc.exists, "document by file name")
        add(screenshot(app, "b11_search_\(device)"))
        patient.tap()
        XCTAssertTrue(containing(app, "S01-0001").waitForExistence(timeout: 10), "opens the patient")
        add(screenshot(app, "b11_search_opened_\(device)"))
    }
}
