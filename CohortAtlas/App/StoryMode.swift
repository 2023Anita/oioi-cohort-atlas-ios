// OiOi Cohort Atlas · story mode for the recorded guide video (launch argument -CA_STORY only; never in normal use).
// The XCUITest that records the video cannot drive the system Files picker, so in story mode:
//   • a folder of SYNTHETIC sample files is written to Documents/示例文件 on launch (master table with identifier
//     columns, three kinds of reports — text-layer PDF, scanned PDF, phone photo —, a transfer table, and a
//     second centre's de-identified analysis table);
//   • every file import used in the video opens an in-app list of that folder instead of the Files picker
//     (the same completion handler runs, so the import itself is the real code path).
// All names, ID numbers (region 999999), phone numbers and values are invented.

import SwiftUI
import UIKit
import PDFKit
import UniformTypeIdentifiers
import CohortCore
import CohortStore

@MainActor
enum StoryMode {
    nonisolated static let isOn = ProcessInfo.processInfo.arguments.contains("-CA_STORY")

    static var folder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("示例文件", isDirectory: true)
    }

    /// promo-v3 video (-CA_STORY -CA_PROMO): only the 2026-12-19 synthetic test pack (six records TP01–TP06 in one
    /// zip, the 44-field template JSON and its REDCap data dictionary) is offered in the in-app file list.
    nonisolated static let promo = ProcessInfo.processInfo.arguments.contains("-CA_PROMO")
    static let promoFiles = ["TP-records_6pdf.zip", "cohort-template_pleural-test-44.cohort-template.json",
                             "redcap-data-dictionary_pleural-test-44.csv"]

    /// Writes the sample files once (idempotent).
    static func prepare() {
        guard isOn else { return }
        let fm = FileManager.default
        if promo {
            try? fm.removeItem(at: folder)
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
            for name in promoFiles {
                let ext = (name as NSString).pathExtension
                let base = (name as NSString).deletingPathExtension
                guard let src = Bundle.main.url(forResource: base, withExtension: ext) else { continue }
                try? fm.copyItem(at: src, to: folder.appendingPathComponent(name))
            }
            return
        }
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        func write(_ name: String, _ data: Data?) {
            let u = folder.appendingPathComponent(name)
            if let data, !fm.fileExists(atPath: u.path) { try? data.write(to: u, options: .atomic) }
        }
        write("总表_胸腔积液_合成.xlsx", masterTable())
        write("转科记录_合成.csv", Data(transferCSV().utf8))
        for (src, dst) in [("SYN-001-D01_lab_report", "C01-0001_胸水生化_文字版.pdf"),
                           ("SYN-001-D02_lab_report", "C01-0001_血清肿瘤标志物_文字版.pdf"),
                           ("SYN-001-D03_discharge_summary_scan", "C01-0001_出院记录_扫描件.pdf")] {
            write(dst, Bundle.main.url(forResource: src, withExtension: "pdf").flatMap { try? Data(contentsOf: $0) })
        }
        write("C01-0008_肿瘤标志物_手机照片.jpg", photo(of: "SYN-008-D01_lab_report"))
        write("C02_第二中心_去标识分析表.zip", secondCentre())
        write("金标准_合成评测.json", Bundle.main.url(forResource: "synthetic_eval_gold", withExtension: "json").flatMap { try? Data(contentsOf: $0) })
    }

    // MARK: sample files

    /// 12 synthetic patients; 编号 1 and 8 match the bundled synthetic reports (index thoracentesis 2025-04-28 / 2025-07-20).
    static func masterTable() -> Data {
        let header = ["编号", "姓名", "身份证号", "联系电话", "年龄", "性别", "索引胸穿日期", "既往恶性肿瘤史", "最终裁定", "末次随访天数"]
        let dates = ["2025-04-28", "2025-05-06", "2025-05-19", "2025-06-02", "2025-06-11", "2025-06-30", "2025-07-08",
                     "2025-07-20", "2025-08-04", "2025-08-21", "2025-09-03", "2025-09-15"]
        let ages = [68, 54, 71, 62, 47, 80, 59, 66, 73, 51, 64, 77]
        var rows: [[String]] = []
        for i in 0..<12 {
            let n = i + 1
            let birth = 2025 - ages[i]
            rows.append([
                "\(n)", "合成患者\(String(format: "%02d", n))", syntheticID(year: birth, seq: n),
                "1990000\(String(format: "%04d", n))", "\(ages[i])", n % 3 == 0 ? "女" : "男", dates[i],
                n % 4 == 1 ? "是" : (n == 6 ? "" : "否"),
                n == 3 || n == 10 ? "" : (n % 2 == 1 ? "恶性" : "非恶性"),
                n % 5 == 0 ? "" : "\(90 + n * 17)",
            ])
        }
        return XLSX.write([CohortCore.Table(name: "总表", header: header, rows: rows)])
    }

    /// 18-digit ID with the non-existent region 999999 and a valid check digit.
    static func syntheticID(year: Int, seq: Int) -> String {
        let body = "999999\(year)0101\(String(format: "%03d", seq))"
        let w = [7, 9, 10, 5, 8, 4, 2, 1, 6, 3, 7, 9, 10, 5, 8, 4, 2]
        let sum = zip(body.compactMap { $0.wholeNumberValue }, w).map { $0 * $1 }.reduce(0, +)
        return body + String(Array("10X98765432")[sum % 11])
    }

    /// Patient 1: 呼吸科 → ICU → 呼吸科; patient 8: 呼吸科 only; patient 4: 急诊 → 呼吸科.
    static func transferCSV() -> String {
        let rows = [
            ["编号", "住院次数", "入院时间", "出院时间", "科室", "转入时间", "转出时间"],
            ["1", "1", "2025-04-26 09:30", "2025-05-08 10:00", "呼吸科", "2025-04-26 09:30", "2025-04-29 07:40"],
            ["1", "1", "2025-04-26 09:30", "2025-05-08 10:00", "重症医学科 ICU", "2025-04-29 07:40", "2025-05-02 15:10"],
            ["1", "1", "2025-04-26 09:30", "2025-05-08 10:00", "呼吸科", "2025-05-02 15:10", "2025-05-08 10:00"],
            ["8", "1", "2025-07-18 14:00", "2025-07-27 09:00", "呼吸科", "2025-07-18 14:00", "2025-07-27 09:00"],
            ["4", "1", "2025-05-31 22:10", "2025-06-09 11:00", "急诊科", "2025-05-31 22:10", "2025-06-01 06:30"],
            ["4", "1", "2025-05-31 22:10", "2025-06-09 11:00", "呼吸科", "2025-06-01 06:30", "2025-06-09 11:00"],
        ]
        return CSV.write(rows, bom: true)
    }

    /// A phone photo of a printed report: page rendered at 2×, slightly rotated, on a warm desk with a soft shadow.
    static func photo(of resource: String) -> Data? {
        guard let url = Bundle.main.url(forResource: resource, withExtension: "pdf"), let page = PDFDocument(url: url)?.page(at: 0) else { return nil }
        let box = page.bounds(for: .mediaBox)
        let scale: CGFloat = 2
        let canvas = CGSize(width: box.width * scale * 1.18, height: box.height * scale * 1.14)
        let r = UIGraphicsImageRenderer(size: canvas)
        let img = r.image { ctx in
            let c = ctx.cgContext
            UIColor(red: 0.62, green: 0.55, blue: 0.47, alpha: 1).setFill()
            c.fill(CGRect(origin: .zero, size: canvas))
            c.translateBy(x: canvas.width / 2, y: canvas.height / 2)
            c.rotate(by: -0.035)
            let paper = CGRect(x: -box.width * scale / 2, y: -box.height * scale / 2, width: box.width * scale, height: box.height * scale)
            c.setShadow(offset: CGSize(width: 10, height: 14), blur: 24, color: UIColor.black.withAlphaComponent(0.45).cgColor)
            UIColor(white: 0.97, alpha: 1).setFill()
            c.fill(paper)
            c.setShadow(offset: .zero, blur: 0, color: nil)
            c.saveGState()
            c.translateBy(x: paper.minX, y: paper.maxY)
            c.scaleBy(x: scale, y: -scale)
            page.draw(with: .mediaBox, to: c)
            c.restoreGState()
            // uneven light across the sheet
            let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                               colors: [UIColor.white.withAlphaComponent(0.10).cgColor, UIColor.black.withAlphaComponent(0.16).cgColor] as CFArray,
                               locations: [0, 1])!
            c.clip(to: paper)
            c.drawLinearGradient(g, start: CGPoint(x: paper.minX, y: paper.minY), end: CGPoint(x: paper.maxX, y: paper.maxY), options: [])
        }
        return img.jpegData(compressionQuality: 0.82)
    }

    /// Centre C02: same template, 10 synthetic patients, exported as a de-identified analysis table (no PDFs, no free text).
    static func secondCentre() -> Data? {
        guard let t = TemplateLibrary.builtIn(id: TemplateLibrary.pleuralId),
              let db = try? AppDatabase.inMemory() else { return nil }
        let repo = CohortRepository(db)
        let p = Project(name: "胸腔积液队列 · 第二中心（合成）", centerCode: "C02", dateShiftPolicy: .alreadyShifted)
        let inst = t.instantiate(projectId: p.id)
        do {
            _ = try repo.createProject(p, fields: inst.fields, rules: inst.rules, qc: inst.qc, actor: "C02")
            for i in 1...10 {
                let pt = Patient(projectId: p.id, studyCode: "C02-\(String(format: "%04d", i))", sex: i % 2 == 0 ? .female : .male)
                try repo.addPatient(pt, actor: "C02")
                func set(_ k: String, _ v: String?) { try? repo.setValue(projectId: p.id, patientId: pt.id, fieldKey: k, value: v, missing: nil, actor: "C02") }
                set("age_years", "\(48 + i * 3)")
                set("sex", i % 2 == 0 ? "female" : "male")
                set("pf_ada", i % 4 == 0 ? nil : String(format: "%.1f", 8.0 + Double(i) * 4.3))
                set("pf_cea", i % 3 == 0 ? nil : String(format: "%.2f", 0.6 + Double(i * i) * 0.9))
                set("serum_cea", String(format: "%.2f", 1.1 + Double(i) * 1.7))
                set("esr", i % 5 == 0 ? nil : "\(12 + i * 6)")
                set("final_label", i % 3 == 0 ? "malignant" : "nonmalignant")
            }
            return try repo.exportCenterTable(projectId: p.id).zip
        } catch {
            return nil
        }
    }
}

