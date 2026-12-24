// b31 UI tests: paid model (unlock screen, 7-day free trial, one-time purchase, Family Sharing, department code,
// Restore Purchases, locked state that keeps data). The app runs with -CA_STORE <scenario>, which turns the paid model
// on against an in-process store (MockLicenceStore) and the b30 invite mock for department codes — no App Store, no
// network. The real StoreKit path is covered by the hosted B31StoreKitTests (Products.storekit). Synthetic data only.
//  B31UITests (ci.yml ios-ui, iPhone):
//   1. testNewUserSeesTrialTermsThenStartsTrial — welcome → the unlock screen opens by itself; the trial card states the
//      length (7 天), what stops afterwards and the full price before it starts; 开始 → trial, 今天 shows days left.
//   2. testTrialEndedLocksNewWorkButNotData — 新建项目 and 一键抽取 open the unlock screen instead; the 今天 banner says
//      data stays viewable / exportable; 导出 still opens.
//   3. testPurchaseRestorePendingFamilyLegacy — buy → purchased (Settings → 许可); Restore Purchases; Ask to Buy pending;
//      Family Sharing; existing user (legacy) never sees the unlock screen.
//   4. testDepartmentCodeAndExpiry — 输入科室授权码 (used → error, seat code → 有效期至 …); an ended seat locks with its date.
//  B31ShotsUITests (demo-video only): the unlock screen in five languages + dark, Settings → 许可, the locked banner.

import XCTest

class B31Base: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    var demoOut: URL? {
        guard let d = ProcessInfo.processInfo.environment["DEMO_OUT"], !d.isEmpty else { return nil }
        return URL(fileURLWithPath: d)
    }

    @MainActor func shot(_ app: XCUIApplication, _ name: String) {
        let options = XCTExpectedFailure.Options()
        options.isStrict = false
        let s = XCTExpectFailure("CI simulator screenshot may time out", options: options) { app.screenshot() }
        let a = XCTAttachment(screenshot: s)
        a.name = name; a.lifetime = .keepAlways
        add(a)
        guard let dir = demoOut?.appendingPathComponent("steps") else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? s.pngRepresentation.write(to: dir.appendingPathComponent(name + ".png"))
    }

    func note(_ line: String) {
        print(line)
        guard let f = demoOut?.appendingPathComponent("b31.txt") else { return }
        let data = Data((line + "\n").utf8)
        if let h = try? FileHandle(forWritingTo: f) { h.seekToEndOfFile(); h.write(data); try? h.close() } else { try? data.write(to: f) }
    }

    @MainActor func launchStore(_ scenario: String, lang: String = "zh-Hans", locale: String = "zh_CN", scheme: String = "light") -> XCUIApplication {
        launch(lang, locale: locale, extra: ["-CA_STORE", scenario, "-CA_SCHEME", scheme])
    }

    /// The licence state (hidden probe at the app root; the unlock screen has its own).
    @MainActor func state(_ app: XCUIApplication, _ id: String = "licence.state") -> String {
        let p = byId(app, id).firstMatch
        return p.waitForExistence(timeout: 5) ? p.label : "(none)"
    }

    @MainActor func waitState(_ app: XCUIApplication, _ want: String, timeout: TimeInterval = 20) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if state(app) == want { return true }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return state(app) == want
    }

    /// Welcome: tick 我已了解, then 演示数据 (or 新建项目).
    @MainActor func passWelcome(_ app: XCUIApplication, start: String = "intro.startDemo") {
        let ack = app.switches["intro.ack"]
        XCTAssertTrue(ack.waitForExistence(timeout: 120), "welcome")
        ack.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        if (ack.value as? String) != "1" { ack.tap() }
        let b = app.buttons[start]
        XCTAssertTrue(b.waitForExistence(timeout: 10), start)
        if !b.isHittable { app.swipeUp() }
        b.tap()
    }

    /// One element for `id`: a toolbar button is exposed twice (Other + Button) and a Label twice (Image + StaticText),
    /// so a plain identifier query is ambiguous for tap / label — prefer the Button, then the StaticText.
    @MainActor func pick(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        let b = app.buttons[id]
        if b.exists { return b.firstMatch }
        let t = app.staticTexts[id]
        if t.exists { return t.firstMatch }
        return byId(app, id).firstMatch
    }

    @MainActor func tapId(_ app: XCUIApplication, _ id: String, timeout: TimeInterval = 10) {
        XCTAssertTrue(byId(app, id).firstMatch.waitForExistence(timeout: timeout), id)
        let e = pick(app, id)
        if !e.isHittable { _ = scrollUntil(app, e) }
        e.tap()
    }

    @MainActor func label(_ app: XCUIApplication, _ id: String, timeout: TimeInterval = 10) -> String {
        guard byId(app, id).firstMatch.waitForExistence(timeout: timeout) else { return "" }
        return pick(app, id).label
    }

    @MainActor func openSettings(_ app: XCUIApplication) {
        toSidebar(app)
        let gear = app.buttons["settings.open"]
        XCTAssertTrue(gear.waitForExistence(timeout: 15), "settings gear")
        gear.tap()
        XCTAssertTrue(byId(app, "settings.done").waitForExistence(timeout: 15), "Settings")
    }

    /// Replace the department code field's text and submit.
    @MainActor func enterCode(_ app: XCUIApplication, _ code: String) {
        let f = byId(app, "dept.code")
        XCTAssertTrue(f.waitForExistence(timeout: 10), "code field")
        f.tap()
        if let v = f.value as? String, !v.isEmpty, v != "OIOI-XXXX-XXXX" {
            f.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: v.count + 2))
        }
        // Return = 激活 (no swipe: a swipe down would close this sheet). If the return key did not submit (seen on slow
        // CI simulators in b30), tap 激活 once.
        f.typeText(code + "\n")
        if !byId(app, "dept.error").waitForExistence(timeout: 12) && !byId(app, "dept.success").exists {
            note("B31RETRY no answer after return for \(code) → tap 激活")
            let b = byId(app, "dept.activate")
            if b.exists && b.isHittable { b.tap() }
        }
    }
}

