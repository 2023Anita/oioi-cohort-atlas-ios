// OiOi Cohort Atlas · promo video v3 (branch promo-v3-video only; demo-video.yml only=PromoWalkthroughUITests).
// The whole flow on synthetic data, recorded on an iPhone simulator in zh-Hans. Every scene is a DEMOSTEP mark (log +
// steps.jsonl + screenshot) so the edit can be cut to the recording. Steps are soft (DEMOFAIL + go on).
//
// A · the real flow with the 2026-12-19 synthetic test pack (-CA_STORY -CA_PROMO: the in-app file list offers only
//     TP-records_6pdf.zip, the 44-field template JSON and its REDCap CSV; XCUITest cannot drive the Files picker):
//     welcome → new project → 从文件导入模板 (REDCap CSV preview, then the JSON) → 添加病历: the zip with six records →
//     姓名 + 住院号 read from each record → 用这份病历新建患者 ×6 → extraction (PDF text + rules on the simulator; the
//     simulator cannot run MedGemma, so the progress says 仅规则) → patients → 待处理: 一键确认 with spot checks, a value
//     card, a missing value marked ND and 撤销 → 今天 / 概览 → 分析 → 导出 (wide CSV + Excel) → 科室空间 + invite QR.
// B · the review cards on the b24 fixture (synthetic blood report + LDH / protein conflicts): lab row edited on the
//     card (78 → 80, 已修改 · 撤销), a second reading on the page tapped in, the conflict card (612 → 268 保存修改, then
//     保留这个，其余不采用), and the audit log (原值 → 新值).
// Names (测试甲 … 演示己), 住院号 (SY92619xx) and every value are invented.

import XCTest
import UIKit

final class PromoWalkthroughUITests: XCTestCase {

    @MainActor
    func testA_RealFlow() throws {
        continueAfterFailure = true
        let w = Promo(test: self)
        w.runA()
        if !w.failures.isEmpty { print("DEMOSUMMARY A failures: \(w.failures.joined(separator: " | "))") }
        XCTAssertTrue(w.reached.contains("project"), "project not created")
    }

    @MainActor
    func testB_ReviewCards() throws {
        continueAfterFailure = true
        let w = Promo(test: self)
        w.stepNo = 100
        w.runB()
        if !w.failures.isEmpty { print("DEMOSUMMARY B failures: \(w.failures.joined(separator: " | "))") }
    }
}

@MainActor
final class Promo: Walk {

    let projectName = "胸腔积液队列（合成演示）"

    // MARK: A · real flow

