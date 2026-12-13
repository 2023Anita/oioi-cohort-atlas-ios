// OiOi Cohort Atlas · the b8 guide video: ONE continuous data-curation story on synthetic data (zh-Hans), recorded by
// .github/workflows/demo-video.yml (only=StoryWalkthroughUITests). The app runs with -CA_UITEST (fresh in-memory
// database) and -CA_STORY (synthetic sample files in Documents/示例文件; file imports open that folder in-app,
// because XCUITest cannot drive the system Files picker). Every scene is a DEMOSTEP mark (log + steps.jsonl +
// screenshot) so the narration can be aligned to the recording. Steps are soft (DEMOFAIL + go on).
//
// Story: 科室空间 + 项目（胸腔积液模板）→ 字段字典 / Field ID / Codebook → 导入总表、看缺失 → 导入 PDF（文字版、扫描件、
// 手机照片）→ 抽取 + 左原文右字段核对 → 日期平移 → 住院 / 转入 ICU、派生变量 → 质控 → 病程时间轴 → 队列检索 →
// 邀请成员 / 附近同步 / .cohortsync 包 → 第二中心映射 / 多中心汇总 → 冻结版本 → 导出宽表 / 长表 + Codebook →
// 模型下载（同意并下载）+ 评测页 → 只读成员的视角（同事的手机，单独启动）。

import XCTest

final class StoryWalkthroughUITests: XCTestCase {
    @MainActor
    func testDataCurationStory() throws {
        continueAfterFailure = true
        let s = Story(test: self)
        s.run()
        XCTAssertTrue(s.reached.contains("project"), "project not created")
        XCTAssertTrue(s.reached.contains("review"), "review not reached")
        XCTAssertTrue(s.reached.contains("export"), "export not reached")
        if !s.failures.isEmpty { print("DEMOSUMMARY failures: \(s.failures.joined(separator: " | "))") }
    }
}

@MainActor
final class Story: Walk {
    let projectName = "胸腔积液 · Wang 评分验证（合成）"