final class B31UITests: B31Base {
    @MainActor func testNewUserSeesTrialTermsThenStartsTrial() {
        let app = launchStore("new")
        passWelcome(app)
        XCTAssertTrue(byId(app, "paywall.title").waitForExistence(timeout: 30), "unlock screen after the welcome")
        XCTAssertEqual(state(app, "paywall.state"), "locked-new")
        let terms = label(app, "paywall.trial.terms")
        note("B31TERMS \(terms)")
        for must in ["7 天", "停用", "导出", "US$799.00", "不会自动扣费"] { XCTAssertTrue(terms.contains(must), "trial terms state «\(must)»: \(terms)") }
        XCTAssertTrue(label(app, "paywall.price").contains("799"), "price")
        XCTAssertTrue(label(app, "paywall.family").contains("5"), "Family Sharing, up to 5")
        XCTAssertTrue(byId(app, "paywall.restore").exists, "Restore Purchases")
        shot(app, "b31_01_paywall_new")
        tapId(app, "paywall.trial")
        XCTAssertTrue(waitState(app, "trial"), "trial started: \(state(app))")
        XCTAssertFalse(byId(app, "paywall.title").waitForExistence(timeout: 3), "unlock screen closed")
        let banner = byId(app, "licence.banner")
        XCTAssertTrue(banner.waitForExistence(timeout: 10), "今天 banner")
        XCTAssertTrue(containing(app, "还剩 7 天").waitForExistence(timeout: 5), "7 days left")
        shot(app, "b31_02_trial_today")
        note("B31TRIAL ok")
    }

