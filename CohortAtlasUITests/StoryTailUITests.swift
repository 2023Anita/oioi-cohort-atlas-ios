// OiOi Cohort Atlas · b8 guide video, tail only (multi-centre → freeze → export → model / evaluation → viewer phone).
// The full story (StoryWalkthroughUITests) ends on a UI-query timeout around step 56 on the CI runner, so this test
// builds the same "already curated" state quietly (no DEMOSTEP marks: project + space, master table, the four story
// documents extracted and high-confidence values confirmed, transfer table) and then records only the tail scenes,
// with the same DEMOSTEP ids / steps.jsonl / screenshots as the full story (work/demo/compose_v2.py TAIL=…).
// Recorded by .github/workflows/demo-video.yml with only=StoryTailUITests. Synthetic data only.

import XCTest

final class StoryTailUITests: XCTestCase {
    @MainActor
    func testStoryTail() throws {
        continueAfterFailure = true
        let s = StoryTail(test: self)
        s.run()
        XCTAssertTrue(s.reached.contains("export"), "export not reached")
        if !s.failures.isEmpty { print("DEMOSUMMARY failures: \(s.failures.joined(separator: " | "))") }
    }
}

@MainActor
final class StoryTail: Story {
    var quiet = true

    override func mark(_ id: String, _ caption: String) {
        if quiet { print("SETUP\t\(id)"); return }
        super.mark(id, caption)
    }

    override func run() {
        if isPad { XCUIDevice.shared.orientation = .landscapeLeft }
        app.launchArguments = ["-CA_UITEST", "-CA_STORY", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        // quiet setup: the state the full story has reached at its step 56
        quiet = true
        intro()
        newProject()
        departmentSpace()
        importTable()
        importDocuments()
        quickReview()
        importTransfers()
        print("SETUP\tdone failures=\(failures.count)")
        // recorded tail
        quiet = false
        openSection("sharing", "协作")
        secondCentre()
        freezeVersion()
        exportData()
        modelAndEvaluation()
        viewerPhone()
    }

    /// Open each story document in 核对 and confirm its high-confidence values (no marks).
    func quickReview() {
        openSection("review", "核对")
        for doc in ["C01-0001_胸水生化_文字版.pdf", "C01-0001_血清肿瘤标志物_文字版.pdf",
                    "C01-0001_出院记录_扫描件.pdf", "C01-0008_肿瘤标志物_手机照片.jpg"] {
            guard tap(doc, timeout: 5) else { fail("setup review \(doc)"); continue }
            if isPad { column = 0.88 }
            pause(short)
            if !tap("确认所有高置信度") {
                _ = scrollTo("确认所有高置信度", maxSwipes: 4)
                if !tap("确认所有高置信度") { fail("setup accept all \(doc)") }
            }
            pause(short)
            backToList()
            column = isPad ? 0.38 : 0.5
        }
        reached.insert("review")
    }

    /// 导入转科记录 from the overview menu (no marks).
    func importTransfers() {
        openSection("overview", "概览")
        guard openOverviewMenu() else { return }
        guard tap("导入转科记录") else { fail("transfer import item"); dismissMenu(); return }
        pause(short)
        _ = tap("选择文件", timeout: 6)
        pause(short)
        guard tapStoryFile("转科记录_合成.csv") else { return }
        pause(short)
        if !tap("导入", timeout: 4) { fail("transfer import run") }
        pause(short)
    }
}
