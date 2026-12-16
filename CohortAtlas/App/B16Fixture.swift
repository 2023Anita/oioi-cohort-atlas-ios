// OiOi Cohort Atlas · b16 UI test fixture (-CA_UITEST with -CA_UITEST_FIXTURE b16 only; in-memory database).
// An empty synthetic oncology project without an identity table (the build-12 situation: a whole chart imported into a
// new project lands in 待归档). -CA_B16_SCREEN opens one screen as the whole window:
//   import-result     a real 添加病历 run on a synthetic .zip: a bound 20-page chart with 5 admissions (new 住院号 from
//                     admission 3), a lab report, __MACOSX / .DS_Store / a .txt / an empty PDF to skip
//   split-confirm     the same with a doubtful cut (a page without header at the cut between admissions 1 and 2)
//   import-progress   the progress page of a running batch (static state)
//   designer-input / designer-draft / designer-diff / designer-history / designer-manual   the template designer
//                     with the deterministic stand-in model (CohortCore.ScriptedTemplateModel)
// Synthetic data only (ID area code 999999 does not exist).

import SwiftUI
import UIKit
import CohortCore
import CohortStore

extension AppModel {
    func installB16Fixture() {
        guard let repo = repository else { return }
        do {
            let p = Project(name: "合成肿瘤队列（压缩包导入）", centerCode: "P", dateShiftPolicy: .applyOnImport)
            try repo.createProject(p, actor: "UI 测试")
            reloadProjects()
            select(p.id)
            section = .documents
            hasSeenIntro = true
            introAcknowledged = true
        } catch {
            errorMessage = AppErrorText.message(error)
        }
    }

    /// The synthetic .zip of the import screens, written to a temp folder.
    static func b16Archive(doubtful: Bool) throws -> URL {
        let entries = [
            ZipEntry(name: "病历_沈建明/住院病历合订本_5次住院.pdf", data: B16Synthetic.boundChart(doubtful: doubtful)),
            ZipEntry(name: "病历_沈建明/门诊化验_合成.pdf", data: B16Synthetic.labReport()),
            ZipEntry(name: "__MACOSX/病历_沈建明/._住院病历合订本_5次住院.pdf", data: Data([0, 5, 22, 7])),
            ZipEntry(name: "病历_沈建明/.DS_Store", data: Data([0, 0, 0, 1])),
            ZipEntry(name: "病历_沈建明/说明.txt", data: Data("合成数据，仅供测试".utf8)),
            ZipEntry(name: "病历_沈建明/空白.pdf", data: Data()),
        ]
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("b16-fixture-\(NewID.make())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(doubtful ? "病历_切分待确认.zip" : "病历_沈建明.zip")
        try Zip.write(entries).write(to: url)
        return url
    }
}

enum B16Synthetic {
    static let nationalId = "999999196408170536"
    static let admissions: [(admit: String, discharge: String, number: String, dept: String, bed: Int, age: Int)] = [
        ("2025-03-06", "2025-03-21", "ZY0418726", "肿瘤内科", 12, 60),
        ("2026-01-12", "2026-02-05", "ZY0418726", "胸外科", 15, 61),
        ("2026-05-18", "2026-06-02", "ZY0533091", "呼吸与危重症医学科", 6, 61),
        ("2026-07-27", "2026-08-07", "ZY0533091", "肿瘤内科", 18, 61),
        ("2026-08-31", "2026-09-17", "ZY0533091", "放射治疗科", 21, 62),
    ]

    static func page(_ ctx: UIGraphicsPDFRendererContext, _ lines: [String]) {
        ctx.beginPage()
        for (i, l) in lines.enumerated() {
            let size: CGFloat = i == 2 ? 17 : 11
            let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: size)]
            (l as NSString).draw(at: CGPoint(x: 40, y: CGFloat(40 + i * 24)), withAttributes: attrs)
        }
    }

    static func header(_ k: Int) -> [String] {
        let a = admissions[k]
        return ["姓名：沈建明 性别：男 年龄：\(a.age)岁 出生日期：1964-08-17 科室：\(a.dept) 床号：\(a.bed)",
                "住院号：\(a.number) 身份证号：\(nationalId) 入院日期：\(a.admit) 第 \(k + 1) 次住院"]
    }

    /// 5 admissions × 4 pages (首页 / 入院记录 · 首次病程 · 检验报告单 · 出院小结). Doubtful: the discharge summary of
    /// admission 1 and the first page of admission 2 lose their header (the cut cannot be told from the headers).
    static func boundChart(doubtful: Bool) -> Data {
        UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842)).pdfData { ctx in
            for k in 0..<admissions.count {
                let a = admissions[k]
                let first = k == 0 || k == 2 ? "住院病案首页" : "入 院 记 录"
                let pages: [(String, [String])] = [
                    (first, ["入院日期 \(a.admit)", "主诉：咳嗽、气促（合成病例）", "入院诊断：右肺腺癌（合成）"]),
                    ("首次病程记录", ["病例特点：合成数据", "诊疗计划：完善检查"]),
                    ("检 验 报 告 单", ["癌胚抗原 CEA   26.4   ng/mL   0-5", "肌酐 Cr   77   μmol/L   57-111"]),
                    ("出 院 小 结", ["入院日期 \(a.admit)   出院日期 \(a.discharge)", "出院诊断：1. 右肺腺癌 ⅣB期（合成）"]),
                ]
                for (i, p) in pages.enumerated() {
                    let headerless = doubtful && ((k == 0 && i == 3) || (k == 1 && i == 0))
                    let head = headerless ? [] : header(k)
                    page(ctx, ["合成数据 SYNTHETIC", "合成演示医院", p.0] + head + p.1)
                }
            }
        }
    }

    static func labReport() -> Data {
        UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842)).pdfData { ctx in
            page(ctx, ["合成数据 SYNTHETIC", "合成演示医院", "检 验 报 告 单", "姓名：沈建明 性别：男 门诊号：MZ771203",
                       "身份证号：\(nationalId) 报告日期：2026-10-12", "癌胚抗原 CEA   52.8   ng/mL   0-5"])
        }
    }
}