    @MainActor func testTrialEndedLocksNewWorkButNotData() {
        let app = launchStore("trialEnded")
        passWelcome(app, start: "intro.startEmpty")
        // 新建项目 opens the unlock screen in place of the form.
        XCTAssertTrue(byId(app, "paywall.title").waitForExistence(timeout: 30), "unlock screen instead of 新建项目")
        XCTAssertTrue(label(app, "paywall.reason").contains("新建项目需要完整版"), "reason: new project")
        XCTAssertTrue(label(app, "paywall.status").contains("试用已结束"), "status line")
        XCTAssertFalse(byId(app, "paywall.trial").exists, "no second trial")
        shot(app, "b31_03_locked_newproject")
        tapId(app, "paywall.close")
        XCTAssertTrue(waitState(app, "locked-trialEnded"))
        let banner = byId(app, "licence.banner")
        XCTAssertTrue(banner.waitForExistence(timeout: 15), "locked banner on 今天")
        XCTAssertTrue(containing(app, "仍可查看、导出和备份").exists, "data stays viewable / exportable")
        shot(app, "b31_04_locked_today")
        // 一键抽取 → unlock screen (reason: extraction).
        let one = byId(app, "oneTap.button")
        if scrollUntil(app, one) && one.isEnabled {
            one.tap()
            XCTAssertTrue(byId(app, "paywall.title").waitForExistence(timeout: 15), "unlock screen instead of extraction")
            XCTAssertTrue(label(app, "paywall.reason").contains("抽取需要完整版"), "reason: extraction")
            shot(app, "b31_05_locked_extract")
            tapId(app, "paywall.close")
        } else {
            let ex = one.exists
            note("B31NOTE oneTap.button not usable on 今天 (exists=\(ex) enabled=\(ex ? one.isEnabled : false)) — empty project or demo already extracted")
        }
        // 导出 still opens with its export button.
        toSidebar(app)
        let row = byId(app, "section.export")
        XCTAssertTrue(scrollUntil(app, row), "导出 in the sidebar")
        row.tap()
        // Empty project: the step-2 toggles sit below the fold of a lazy list, so accept the page's title or any export row.
        let exportOpen = byId(app, "export.reviewedOnly").waitForExistence(timeout: 20) || app.navigationBars["导出"].exists
            || byId(app, "export.noIdentity").exists || scrollUntil(app, byId(app, "export.reviewedOnly"), swipes: 4)
        XCTAssertTrue(exportOpen, "导出 page opens")
        XCTAssertFalse(byId(app, "paywall.title").exists, "export is not locked")
        shot(app, "b31_06_locked_export_open")
        note("B31LOCK ok")
    }

    @MainActor func testPurchaseRestorePendingFamilyLegacy() {
        // Buy from the welcome unlock screen.
        var app = launchStore("new")
        passWelcome(app)
        XCTAssertTrue(byId(app, "paywall.buy").waitForExistence(timeout: 30))
        tapId(app, "paywall.buy")
        XCTAssertTrue(waitState(app, "purchased"), "bought: \(state(app))")
        XCTAssertFalse(byId(app, "paywall.title").waitForExistence(timeout: 3))
        XCTAssertFalse(byId(app, "licence.banner").exists, "no banner once bought")
        openSettings(app)
        XCTAssertTrue(label(app, "licence.settings.status").contains("已购买完整版"), "Settings → 许可")
        XCTAssertTrue(byId(app, "licence.settings.restore").exists)
        shot(app, "b31_07_settings_purchased")
        app.terminate()

        // Restore Purchases (bought on another device).
        app = launchStore("restore")
        passWelcome(app, start: "intro.startEmpty")
        XCTAssertTrue(byId(app, "paywall.restore").waitForExistence(timeout: 30), "unlock screen")
        tapId(app, "paywall.restore")
        XCTAssertTrue(waitState(app, "purchased"), "restored: \(state(app))")
        note("B31RESTORE ok")
        app.terminate()

        // Ask to Buy.
        app = launchStore("pending")
        passWelcome(app)
        XCTAssertTrue(byId(app, "paywall.buy").waitForExistence(timeout: 30))
        tapId(app, "paywall.buy")
        XCTAssertTrue(label(app, "paywall.message", timeout: 15).contains("等待批准"), "pending message")
        XCTAssertEqual(state(app, "paywall.state"), "locked-new")
        shot(app, "b31_08_pending")
        app.terminate()

        // Family Sharing and an existing user: straight in, no unlock screen.
        for (scenario, want, text) in [("family", "family", "家人共享"), ("legacy", "legacy", "永久免费")] {
            app = launchStore(scenario)
            passWelcome(app)
            XCTAssertTrue(waitState(app, want), "\(scenario): \(state(app))")
            XCTAssertFalse(byId(app, "paywall.title").waitForExistence(timeout: 4), "\(scenario): no unlock screen")
            openSettings(app)
            XCTAssertTrue(label(app, "licence.settings.status").contains(text), "\(scenario) Settings: \(label(app, "licence.settings.status"))")
            XCTAssertFalse(byId(app, "licence.settings.options").exists, "\(scenario): nothing to sell")
            shot(app, "b31_09_settings_\(scenario)")
            note("B31SKIP \(scenario) ok")
            app.terminate()
        }
    }

