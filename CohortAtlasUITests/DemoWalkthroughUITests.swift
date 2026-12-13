// OiOi Cohort Atlas · first-use walkthrough on the synthetic demo project (zh-Hans).
// Used by .github/workflows/demo-video.yml to record the teaching video, and as an end-to-end smoke test.
// Each scene is marked (DEMOSTEP line in the log + steps.jsonl + a screenshot) so subtitles can be aligned
// to the screen recording. Steps are soft: a missing element is logged as DEMOFAIL and the walk goes on,
// so one changed label never costs the whole recording. Only synthetic demo data is used.

import XCTest
import UIKit

final class DemoWalkthroughUITests: XCTestCase {

    @MainActor
    func testFirstUseWalkthrough() throws {
        continueAfterFailure = true
        let w = Walk(test: self)
        w.run()
        // Hard failures: the flow must reach these screens.
        XCTAssertTrue(w.reached.contains("home"), "never left the first-run screen")
        XCTAssertTrue(w.reached.contains("patientDetail"), "patient page not reached")
        XCTAssertTrue(w.reached.contains("export"), "export not reached")
        if !w.failures.isEmpty { print("DEMOSUMMARY failures: \(w.failures.joined(separator: " | "))") }
    }
}

@MainActor
class Walk {
    let test: XCTestCase
    let app = XCUIApplication()
    let out: URL?
    let isPad: Bool
    var stepNo = 0
    var reached: Set<String> = []
    var failures: [String] = []
    let short: TimeInterval = 1.2
    let dwell: TimeInterval = 2.6

    init(test: XCTestCase) {
        self.test = test
        let env = ProcessInfo.processInfo.environment
        if let dir = env["DEMO_OUT"], !dir.isEmpty {
            let u = URL(fileURLWithPath: dir).appendingPathComponent("steps", isDirectory: true)
            try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
            out = u
        } else {
            out = nil
        }
        isPad = UIDevice.current.userInterfaceIdiom == .pad
    }

    // MARK: the walk

    func run() {
        if isPad { XCUIDevice.shared.orientation = .landscapeLeft }
        app.launchArguments += ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()

        firstRun()
        overview()
        patients()
        documents()
        review()
        fields()
        missingAndQC()
        export()
        settings()
        finish()
    }

    func firstRun() {
        guard waitAny(["队列图谱", "看演示（合成数据）"], timeout: 20) else { fail("first run screen missing"); return }
        mark("intro", "首次启动 · 使用须知")
        pause(dwell)
        scroll()
        mark("intro_notice", "请先阅读：科研用途、伦理批准、本机存储")
        pause(dwell)
        let sw = app.switches.firstMatch
        if sw.waitForExistence(timeout: 5) {
            if !sw.isHittable { scroll() }
            sw.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
            pause(short)
            if (sw.value as? String) != "1" { sw.tap(); pause(short) }
        } else { fail("acknowledge switch missing") }
        mark("intro_ack", "勾选“我已了解”")
        pause(short)
        if tap("看演示（合成数据）") {
            mark("intro_demo", "点“看演示（合成数据）”")
        } else { fail("start demo button") }
        pause(dwell)
    }

    func overview() {
        column = isPad ? 0.38 : 0.5
        if exists("看演示（合成数据）") { fail("intro sheet still visible") }
        reached.insert("home")
        mark("home", "项目首页 · 演示项目已载入")
        pause(dwell)
        openSection("overview", "概览")
        mark("overview", "概览：患者数、变量数、完整度、工作流程")
        pause(dwell)
        scroll()
        mark("overview_flow", "七步工作流程 + 最值得补的变量")
        pause(dwell)
        scroll(down: true)
    }

    func patients() {
        column = isPad ? 0.38 : 0.5
        openSection("patients", "患者")
        mark("patients", "患者列表：研究编号 + 完整度")
        pause(dwell)
        guard tap("DEMO-001") else { fail("patient DEMO-001"); return }
        pause(short)
        reached.insert("patientDetail")
        if isPad { column = 0.78 }
        mark("patient_detail", "患者详情：研究字段一览")
        pause(dwell)
        // scroll to admissions / ward stays
        if scrollTo("住院与转科", maxSwipes: 14) || scrollTo("重症医学科 ICU", maxSwipes: 4) {
            mark("stays", "住院与转科：急诊 → 呼吸科 → ICU → 呼吸科")
            pause(dwell)
        } else { fail("stays section") }
        if scrollTo("重症医学科 ICU", maxSwipes: 4) {
            _ = tap("重症医学科 ICU")
            pause(short)
            mark("stay_icu", "展开 ICU 停留：落在这段时间里的化验自动归入")
            pause(dwell)
            scroll()
            pause(short)
        } else { fail("ICU stay row") }
        scroll()
        mark("observations", "化验与观察记录（体温、生命体征等）")
        pause(dwell)
        scroll()
        pause(short)
        mark("outcomes", "结局：出院去向、院内死亡")
        pause(short)
        backToList()
    }

