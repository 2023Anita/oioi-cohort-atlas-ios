// b11 UI tests (iPhone + iPad in CI): the sidebar in four work-order groups (收集 · 整理 · 分析 · 发布, every
// section still there, 设置 at the end), the 下一步 board on the overview, review with the 10-second undo, and the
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
        // Every section is still in the sidebar (none removed), and 设置 sits at the end.
        for id in ["overview", "patients", "documents", "review", "missing", "qc", "evaluation", "cohort", "fields", "versions", "export", "sharing"] {
            let cell = byId(app, "section.\(id)")
            XCTAssertTrue(scrollSidebarUntil(app, cell, isPad: isPad), "section \(id) in the grouped sidebar")
        }
        XCTAssertTrue(byId(app, "sidebar.group.analyze").exists, "分析 group header")
        XCTAssertTrue(byId(app, "sidebar.group.publish").exists || scrollSidebarUntil(app, byId(app, "sidebar.group.publish"), isPad: isPad), "发布 group header")
        XCTAssertTrue(scrollSidebarUntil(app, byId(app, "sidebar.settings"), isPad: isPad), "设置 row")
        add(screenshot(app, "b11_sidebar_\(device)_end"))
    }

    @MainActor
    func testNextStepBoard() {
        let app = start()
        if !isPad { toSidebar(app); byId(app, "section.overview").tap() }
        let board = byId(app, "next.board")
        XCTAssertTrue(scrollUntil(app, board), "下一步 board on the overview")
        XCTAssertTrue(containing(app, "3 项等待核对").exists, "pending review count")
        XCTAssertTrue(byId(app, "next.missing").exists && byId(app, "next.export").exists, "missing + export items")
        XCTAssertTrue(containing(app, "还没有导出过").exists, "no export yet")
        XCTAssertTrue(byId(app, "checklist.toggle").exists || scrollUntil(app, byId(app, "checklist.toggle")), "上手清单 kept")
        for _ in 0..<4 { app.swipeDown(velocity: .fast) }
        add(screenshot(app, "b11_next_board_\(device)"))
        let review = app.buttons["next.review"]
        XCTAssertTrue(scrollUntil(app, review))
        review.tap()
        XCTAssertTrue(containing(app, docName).waitForExistence(timeout: 10), "去核对 opens the review queue")
    }

    @MainActor
    func testReviewWithUndo() {
        let app = start()
        openSection(app, "review", isPad: isPad)
        let row = containing(app, docName)
        XCTAssertTrue(row.waitForExistence(timeout: 10), "document in the review queue")
        row.tap()
        // ALT has the lowest confidence, so it is the first value waiting.
        let pendingRow = byId(app, "lab.row.ALT.pending")
        XCTAssertTrue(pendingRow.waitForExistence(timeout: 15), "ALT waiting for review")
        let accept = pendingRow.buttons["lab.accept"]
        XCTAssertTrue(accept.exists, "确认 on the row")
        accept.tap()
        let undo = app.buttons["undo.button"]
        XCTAssertTrue(undo.waitForExistence(timeout: 5), "undo bar after 确认")
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: byId(app, "lab.row.ALT.pending"))
        waitForExpectations(timeout: 5)   // ALT left the waiting state because of the tap (nothing else confirms it)
        XCTAssertTrue(byId(app, "lab.row.AST.pending").exists || byId(app, "lab.row.ALB.pending").exists, "the others still wait")
        add(screenshot(app, "b11_review_undo_\(device)"))
        undo.tap()
        XCTAssertTrue(byId(app, "lab.row.ALT.pending").waitForExistence(timeout: 10), "撤销 puts ALT back to waiting")
        XCTAssertFalse(app.buttons["undo.button"].exists, "undo bar gone after 撤销")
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