    override func run() {
        if isPad { XCUIDevice.shared.orientation = .landscapeLeft }
        app.launchArguments = ["-CA_UITEST", "-CA_STORY", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        intro()
        newProject()
        departmentSpace()
        dictionary()
        importTable()
        importDocuments()
        reviewDocs()
        staysAndDerived()
        qualityControl()
        chronology()
        cohortSearch()
        collaborate()
        secondCentre()
        freezeVersion()
        exportData()
        modelAndEvaluation()
        viewerPhone()
    }

    // MARK: chapters

    func intro() {
        guard waitAny(["队列图谱", "开始使用"], timeout: 30) else { fail("first run screen"); return }
        mark("intro", "首次启动：使用须知")
        pause(dwell)
        scroll()
        let sw = app.switches["intro.ack"]
        if sw.waitForExistence(timeout: 5) {
            sw.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
            pause(short)
            if (sw.value as? String) != "1" { sw.tap(); pause(short) }
        } else { fail("ack switch") }
        mark("intro_ack", "勾选我已了解")
        pause(short)
        let start = app.buttons["intro.startEmpty"]
        if start.waitForExistence(timeout: 4) { start.tap() } else { fail("start empty") }
        pause(dwell)
    }

    func newProject() {
        goHome()
        let b = app.buttons["projects.new"]
        guard b.waitForExistence(timeout: 8) else { fail("projects.new"); return }
        mark("empty_home", "空白首页：新建项目或加入科室空间")
        pause(short)
        b.tap()
        pause(short)
        let name = app.textFields["newProject.name"]
        guard name.waitForExistence(timeout: 8) else { fail("project name field"); return }
        typeInto(name, projectName)
        let center = app.textFields.matching(NSPredicate(format: "placeholderValue BEGINSWITH %@ OR label BEGINSWITH %@", "中心编码", "中心编码")).firstMatch
        if center.exists { typeInto(center, "C01") } else { fail("centre code field") }
        let ethics = app.textFields.matching(NSPredicate(format: "placeholderValue == %@ OR label == %@", "伦理批件号", "伦理批件号")).firstMatch
        if ethics.exists { typeInto(ethics, "SYN-2026-001") }
        mark("new_project", "新建项目：名称、中心编码 C01、伦理批件号")
        pause(dwell)
        hideKeyboard()
        if scrollTo("胸腔积液（合成示例）", maxSwipes: 6), tap("胸腔积液（合成示例）") {
            pause(short)
            mark("template", "选模板：胸腔积液（Wang 评分变量 + 住院 / ICU / 结局变量）")
            pause(dwell)
        } else { fail("pleural template row") }
        if scrollTo("导入时按患者平移日期（推荐）", maxSwipes: 6) {
            mark("date_shift_policy", "日期平移：导入时每位患者整体平移同样的天数")
            pause(dwell)
        } else { fail("date shift policy") }
        let create = app.buttons["newProject.create"]
        if create.waitForExistence(timeout: 4), create.isEnabled { create.tap() } else { fail("create project") }
        pause(dwell)
        reached.insert("project")
        openSection("overview", "概览")
        mark("project_overview", "项目概览：七步工作流程")
        pause(dwell)
    }

    func departmentSpace() {
        openSection("sharing", "协作")
        let create = app.buttons["sharing.create"]
        guard scrollToElement(create) else { fail("sharing.create"); return }
        mark("sharing_intro", "协作：科室空间，数据只在成员设备之间加密传递")
        pause(dwell)
        create.tap()
        pause(short)
        let h = app.textFields["space.hospital"]
        guard h.waitForExistence(timeout: 6) else { fail("space form"); return }
        h.tap(); h.typeText("合成医院")
        let d = app.textFields["space.department"]
        d.tap(); d.typeText("呼吸与危重症医学科")
        mark("space_form", "创建科室空间：医院、科室")
        pause(dwell)
        let ok = app.buttons["space.createConfirm"]
        if ok.exists { ok.tap() } else { fail("space.createConfirm") }
        pause(dwell)
        mark("space_created", "本机成为管理员，项目已在空间里")
        pause(dwell)
    }

    func dictionary() {
        openSection("fields", "变量目录")
        mark("catalog", "变量目录：每个变量有固定的 Field ID、定义、单位")
        pause(dwell)
        if scrollTo("胸水 ADA", maxSwipes: 6), tap("胸水 ADA") {
            pause(short)
            if isPad { column = 0.78 }
            mark("field_ada", "变量详情：Field ID、定义、取值规则、修订历史")
            pause(dwell)
            scroll()
            mark("field_ada_rule", "派生规则：索引胸穿前后 1 天的胸水 ADA")
            pause(dwell)
            backToList()
            column = isPad ? 0.38 : 0.5
        } else { fail("field 胸水 ADA") }
        let menu = app.buttons["变量目录操作"]
        if menu.waitForExistence(timeout: 4) {
            menu.tap(); pause(short)
            mark("catalog_menu", "新建变量、模板库、同义词表、导出 Codebook")
            pause(dwell)
            if tap("导出 Codebook（变量说明页）") {
                pause(dwell)
                mark("codebook", "Codebook 已生成：每个变量一页说明")
                pause(dwell)
            } else { fail("codebook export"); dismissMenu() }
        } else { fail("catalog menu") }
    }

    func importTable() {
        openSection("overview", "概览")
        guard openOverviewMenu() else { return }
        guard tap("导入已有表格") else { fail("import table item"); dismissMenu(); return }
        pause(short)
        _ = tap("选择文件", timeout: 6)
        pause(short)
        mark("table_pick", "选择科室原来的总表（Excel）")
        pause(short)
        guard tapStoryFile("总表_胸腔积液_合成.xlsx") else { return }
        pause(dwell)
        mark("table_identifiers", "姓名、身份证号、电话列自动识别并划掉，不会存入")
        pause(dwell + 0.6)
        scroll()
        mark("table_mapping", "列 → 变量对应：年龄、性别、索引胸穿日期、最终裁定…")
        pause(dwell)
        if !tap("导入", timeout: 4) { fail("import run") }
        pause(dwell)
        mark("table_done", "导入完成：12 位患者，研究编号 C01-0001…")
        pause(short)
        openSection("missing", "缺失")
        mark("missing", "缺失：哪些变量最值得补、哪些可以从病历里抽取")
        pause(dwell)
        let row = app.cells.containing(NSPredicate(format: "label CONTAINS %@", "胸水 ADA")).firstMatch
        if row.waitForExistence(timeout: 3), row.isHittable {
            row.tap(); pause(short)
            if isPad { column = 0.78 }
            mark("missing_detail", "缺这个变量的患者，可标注原因：未做 / 未记录 / 不适用")
            pause(dwell)
            backToList()
            column = isPad ? 0.38 : 0.5
        }
    }

    func importDocuments() {
        openSection("documents", "文档")
        mark("documents_empty", "文档：上传病历和化验单")
        pause(short)
        importFor(patient: "C01-0001", files: ["C01-0001_胸水生化_文字版.pdf", "C01-0001_血清肿瘤标志物_文字版.pdf", "C01-0001_出院记录_扫描件.pdf"],
                  caption: "给 C01-0001 选三份：两份文字版 PDF、一份扫描件")
        importFor(patient: "C01-0008", files: ["C01-0008_肿瘤标志物_手机照片.jpg"], caption: "给 C01-0008 加一张手机拍的化验单照片")
        mark("documents_added", "4 份文档已导入：本机读取文字，身份信息先抹掉再保存")
        pause(dwell)
        guard openDocsMenu(item: "抽取全部未处理文档") else { fail("documents menu 2"); return }
        guard tap("抽取全部未处理文档") else { fail("extract all"); dismissMenu(); return }
        mark("extracting", "一键抽取：识别项目、数值、单位、采样时间")
        waitGone("正在抽取…", timeout: 180)
        waitGone("正在本机读取文字…", timeout: 60)
        pause(short)
        mark("extracted", "抽取完成，去“核对”逐条确认")
        pause(dwell)
    }

    private func importFor(patient: String, files: [String], caption: String) {
        guard openDocsMenu(item: "从“文件”导入") else { fail("documents menu"); return }
        guard tap("从“文件”导入") else { fail("from files"); dismissMenu(); return }
        pause(short)
        // run 49124248303 (iPad): C01-0008 sat below the medium-detent patient sheet and the open sheet blocked every
        // later chapter, so scroll inside the sheet and close it when the patient cannot be found.
        guard pickPatient(patient) else { fail("patient \(patient) in picker"); dismissSheet(); return }
        pause(1.5)
        for f in files {
            if !tapStoryFile(f) { continue }
            pause(0.5)
        }
        mark("pick_\(patient)", caption)
        pause(dwell)
        let open = app.buttons["story.open"]
        if open.exists && open.isEnabled { open.tap() } else { fail("story.open"); dismissSheet() }
        waitGone("正在本机读取文字…", timeout: 120)
        pause(dwell)
    }

    func reviewDocs() {
        openSection("review", "核对")
        mark("review_queue", "核对队列：每份文档的待核对数、低置信度数")
        pause(dwell)
        guard tap("C01-0001_胸水生化_文字版.pdf", timeout: 6) else { fail("review doc 1"); return }
        reached.insert("review")
        if isPad { column = 0.88 }
        pause(dwell)
        mark("review_split", "左边原文、右边字段：报告信息 + 抽出的化验结果")
        pause(dwell)
        if exists("日期平移") || scrollTo("日期平移", maxSwipes: 2) {
            mark("review_dateshift", "日期平移：这位患者的所有日期统一平移，间隔不变")
            pause(dwell)
        } else { fail("date shift row") }
        let firstAccept = app.buttons["lab.accept"].firstMatch
        if firstAccept.waitForExistence(timeout: 6) || scrollToElement(firstAccept, swipes: 4) {
            let cell = app.cells.containing(.button, identifier: "lab.accept").firstMatch
            if cell.exists && cell.isHittable {
                cell.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.2)).tap()
            } else {
                firstAccept.coordinate(withNormalizedOffset: CGVector(dx: -2.5, dy: -1.5)).tap()
            }
            pause(short)
            mark("review_original", "点一行：原文里高亮这个数值的位置（溯源）")
            pause(dwell + 0.6)
            // iPhone always, iPad when the sidebar leaves the detail too narrow for side by side (run 49130351928):
            // the original opens as a sheet that hid the accept / edit / reject buttons
            if !isPad || app.buttons["表单控制柄"].exists { dismissSheet() }
        } else { fail("pending lab row") }
        let accept = app.buttons["lab.accept"].firstMatch
        if !(accept.exists && accept.isHittable) { _ = scrollToElement(accept, swipes: 4) }
        if accept.waitForExistence(timeout: 4), accept.isHittable {
            accept.tap(); pause(short)
            mark("review_accept", "确认：数值正确，写入数据库并留审计记录")
            pause(dwell)
        } else { fail("accept") }
        let edit = app.buttons["lab.edit"].firstMatch
        if !(edit.exists && edit.isHittable) { _ = scrollToElement(edit, swipes: 4) }
        if edit.waitForExistence(timeout: 4), edit.isHittable {
            edit.tap(); pause(short)
            mark("review_edit", "修改：改项目、数值、单位或时间；可“记住这个写法”")
            pause(dwell)
            if !tap("保存") && !tap("取消") { dismissSheet() }
            pause(short)
            if app.buttons["lab.edit"].exists && !app.buttons["lab.edit"].isHittable { dismissSheet() }
        } else { fail("edit") }
        let reject = app.buttons["lab.reject"].firstMatch
        if !(reject.exists && reject.isHittable) { _ = scrollToElement(reject, swipes: 4) }
        if reject.waitForExistence(timeout: 4), reject.isHittable {
            reject.tap(); pause(short)
            mark("review_reject", "不采用：抽错的行不进入数据")
            pause(dwell)
        } else { fail("reject") }
        if tap("确认所有高置信度") {
            pause(short)
            mark("review_accept_all", "高置信度一键确认，低置信度的逐条看")
            pause(dwell)
        } else { fail("accept all high") }
        backToList()
        column = isPad ? 0.38 : 0.5
        if tap("C01-0001_出院记录_扫描件.pdf", timeout: 5) {
            if isPad { column = 0.88 }
            pause(dwell)
            mark("review_scan", "扫描件：本机 OCR 识别，常见错字自动校正（Sa02→SaO2）")
            pause(dwell)
            scroll()
            mark("review_scan_events", "出院记录里的诊断、操作、用药也一并抽出待核对")
            pause(dwell)
            _ = tap("确认所有高置信度")
            pause(short)
            backToList()
            column = isPad ? 0.38 : 0.5
        } else { fail("scan doc") }
        if tap("C01-0008_肿瘤标志物_手机照片.jpg", timeout: 5) {
            if isPad { column = 0.88 }
            pause(dwell)
            mark("review_photo", "手机照片：同样识别成结构化结果")
            pause(dwell)
            _ = tap("确认所有高置信度")
            pause(short)
            backToList()
            column = isPad ? 0.38 : 0.5
        } else { fail("photo doc") }
    }

    func staysAndDerived() {
        openSection("overview", "概览")
        guard openOverviewMenu() else { return }
        guard tap("导入转科记录") else { fail("transfer import item"); dismissMenu(); return }
        pause(short)
        _ = tap("选择文件", timeout: 6)
        pause(short)
        guard tapStoryFile("转科记录_合成.csv") else { return }
        pause(dwell)
        mark("transfers_columns", "转科记录：自动认出住院次数、科室、转入转出时间")
        pause(dwell)
        if !tap("导入", timeout: 4) { fail("transfer import run") }
        pause(dwell)
        openSection("patients", "患者")
        mark("patients", "患者列表：研究编号 + 完整度")
        pause(short)
        guard tap("C01-0001", timeout: 6) else { fail("patient C01-0001"); return }
        if isPad { column = 0.78 }
        pause(dwell)
        mark("patient_detail", "患者详情：所有研究字段一页看全")
        pause(dwell)
        if scrollTo("重症医学科 ICU", maxSwipes: 16) {
            mark("stays", "住院与转科：呼吸科 → ICU → 呼吸科")
            pause(dwell)
            _ = tap("重症医学科 ICU")
            pause(short)
            mark("stay_icu", "ICU 停留里的化验按时间自动归入")
            pause(dwell)
        } else { fail("ICU stay") }
        backToList()
        column = isPad ? 0.38 : 0.5
        openSection("fields", "变量目录")
        if scrollTo("是否入 ICU", maxSwipes: 12), tap("是否入 ICU") {
            if isPad { column = 0.78 }
            pause(short)
            mark("derived_icu", "派生变量：是否入 ICU、ICU 天数，由转科记录自动计算")
            pause(dwell)
            backToList()
            column = isPad ? 0.38 : 0.5
        } else { fail("field 是否入 ICU") }
    }

    func qualityControl() {
        openSection("qc", "质控")
        mark("qc", "质控：超范围、逻辑冲突、时间不在住院期内")
        pause(dwell)
        let row = app.cells.element(boundBy: 1)
        if row.waitForExistence(timeout: 3), row.isHittable {
            row.tap(); pause(short)
            if isPad { column = 0.78 }
            mark("qc_detail", "每条问题说明原因，点进去直接改")
            pause(dwell)
            backToList()
            column = isPad ? 0.38 : 0.5
        }
    }

    func chronology() {
        openSection("patients", "患者")
        guard tap("C01-0001", timeout: 6) else { fail("patient for chronology"); return }
        if isPad { column = 0.78 }
        pause(short)
        let link = app.descendants(matching: .any)["patient.chronology"]
        if link.waitForExistence(timeout: 5) {
            link.tap(); pause(dwell)
            mark("chrono", "病程时间轴：以索引胸穿为 D0，化验、事件、文档按天排开")
            pause(dwell)
            scroll()
            mark("chrono_trend", "可按类别筛选，看化验趋势")
            pause(dwell)
            popBack()
        } else { fail("chronology link") }
        backToList()
        column = isPad ? 0.38 : 0.5
    }

    func cohortSearch() {
        openSection("cohort", "队列检索")
        mark("cohort", "队列检索：按变量条件筛患者")
        pause(dwell)
        let add = app.buttons["cohort.addCondition"]
        guard scrollToElement(add) else { fail("cohort.addCondition"); return }
        add.tap(); pause(short)
        mark("cohort_condition", "添加条件：选变量、比较方式、值")
        pause(dwell)
        let save = app.buttons["cohort.conditionSave"]
        if save.waitForExistence(timeout: 6) { save.tap() } else { fail("condition save") }
        pause(short)
        mark("cohort_attrition", "每一步命中和剩余人数（纳入流程图）")
        pause(dwell)
        for _ in 0..<3 { scroll(down: true) }
        let name = app.textFields["cohort.name"]
        if name.waitForExistence(timeout: 4), name.isHittable {
            name.tap(); name.typeText("有基线年龄的患者")
            hideKeyboard()
        }
        let saveQ = app.buttons["cohort.save"]
        if scrollToElement(saveQ), saveQ.isEnabled { saveQ.tap(); pause(short); mark("cohort_saved", "保存检索，随科室空间同步给同事"); pause(dwell) }
        else { fail("cohort save") }
    }

    func collaborate() {
        openSection("sharing", "协作")
        let invite = app.buttons["sharing.invite"]
        if scrollToElement(invite) {
            invite.tap(); pause(short)
            mark("invite_form", "邀请成员：角色（录入 / 只读）、有效期、可加入设备数")
            pause(dwell)
            let make = app.buttons["invite.make"]
            if make.waitForExistence(timeout: 5) { make.tap() } else { fail("invite.make") }
            pause(dwell)
            let copy = app.buttons["invite.copy"]
            for _ in 0..<4 where !(copy.exists && copy.isHittable) { scroll() }
            mark("invite_qr", "邀请二维码：同事当面扫码加入")
            pause(dwell + 0.6)
            if !tap("完成") { app.swipeDown(velocity: .fast) }
            pause(short)
        } else { fail("sharing.invite") }
        let nearby = app.descendants(matching: .any)["sharing.nearby"]
        if scrollToElement(nearby) {
            mark("nearby", "附近自动同步：同一 Wi‑Fi 或彼此附近，自动互换新数据（含 PDF）")
            pause(dwell)
        } else { fail("sharing.nearby") }
        let export = app.buttons["sharing.export"]
        if scrollToElement(export) {
            export.tap(); pause(dwell)
            mark("package", "或导出加密变更包 .cohortsync，用 AirDrop / 文件 发送")
            pause(dwell)
        } else { fail("sharing.export") }
    }

    func secondCentre() {
        let imp = app.buttons.matching(NSPredicate(format: "label == %@", "导入他院分析表")).firstMatch
        guard scrollToElement(imp) else { fail("center import"); return }
        mark("centre", "多中心：他院只发去标识分析表（不含 PDF 和自由文本）")
        pause(short)
        imp.tap(); pause(short)
        guard tapStoryFile("C02_第二中心_去标识分析表.zip") else { return }
        pause(dwell)
        mark("centre_match", "按 Field ID 自动对应变量，列出不一致的地方")
        pause(dwell + 0.6)
        if !tap("完成") { app.swipeDown(velocity: .fast) }
        pause(short)
        let summary = app.descendants(matching: .any)["sharing.centerSummary"]
        if scrollToElement(summary) {
            summary.tap(); pause(dwell)
            mark("centre_summary", "多中心汇总：各中心行数、完整度，偏低的变量标出来")
            pause(dwell)
            popBack()
        } else { fail("centre summary") }
    }

    func freezeVersion() {
        openSection("versions", "版本")
        let f = app.buttons["versions.freeze"]
        guard scrollToElement(f) else { fail("versions.freeze"); return }
        mark("versions", "版本：分析前先冻结一个版本")
        pause(short)
        f.tap(); pause(short)
        let note = app.textFields.firstMatch
        if note.waitForExistence(timeout: 4) { note.tap(); note.typeText("首次分析：12 例") }
        mark("freeze_form", "写变更说明，生成版本号和内容哈希")
        pause(dwell)
        if !tap("冻结") { fail("freeze confirm") }
        pause(dwell)
        mark("frozen", "版本已冻结：论文和导出引用同一个版本号")
        pause(dwell)
    }

    func exportData() {
        openSection("export", "导出")
        reached.insert("export")
        mark("export", "导出：选指标（默认必填项）")
        pause(dwell)
        if exists("全选") { _ = tap("全选"); pause(short) }
        if scrollTo("第二步 · 选形态", maxSwipes: 24) || scrollTo("表格形态", maxSwipes: 2) {
            scroll()
            if tapPrefix("表格形态") || tapValue("分析宽表 · 一人一行") {
                pause(short)
                mark("export_shapes", "宽表（一人一行 / 一次住院一行 / 一次病区停留一行）或长表")
                pause(dwell)
                if !tap("指标长表 · 一次测量一行") { _ = tap("分析宽表 · 一人一行") }
                pause(short)
            } else { fail("shape picker") }
        } else { fail("shape section") }
        scroll()
        mark("export_formats", "格式：CSV / Excel（含 Codebook 页）/ REDCap")
        pause(dwell)
        if scrollTo("生成导出包", maxSwipes: 8), tap("生成导出包") {
            pause(dwell)
            _ = scrollTo("导出包含数据", maxSwipes: 3)
            mark("export_done", "导出包：数据 + Codebook + 版本号 + R / Python 读取脚本")
            pause(dwell)
        } else { fail("run export") }
    }

    func modelAndEvaluation() {
        goSidebar()
        let gear = app.buttons["settings.open"]
        if gear.waitForExistence(timeout: 5) {
            gear.tap(); pause(short)
            column = 0.5
            let setup = app.buttons["settings.modelSetup"]
            if scrollToElement(setup) {
                mark("settings_model", "设置：本机 AI 模型 MedGemma（可选）")
                pause(short)
                setup.tap(); pause(dwell)
                mark("model_terms", "下载前先看条款摘要和使用限制")
                pause(dwell)
                let agree = app.buttons["model.agree"]
                if scrollToElement(agree) {
                    mark("model_agree", "一键“同意并下载”，约 4.7 GB，下载后逐段校验")
                    pause(dwell)
                } else { fail("model.agree") }
                if !tap("完成") && !tap("关闭") { app.swipeDown(velocity: .fast) }
                pause(short)
            } else { fail("settings.modelSetup (model unsupported on this simulator?)") }
            if !tap("完成") { app.swipeDown(velocity: .fast) }
            pause(short)
        } else { fail("settings gear") }
        openSection("evaluation", "评测")
        mark("eval", "评测：抽取结果和人工核对 / 金标准比较")
        pause(short)
        let gold = app.buttons["eval.goldImport"]
        if gold.waitForExistence(timeout: 4) {
            gold.tap(); pause(short)
            let f = app.buttons["story.file.金标准_合成评测.json"]
            if f.waitForExistence(timeout: 6) { f.tap(); pause(0.4) }
            let open = app.buttons["story.open"]
            if open.exists && open.isEnabled { open.tap() }
            pause(dwell)
            _ = tap("金标准")
            pause(dwell)
            mark("eval_gold", "导入合成金标准：精确率、召回率、F1、每份耗时")
            pause(dwell)
            scroll()
            mark("eval_fields", "按字段看哪里容易错，可导出 CSV 写方法学")
            pause(dwell)
        } else { fail("eval gold import") }
        openSection("overview", "概览")
        mark("end_overview", "回到概览：完整度、待核对数都已更新")
        pause(dwell)
    }

    /// A colleague's phone that joined the space as 只读 (separate launch with the viewer fixture).
    func viewerPhone() {
        app.terminate()
        app.launchArguments = ["-CA_UITEST", "-CA_UITEST_FIXTURE", "viewer", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        pause(4)
        mark("viewer", "同事的手机（只读成员）：能看全部数据，不能修改")
        pause(dwell + 1)
    }

    // MARK: helpers

    func goHome() {
        let hook = app.buttons["uitest.sidebar"]
        if !isPad && hook.exists && hook.isHittable { hook.tap(); pause(0.6) }
        goSidebar()
    }

    override func openSection(_ id: String, _ title: String) {
        if !isPad {
            let hook = app.buttons["uitest.sidebar"]
            if hook.exists && hook.isHittable { hook.tap(); pause(0.6) }
        }
        goSidebar()
        let cell = app.descendants(matching: .any)["section.\(id)"]
        // iPad landscape: the sidebar list is taller than the screen, lower sections (导出 / 评测 / 协作) are not in the
        // tree until scrolled (run 49124248303: "section sharing" failed on iPad), so scroll on both idioms.
        if !cell.waitForExistence(timeout: 3) {
            let list = app.collectionViews.firstMatch
            for _ in 0..<8 { list.swipeUp(velocity: .slow); if cell.exists && cell.isHittable { break } }
        }
        if cell.exists && !cell.isHittable {
            for _ in 0..<6 { app.collectionViews.firstMatch.swipeUp(velocity: .slow); if cell.isHittable { break } }
            if !cell.isHittable { for _ in 0..<6 { app.collectionViews.firstMatch.swipeDown(velocity: .slow); if cell.isHittable { break } } }
        }
        if !(cell.exists && cell.isHittable) && !exists(title) {
            // a sheet left open by a failed step hides the sidebar: close it and look again
            dismissSheet(); goSidebar()
            if !cell.waitForExistence(timeout: 3) {
                for _ in 0..<8 { app.collectionViews.firstMatch.swipeUp(velocity: .slow); if cell.exists && cell.isHittable { break } }
            }
        }
        if cell.exists && cell.isHittable { cell.tap() } else if !tap(title) { fail("section \(id)"); return }
        column = isPad ? (["overview", "versions", "export", "evaluation", "sharing", "cohort"].contains(id) ? 0.6 : 0.38) : 0.5
        pause(short)
    }

    /// Pop one pushed page. iPad: the first bar button can be "显示边栏" (sidebar toggle), so only the system back
    /// button counts there.
    func popBack() {
        let sys = app.navigationBars.buttons.matching(identifier: "BackButton").allElementsBoundByIndex.last { $0.isHittable }
        if let sys { sys.tap(); pause(short); return }
        if isPad { return }
        let back = app.navigationBars.buttons.element(boundBy: 0)
        if back.exists && back.isHittable { back.tap(); pause(short) }
    }

    func openOverviewMenu() -> Bool {
        let m = app.buttons["overview.menu"]
        if m.waitForExistence(timeout: 4), m.isHittable { m.tap(); pause(short); return true }
        fail("overview.menu"); return false
    }

    func tapStoryFile(_ name: String) -> Bool {
        let e = app.buttons["story.file.\(name)"]
        if e.waitForExistence(timeout: 8) {
            if !e.isHittable { swipeInSheet(up: true) }
            if !e.isHittable { swipeInSheet(up: true) }
            if e.isHittable { e.tap(); return true }
            // run 49130351928 (iPhone): the C02 zip row existed but never reported hittable inside the sheet;
            // a coordinate tap reaches it anyway
            if e.exists && e.frame.height > 0 && app.frame.contains(CGPoint(x: e.frame.midX, y: e.frame.midY)) {
                e.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap(); return true
            }
        }
        fail("story file \(name)"); dismissSheet(); return false
    }

    /// The documents "+" menu (identifier documents.add); a tap during the section transition can open nothing
    /// (run 49124248303: "from files" missing on the first try), so retry until the menu item shows.
    func openDocsMenu(item: String) -> Bool {
        let plus = app.buttons["documents.add"].firstMatch
        for _ in 0..<3 {
            if plus.waitForExistence(timeout: 4), plus.isHittable { plus.tap() } else if !openAddMenu() { pause(0.8); continue }
            pause(0.8)
            if element(item) != nil { return true }
            dismissMenu(); pause(0.8)
        }
        return false
    }

    /// Patient picker sheet ("属于哪位患者"): the row may sit below the medium detent.
    func pickPatient(_ code: String) -> Bool {
        _ = app.staticTexts["属于哪位患者"].waitForExistence(timeout: 6)
        for i in 0..<7 {
            if let e = element(code) { e.tap(); return true }
            if i == 0 { pause(0.6); continue }
            swipeInSheet(up: true)
        }
        return false
    }

    /// Swipe inside the frontmost sheet: grab its list below the sheet's navigation bar.
    func swipeInSheet(up: Bool) {
        let bars = app.navigationBars.allElementsBoundByIndex
        let x: CGFloat = 0.5
        var y0: CGFloat = 0.72, y1: CGFloat = 0.38
        if let bar = bars.last, bar.exists {
            let h = app.frame.height
            let top = (bar.frame.maxY + 40) / h
            y0 = min(0.9, max(top + 0.25, 0.6)); y1 = max(top, 0.2)
        }
        let a = app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: up ? y0 : y1))
        let b = app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: up ? y1 : y0))
        a.press(forDuration: 0.05, thenDragTo: b, withVelocity: .slow, thenHoldForDuration: 0.1)
        pause(0.4)
    }

    /// Close the frontmost sheet: its cancel / done / close button, else drag its navigation bar down.
    func dismissSheet() {
        hideKeyboard()
        for label in ["取消", "完成", "关闭"] {
            let b = app.navigationBars.buttons[label]
            if b.exists && b.isHittable { b.tap(); pause(0.8); return }
        }
        if let bar = app.navigationBars.allElementsBoundByIndex.last, bar.exists, bar.isHittable {
            let start = bar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
            start.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)), withVelocity: .fast, thenHoldForDuration: 0)
            pause(0.8)
            return
        }
        // a sheet without a navigation bar (the original page on iPhone): drag from just below its top edge
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: isPad ? 0.2 : 0.1))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)), withVelocity: .fast, thenHoldForDuration: 0)
        pause(0.8)
    }

    func scrollToElement(_ e: XCUIElement, swipes: Int = 10) -> Bool {
        if e.waitForExistence(timeout: 3) && e.isHittable { return true }
        for _ in 0..<swipes { scroll(); if e.exists && e.isHittable { return true } }
        for _ in 0..<(swipes + 2) { scroll(down: true); if e.exists && e.isHittable { return true } }
        return false
    }
}
