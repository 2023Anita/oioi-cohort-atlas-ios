// Audit tour (branch audit-b15 only; demo-video.yml only=AuditTourUITests): one screenshot per step of the whole
// user journey, for a UX review — first run → new project (template designer) → fields / project settings → add records
// (zip import, long PDF split) → extraction progress → 待处理 / review card (batch spot check, undo bar) → patients
// (new patient, patient page, readmission filing) → missing / QC → export → department space → settings → versions,
// plus a few dark-mode samples. Soft: a missing element is logged (AUDITMISS + steps/misses.txt) and the tour goes on;
// nothing is asserted except that the app launched. Models are the deterministic stand-ins of the fixtures (the
// simulator cannot run MedGemma). Synthetic data only.

import XCTest

class AuditTourUITests: XCTestCase {

    @MainActor static var n = 0

    @MainActor var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    override func setUp() { continueAfterFailure = true }

    // MARK: helpers

    @MainActor fileprivate var outDir: URL? {
        let env = ProcessInfo.processInfo.environment
        guard let d = env["DEMO_OUT"], !d.isEmpty else { return nil }
        let u = URL(fileURLWithPath: d).appendingPathComponent("steps", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    @MainActor fileprivate func start(_ extra: [String]) -> XCUIApplication {
        if isPad { XCUIDevice.shared.orientation = .landscapeLeft }
        return launch("zh-Hans", locale: "zh_CN", extra: extra)
    }

    @MainActor fileprivate func shot(_ app: XCUIApplication, _ name: String) {
        Self.n += 1
        let fname = String(format: "%03d_%@", Self.n, name)
        let options = XCTExpectedFailure.Options()
        options.isStrict = false
        let s = XCTExpectFailure("CI simulator screenshot may time out", options: options) { XCUIScreen.main.screenshot() }
        let a = XCTAttachment(screenshot: s)
        a.name = fname; a.lifetime = .keepAlways
        add(a)
        print("AUDITSHOT\t\(fname)\t\(Date().timeIntervalSince1970)")
        guard let outDir else { return }
        try? s.pngRepresentation.write(to: outDir.appendingPathComponent(fname + ".png"))
    }

    @MainActor fileprivate func miss(_ what: String) {
        let line = "AUDITMISS\t\(Self.n)\t\(what)"
        print(line)
        guard let outDir else { return }
        let f = outDir.appendingPathComponent("misses.txt")
        let old = (try? String(contentsOf: f, encoding: .utf8)) ?? ""
        try? (old + line + "\n").write(to: f, atomically: true, encoding: .utf8)
    }

    @MainActor fileprivate func note(_ what: String) {
        print("AUDITNOTE\t\(Self.n)\t\(what)")
        guard let outDir else { return }
        let f = outDir.appendingPathComponent("notes.txt")
        let old = (try? String(contentsOf: f, encoding: .utf8)) ?? ""
        try? (old + "\(Self.n)\t\(what)\n").write(to: f, atomically: true, encoding: .utf8)
    }

    @MainActor fileprivate func el(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    @MainActor fileprivate func label(_ e: XCUIElement) -> String { e.exists ? e.label : "" }

    /// Tap an element by identifier (scrolling to it when asked). Logs a miss and returns false when it is not there.
    @discardableResult
    @MainActor fileprivate func tap(_ app: XCUIApplication, _ id: String, wait: TimeInterval = 10, scroll: Int = 0) -> Bool {
        let e = el(app, id)
        let there = e.waitForExistence(timeout: wait)
        if scroll > 0 && !(e.exists && e.isHittable) { _ = scrollUntil(app, e, swipes: scroll) }
        guard (there || e.exists) && e.isHittable else { miss(id); return false }
        e.tap()
        return true
    }

    @MainActor fileprivate func wait(_ app: XCUIApplication, _ id: String, _ t: TimeInterval) -> Bool {
        let ok = el(app, id).waitForExistence(timeout: t)
        if !ok { miss("wait \(id)") }
        return ok
    }

    @MainActor fileprivate func gone(_ e: XCUIElement, within t: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(t)
        while e.exists && Date() < deadline { Thread.sleep(forTimeInterval: 0.3) }
        return !e.exists
    }

    @MainActor fileprivate func top(_ app: XCUIApplication) { for _ in 0..<4 { app.swipeDown(velocity: .fast) } }

    /// Shot, then up to `more` extra shots while scrolling down.
    @MainActor fileprivate func shotScroll(_ app: XCUIApplication, _ name: String, more: Int = 1) {
        shot(app, name)
        for i in 0..<more {
            app.swipeUp(velocity: .slow)
            Thread.sleep(forTimeInterval: 0.8)
            shot(app, "\(name)_\(i + 2)")
        }
    }

    @MainActor fileprivate func acceptIntro(_ app: XCUIApplication) -> Bool {
        let ack = app.switches["intro.ack"]
        guard ack.waitForExistence(timeout: 40) else { miss("intro.ack"); return false }
        ack.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        if (ack.value as? String) != "1" { ack.tap() }
        return true
    }

    @MainActor fileprivate func demo(_ extra: [String] = []) -> XCUIApplication? {
        let app = start(extra)
        guard acceptIntro(app), tap(app, "intro.startDemo", wait: 5) else { return nil }
        Thread.sleep(forTimeInterval: 4)
        return app
    }

    /// A sidebar section (iPhone: via the sidebar root), its page, and optionally the first row's detail.
    @MainActor fileprivate func visit(_ app: XCUIApplication, _ id: String, _ name: String, more: Int = 1, detail: Bool = false) {
        let cell = app.descendants(matching: .any)["section.\(id)"]
        if !isPad { toSidebar(app) }
        if !cell.waitForExistence(timeout: 4) && isPad { revealSidebar(app) }
        if !(cell.exists && cell.isHittable) {
            let list = sidebarList(app, isPad: isPad)
            for _ in 0..<3 { list.swipeDown(velocity: .fast) }
            _ = scrollSidebarUntil(app, cell, isPad: isPad)
        }
        guard cell.exists && cell.isHittable else { miss("section \(id)"); return }
        cell.tap()
        Thread.sleep(forTimeInterval: 2)
        shotScroll(app, name, more: more)
        guard detail else { return }
        top(app)
        let minX: CGFloat = isPad ? 300 : 0
        let cells = app.cells.allElementsBoundByIndex.prefix(40)
        guard let row = cells.first(where: { $0.isHittable && $0.frame.minX >= minX && $0.frame.height > 30
                                             && !$0.identifier.hasPrefix("section.") }) else { miss("row in \(id)"); return }
        row.tap()
        Thread.sleep(forTimeInterval: 2)
        shotScroll(app, name + "_详情", more: 1)
        if !isPad {
            let back = app.navigationBars.buttons.element(boundBy: 0)
            if back.exists && back.isHittable { back.tap() }
        }
    }

    // MARK: 1 · first run, new project

    @MainActor
    func test01_FirstRunAndNewProject() {
        let app = start(["-CA_WELCOME"])
        if wait(app, "welcome.next", 40) {
            Thread.sleep(forTimeInterval: 1)
            shot(app, "引导1_欢迎")
            tap(app, "welcome.next"); Thread.sleep(forTimeInterval: 1)
            shot(app, "引导2")
            tap(app, "welcome.next"); Thread.sleep(forTimeInterval: 1)
        }
        shotScroll(app, "引导3_声明与开始", more: 1)
        guard acceptIntro(app) else { return }
        shot(app, "引导3_已勾选")
        tap(app, "intro.startEmpty", wait: 5)
        Thread.sleep(forTimeInterval: 3)
        // b20 (A14): 开始使用 opens the new-project form directly.
        let name = el(app, "newProject.name")
        if !name.waitForExistence(timeout: 5) {
            shot(app, "空项目首页")
            if !isPad { toSidebar(app) }
            let newProject = app.buttons["projects.new"]
            if !newProject.waitForExistence(timeout: 5) { revealSidebar(app) }
            guard newProject.waitForExistence(timeout: 5) else { miss("projects.new"); return }
            newProject.tap()
            Thread.sleep(forTimeInterval: 2)
        }
        shot(app, "新建项目_空_开始使用直达")
        if name.waitForExistence(timeout: 5) {
            name.tap()
            name.typeText("慢阻肺急性加重队列（合成）")
            Thread.sleep(forTimeInterval: 1)
            shot(app, "新建项目_已填名称")
            app.swipeUp(velocity: .slow); Thread.sleep(forTimeInterval: 1)
            shot(app, "新建项目_起始模板")
            app.swipeUp(velocity: .slow); Thread.sleep(forTimeInterval: 1)
            shot(app, "新建项目_日期偏移")
            top(app)
            if tap(app, "newProject.designer", wait: 5, scroll: 4) {
                Thread.sleep(forTimeInterval: 3)
                shotScroll(app, "新建项目_大模型设计入口_模拟器无模型", more: 1)
            }
        } else { miss("newProject.name") }
    }

    // MARK: 2 · template designer (deterministic stand-in model)

    @MainActor
    func test02_TemplateDesigner() {
        var app = start(["-CA_UITEST_FIXTURE", "b16", "-CA_B16_SCREEN", "designer-input"])
        let d = el(app, "designer.describe")
        if d.waitForExistence(timeout: 30) {
            shot(app, "模板设计_输入页_预置")
            d.tap()
            let old = (d.value as? String) ?? ""
            if !old.isEmpty { d.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count + 2)) }
            d.typeText("慢阻肺急性加重住院患者无创通气失败的危险因素")
            Thread.sleep(forTimeInterval: 1)
            shot(app, "模板设计_输入呼吸科研究_键盘")
        } else { miss("designer.describe") }
        if tap(app, "designer.generate", wait: 5, scroll: 4) {
            let t0 = Date()
            if wait(app, "designer.version", 60) {
                note("designer stand-in draft after \(Int(Date().timeIntervalSince(t0))) s")
                Thread.sleep(forTimeInterval: 1)
                shotScroll(app, "模板设计_草稿_替身模型", more: 2)
            } else { shot(app, "模板设计_生成未完成") }
        }
        app.terminate()

        app = start(["-CA_UITEST_FIXTURE", "b16", "-CA_B16_SCREEN", "designer-input", "-CA_B19_DESIGN_SLOW"])
        if tap(app, "designer.generate", wait: 30) {
            Thread.sleep(forTimeInterval: 4)
            shot(app, "模板设计_进行中_阶段与用时")
        }
        app.terminate()
        app = start(["-CA_UITEST_FIXTURE", "b16", "-CA_B16_SCREEN", "designer-input", "-CA_B19_DESIGN_SLOW", "-CA_B19_DESIGN_TIMEOUT"])
        if tap(app, "designer.generate", wait: 30), wait(app, "designer.retry", 30) { shot(app, "模板设计_看门狗超时_重试") }
        app.terminate()

        app = start(["-CA_UITEST_FIXTURE", "b16", "-CA_B16_SCREEN", "designer-diff"])
        if wait(app, "designer.changes.apply", 30) { Thread.sleep(forTimeInterval: 1); shotScroll(app, "模板设计_修改清单", more: 1) }
        app.terminate()
        app = start(["-CA_UITEST_FIXTURE", "b16", "-CA_B16_SCREEN", "designer-history"])
        if wait(app, "designer.history.restore.1", 30) { shot(app, "模板设计_版本历史") }
        app.terminate()
        app = start(["-CA_UITEST_FIXTURE", "b16", "-CA_B16_SCREEN", "designer-manual"])
        Thread.sleep(forTimeInterval: 4)
        shotScroll(app, "字段编辑器_手动", more: 1)
    }

    // MARK: 3 · demo project: today, overview, project settings, field dictionary

    @MainActor
    func test03_ProjectFieldsSettings() {
        guard let app = demo() else { return }
        shot(app, "演示项目_今天")
        visit(app, "overview", "项目概览", more: 1)
        top(app)
        if tap(app, "overview.projectSettings", wait: 5, scroll: 4) {
            Thread.sleep(forTimeInterval: 2)
            shotScroll(app, "项目设置", more: 2)
            tap(app, "projectSettings.cancel", wait: 3)
        }
        visit(app, "fields", "字段字典", more: 1, detail: true)
    }

    // MARK: 4 · add records: sources, zip import, readmissions filed, long-PDF split

    @MainActor
    func test04_AddRecordsImportSplit() {
        var app = start(["-CA_UITEST_FIXTURE", "b12", "-CA_B12_SCREEN", "addrecords"])
        Thread.sleep(forTimeInterval: 5)
        shotScroll(app, "添加病历_来源选择", more: 1)
        app.terminate()

        app = start(["-CA_UITEST_FIXTURE", "b16", "-CA_B16_SCREEN", "import-progress"])
        if wait(app, "addRecords.background", 30) { Thread.sleep(forTimeInterval: 1); shotScroll(app, "压缩包导入_读取中", more: 1) }
        app.terminate()

        app = start(["-CA_UITEST_FIXTURE", "b16", "-CA_B16_SCREEN", "import-result"])
        Thread.sleep(forTimeInterval: isPad ? 20 : 8)
        let t0 = Date()
        if wait(app, "addRecords.summary", 120) {
            shot(app, "压缩包导入_读取过程")
            _ = gone(el(app, "addRecords.progress"), within: 180)
            note("zip import (6 files, 20-page bound chart) read in ~\(Int(Date().timeIntervalSince(t0)) + 8) s")
            Thread.sleep(forTimeInterval: 1)
            top(app)
            shotScroll(app, "压缩包导入_结果", more: 2)
            let make = app.buttons.matching(identifier: "addRecords.newPatientFromRecord").firstMatch
            if scrollUntil(app, make, swipes: 6) {
                make.tap()
                if wait(app, "record.newPatient.tableOn", 60) || el(app, "record.newPatient.confirm").exists {
                    Thread.sleep(forTimeInterval: 1)
                    shotScroll(app, "用病历新建患者_确认身份", more: 1)
                    let confirm = app.buttons.matching(identifier: "record.newPatient.confirm").firstMatch
                    if scrollUntil(app, confirm, swipes: 4) {
                        confirm.tap()
                        _ = gone(confirm, within: 30)
                        Thread.sleep(forTimeInterval: 3)
                        top(app)
                        shotScroll(app, "再次住院自动归档_全部归到同一患者", more: 1)
                    } else { miss("record.newPatient.confirm") }
                }
            } else { miss("addRecords.newPatientFromRecord") }
        }
        app.terminate()

        app = start(["-CA_UITEST_FIXTURE", "b16", "-CA_B16_SCREEN", "split-confirm"])
        Thread.sleep(forTimeInterval: isPad ? 20 : 8)
        if wait(app, "split.confirm", 150) {
            Thread.sleep(forTimeInterval: 1)
            shotScroll(app, "长PDF切分确认", more: 2)
            let apply = app.buttons.matching(identifier: "split.apply").firstMatch
            if scrollUntil(app, apply, swipes: 10) {
                apply.tap()
                if wait(app, "addRecords.summary", 90) { Thread.sleep(forTimeInterval: 2); shot(app, "长PDF切分后结果") }
            }
        }
    }

    // MARK: 5 · extraction progress, details, diagnostics, a hung model part

    @MainActor
    func test05_Extraction() {
        var app = start(["-CA_UITEST_FIXTURE", "b17", "-CA_B17_SIM", "-CA_B17_AUTOSTART"])
        let bar = el(app, "extract.bar")
        if bar.waitForExistence(timeout: 60) {
            Thread.sleep(forTimeInterval: 2)
            shot(app, "抽取_收集页进度行")
            if !isPad, tap(app, "tab.patients", wait: 5) {
                Thread.sleep(forTimeInterval: 1)
                shot(app, "抽取_其他页标签角标")
                tap(app, "tab.collect", wait: 5)
                Thread.sleep(forTimeInterval: 1)
            }
            if tap(app, "extract.bar", wait: 10) {
                if wait(app, "extract.overall", 25) {
                    Thread.sleep(forTimeInterval: 2)
                    shotScroll(app, "抽取_详情进行中", more: 1)
                    let t0 = Date()
                    if el(app, "extract.step.done").waitForExistence(timeout: 240) {
                        note("b17 stand-in extraction of 5 segments finished ~\(Int(Date().timeIntervalSince(t0))) s after the detail opened")
                    } else { miss("extract.step.done within 240 s") }
                    top(app)
                    shotScroll(app, "抽取_详情完成", more: 1)
                    if tap(app, "extract.diag", wait: 3, scroll: 10) {
                        Thread.sleep(forTimeInterval: 1)
                        shotScroll(app, "抽取_诊断耗时", more: 1)
                    }
                }
            }
        } else { miss("extract.bar") }
        app.terminate()

        app = start(["-ca.model.timeoutFloor", "12", "-ca.model.timeoutCeiling", "12", "-CA_B18_HANG", "1",
                     "-CA_UITEST_FIXTURE", "b17", "-CA_B17_SIM", "-CA_B17_AUTOSTART"])
        if tap(app, "extract.bar", wait: 60), wait(app, "extract.overall", 25) {
            if containing(app, "已等").waitForExistence(timeout: 90) {
                Thread.sleep(forTimeInterval: 3)
                shot(app, "抽取_大模型卡住_已等n秒")
            } else { miss("已等") }
        }
    }

    // MARK: 6 · 待处理: review cards, mismatch, batch spot check, undo bar, excluded observations

    @MainActor
    func test06_InboxReview() {
        var app = start(["-CA_UNDO_SECONDS", "30", "-CA_UITEST_FIXTURE", "b19"])
        guard wait(app, "inbox.row.review.0", 45) else { return }
        Thread.sleep(forTimeInterval: 1)
        shotScroll(app, "待处理_待核对列表", more: 1)
        top(app)
        let cr = containing(app, "肌酐")
        if cr.waitForExistence(timeout: 10) {
            cr.tap()
            if wait(app, "fix.card", 15) {
                Thread.sleep(forTimeInterval: 2)
                shotScroll(app, "核对卡_原文与抽取不一致", more: 1)
                tap(app, "fix.close", wait: 5)
                Thread.sleep(forTimeInterval: 1)
            }
        } else { miss("肌酐 row") }
        let cea = containing(app, "CEA")
        if cea.waitForExistence(timeout: 10) {
            cea.tap()
            if wait(app, "fix.card", 15) {
                _ = el(app, "fix.original.highlight").waitForExistence(timeout: 15)
                Thread.sleep(forTimeInterval: 2)
                shotScroll(app, "核对卡_原图高亮_来源标签", more: 1)
                top(app)
                if tap(app, "fix.fullPage", wait: 3, scroll: 3) {
                    Thread.sleep(forTimeInterval: 2)
                    shot(app, "核对卡_整页原文")
                    tap(app, "fix.fullPage.done", wait: 5)
                }
                tap(app, "fix.close", wait: 5)
                Thread.sleep(forTimeInterval: 1)
            }
        }
        top(app)
        if tap(app, "batch.open", wait: 10) {
            let pos = el(app, "fix.position")
            if pos.waitForExistence(timeout: 15) {
                for k in 1...5 {
                    guard el(app, "fix.card").exists else { break }
                    Thread.sleep(forTimeInterval: 1.5)
                    shot(app, "批量确认_抽检卡\(k)")
                    let save = el(app, "fix.save")
                    guard save.waitForExistence(timeout: 10), save.isEnabled else { miss("fix.save on spot check \(k)"); break }
                    save.tap()
                    Thread.sleep(forTimeInterval: 1.5)
                }
                _ = gone(el(app, "fix.card"), within: 15)
                Thread.sleep(forTimeInterval: 1)
                shot(app, "批量确认后_撤销条")
            }
        }
        if tap(app, "inbox.excludedObs", wait: 5, scroll: 8) {
            Thread.sleep(forTimeInterval: 1.5)
            shotScroll(app, "已排除观察_可恢复", more: 1)
        }
        app.terminate()

        // b15 fixture: missing items grouped by field with patient chips, conflicts, the four missing reasons.
        app = start(["-CA_UITEST_FIXTURE", "b15", "-CA_SECTION", "inbox", "-CA_SCHEME", "light", "-CA_UNDO_SECONDS", "45"])
        Thread.sleep(forTimeInterval: 5)
        if tap(app, "inbox.seg.missing", wait: 20) {
            Thread.sleep(forTimeInterval: 1)
            shotScroll(app, "待处理_缺失项按字段分组", more: 1)
            top(app)
            if tap(app, "inbox.chip.DEMO-007", wait: 5, scroll: 4) {
                if wait(app, "fix.position", 10) {
                    Thread.sleep(forTimeInterval: 1)
                    shotScroll(app, "缺失项卡_四种缺失原因", more: 1)
                    top(app)
                    if tap(app, "fix.missing.ND", wait: 3, scroll: 4) {
                        Thread.sleep(forTimeInterval: 1)
                        tap(app, "fix.save", wait: 3, scroll: 3)
                        Thread.sleep(forTimeInterval: 1.5)
                        shot(app, "缺失项保存后_下一条或撤销")
                    }
                    if el(app, "fix.close").exists { tap(app, "fix.close", wait: 2) }
                    Thread.sleep(forTimeInterval: 1)
                    if el(app, "undo.bar").exists { shot(app, "单条撤销条") }
                }
            }
        }
        if tap(app, "inbox.seg.conflict", wait: 5) {
            Thread.sleep(forTimeInterval: 1)
            shot(app, "待处理_冲突")
        }
    }

    // MARK: 7 · patients: list + search, new patient, patient page, privacy mode, record page

    @MainActor
    func test07_Patients() {
        if let app = demo() {
            visit(app, "patients", "患者列表_演示", more: 0)
            if tap(app, "patients.add", wait: 5) {
                Thread.sleep(forTimeInterval: 2)
                shotScroll(app, "新增患者_表单", more: 1)
                tap(app, "patients.add.cancel", wait: 3)
            }
            app.terminate()
        }
        var app = start(["-CA_UITEST_FIXTURE", "b19", "-CA_SECTION", "patients"])
        Thread.sleep(forTimeInterval: 6)
        if !isPad && !el(app, "patients.add").exists { tap(app, "tab.patients", wait: 5) }
        Thread.sleep(forTimeInterval: 1)
        shot(app, "患者列表_身份管理员设备")
        let field = app.searchFields.firstMatch
        if field.waitForExistence(timeout: 5) || scrollUntilSearch(app, field) {
            field.tap()
            field.typeText("ZY2026")
            Thread.sleep(forTimeInterval: 2)
            shot(app, "患者搜索_按住院号")
            let clear = field.buttons.firstMatch
            if clear.exists { clear.tap() }
            field.typeText("周")
            Thread.sleep(forTimeInterval: 2)
            shot(app, "患者搜索_按姓名")
        } else { miss("patients search field") }
        app.terminate()

        app = start(["-CA_UITEST_FIXTURE", "b19", "-CA_B19_SCREEN", "patient"])
        if wait(app, "patient.identity.line", 40) {
            Thread.sleep(forTimeInterval: 1)
            shotScroll(app, "患者详情_身份与待核对", more: 2)
            let adm = el(app, "admission.records")
            if scrollUntil(app, adm, swipes: 6) { Thread.sleep(forTimeInterval: 1); shot(app, "患者详情_按住院分组") }
            top(app); top(app)
            let privacy = el(app, "identity.privacy")
            if privacy.waitForExistence(timeout: 10) {
                if privacy.switches.firstMatch.exists { privacy.switches.firstMatch.tap() } else { privacy.tap() }
                Thread.sleep(forTimeInterval: 1)
                shot(app, "患者详情_隐私模式")
            } else { miss("identity.privacy") }
            if tap(app, "detail.pending", wait: 5, scroll: 4) {
                Thread.sleep(forTimeInterval: 2)
                shot(app, "待处理_按患者筛选")
            }
        }
        app.terminate()

        app = start(["-CA_UITEST_FIXTURE", "b19", "-CA_B19_SCREEN", "document"])
        if wait(app, "detail.pending", 40) {
            Thread.sleep(forTimeInterval: 1.5)
            shotScroll(app, "病历详情_只读与待核对入口", more: 2)
        }
        app.terminate()

        newPatientScreens()
    }

    /// b20: the new-patient form with 姓名 / 住院号 and the form opened from a record (end of test07; run alone by
    /// AuditTourTailUITests when a slow simulator cut test07 short).
    @MainActor fileprivate func newPatientScreens() {
        var app = start(["-CA_UITEST_FIXTURE", "b12", "-CA_B12_SCREEN", "newpatient"])
        if wait(app, "patients.add.name", 30) {
            Thread.sleep(forTimeInterval: 1)
            shotScroll(app, "新增患者_姓名住院号_未填不能创建", more: 1)
        } else { miss("patients.add.name") }
        app.terminate()

        app = start(["-CA_UITEST_FIXTURE", "b12", "-CA_B12_SCREEN", "newpatient-record"])
        Thread.sleep(forTimeInterval: 5)
        shotScroll(app, "用门诊病历新建患者", more: 1)
    }

    @MainActor fileprivate func scrollUntilSearch(_ app: XCUIApplication, _ field: XCUIElement) -> Bool {
        for _ in 0..<2 { app.swipeDown(velocity: .slow); if field.exists { return true } }
        return field.exists
    }

    // MARK: 8 · missing / QC / cohort

    @MainActor
    func test08_MissingQCCohort() {
        guard let app = demo() else { return }
        // b20 (A12): 核对 / 缺失 are 待处理 segments, no longer sidebar pages.
        visit(app, "inbox", "待处理_全部", more: 1)
        if tap(app, "inbox.seg.missing", wait: 5) {
            Thread.sleep(forTimeInterval: 1.5)
            shotScroll(app, "待处理_缺失分段", more: 1)
        }
        visit(app, "qc", "质控_只留规则错误", more: 1, detail: true)
        visit(app, "cohort", "队列筛选", more: 1)
        visit(app, "documents", "病历列表", more: 1, detail: true)
        if !isPad { toSidebar(app) } else { revealSidebar(app) }
        Thread.sleep(forTimeInterval: 1)
        shotScroll(app, "侧栏_无核对缺失", more: 1)
    }

    // MARK: 9 · export, versions, evaluation

    @MainActor
    func test09_ExportVersionsEvaluation() {
        guard let app = demo() else { return }
        visit(app, "export", "导出", more: 3)
        visit(app, "versions", "版本冻结", more: 1)
        visit(app, "evaluation", "评测", more: 2)
        app.terminate()
        let f = start(["-CA_UITEST_FIXTURE", "b13", "-CA_B13_SCREEN", "freeze"])
        Thread.sleep(forTimeInterval: 5)
        shot(f, "冻结版本_确认")
    }

    // MARK: 10 · department space: owner, editor, viewer

    @MainActor
    func test10_Sharing() {
        if let app = demo() {
            visit(app, "sharing", "科室空间_负责人", more: 2)
            app.terminate()
        }
        var app = start(["-CA_UITEST_FIXTURE", "editor"])
        Thread.sleep(forTimeInterval: 5)
        visit(app, "sharing", "科室空间_录入成员", more: 1)
        visit(app, "patients", "录入成员_患者列表", more: 0)
        app.terminate()
        app = start(["-CA_UITEST_FIXTURE", "viewer"])
        Thread.sleep(forTimeInterval: 5)
        visit(app, "patients", "只读成员_患者列表", more: 0)
        visit(app, "sharing", "只读成员_科室空间", more: 0)
    }

    // MARK: 11 · settings, model setup, security / backup

    @MainActor
    func test11_Settings() {
        if let app = demo() {
            if !isPad { toSidebar(app) }
            if tap(app, "settings.open", wait: 8) {
                Thread.sleep(forTimeInterval: 2)
                shotScroll(app, "设置", more: 3)
                top(app)
                if tap(app, "settings.modelSetup", wait: 3, scroll: 6) {
                    Thread.sleep(forTimeInterval: 2)
                    shotScroll(app, "模型下载与设置", more: 2)
                }
            }
            app.terminate()
        }
        let app = start(["-CA_UITEST_FIXTURE", "b13", "-CA_B13_SCREEN", "security", "-CA_NO_PASSCODE"])
        Thread.sleep(forTimeInterval: 5)
        shotScroll(app, "安全与备份_未设锁屏密码", more: 1)
    }

    // MARK: 12 · dark-mode samples

    @MainActor
    func test12_DarkSamples() {
        var app = start(["-CA_UITEST_FIXTURE", "b15", "-CA_SECTION", "today", "-CA_SCHEME", "dark"])
        Thread.sleep(forTimeInterval: 6)
        shot(app, "深色_今天")
        if !isPad { tap(app, "tab.inbox", wait: 5) } else { visit(app, "inbox", "深色_待处理", more: 0) }
        Thread.sleep(forTimeInterval: 2)
        if !isPad { shot(app, "深色_待处理") }
        app.terminate()
        app = start(["-CA_UITEST_FIXTURE", "b19", "-CA_SCHEME", "dark"])
        let cea = containing(app, "CEA")
        if cea.waitForExistence(timeout: 45) {
            cea.tap()
            if wait(app, "fix.card", 15) {
                _ = el(app, "fix.original.highlight").waitForExistence(timeout: 15)
                Thread.sleep(forTimeInterval: 2)
                shot(app, "深色_核对卡")
            }
        }
    }
}

/// b20 re-run (demo-video only=AuditTourTailUITests): the part of the tour a 45-minute recording cut off on a slow
/// runner — the review cards again (test06, after the review.fromFact key fix), the new-patient screens (A4), 协作, 设置, dark
/// samples. Steps 1–5 and 8–9 are skipped; shots are numbered from 201.
final class AuditTourTailUITests: AuditTourUITests {
    override func setUp() { super.setUp(); MainActor.assumeIsolated { if AuditTourUITests.n < 200 { AuditTourUITests.n = 200 } } }
    @MainActor override func test01_FirstRunAndNewProject() {}
    @MainActor override func test02_TemplateDesigner() {}
    @MainActor override func test03_ProjectFieldsSettings() {}
    @MainActor override func test04_AddRecordsImportSplit() {}
    @MainActor override func test05_Extraction() {}
    @MainActor override func test07_Patients() { newPatientScreens() }
    @MainActor override func test08_MissingQCCohort() {}
    @MainActor override func test09_ExportVersionsEvaluation() {}
}