// MARK: in-app file list instead of the Files picker (story mode only)

extension View {
    /// `.fileImporter` in normal use; in story mode a list of Documents/示例文件 (filtered by type).
    @ViewBuilder
    func storyFileImporter(isPresented: Binding<Bool>, allowedContentTypes: [UTType],
                           onCompletion: @escaping (Result<URL, Error>) -> Void) -> some View {
        if StoryMode.isOn {
            self.sheet(isPresented: isPresented) {
                StoryFilePicker(types: allowedContentTypes, multiple: false) { urls in
                    isPresented.wrappedValue = false
                    if let u = urls.first { onCompletion(.success(u)) }
                }
            }
        } else {
            self.fileImporter(isPresented: isPresented, allowedContentTypes: allowedContentTypes, onCompletion: onCompletion)
        }
    }

    @ViewBuilder
    func storyFileImporter(isPresented: Binding<Bool>, allowedContentTypes: [UTType], allowsMultipleSelection: Bool,
                           onCompletion: @escaping (Result<[URL], Error>) -> Void) -> some View {
        if StoryMode.isOn {
            self.sheet(isPresented: isPresented) {
                StoryFilePicker(types: allowedContentTypes, multiple: allowsMultipleSelection) { urls in
                    isPresented.wrappedValue = false
                    if !urls.isEmpty { onCompletion(.success(urls)) }
                }
            }
        } else {
            self.fileImporter(isPresented: isPresented, allowedContentTypes: allowedContentTypes,
                              allowsMultipleSelection: allowsMultipleSelection, onCompletion: onCompletion)
        }
    }
}

