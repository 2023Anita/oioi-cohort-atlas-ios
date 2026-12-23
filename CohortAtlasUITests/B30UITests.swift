// b30 UI tests: 输入邀请码 (one-time invite codes, 方案 A). Synthetic codes only; the app runs with -CA_INVITE <scenario>,
// which turns the gate on against an in-process mock of the Worker (MockInviteURLProtocol → InviteMockServer: same
// rules and credential format, no network). Without -CA_INVITE every other UI test runs with the gate off.
//  B30UITests (ci.yml ios-ui, iPhone):
//   1. testGateErrorsThenActivate — new install: the page, then each error (format / invalid / used / expired /
//      revoked / no connection), the department-member way in opens the join sheet, then OIOI-TEST-GD26 → 已激活 →
//      开始使用 → the app (welcome) opens.
//   2. testExistingUsersAndActivatedInstallSkipTheGate — a library with a project (legacy) and an install that holds a
//      credential both open straight into the app.
//  B30ShotsUITests (demo-video only): the page in dark mode and in English, 日本語, Deutsch, 繁體中文.

import XCTest

class B30Base: XCTestCase {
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
        guard let f = demoOut?.appendingPathComponent("b30.txt") else { return }
        let data = Data((line + "\n").utf8)
        if let h = try? FileHandle(forWritingTo: f) { h.seekToEndOfFile(); h.write(data); try? h.close() } else { try? data.write(to: f) }
    }

    @MainActor func launchGate(_ scenario: String, lang: String = "zh-Hans", locale: String = "zh_CN", scheme: String = "light") -> XCUIApplication {
        launch(lang, locale: locale, extra: ["-CA_INVITE", scenario, "-CA_SCHEME", scheme])
    }

    @MainActor func probe(_ app: XCUIApplication) -> String {
        let p = byId(app, "invite.state")
        return p.waitForExistence(timeout: 3) ? p.label : "(none)"
    }

    /// Replace the field's text and submit (return key = 激活).
    @MainActor func submit(_ app: XCUIApplication, _ code: String) {
        let f = byId(app, "invite.code")
        XCTAssertTrue(f.waitForExistence(timeout: 10), "code field")
        f.tap()
        if let v = f.value as? String, !v.isEmpty, v != "OIOI-XXXX-XXXX" {
            f.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: v.count + 2))
        }
        f.typeText(code + "\n")
    }

    /// Waits for the error line and returns its text. If the return key did not submit (seen once on a slow CI
    /// simulator: the field held the code, no error line after 20 s), logs it and taps 激活 once, then waits again.
    @MainActor func errorText(_ app: XCUIApplication, timeout: TimeInterval = 20) -> String {
        let e = byId(app, "invite.error")
        if e.waitForExistence(timeout: timeout) { return e.label }
        let f = byId(app, "invite.code")
        note("B30RETRY no error line after return; field=«\((f.value as? String) ?? "?")» state=\(probe(app)) → tap 激活")
        if app.keyboards.count > 0 { app.swipeDown() }
        let b = byId(app, "invite.activate")
        if b.waitForExistence(timeout: 5) {
            if !b.isHittable { app.swipeUp() }
            b.tap()
        }
        return e.waitForExistence(timeout: timeout) ? e.label : ""
    }
}