    func runA() {
        app.launchArguments = ["-CA_UITEST", "-CA_STORY", "-CA_PROMO", "-CA_WELCOME", "-CA_B19_AUTOID",
                               "-CA_UNDO_SECONDS", "20", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        welcome()
        newProject()
        addRecords()
        extraction()
        patientsTab()
        inbox()
        overviewAndAnalysis()
        exportData()
        sharing()
        tabTap("today")
        pause(dwell)
        mark("A_end", "回到今天")
        pause(dwell)
    }

    func welcome() {
        let next = el("welcome.next")
        if next.waitForExistence(timeout: 60) {
            pause(1.5)
            mark("A_welcome1", "欢迎页")
            pause(dwell)
            next.tap(); pause(1.2)
            mark("A_welcome2", "欢迎页 2")
            pause(dwell)
            if next.exists && next.isHittable { next.tap(); pause(1.2) }
        } else { fail("welcome.next") }
        let ack = app.switches["intro.ack"]
        guard ack.waitForExistence(timeout: 20) else { fail("intro.ack"); return }
        mark("A_notice", "使用须知：科研用途、伦理、本机存储")
        pause(dwell)
        if !ack.isHittable { scroll() }
        ack.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        pause(short)
        if (ack.value as? String) != "1" { ack.tap(); pause(short) }
        mark("A_ack", "勾选我已了解")
        pause(short)
        if !tapId("intro.startEmpty", wait: 5) { fail("intro.startEmpty") }
        pause(dwell)
    }

    func newProject() {
        let name = el("newProject.name")
        if !name.waitForExistence(timeout: 8) {
            goSidebarRoot()
            if !tapId("projects.new", wait: 6) { fail("projects.new"); return }
            pause(short)
        }
        guard name.waitForExistence(timeout: 8) else { fail("newProject.name"); return }
        mark("A_newproject_empty", "新建项目")
        pause(short)
        typeInto(name, projectName)
        let center = app.textFields.matching(NSPredicate(format: "placeholderValue BEGINSWITH %@ OR label BEGINSWITH %@", "中心编码", "中心编码")).firstMatch
        if center.exists { typeInto(center, "TP") } else { fail("centre code field") }
        hideKeyboard()
        pause(short)
        mark("A_newproject_named", "项目名称、中心编码")
        pause(dwell)
        // 从文件导入模板 (b23): REDCap CSV first (recognised, previewed), then the app's template JSON.
        guard tapId("newProject.importFile", wait: 6, swipes: 4) else { fail("newProject.importFile"); return }
        pause(short)
        guard tapId("templateImport.pick", wait: 8) else { fail("templateImport.pick"); return }
        pause(short)
        mark("A_tpl_files", "选择模板文件（合成示例文件）")
        pause(dwell)
        if tapId("story.file.redcap-data-dictionary_pleural-test-44.csv", wait: 8) {
            if el("templateImport.fieldCount").waitForExistence(timeout: 20) {
                pause(1.5)
                mark("A_tpl_redcap", "REDCap 数据字典：44 个字段")
                pause(dwell)
                scroll(); pause(short)
                mark("A_tpl_redcap_fields", "REDCap 字段预览")
                pause(dwell)
                scroll(down: true); scroll(down: true)
            } else { fail("redcap preview") }
            if tapId("templateImport.chooseOther", wait: 6, swipes: 3) { pause(short) } else { fail("templateImport.chooseOther") }
        } else { fail("story.file redcap") }
        if tapId("story.file.cohort-template_pleural-test-44.cohort-template.json", wait: 8) {
            if el("templateImport.fieldCount").waitForExistence(timeout: 20) {
                pause(1.5)
                mark("A_tpl_json", "队列图谱模板 JSON：44 个字段，含单位、编码表")
                pause(dwell)
                scroll(); pause(short)
                mark("A_tpl_json_fields", "模板字段预览")
                pause(dwell)
                scroll(); pause(short)
                mark("A_tpl_json_fields2", "模板字段预览 2")
                pause(short)
            } else { fail("json preview") }
        } else { fail("story.file json") }
        let confirm = app.buttons.matching(identifier: "templateImport.confirm").firstMatch
        if confirm.waitForExistence(timeout: 6) && confirm.isEnabled { confirm.tap() } else { fail("templateImport.confirm") }
        pause(dwell)
        mark("A_newproject_template", "起点模板：刚导入的 44 字段模板")
        pause(dwell)
        if tapId("newProject.preview", wait: 3, swipes: 3) {
            pause(short)
            mark("A_newproject_preview", "变量预览")
            pause(dwell)
        }
        let create = app.buttons.matching(identifier: "newProject.create").firstMatch
        if create.waitForExistence(timeout: 5) && create.isEnabled { create.tap(); reached.insert("project") } else { fail("newProject.create") }
        pause(dwell)
        mark("A_overview_new", "项目已建好")
        pause(dwell)
    }

    func addRecords() {
        if !tapId("overview.addRecords", wait: 6, swipes: 3) {
            goSidebarRoot()
            if !tapSection("overview") || !tapId("overview.addRecords", wait: 6, swipes: 3) { fail("overview.addRecords"); return }
        }
        pause(short)
        let auto = el("addRecords.autoExtract")
        if auto.waitForExistence(timeout: 8) {
            let sw = auto.switches.firstMatch.exists ? auto.switches.firstMatch : auto
            if (sw.value as? String) != "1" { sw.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap(); pause(short) }
            if (sw.value as? String) != "1" { sw.tap(); pause(short) }
        } else { fail("addRecords.autoExtract") }
        mark("A_add_sources", "添加病历：文件 / 照片 / 扫描，导入后自动抽取")
        pause(dwell)
        guard tapId("addRecords.files", wait: 5) else { fail("addRecords.files"); return }
        pause(short)
        guard tapId("story.file.TP-records_6pdf.zip", wait: 8) else { fail("story.file zip"); return }
        pause(short)
        mark("A_add_zip_picked", "选中压缩包：6 份合成住院病历")
        pause(dwell)
        guard tapId("story.open", wait: 4) else { fail("story.open"); return }
        pause(1.0)
        mark("A_add_unpacking", "本机解压、读取")
        let firstNew = app.buttons.matching(identifier: "addRecords.newPatientFromRecord").firstMatch
        if !firstNew.waitForExistence(timeout: 240) { fail("import result (newPatientFromRecord)") }
        pause(1.5)
        mark("A_add_result", "6 份病历已读取：未识别患者，进入待归档")
        pause(dwell)
        scroll(); pause(short)
        mark("A_add_result_rows", "每份病历：用这份病历新建患者")
        pause(dwell)
        // 用这份病历新建患者 ×6 (姓名 + 住院号 read from each record).
        var made = 0
        for k in 0..<6 {
            let b = app.buttons.matching(identifier: "addRecords.newPatientFromRecord").firstMatch
            if !(b.waitForExistence(timeout: 8)) { break }
            if !b.isHittable { _ = scrollToElement(b) }
            guard b.isHittable else { fail("newPatientFromRecord \(k) not hittable"); break }
            b.tap()
            let ok = app.buttons.matching(identifier: "record.newPatient.confirm").firstMatch
            let deadline = Date().addingTimeInterval(60)
            while !(ok.exists && ok.isEnabled) && Date() < deadline { pause(0.4) }
            guard ok.exists && ok.isEnabled else { fail("record.newPatient.confirm \(k)"); break }
            pause(1.0)
            if k == 0 {
                mark("A_np_first", "从病历读出：姓名、住院号（只存加密指纹）")
                pause(dwell + 1)
            } else if k == 5 {
                mark("A_np_last", "第 6 位")
                pause(short)
            } else {
                mark("A_np_\(k + 1)", "第 \(k + 1) 位")
                pause(0.6)
            }
            ok.tap()
            let gone = Date().addingTimeInterval(20)
            while ok.exists && Date() < gone { pause(0.3) }
            pause(1.2)
            made += 1
        }
        print("DEMONOTE patients made from records: \(made)")
        for _ in 0..<3 { scroll(down: true) }
        mark("A_add_filed", "6 位患者已建，病历已归档")
        pause(dwell)
        // run 50714241850: the first tap landed while the list was still settling after the swipe and the sheet stayed
        // open (no extraction, every later step failed) → let it settle, tap, and tap again until the sheet is gone.
        let done = app.buttons.matching(identifier: "addRecords.done").firstMatch
        let rowInSheet = el("addRecords.originalName")
        var closed = false
        for attempt in 0..<4 {
            // the list is lazy: 完成 is only in the hierarchy once scrolled to (run 50722620295)
            if !done.exists && !rowInSheet.exists { closed = true; break }
            if !(done.exists && done.isHittable) { _ = scrollToElement(done) }
            // run 50738263547: scrollToElement stopped as soon as 完成 counted as hittable — only its top edge showed
            // above the home indicator, so every tap fell into the system gesture area. Scroll on until the whole
            // button is well above the bottom edge (the list bounces at its end, extra swipes are harmless).
            let bottom = app.frame.maxY - 160
            var extra = 0
            while done.exists && done.frame.maxY > bottom && extra < 5 { scroll(); pause(0.6); extra += 1 }
            print("DEMONOTE addRecords.done frame \(done.exists ? done.frame : .zero) window \(app.frame) extra swipes \(extra)")
            pause(1.5)
            // run 50738263547 (FAIL_27 screenshot): 完成 is a .primary pill on the LEFT of a list row, but its
            // accessibility frame is the whole row (16…386 pt). A tap at the frame's centre fell on empty row space and
            // did nothing (the row itself is not a button). Tap the pill: ~46 pt in from the row's left edge.
            if done.exists {
                let f = done.frame
                let dy = (f.maxY > bottom && f.minY < bottom) ? max(8, (bottom - f.minY) / 2) : f.height / 2
                done.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: min(46, f.width / 2), dy: dy)).tap()
                pause(0.8)
                // second try on the label text inside the pill, if XCUITest exposes it
                let label = done.staticTexts.firstMatch
                if (done.exists || rowInSheet.exists) && label.exists && label.isHittable { label.tap() }
            }
            let end = Date().addingTimeInterval(8)
            while (done.exists || rowInSheet.exists) && Date() < end { pause(0.4) }
            if !done.exists && !rowInSheet.exists { closed = true; break }
            print("DEMONOTE addRecords.done: sheet still open after attempt \(attempt + 1)")
        }
        if !closed { fail("addRecords.done (sheet stayed open)") }
        pause(short)
    }

    func extraction() {
        let bar = el("extract.bar")
        if bar.waitForExistence(timeout: 60) {
            pause(1.5)
            mark("A_extract_bar", "后台抽取进度")
            pause(short)
            bar.tap()
            if el("extract.overall").waitForExistence(timeout: 25) {
                pause(1.5)
                mark("A_extract_detail", "抽取进度：每份病历读页、规则识别")
                pause(dwell)
                let end = Date().addingTimeInterval(420)
                while Date() < end {
                    if containing("抽取完成") { break }
                    pause(2)
                }
                pause(1.5)
                mark("A_extract_done", "抽取完成")
                pause(dwell)
                scroll(); pause(short)
                mark("A_extract_done_rows", "每份病历的结果")
                pause(short)
                if !tapId("extract.detail.done", wait: 4) { app.swipeDown(velocity: .fast) }
                pause(short)
            } else { fail("extract.overall") }
        } else { fail("extract.bar") }
    }

    func patientsTab() {
        guard tabTap("patients") else { return }
        pause(dwell)
        mark("A_patients", "患者：研究编号，身份管理员设备上可见姓名、住院号")
        pause(dwell)
        let row = app.cells.element(boundBy: 0)
        let first: XCUIElement? = containing("测试甲") ? anyLabel("测试甲") : (row.exists ? row : nil)
        if let first, first.isHittable {
            first.tap(); pause(dwell)
            mark("A_patient_detail", "患者页：字段按模板分组")
            pause(dwell)
            scroll(); pause(short)
            mark("A_patient_detail2", "患者页 2")
            pause(short)
            backOnce()
        } else { fail("patient row") }
    }

    func inbox() {
        guard tabTap("inbox") else { return }
        pause(dwell)
        mark("A_inbox", "待处理：待核对、缺失、冲突")
        pause(dwell)
        // 一键确认 with the 10 % spot check (3–5 cards).
        if tapId("batch.open", wait: 6, swipes: 2) {
            let pos = el("fix.position")
            if pos.waitForExistence(timeout: 20) {
                for k in 1...6 {
                    guard el("fix.card").exists else { break }
                    pause(1.4)
                    if k == 1 { mark("A_batch_card1", "一键确认前先随机抽检：原件高亮对照") ; pause(dwell) }
                    else { mark("A_batch_card\(k)", "抽检 \(k)") }
                    let save = el("fix.save")
                    guard save.waitForExistence(timeout: 10), save.isEnabled else { fail("fix.save spot \(k)"); break }
                    save.tap()
                    pause(1.4)
                }
                let end = Date().addingTimeInterval(15)
                while el("fix.card").exists && Date() < end { pause(0.4) }
                pause(1.0)
                mark("A_batch_done", "抽检无误，整批确认")
                pause(dwell)
            } else { fail("batch spot check card") }
        } else { fail("batch.open") }
        // One value card by itself.
        for _ in 0..<3 { scroll(down: true) }
        let row = el("inbox.row.review.0")
        if row.waitForExistence(timeout: 6) {
            if !row.isHittable { _ = scrollToElement(row) }
            row.tap()
            if el("fix.card").waitForExistence(timeout: 20) {
                _ = el("fix.original.highlight").waitForExistence(timeout: 15)
                pause(1.5)
                mark("A_card", "核对卡：原文高亮 + 抽取值")
                pause(dwell + 0.6)
                scroll(); pause(short)
                mark("A_card2", "核对卡：确认 / 修改 / 不采用")
                pause(dwell)
                if tapId("fix.accept", wait: 4, swipes: 2) || tapId("fix.save", wait: 2) {
                    pause(1.5)
                    mark("A_card_next", "确认，下一条")
                    pause(short)
                }
                _ = tapId("fix.close", wait: 4)
                pause(short)
            } else { fail("fix.card from review row") }
        } else { fail("inbox.row.review.0") }
        // A missing value: the four reasons, ND, then 撤销.
        if tapId("inbox.seg.missing", wait: 5) {
            pause(short)
            mark("A_missing", "缺失：按变量分组，先补最值得补的")
            pause(dwell)
            let group = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'inbox.group.'")).firstMatch
            if group.waitForExistence(timeout: 5) && group.isHittable {
                group.tap(); pause(short)
                let chip = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'inbox.chip.'")).firstMatch
                if chip.waitForExistence(timeout: 5) && chip.isHittable {
                    chip.tap()
                    if el("fix.card").waitForExistence(timeout: 20) {
                        pause(1.5)
                        let nd = el("fix.missing.ND")
                        if !nd.isHittable { _ = scrollToElement(nd) }
                        mark("A_missing_card", "缺失原因：ND 未查 / NR 未记录 / NA 不适用 / UV 无法核实")
                        pause(dwell + 0.6)
                        if nd.exists && nd.isHittable {
                            nd.tap(); pause(short)
                            mark("A_missing_nd", "标记 ND 未查")
                            pause(short)
                            if tapId("fix.save", wait: 4, swipes: 2) {
                                pause(0.8)
                                if el("undo.bar").waitForExistence(timeout: 6) {
                                    mark("A_undo_bar", "已保存 · 可撤销")
                                    pause(short)
                                    if tapId("undo.button", wait: 3) {
                                        pause(1.2)
                                        mark("A_undone", "已撤销")
                                        pause(short)
                                    } else { fail("undo.button") }
                                } else { fail("undo.bar") }
                            } else { fail("fix.save after ND") }
                        } else { fail("fix.missing.ND") }
                        if el("fix.close").exists { _ = tapId("fix.close", wait: 3) }
                        pause(short)
                    } else { fail("missing card") }
                } else { fail("missing chip") }
            } else { fail("missing group") }
        } else { fail("inbox.seg.missing") }
        _ = tapId("inbox.seg.all", wait: 3)
    }

    func overviewAndAnalysis() {
        if tabTap("today") {
            pause(dwell)
            mark("A_today", "今天：待处理、完整度、继续上次")
            pause(dwell)
        }
        goSidebarRoot()
        pause(short)
        mark("A_sidebar", "全部功能")
        pause(short)
        if tapSection("overview") {
            pause(dwell)
            mark("A_overview", "概览：患者、变量、完整度、待核对")
            pause(dwell)
            scroll(); pause(short)
            mark("A_overview2", "概览：工作流程")
            pause(dwell)
        }
        if tabTap("analyze") {
            pause(dwell)
            mark("A_analyze", "分析：队列筛选")
            pause(dwell)
        }
        goSidebarRoot()
        if tapSection("fields") {
            pause(dwell)
            mark("A_fields", "变量目录：44 个字段")
            pause(dwell)
        }
    }

    func exportData() {
        goSidebarRoot()
        guard tapSection("export") else { return }
        pause(dwell)
        mark("A_export", "导出：只导出已核对的值，不含身份信息")
        pause(dwell)
        if scrollTo("第二步 · 选形态", maxSwipes: 30) {
            scroll(); pause(short)
            mark("A_export_shape", "宽表一人一行，CSV + Excel")
            pause(dwell)
        } else { fail("export step2") }
        if scrollTo("生成导出包", maxSwipes: 8), tap("生成导出包") {
            pause(dwell)
            let share = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "分享")).firstMatch
            _ = share.waitForExistence(timeout: 20)
            if !share.isHittable { scroll() }
            pause(short)
            mark("A_export_done", "导出包：数据 + Codebook + 版本 + R/Python 脚本")
            pause(dwell)
        } else { fail("生成导出包") }
    }

    func sharing() {
        goSidebarRoot()
        guard tapSection("sharing") else { return }
        pause(dwell)
        mark("A_space", "科室空间：端到端加密，在成员设备之间同步")
        pause(dwell)
        if tapId("sharing.create", wait: 5, swipes: 6) {
            pause(short)
            let h = el("space.hospital")
            if h.waitForExistence(timeout: 8) {
                typeInto(h, "示例市第一人民医院")
                let d = el("space.department")
                if d.exists { typeInto(d, "呼吸与危重症医学科") }
                hideKeyboard()
                mark("A_space_form", "创建科室空间")
                pause(dwell)
                if !tapId("space.createConfirm", wait: 4) { fail("space.createConfirm") }
                pause(dwell)
                mark("A_space_created", "本机成为空间管理员")
                pause(dwell)
            } else { fail("space form") }
        } else { fail("sharing.create") }
        if tapId("sharing.invite", wait: 5, swipes: 8) {
            pause(short)
            mark("A_invite_form", "邀请成员：角色、有效期")
            pause(dwell)
            if tapId("invite.make", wait: 5, swipes: 3) {
                pause(dwell)
                let copy = el("invite.copy")
                for _ in 0..<4 where !(copy.exists && copy.isHittable) { scroll() }
                mark("A_invite_qr", "邀请二维码：同事当面扫码加入")
                pause(dwell + 0.6)
            } else { fail("invite.make") }
            if !tap("完成") { app.swipeDown(velocity: .fast) }
            pause(short)
        } else { fail("sharing.invite") }
        let nearby = el("sharing.nearby")
        if scrollToElement(nearby) {
            mark("A_nearby", "附近自动同步")
            pause(dwell)
        }
    }

    // MARK: B · review cards (b24 fixture)

    func runB() {
        app.launchArguments = ["-CA_UITEST", "-CA_UNDO_SECONDS", "20", "-CA_UITEST_FIXTURE", "b24",
                               "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        guard el("inbox.row.review.0").waitForExistence(timeout: 60) else { fail("b24 review rows"); return }
        pause(1.5)
        mark("B_inbox", "待处理（化验单合成示例）")
        pause(dwell)
        // ① 化验行卡: the input on the card, 78 → 80.
        if openRow("单核细胞") {
            let input = el("fix.lab.input")
            if input.waitForExistence(timeout: 10) {
                _ = el("fix.original.highlight").waitForExistence(timeout: 20)
                pause(1.5)
                mark("B_lab_card", "化验行卡：原件高亮，数值直接可改")
                pause(dwell + 0.6)
                replace(input, with: "80")
                pause(1.0)
                mark("B_lab_changed", "改成 80：显示原读数，按钮变成保存")
                pause(dwell)
                hideCardKeyboard()
                if tapId("fix.accept", wait: 4) {
                    pause(0.6)
                    mark("B_lab_saved", "已修改 · 可撤销，写入审计")
                    pause(short + 0.8)
                }
            } else { fail("fix.lab.input") }
            closeCard()
        }
        // ② a second reading on the same page: tap it in.
        if openRow("葡萄糖") {
            let input = el("fix.lab.input")
            if el("fix.candidates").waitForExistence(timeout: 10) && input.waitForExistence(timeout: 5) {
                pause(1.2)
                mark("B_candidates", "同一页有两个读数")
                pause(dwell)
                var picked = false
                for i in 0..<3 {
                    let c = el("fix.lab.candidate.\(i)")
                    if c.exists && c.label.contains("7.8") { c.tap(); picked = true; break }
                }
                if picked {
                    pause(1.0)
                    mark("B_candidate_picked", "点一下候选值，直接填入")
                    pause(dwell)
                    hideCardKeyboard()
                    _ = tapId("fix.accept", wait: 4)
                    pause(1.5)
                } else { fail("candidate 7.8") }
            } else { fail("fix.candidates") }
            closeCard()
        }
        // ③ 字段卡 (value card) beside it.
        let fieldRow = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'inbox.row.review' AND label CONTAINS '乳酸脱氢酶'")).firstMatch
        if scrollToElement(fieldRow) {
            fieldRow.tap()
            if el("fix.input").waitForExistence(timeout: 20) {
                pause(1.5)
                mark("B_field_card", "字段卡：值来自化验项，可直接改，或标缺失原因")
                pause(dwell)
                scroll(); pause(short)
                mark("B_field_card2", "字段卡：缺失原因 ND / NR / NA / UV")
                pause(dwell)
            } else { fail("fix.input") }
            closeCard()
        } else { fail("乳酸脱氢酶 field row") }
        for _ in 0..<4 { app.swipeDown(velocity: .fast) }
        // ④ 冲突卡.
        if tapId("inbox.seg.conflict", wait: 5) { pause(short); mark("B_conflicts", "冲突：同一时间有不同结果"); pause(dwell) }
        // run 50714241850: picking the 7.8 candidate above made a glucose conflict that sorts first → open the
        // LDH and the protein conflicts by their labels, one card each, closing the card in between.
        if openConflict("胸水乳酸脱氢酶") {
            pause(1.5)
            mark("B_conflict_card", "冲突卡：逐条列出，点哪条改哪条")
            pause(dwell + 0.6)
            editLDH()
            closeCard()
        }
        if openConflict("胸水总蛋白") {
            pause(1.2)
            keepOne()
            closeCard()
        }
        if tapId("inbox.seg.conflict", wait: 4) { pause(short) }
        mark("B_conflicts_done", "冲突已处理")
        pause(dwell)
        if el("fix.card").exists { closeCard() }
        // ⑤ 审计日志.
        goSidebarRoot()
        if tapSection("versions") {
            pause(short)
            if tap("审计日志", timeout: 8) {
                pause(dwell)
                mark("B_audit", "审计日志：原值 → 新值，谁、何时")
                pause(dwell + 1)
            } else { fail("审计日志 tab") }
        }
    }

    private func editLDH() {
        guard let row = dupRow("612") else { fail("612 row"); return }
        row.tap()
        let input = el("fix.lab.input")
        guard input.waitForExistence(timeout: 10) else { fail("dup input"); return }
        _ = el("fix.original.highlight").waitForExistence(timeout: 15)
        pause(1.2)
        mark("B_conflict_row", "点 612：上面是它的原件，下面就地修改")
        pause(dwell)
        replace(input, with: "268")
        pause(0.8)
        hideCardKeyboard()
        mark("B_conflict_edit", "改成 268，保存修改")
        pause(short)
        if !tapId("fix.dup.save", wait: 4) { fail("fix.dup.save") }
        pause(1.8)
    }

    private func keepOne() {
        let end = Date().addingTimeInterval(15)
        var row = dupRow("45")
        while row == nil && Date() < end { pause(0.5); row = dupRow("45") }
        guard let row else { fail("45 row"); return }
        row.tap()
        if el("fix.dup.keepOnly").waitForExistence(timeout: 10) {
            pause(1.2)
            mark("B_keep_one", "保留这个，其余不采用")
            pause(dwell)
            _ = tapId("fix.dup.keepOnly", wait: 3)
            pause(1.8)
        } else { fail("fix.dup.keepOnly") }
    }

    private func openConflict(_ text: String) -> Bool {
        if !el("inbox.seg.conflict").exists { for _ in 0..<4 { app.swipeDown(velocity: .fast) } }
        _ = tapId("inbox.seg.conflict", wait: 4)
        pause(1.0)
        let row = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'inbox.row.conflict' AND label CONTAINS %@", text)).firstMatch
        let target = row.waitForExistence(timeout: 5) ? row
            : app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        guard scrollToElement(target) else { fail("conflict row \(text)"); return false }
        target.tap()
        guard el("fix.dup").waitForExistence(timeout: 20) else { fail("fix.dup \(text)"); return false }
        return true
    }

    private func dupRow(_ text: String) -> XCUIElement? {
        for i in 0..<4 {
            let r = el("fix.dup.row.\(i)")
            if r.waitForExistence(timeout: i == 0 ? 6 : 1) && r.label.contains(text) { return r }
        }
        return nil
    }

    private func openRow(_ text: String) -> Bool {
        let row = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        guard scrollToElement(row) else { fail("row \(text)"); return false }
        row.tap()
        guard el("fix.card").waitForExistence(timeout: 20) else { fail("card \(text)"); return false }
        return true
    }

    private func closeCard() {
        if el("fix.close").waitForExistence(timeout: 5) { el("fix.close").tap() }
        pause(1.5)
        for _ in 0..<4 { app.swipeDown(velocity: .fast) }
    }

    private func hideCardKeyboard() {
        if tapId("fix.hideKeyboard", wait: 3) {
            let end = Date().addingTimeInterval(5)
            while app.keyboards.count > 0 && Date() < end { pause(0.3) }
        }
    }

    private func replace(_ field: XCUIElement, with text: String) {
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        pause(0.6)
        let n = ((field.value as? String) ?? "").count + 2
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: n))
        field.typeText(text)
    }

    // MARK: helpers

    func el(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }

    func containing(_ text: String) -> Bool {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch.exists
    }

    func anyLabel(_ text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    @discardableResult
    func tapId(_ id: String, wait: TimeInterval = 5, swipes: Int = 0) -> Bool {
        let e = el(id)
        _ = e.waitForExistence(timeout: wait)
        if swipes > 0 && !(e.exists && e.isHittable) {
            for _ in 0..<swipes { scroll(); if e.exists && e.isHittable { break } }
            if !(e.exists && e.isHittable) { for _ in 0..<(swipes + 1) { scroll(down: true); if e.exists && e.isHittable { break } } }
        }
        guard e.exists && e.isHittable else { return false }
        e.tap()
        return true
    }

    func scrollToElement(_ e: XCUIElement, swipes: Int = 10) -> Bool {
        if e.waitForExistence(timeout: 3) && e.isHittable { return true }
        for _ in 0..<swipes { scroll(); if e.exists && e.isHittable { return true } }
        for _ in 0..<(swipes + 2) { scroll(down: true); if e.exists && e.isHittable { return true } }
        return false
    }

    @discardableResult
    func tabTap(_ tab: String) -> Bool {
        let t = el("tab.\(tab)")
        if t.waitForExistence(timeout: 6) && t.isHittable { t.tap(); pause(short); return true }
        // the tab bar hides on pushed pages: back to the root first
        goSidebarRoot()
        if t.waitForExistence(timeout: 3) && t.isHittable { t.tap(); pause(short); return true }
        if tapSection(tab == "collect" ? "documents" : tab == "analyze" ? "cohort" : tab) { return true }
        fail("tab.\(tab)")
        return false
    }

    /// iPhone: the sidebar root (all sections) via the UI-test hook, else the back button.
    func goSidebarRoot() {
        let hook = app.buttons["uitest.sidebar"]
        if hook.exists && hook.isHittable { hook.tap(); pause(0.8) }
        for _ in 0..<3 {
            if el("section.overview").exists { return }
            let back = app.navigationBars.buttons.element(boundBy: 0)
            if back.exists && back.isHittable && back.identifier != "settings.open" { back.tap(); pause(0.7) } else { break }
        }
    }

    @discardableResult
    func tapSection(_ id: String) -> Bool {
        let cell = el("section.\(id)")
        if !cell.waitForExistence(timeout: 4) { goSidebarRoot() }
        if !(cell.exists && cell.isHittable) {
            let list = app.collectionViews.firstMatch
            if list.exists {
                for _ in 0..<4 { list.swipeDown(velocity: .fast) }
                for _ in 0..<10 { if cell.exists && cell.isHittable { break }; list.swipeUp(velocity: .slow) }
            }
        }
        guard cell.exists && cell.isHittable else { fail("section \(id)"); return false }
        cell.tap()
        pause(short)
        return true
    }

    func backOnce() {
        let back = app.navigationBars.buttons.element(boundBy: 0)
        if back.exists && back.isHittable { back.tap(); pause(0.8) }
    }
}