/// UI tests only: one b16 screen as the whole window (-CA_B16_SCREEN).
struct B16ScreenHost: View {
    @Environment(AppModel.self) private var model
    let screen: String
    @State private var started = false

    private static func draft() -> [FieldDefinition] {
        let p = TemplateDesignPrompt.design(TemplateDesignRequest(description: "肺腺癌 EGFR 靶向耐药队列，看免疫治疗肺炎",
                                                                 studyType: .retrospectiveCohort, outcomes: "3 级以上免疫相关性肺炎"))
        return (try? TemplateDraftParser.parseDesign(ScriptedTemplateModel().respond(system: p.system, user: p.user)).fields) ?? []
    }

    private static func revision(_ fields: [FieldDefinition]) -> (String, [TemplateChange]) {
        let text = "加上 ASA 分级和手术时长，把吸烟改成包年，删除 PD-L1"
        let p = TemplateDesignPrompt.revise(fields: fields, instruction: text)
        return (text, (try? TemplateDraftParser.parseRevision(ScriptedTemplateModel().respond(system: p.system, user: p.user), current: fields).changes) ?? [])
    }

    private static func diffPreset() -> TemplateDesignerPreset {
        let f = draft()
        let r = revision(f)
        return TemplateDesignerPreset(workspace: TemplateWorkspace(fields: f, note: L("designer.version.draft")), instruction: r.0, changes: r.1)
    }

    /// The smoking field after "把吸烟改成包年" (number, 包年, 0–200), as the manual editor shows it.
    private static func manualField() -> FieldDefinition {
        let f = draft()
        return revision(f).1.first { $0.key == "smoking_status" }?.after ?? f[0]
    }

    /// Three versions: model draft → accepted changes (removal rejected) → one field edited by hand.
    private static func historyWorkspace() -> TemplateWorkspace {
        let f = draft()
        let (_, changes) = revision(f)
        var ws = TemplateWorkspace(fields: f, note: L("designer.version.draft"))
        ws.apply(changes, accepted: Set(changes.filter { $0.op != .remove }.map(\.id)), words: TemplateDesignerView.noteWords)
        if var e = ws.current.first(where: { $0.key == "ecog_ps" }) {
            e.label = "ECOG 体能评分"
            ws.save(field: e, note: LF("designer.version.manual", e.label))
        }
        return ws
    }

    private var newMode: TemplateDesignerView.Mode {
        .newProject(name: "肺腺癌 EGFR 耐药队列（合成）", center: "E", ethics: "", policy: .applyOnImport)
    }

    var body: some View {
        switch screen {
        case "import-result", "split-confirm", "import-progress":
            AddRecordsSheet()
                .onAppear { start() }
        case "designer-input":
            TemplateDesignerView(mode: newMode, preset: TemplateDesignerPreset(description: "肺腺癌 EGFR 靶向耐药队列，看免疫治疗肺炎",
                                                                              studyType: .retrospectiveCohort, outcomes: "3 级以上免疫相关性肺炎"))
        case "designer-draft":
            TemplateDesignerView(mode: newMode, preset: TemplateDesignerPreset(workspace: TemplateWorkspace(fields: Self.draft(), note: L("designer.version.draft"))))
        case "designer-diff":
            TemplateDesignerView(mode: newMode, preset: Self.diffPreset())
        case "designer-history":
            TemplateDesignerView(mode: newMode, preset: TemplateDesignerPreset(workspace: Self.historyWorkspace(), showHistory: true))
        case "designer-manual":
            FieldEditorView(field: Self.manualField(), isNew: false, draftSave: { _ in })
        default:
            Text(screen)
        }
    }

    private func start() {
        guard !started else { return }
        started = true
        switch screen {
        case "import-progress":
            let srcs = (0..<12).map { RecordSource(data: Data(), fileName: "病历_\($0 + 1).pdf") }
            var run = ImportRun(phase: .running, sources: srcs, skipped: 1, patientId: nil, autoExtract: false)
            run.archiveNames = ["病历_2026Q4_胸外科.zip"]
            run.done = 7
            run.archiveSkipped = [ArchiveSkip(path: "__MACOSX/._a.pdf", reason: .macMetadata), ArchiveSkip(path: "说明.txt", reason: .unsupportedType)]
            run.items = (0..<6).map { i in
                ImportRunItem(id: "fixture-\(i)", fileName: "住院病历_2026-12-16_00\(i + 1).pdf", assignedPatientId: nil, suggestion: nil,
                              acceptSuggestion: false)
            }
            model.importRun = run
        default:
            if let url = try? AppModel.b16Archive(doubtful: screen == "split-confirm") {
                RecordImport.begin(urls: [url], model: model, patientId: nil)
            }
        }
    }
}