    func documents() {
        openSection("documents", "文档")
        mark("documents_empty", "文档：上传 PDF / 拍照 / 扫描")
        pause(dwell)
        guard openAddMenu() else { fail("documents + menu"); return }
        mark("documents_menu", "加号菜单：从“文件”导入、扫描、演示化验单")
        pause(dwell)
        guard tap("添加 3 份演示化验单") else { fail("add demo reports"); dismissMenu(); return }
        _ = waitAny(["demo_pleural_fluid.pdf", "demo_serum_tumour_markers.pdf"], timeout: 30)
        pause(short)
        mark("documents_added", "3 份合成化验单已导入（未抽取）")
        pause(dwell)
        guard openAddMenu() else { fail("documents + menu 2"); return }
        guard tap("抽取全部未处理文档") else { fail("extract all"); dismissMenu(); return }
        mark("extracting", "一键抽取：本机读取文字 → 规则识别项目、数值、单位")
        waitGone("正在抽取…", timeout: 90)
        waitGone("正在本机读取文字…", timeout: 30)
        pause(short)
        mark("extracted", "抽取完成，去“核对”确认")
        pause(dwell)
    }

    func review() {
        openSection("review", "核对")
        mark("review_queue", "核对队列：每份文档的待核对数和低置信度数")
        pause(dwell)
        let docName = ["demo_pleural_fluid.pdf", "demo_serum_tumour_markers.pdf", "demo_esr_temperature.pdf"].first { exists($0) }
        guard let docName, tap(docName) else { fail("no document in review queue"); return }
        pause(short)
        reached.insert("review")
        if isPad { column = 0.88 }
        mark("review_doc", "核对页：报告信息 + 抽出的化验结果")
        pause(dwell)
        // provenance: tap a lab row to see the original page with the line highlighted
        let accept = app.buttons.matching(NSPredicate(format: "label == %@", "确认")).firstMatch
        if accept.waitForExistence(timeout: 5) {
            let cell = app.cells.containing(.button, identifier: "确认").firstMatch
            if cell.exists {
                cell.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.2)).tap()
                pause(short)
                mark("review_original", "点一行 → 看原文，高亮该数值所在位置（溯源）")
                pause(dwell + 0.8)
                if !isPad { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).tap(); pause(short) }
                if !isPad && exists("看原文") == false { app.swipeDown(velocity: .fast); pause(short) }
            }
            if accept.isHittable {
                accept.tap()
                pause(short)
                mark("review_accept", "点“确认”：数值正确，记入数据库并留审计记录")
                pause(dwell)
            } else { fail("accept not hittable") }
        } else { fail("no pending lab") }
        // edit another value
        let edit = app.buttons.matching(NSPredicate(format: "label == %@", "修改")).firstMatch
        if edit.waitForExistence(timeout: 4), edit.isHittable {
            edit.tap()
            pause(short)
            mark("review_edit", "点“修改”：改对应项目、数值、单位、采样时间")
            pause(dwell)
            let byLabel = app.textFields["数值或文字结果"]
            let tf = byLabel.exists ? byLabel : app.textFields.firstMatch   // first field = 报告原文 (literal value)
            if tf.waitForExistence(timeout: 3) {
                tf.tap()
                let current = (tf.value as? String) ?? ""
                if !current.isEmpty && current != "数值或文字结果" && current != "报告原文" {
                    tf.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count + 1))
                    tf.typeText(current)   // retype the same synthetic value: shows the edit without changing data
                }
                pause(short)
                mark("review_edit_value", "例如对照原文改正数值；“记住这个写法”会学习同义词")
                pause(dwell)
            } else { fail("value text field") }
            if !tap("保存") { _ = tap("取消") }
            pause(short)
            mark("review_edited", "已修改：标记为人工修正，以后不会被自动抽取覆盖")
            pause(dwell)
        } else { fail("edit button") }
        // accept the rest with high confidence
        if tap("确认所有高置信度") {
            pause(short)
            mark("review_accept_all", "高置信度的一键确认；低置信度的逐条看")
            pause(dwell)
        } else { fail("accept all high (toolbar)") }
        backToList()
    }

    func fields() {
        column = isPad ? 0.38 : 0.5
        openSection("fields", "变量目录")
        mark("fields", "变量目录：字段字典驱动，每个变量有固定 ID、定义、单位")
        pause(dwell)
        if scrollTo("是否入 ICU", maxSwipes: 10), tap("是否入 ICU") {
            pause(short)
            if isPad { column = 0.78 }
            mark("field_icu", "派生变量：是否入 ICU（由转科记录自动计算）")
            pause(dwell)
            scroll()
            pause(short)
            mark("field_icu_rule", "派生规则、完整度、缺此项的患者")
            pause(dwell)
            backToList()
            column = isPad ? 0.38 : 0.5
        } else { fail("field 是否入 ICU") }
        if scrollTo("入 ICU 24 小时内 CRP 最高值", maxSwipes: 4, bothWays: true), tap("入 ICU 24 小时内 CRP 最高值") {
            pause(short)
            mark("field_crp", "时间规则：入 ICU 后 24 小时内 CRP 最高值")
            pause(dwell)
            scroll()
            pause(dwell)
            backToList()
        } else { fail("field CRP 24h") }
        if scrollTo("院内死亡", maxSwipes: 4, bothWays: true), tap("院内死亡") {
            pause(short)
            mark("field_death", "结局变量：院内死亡、自动出院")
            pause(dwell)
            backToList()
        } else { fail("field 院内死亡") }
    }

    func missingAndQC() {
        openSection("missing", "缺失")
        mark("missing", "缺失：哪些变量最值得补，缺失可标注原因（未做/未记录/不适用/无法核实）")
        pause(dwell)
        openSection("qc", "质控")
        mark("qc", "质控：超范围、逻辑冲突、时间不在病区停留内等")
        pause(dwell)
    }

    func export() {
        column = isPad ? 0.38 : 0.5
        openSection("export", "导出")
        guard waitAny(["生成导出包"], timeout: 2) || scrollTo("生成导出包", maxSwipes: 0) || exists("全选") || exists("全不选") else {
            fail("export screen"); return
        }
        reached.insert("export")
        mark("export", "导出第一步：选指标（默认已选必填项）")
        pause(dwell)
        if exists("全选") { _ = tap("全选"); pause(short); mark("export_all", "全选指标"); pause(short) }
        if tap("时间规则") {
            pause(short)
            mark("export_rule", "每个化验指标可设时间规则：锚点前后几天、取最高/首次/最近一次")
            pause(dwell)
            if !tap("保存") { _ = tap("取消") }
            pause(short)
        } else { fail("time rule button") }
        if scrollTo("第二步 · 选形态", maxSwipes: 24) || scrollTo("表格形态", maxSwipes: 2) {
            scroll()
            mark("export_shape", "第二步：选表格形态")
            pause(short)
            if tapPrefix("表格形态") || tapValue("分析宽表 · 一人一行") {
                pause(short)
                mark("export_shape_menu", "宽表（一人一行/一次住院一行/一次病区停留一行）或长表")
                pause(dwell)
                if !tap("指标长表 · 一次测量一行") { fail("long table option") }
                pause(short)
                mark("export_long", "长表：一次测量一行，适合趋势分析")
                pause(dwell)
                if tapPrefix("表格形态") || tapValue("指标长表 · 一次测量一行") {
                    pause(short)
                    _ = tap("分析宽表 · 一人一行")
                    pause(short)
                }
            } else { fail("shape picker") }
        } else { fail("shape section") }
        scroll()
        mark("export_formats", "格式：CSV / Excel（含 Codebook 页）/ REDCap；缺失值写法")
        pause(dwell)
        if scrollTo("生成导出包", maxSwipes: 8), tap("生成导出包") {
            pause(dwell)
            _ = scrollTo("导出包含数据", maxSwipes: 3)
            mark("export_done", "生成导出包：数据 + Codebook + 版本号 + R/Python 读取脚本")
            pause(dwell)
            let share = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "分享")).firstMatch
            if share.waitForExistence(timeout: 4), share.isHittable {
                share.tap()
                pause(dwell)
                mark("export_share", "分享导出包：存到“文件”或发到电脑，用 SPSS / R / Stata 打开")
                pause(dwell)
                dismissShareSheet()
            } else { fail("share link") }
        } else { fail("run export") }
    }

    func settings() {
        goSidebar()
        let gear = app.buttons["settings.open"]
        guard gear.waitForExistence(timeout: 5) else { fail("settings gear"); return }
        gear.tap()
        column = 0.5
        pause(short)
        mark("settings", "设置：语言（跟随系统或 5 种语言）")
        pause(dwell)
        if tap("English") {
            pause(dwell)
            _ = waitAny(["English", "Done"], timeout: 8)
            mark("settings_en", "切换为 English，界面立即改变")
            pause(short)
            if !tap("简体中文", timeout: 8) { fail("back to 简体中文") }
            pause(short)
            _ = waitAny(["完成", "语言"], timeout: 8)
        } else { fail("English row") }
        if scrollTo("本机 AI 模型（可选）", maxSwipes: 8) || scrollTo("下载模型", maxSwipes: 4) {
            scroll()
            pause(short)
            mark("settings_model", "本机 AI 模型 MedGemma（可选，约 4.7 GB）：只展示，不下载")
            pause(dwell + 0.6)
        } else { fail("model section") }
        if scrollTo("隐私与存储", maxSwipes: 6) {
            mark("settings_privacy", "隐私：只存本机、不进 iCloud、研究编号替代身份")
            pause(dwell)
        }
        if !tap("完成") { fail("settings done") }
        pause(short)
    }

    func finish() {
        openSection("overview", "概览")
        mark("end", "回到概览：完整度和待核对数已更新")
        pause(dwell)
    }

    // MARK: navigation helpers

    /// Shows the sidebar (iPhone: pop back to the root; iPad landscape: already visible).
    func goSidebar() {
        for _ in 0..<5 {
            if app.buttons["settings.open"].exists && app.buttons["settings.open"].isHittable { return }
            let back = app.navigationBars.buttons.element(boundBy: 0)
            if back.exists && back.isHittable { back.tap(); pause(0.6) } else { break }
        }
    }

    func openSection(_ id: String, _ title: String) {
        goSidebar()
        let link = app.descendants(matching: .any)["section.\(id)"]
        if link.waitForExistence(timeout: 4) {
            if !link.isHittable { scroll() }
            link.tap()
        } else if !tap(title) {
            fail("section \(id)"); return
        }
        pause(short)
    }

    /// From a detail page back to the list it came from (iPhone pops once; iPad keeps the list visible).
    func backToList() {
        if isPad { return }
        let back = app.navigationBars.buttons.element(boundBy: 0)
        if back.exists && back.isHittable { back.tap(); pause(0.8) }
    }

    func openAddMenu() -> Bool {
        let plus = app.navigationBars.buttons.matching(NSPredicate(format: "label IN %@ OR identifier IN %@",
                                                                   ["Add", "添加", "plus", "新增"], ["plus", "Add"])).firstMatch
        if plus.waitForExistence(timeout: 3), plus.isHittable { plus.tap(); pause(short); return true }
        let last = app.navigationBars.buttons.allElementsBoundByIndex.last { $0.isHittable && $0.label != "设置" }
        if let last { last.tap(); pause(short); return true }
        return false
    }

    func dismissMenu() { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)).tap() }

    func dismissShareSheet() {
        for label in ["关闭", "Close", "取消", "Cancel"] {
            let b = app.buttons[label]
            if b.exists && b.isHittable { b.tap(); pause(short); return }
        }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()
        pause(short)
    }

    // MARK: element helpers

    func element(_ label: String) -> XCUIElement? {
        // one snapshot per lookup (six typed queries made every lookup slow on the Intel runner)
        let pred = NSPredicate(format: "label == %@ AND elementType IN %@", label,
                               [XCUIElement.ElementType.button, .staticText, .cell, .switch, .link, .menuItem].map(\.rawValue))
        let all = app.descendants(matching: .any).matching(pred).allElementsBoundByIndex
        return all.prefix(6).first(where: { $0.isHittable })
    }

    func exists(_ label: String) -> Bool { element(label) != nil }

    @discardableResult func tap(_ label: String, timeout: TimeInterval = 4) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        repeat {
            if let e = element(label) { e.tap(); return true }
            Thread.sleep(forTimeInterval: 0.3)
        } while Date() < end
        return false
    }

    /// Taps a Picker row whose current value is `value` (menu pickers expose the value, not the title).
    func tapValue(_ value: String) -> Bool {
        let e = app.buttons.matching(NSPredicate(format: "value == %@", value)).firstMatch
        if e.exists && e.isHittable { e.tap(); return true }
        return false
    }

    func waitAny(_ labels: [String], timeout: TimeInterval) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        repeat {
            if labels.contains(where: { exists($0) }) { return true }
            Thread.sleep(forTimeInterval: 0.4)
        } while Date() < end
        return false
    }

    func waitGone(_ label: String, timeout: TimeInterval) {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end && app.staticTexts[label].exists { Thread.sleep(forTimeInterval: 0.5) }
    }

    func scrollTo(_ label: String, maxSwipes: Int, bothWays: Bool = false) -> Bool {
        if exists(label) { return true }
        for _ in 0..<maxSwipes {
            scroll()
            if exists(label) { return true }
        }
        if bothWays {
            for _ in 0..<(maxSwipes + 2) {
                scroll(down: true)
                if exists(label) { return true }
            }
        }
        return false
    }

    func pause(_ s: TimeInterval) { Thread.sleep(forTimeInterval: s) }

    /// Tap a text field until it has keyboard focus (a tap during a sheet animation can land without focus), then type.
    func typeInto(_ field: XCUIElement, _ text: String) {
        for _ in 0..<3 {
            field.tap()
            if app.keyboards.firstMatch.waitForExistence(timeout: 3) { field.typeText(text); return }
            pause(0.8)
        }
        fail("no keyboard focus")
    }

    /// iPad + zh-Hans: a swipe over the Pinyin keyboard types letters instead of closing it (run 49120068016).
    /// Use the keyboard's hide key, else Return, else drag in the top of the screen (never over the keyboard).
    func hideKeyboard() {
        guard app.keyboards.count > 0 else { return }
        let keys = app.keyboards.firstMatch.buttons
        for label in ["Hide keyboard", "隐藏键盘", "关闭键盘", "dismiss"] {
            let b = keys[label]
            if b.exists && b.isHittable { b.tap(); pause(0.5); if app.keyboards.count == 0 { return } }
        }
        app.typeText("\n"); pause(0.5)
        if app.keyboards.count > 0 {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)))
            pause(0.5)
        }
    }

    /// Horizontal position of the column being scrolled (iPad landscape: 0.38 = list column, 0.78 = detail).
    var column: CGFloat = 0.5

    /// Gentle scroll by about a third of the screen (a fling overshoots the row we look for).
    func scroll(down: Bool = false) {
        let a = app.coordinate(withNormalizedOffset: CGVector(dx: column, dy: down ? 0.32 : 0.70))
        let b = app.coordinate(withNormalizedOffset: CGVector(dx: column, dy: down ? 0.66 : 0.36))
        a.press(forDuration: 0.05, thenDragTo: b, withVelocity: .slow, thenHoldForDuration: 0.15)
        pause(0.3)
    }

    /// Taps a button whose label starts with `prefix` (menu pickers read "title、value").
    func tapPrefix(_ prefix: String) -> Bool {
        let e = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
        guard e.waitForExistence(timeout: 3) else { return false }
        if !e.isHittable { scroll(down: true) }
        guard e.isHittable else { return false }
        e.tap(); return true
    }

    // MARK: scene markers

    func mark(_ id: String, _ caption: String) {
        stepNo += 1
        let t = Date().timeIntervalSince1970
        print(String(format: "DEMOSTEP\t%.3f\t%02d_%@\t%@", t, stepNo, id, caption))
        let shot = XCUIScreen.main.screenshot()
        let att = XCTAttachment(screenshot: shot)
        att.name = String(format: "%02d_%@", stepNo, id)
        att.lifetime = .keepAlways
        test.add(att)
        guard let out else { return }
        try? shot.pngRepresentation.write(to: out.appendingPathComponent(String(format: "%02d_%@.png", stepNo, id)))
        let line = "{\"t\":\(t),\"n\":\(stepNo),\"id\":\"\(id)\",\"caption\":\"\(caption)\"}\n"
        let f = out.appendingPathComponent("steps.jsonl")
        if let h = try? FileHandle(forWritingTo: f) { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
        else { try? Data(line.utf8).write(to: f) }
    }

    func fail(_ what: String) {
        failures.append(what)
        print("DEMOFAIL\t\(stepNo)\t\(what)")
        // one screenshot per failure (each request can time out on a loaded runner and end the test)
        let shot = XCUIScreen.main.screenshot()
        let att = XCTAttachment(screenshot: shot)
        att.name = "FAIL_\(stepNo)_\(what)"
        att.lifetime = .keepAlways
        test.add(att)
        if let out {
            try? shot.pngRepresentation.write(to: out.appendingPathComponent("FAIL_\(String(format: "%02d", stepNo))_\(what.replacingOccurrences(of: " ", with: "_")).png"))
            // a hierarchy dump makes the next fix a one-shot
            try? app.debugDescription.write(to: out.appendingPathComponent("FAIL_\(String(format: "%02d", stepNo))_tree.txt"), atomically: true, encoding: .utf8)
        }
    }
}