final class B30UITests: B30Base {
    @MainActor func testGateErrorsThenActivate() {
        let app = launchGate("new")
        XCTAssertTrue(byId(app, "invite.title").waitForExistence(timeout: 120), "invite page on a new install")
        XCTAssertEqual(probe(app), "required")
        XCTAssertTrue(byId(app, "invite.privacy").exists, "privacy line")
        XCTAssertFalse(byId(app, "intro.ack").exists, "the welcome waits behind the gate")
        shot(app, "b30_01_page_zh_light")

        let cases: [(code: String, expect: String, shot: String?)] = [
            ("OIOI-12", "格式不对", "b30_02_error_format"),
            ("OIOI-ZZZZ-ZZZZ", "邀请码无效", nil),
            ("OIOI-USED-2K26", "已被使用", "b30_03_error_used"),
            ("OIOI-EXPD-2K26", "已过期", nil),
            ("OIOI-RVKD-2K26", "已被停用", nil),
            ("OIOI-NETW-RKDN", "无法连接验证服务器", "b30_04_error_network"),
        ]
        for c in cases {
            submit(app, c.code)
            let t = errorText(app)
            note("B30ERROR \(c.code) → \(t)")
            XCTAssertTrue(t.contains(c.expect), "\(c.code): «\(t)»")
            XCTAssertEqual(probe(app), "required", "still on the page after \(c.code)")
            if let s = c.shot { shot(app, s) }
        }

        // Department member: the join sheet opens from the page (cancel).
        if app.keyboards.count > 0 { app.swipeDown() }
        let join = byId(app, "invite.joinSpace")
        XCTAssertTrue(join.waitForExistence(timeout: 5))
        if !join.isHittable { app.swipeUp() }
        join.tap()
        XCTAssertTrue(byId(app, "join.code").waitForExistence(timeout: 15), "join sheet")
        shot(app, "b30_05_join_sheet")
        let cancel = app.buttons["取消"].firstMatch
        if cancel.waitForExistence(timeout: 5) { cancel.tap() } else { app.swipeDown(velocity: .fast) }
        XCTAssertTrue(byId(app, "invite.code").waitForExistence(timeout: 10), "back on the page")

        submit(app, "oioi test gd26")   // lower case and spaces are accepted
        XCTAssertTrue(byId(app, "invite.success").waitForExistence(timeout: 20), "已激活")
        XCTAssertEqual(probe(app), "justActivated")
        shot(app, "b30_06_activated")
        byId(app, "invite.continue").tap()
        XCTAssertTrue(byId(app, "intro.ack").waitForExistence(timeout: 30), "the app opens (welcome)")
        XCTAssertFalse(byId(app, "invite.title").exists)
        shot(app, "b30_07_app_opens")
        note("B30FLOW ok")
    }

    @MainActor func testExistingUsersAndActivatedInstallSkipTheGate() {
        for scenario in ["legacy", "activated"] {
            let app = launchGate(scenario)
            XCTAssertTrue(byId(app, "intro.ack").waitForExistence(timeout: 120), "\(scenario): straight into the app")
            XCTAssertFalse(byId(app, "invite.title").exists, "\(scenario): no invite page")
            shot(app, "b30_08_skip_\(scenario)")
            note("B30SKIP \(scenario) ok")
            app.terminate()
        }
    }
}

/// Screenshots only (demo-video only=B30ShotsUITests): dark mode and the other four languages.
final class B30ShotsUITests: B30Base {
    @MainActor func testPageInDarkModeAndFiveLanguages() {
        let runs: [(lang: String, locale: String, scheme: String, name: String, used: String)] = [
            ("zh-Hans", "zh_CN", "dark", "zh_dark", "已被使用"),
            ("en", "en_US", "light", "en_light", "already been used"),
            ("ja", "ja_JP", "light", "ja_light", "すでに使用"),
            ("de", "de_DE", "light", "de_light", "bereits verwendet"),
            ("zh-Hant", "zh_TW", "light", "zhHant_light", "已被使用"),
        ]
        for r in runs {
            let app = launchGate("new", lang: r.lang, locale: r.locale, scheme: r.scheme)
            XCTAssertTrue(byId(app, "invite.title").waitForExistence(timeout: 120), "\(r.name) page")
            shot(app, "b30_s_\(r.name)_page")
            submit(app, "OIOI-USED-2K26")
            let t = errorText(app)
            note("B30LANG \(r.name) → \(t)")
            XCTAssertTrue(t.contains(r.used), "\(r.name): «\(t)»")
            shot(app, "b30_s_\(r.name)_used")
            if r.name == "zh_dark" {
                submit(app, "OIOI-TEST-GD26")
                XCTAssertTrue(byId(app, "invite.success").waitForExistence(timeout: 20))
                shot(app, "b30_s_zh_dark_activated")
            }
            app.terminate()
        }
    }
}