struct StoryFilePicker: View {
    let types: [UTType]
    let multiple: Bool
    let done: ([URL]) -> Void
    @State private var chosen: Set<URL> = []
    @Environment(\.dismiss) private var dismiss

    private var files: [URL] {
        let all = (try? FileManager.default.contentsOfDirectory(at: StoryMode.folder, includingPropertiesForKeys: nil)) ?? []
        return all.filter { u in
            guard let t = UTType(filenameExtension: u.pathExtension) else { return false }
            return types.contains { t.conforms(to: $0) }
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(files, id: \.self) { u in
                        Button {
                            if multiple { if chosen.contains(u) { chosen.remove(u) } else { chosen.insert(u) } } else { done([u]) }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: icon(u)).foregroundStyle(Theme.accent).frame(width: 24)
                                Text(u.lastPathComponent).font(Theme.body).foregroundStyle(Theme.textPrimary).lineLimit(2)
                                Spacer()
                                if chosen.contains(u) { Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent) }
                            }
                        }
                        .accessibilityIdentifier("story.file.\(u.lastPathComponent)")
                    }
                } header: {
                    Text(verbatim: "示例文件（合成数据）")
                } footer: {
                    Text(verbatim: "演示录像用：真机上这里是系统“文件”选择器，可从“文件”、微信存储的 PDF 或电脑共享中选择。").font(Theme.caption)
                }
            }
            .canvas()
            .navigationTitle(Text(verbatim: "选择文件"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("common.cancel")) { done([]) } }
                if multiple {
                    ToolbarItem(placement: .confirmationAction) {
                        Button { done(files.filter { chosen.contains($0) }) } label: { Text(verbatim: "打开（\(chosen.count)）") }
                            .disabled(chosen.isEmpty)
                            .accessibilityIdentifier("story.open")
                    }
                }
            }
        }
    }

    private func icon(_ u: URL) -> String {
        switch u.pathExtension.lowercased() {
        case "pdf": "doc.richtext"
        case "jpg", "jpeg", "png", "heic": "photo"
        case "zip": "doc.zipper"
        default: "tablecells"
        }
    }
}
