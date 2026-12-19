// b22 repeat run (demo-video.yml only=B22RepeatUITests; not in ci.yml): scenario ① of B22UITests — two uploads while
// the first model part hangs — four times in a row, each from a fresh launch. demo-video 50490365875 iPhone stopped at
// 快速结果 4/6 for > 2 min once (the model part kept counting, so the app was running); this run looks for that again
// and, for every round, writes the queue's inner state and the main-thread probe (B22MainProbe, extract.debug).
// Synthetic data only.

import XCTest

final class B22RepeatUITests: XCTestCase {
    override func setUp() { continueAfterFailure = true }

    @MainActor private func debugText(_ app: XCUIApplication) -> String {
        let e = byId(app, "extract.debug")
        return e.exists ? e.label : "(no extract.debug)"
    }

    @MainActor
    func testLateUploadFourTimes() {
        var misses: [String] = []
        for round in 1...4 {
            let app = launch("zh-Hans", locale: "zh_CN",
                             extra: ["-ca.model.timeoutFloor", "600", "-ca.model.timeoutCeiling", "600", "-CA_B18_HANG", "1",
                                     "-CA_UITEST_FIXTURE", "b22", "-CA_B17_SIM", "-CA_B17_AUTOSTART", "-CA_B22_SPLIT_ENQUEUE"])
            let bar = byId(app, "extract.bar")
            XCTAssertTrue(bar.waitForExistence(timeout: 60), "round \(round): extraction bar")
            bar.tap()
            XCTAssertTrue(byId(app, "extract.overall").waitForExistence(timeout: 25), "round \(round): detail sheet")
            let t0 = Date()
            _ = containing(app, "/6 份").waitForExistence(timeout: 90)
            // Poll every 10 s so a stuck line is caught with its state (not only at the end).
            var ok = false
            var trail: [String] = []
            while Date().timeIntervalSince(t0) < 180 {
                if containing(app, "快速结果 6/6 份").waitForExistence(timeout: 10) { ok = true; break }
                let q = containing(app, "快速结果").exists ? containing(app, "快速结果").label : "?"
                trail.append("\(Int(Date().timeIntervalSince(t0)))s \(q)")
            }
            let state = debugText(app)
            let line = "round \(round): \(ok ? "6/6" : "MISS") after \(Int(Date().timeIntervalSince(t0))) s | \(trail.joined(separator: ", ")) || \(state)"
            print("B22REPEAT [\(UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone")] " + line)
            let a = XCTAttachment(string: line); a.name = "b22_repeat_round\(round)"; a.lifetime = .keepAlways; add(a)
            if !ok {
                misses.append(line)
                add(screenshot(app, "b22_repeat_miss_round\(round)"))
            }
            app.terminate()
        }
        XCTAssertTrue(misses.isEmpty, misses.joined(separator: " ## "))
    }
}