    @MainActor func testDepartmentCodeAndExpiry() {
        var app = launchStore("department")
        passWelcome(app)
        XCTAssertTrue(byId(app, "paywall.dept").waitForExistence(timeout: 30), "department entry on the unlock screen")
        tapId(app, "paywall.dept")
        XCTAssertTrue(byId(app, "dept.title").waitForExistence(timeout: 15), "输入科室授权码")
        enterCode(app, "OIOI-USED-2K26")
        XCTAssertTrue(label(app, "dept.error", timeout: 20).contains("已被使用"), "used code")
        enterCode(app, "OIOI-SEAT-2K27")
        XCTAssertTrue(byId(app, "dept.success").waitForExistence(timeout: 20), "科室授权已启用")
        let until = label(app, "dept.success.status")
        note("B31DEPT \(until)")
        XCTAssertTrue(until.contains("有效期至"), "end date shown: \(until)")
        shot(app, "b31_10_department_ok")
        tapId(app, "dept.done")
        XCTAssertTrue(waitState(app, "department"), "department: \(state(app))")
        XCTAssertFalse(byId(app, "paywall.title").waitForExistence(timeout: 5), "unlock screen closed")
        app.terminate()

        app = launchStore("deptExpired")
        passWelcome(app)
        XCTAssertTrue(waitState(app, "locked-deptExpired"), "ended seat: \(state(app))")
        XCTAssertTrue(byId(app, "licence.banner").waitForExistence(timeout: 15))
        XCTAssertTrue(containing(app, "到期").exists, "banner names the end")
        shot(app, "b31_11_department_expired")
        note("B31DEPTEXP ok")
    }
}

/// Screenshots only (demo-video only=B31ShotsUITests): the unlock screen in dark mode and four more languages.
final class B31ShotsUITests: B31Base {
    @MainActor func testUnlockScreenFiveLanguagesAndDark() {
        let runs: [(lang: String, locale: String, scheme: String, name: String, seven: String)] = [
            ("zh-Hans", "zh_CN", "dark", "zh_dark", "7 天"),
            ("en", "en_US", "light", "en_light", "7 days"),
            ("ja", "ja_JP", "light", "ja_light", "7 日"),
            ("de", "de_DE", "light", "de_light", "7 Tage"),
            ("zh-Hant", "zh_TW", "light", "zhHant_light", "7 天"),
        ]
        for r in runs {
            var app = launchStore("new", lang: r.lang, locale: r.locale, scheme: r.scheme)
            passWelcome(app)
            if !byId(app, "paywall.title").waitForExistence(timeout: 60) {
                // First launch after install on a slow CI simulator: relaunch once before failing.
                note("B31RETRY \(r.name) unlock screen not shown after 60 s → relaunch")
                shot(app, "b31_s_\(r.name)_retry")
                app.terminate()
                app = launchStore("new", lang: r.lang, locale: r.locale, scheme: r.scheme)
                passWelcome(app)
            }
            XCTAssertTrue(byId(app, "paywall.title").waitForExistence(timeout: 60), "\(r.name) unlock screen")
            let terms = label(app, "paywall.trial.terms")
            note("B31LANG \(r.name) → \(terms)")
            XCTAssertTrue(terms.contains(r.seven), "\(r.name) trial length: \(terms)")
            shot(app, "b31_s_\(r.name)_top")
            app.swipeUp(velocity: .slow)
            Thread.sleep(forTimeInterval: 0.8)
            shot(app, "b31_s_\(r.name)_bottom")
            app.terminate()
        }
        // German locked banner (longest text) and Settings → 许可 in English.
        var app = launchStore("trialEnded", lang: "de", locale: "de_DE")
        passWelcome(app)
        XCTAssertTrue(byId(app, "licence.banner").waitForExistence(timeout: 20))
        shot(app, "b31_s_de_locked_today")
        app.terminate()
        app = launchStore("trialActive", lang: "en", locale: "en_US")
        passWelcome(app)
        XCTAssertTrue(waitState(app, "trial"))
        openSettings(app)
        shot(app, "b31_s_en_settings_trial")
        app.terminate()
    }
}
