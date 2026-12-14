// b10 UI tests (iPhone + iPad in CI): the three welcome pages (-CA_WELCOME starts on page 1; other UI tests
// start on the notices page as before), the 上手清单 card, the 添加病历 sheet with its three sources, and the
// 待归档 inbox with a suggestion from a research ID in a file name. Fixture -CA_UITEST_FIXTURE b10 (synthetic).
// Screenshots are evidence only.

import XCTest

final class B10UITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    @MainActor
    func testWelcomePages() {
        let app = launch("zh-Hans", locale: "zh_CN", extra: ["-CA_WELCOME"])
        let next = app.buttons["welcome.next"]
        XCTAssertTrue(next.waitForExistence(timeout: 30), "welcome page 1")
        XCTAssertTrue(containing(app, "不是诊断工具").exists, "page 1 says what it is not")
        add(screenshot(app, "b10_welcome_1"))
        next.tap()
        XCTAssertTrue(containing(app, "一条主线").waitForExistence(timeout: 10), "page 2: main line")
        add(screenshot(app, "b10_welcome_2"))
        app.buttons["welcome.next"].tap()
        let ack = app.switches["intro.ack"]
        XCTAssertTrue(ack.waitForExistence(timeout: 10), "page 3: notices and acknowledgement")
        XCTAssertTrue(app.buttons["intro.startDemo"].exists && app.buttons["intro.startEmpty"].exists, "demo or new project")
        add(screenshot(app, "b10_welcome_3"))
    }

    @MainActor
    func testChecklistAddRecordsAndInbox() {
        let app = launch("zh-Hans", locale: "zh_CN", extra: ["-CA_UITEST_FIXTURE", "b10"])
        let toggle = app.buttons["checklist.toggle"]
        XCTAssertTrue(scrollUntil(app, toggle), "上手清单 on the overview")
        XCTAssertTrue(app.buttons["checklist.step.extraction"].exists, "steps listed")
        add(screenshot(app, "b10_checklist"))

        for _ in 0..<4 { app.swipeDown(velocity: .fast) }
        let addButton = app.buttons["overview.addRecords"]
        XCTAssertTrue(scrollUntil(app, addButton), "添加病历 on the overview")
        addButton.tap()
        XCTAssertTrue(app.buttons["addRecords.files"].waitForExistence(timeout: 10), "sources: files")
        XCTAssertTrue(byId(app, "addRecords.photos").exists, "sources: photo library")
        XCTAssertTrue(byId(app, "addRecords.scan").exists, "sources: scan")
        self.add(screenshot(app, "b10_add_records"))
        app.buttons["addRecords.cancel"].tap()

        openSection(app, "documents", isPad: isPad)
        let inbox = app.buttons["documents.inbox"]
        XCTAssertTrue(scrollUntil(app, inbox), "待归档 row in documents")
        inbox.tap()
        XCTAssertTrue(containing(app, "IMG_0001.HEIC").waitForExistence(timeout: 10), "inbox lists unassigned records")
        XCTAssertTrue(containing(app, "建议：S01-0002").exists, "suggestion from the research ID in the file name")
        app.buttons["inbox.selectAll"].tap()
        XCTAssertTrue(app.buttons["inbox.applySuggestions"].waitForExistence(timeout: 5), "assign as suggested")
        self.add(screenshot(app, "b10_inbox"))
        app.buttons["inbox.applySuggestions"].tap()
        XCTAssertTrue(containing(app, "IMG_0002.HEIC").waitForExistence(timeout: 5), "unrecognised records stay in the inbox")
        // The documents list under the sheet still names the assigned file (run 49197561314), so check the inbox's
        // own signs: the suggestion line and the 按建议归属 button are gone once it is assigned.
        let suggestionLine = containing(app, "建议：S01-0002")
        var gone = false
        for _ in 0..<10 {
            if !suggestionLine.exists && !app.buttons["inbox.applySuggestions"].exists { gone = true; break }
            Thread.sleep(forTimeInterval: 0.5)
        }
        XCTAssertTrue(gone, "suggested record assigned (left the inbox)")
        app.buttons["inbox.done"].tap()
    }
}
