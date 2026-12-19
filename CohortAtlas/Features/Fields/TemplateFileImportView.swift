// OiOi Cohort Atlas · b23 从文件导入模板 (work/proposal-b23-template-import.md). One sheet, three entries:
// 项目设置 → 起点模板 (append the missing fields to this project), 新建项目 → 起点模板 and 模板库 (save to 我的模板).
// The file kind is recognised by content (REDCap Data Dictionary CSV, CDISC ODM 1.3 XML, the app's template JSON);
// a preview shows the field count, groups, types, units, code lists and every item left out with its reason
// before anything is written. Appending follows the 起点模板 rule: only fields the project lacks (same variable
// name or same label) are added; nothing is deleted or changed and stored values stay as they are.

import SwiftUI
import UniformTypeIdentifiers
import CohortCore
import CohortStore

struct TemplateFileImportSheet: View {
    enum Mode: Equatable {
        /// Append to this project (and keep the template in 我的模板, so 当前模板 shows its name).
        case project(projectId: String)
        /// Save to 我的模板 only (新建项目 / 模板库).
        case library
    }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let mode: Mode
    var onDone: (ProjectTemplate) -> Void = { _ in }

    @State private var picking = false
    @State private var preview: TemplateImportPreview?
    @State private var fileName = ""
    @State private var existing: [FieldDefinition] = []
    @State private var error: String?

    static let fileTypes: [UTType] = [.commaSeparatedText, .xml, .json, .plainText, .data]

    private var plan: (add: [FieldDefinition], present: Int)? {
        guard let p = preview else { return nil }
        return p.plan(existing: existing)
    }

    var body: some View {
        NavigationStack {
            List {
                if let p = preview { previewSections(p) } else { startSections }
                if let error {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle").font(Theme.caption).foregroundStyle(Theme.critical)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("templateImport.error")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .canvas()
            .navigationTitle(L("templateImport.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L("common.cancel")) { dismiss() }.accessibilityIdentifier("templateImport.cancel")
                }
                if preview != nil {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(confirmTitle) { confirm() }
                            .disabled(!canConfirm)
                            .accessibilityIdentifier("templateImport.confirm")
                    }
                }
            }
            .modifier(TemplateFilePicker(isPresented: $picking) { url in read(url) })
            .onAppear(perform: loadExisting)
        }
    }

    // MARK: start

    @ViewBuilder private var startSections: some View {
        Section {
            Text(L("templateImport.intro")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Button { picking = true } label: { Label(L("templateImport.pick"), systemImage: "doc.badge.plus") }
                .accessibilityIdentifier("templateImport.pick")
        }
        Section {
            ForEach([TemplateFileFormat.redcapCSV, .odmXML, .appTemplate], id: \.self) { f in
                Label(formatName(f), systemImage: formatIcon(f)).font(Theme.body)
            }
        } header: {
            Text(L("templateImport.supported.header"))
        } footer: {
            Text(L("templateImport.notFHIR")).font(Theme.caption)
        }
    }

    // MARK: preview

    @ViewBuilder private func previewSections(_ p: TemplateImportPreview) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(p.template.name).font(Theme.headline).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Pill(text: formatName(p.format), tint: Theme.accent)
                }
                Text(fileName).font(Theme.mono(.caption)).foregroundStyle(Theme.textTertiary).lineLimit(1)
                Text(LF("templateImport.fields", p.fieldCount)).font(Theme.title)
                    .accessibilityIdentifier("templateImport.fieldCount")
                HStack(spacing: 12) {
                    Text(LF("templateImport.withUnit", p.withUnit))
                    Text(LF("templateImport.withCodes", p.withCodes))
                }
                .font(Theme.caption).foregroundStyle(Theme.textSecondary)
            }
            .padding(.vertical, 2)
            if case .project = mode, let plan {
                if plan.add.isEmpty {
                    Label(L("templateImport.plan.none"), systemImage: "checkmark.circle").font(Theme.body).foregroundStyle(Theme.textSecondary)
                } else {
                    Label(LF("templateImport.plan.add", plan.add.count), systemImage: "plus.rectangle.on.rectangle")
                        .font(Theme.body).foregroundStyle(Theme.accent)
                        .accessibilityIdentifier("templateImport.plan.add")
                }
                if plan.present > 0 {
                    Text(LF("templateImport.plan.present", plan.present)).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Button(L("templateImport.chooseOther")) { picking = true }.font(Theme.caption)
                .accessibilityIdentifier("templateImport.chooseOther")
        }

        Section(L("templateImport.groups.header")) {
            ForEach(Array(p.groups.enumerated()), id: \.offset) { _, g in
                LabeledContent(g.name.isEmpty ? L("templateImport.noGroup") : g.name) {
                    Text(verbatim: "\(g.count)").font(Theme.mono(.body))
                }
            }
        }
        Section(L("templateImport.types.header")) {
            ForEach(p.typeCounts, id: \.type) { t in
                LabeledContent(L("fieldType.\(t.type.rawValue)")) { Text(verbatim: "\(t.count)").font(Theme.mono(.body)) }
            }
        }
        if !p.skipped.isEmpty {
            Section(LF("templateImport.skipped.header", p.skipped.count)) {
                ForEach(Array(p.skipped.enumerated()), id: \.offset) { _, i in issueRow(i, format: p.format) }
            }
            .accessibilityIdentifier("templateImport.skipped")
        }
        if !p.notes.isEmpty {
            Section(LF("templateImport.notes.header", p.notes.count)) {
                ForEach(Array(p.notes.enumerated()), id: \.offset) { _, i in issueRow(i, format: p.format) }
            }
        }
        Section(LF("templateImport.list.header", min(80, p.fieldCount))) {
            let adding = Set(plan?.add.map(\.key) ?? p.template.fields.map(\.key))
            ForEach(p.template.fields.prefix(80)) { f in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(f.label + (f.unit.isEmpty ? "" : "（\(f.unit)）")).font(Theme.body)
                            .foregroundStyle(adding.contains(f.key) ? Theme.textPrimary : Theme.textTertiary)
                        Text(verbatim: f.key).font(Theme.mono(.caption)).foregroundStyle(Theme.textTertiary)
                    }
                    Spacer()
                    Text(L("fieldType.\(f.type.rawValue)")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                    if let n = f.codingTable?.codes.count, n > 0 {
                        Text(verbatim: "\(n)").font(Theme.mono(.caption)).foregroundStyle(Theme.textTertiary)
                    }
                }
            }
        }
    }

    @ViewBuilder private func issueRow(_ i: TemplateImportIssue, format: TemplateFileFormat) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(format == .redcapCSV ? LF("templateImport.row", i.item) : i.item).font(Theme.mono(.caption)).foregroundStyle(Theme.textTertiary)
                Text(i.name).font(Theme.body).lineLimit(1)
            }
            Text(reasonText(i.reason) + (i.detail.isEmpty ? "" : " · \(i.detail)")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func reasonText(_ r: TemplateImportIssue.Reason) -> String {
        switch r {
        case .descriptive: L("templateImport.reason.descriptive")
        case .fileUpload: L("templateImport.reason.fileUpload")
        case .calculated: L("templateImport.reason.calculated")
        case .checkboxAsSingle: L("templateImport.reason.checkboxAsSingle")
        case .noName: L("templateImport.reason.noName")
        case .duplicate: L("templateImport.reason.duplicate")
        case .missingCodeList: L("templateImport.reason.missingCodeList")
        case .unknownType: L("templateImport.reason.unknownType")
        case .missingItem: L("templateImport.reason.missingItem")
        }
    }

    private func formatName(_ f: TemplateFileFormat) -> String {
        switch f {
        case .redcapCSV: L("templateImport.format.redcapCSV")
        case .odmXML: L("templateImport.format.odmXML")
        case .appTemplate: L("templateImport.format.appTemplate")
        case .fieldDictionaryJSON: L("templateImport.format.fieldDictionaryJSON")
        }
    }

    private func formatIcon(_ f: TemplateFileFormat) -> String {
        switch f {
        case .redcapCSV: "tablecells"
        case .odmXML: "chevron.left.forwardslash.chevron.right"
        case .appTemplate, .fieldDictionaryJSON: "curlybraces"
        }
    }

    private var confirmTitle: String {
        if case .project = mode { return LF("templateImport.confirm.append", plan?.add.count ?? 0) }
        return L("templateImport.confirm.save")
    }

    private var canConfirm: Bool {
        guard preview != nil else { return false }
        if case .project = mode { return !(plan?.add.isEmpty ?? true) }
        return true
    }

    // MARK: actions

    private func loadExisting() {
        guard case .project(let pid) = mode, let repo = model.repository else { return }
        existing = (try? repo.snapshot(projectId: pid).fields) ?? []
    }

    private func read(_ url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else { error = L("templateImport.error.unrecognized"); return }
        fileName = url.lastPathComponent
        do {
            preview = try TemplateFileImport.preview(data, fileName: url.lastPathComponent)
            error = nil
            loadExisting()
        } catch let e as TemplateFileImportError {
            preview = nil
            switch e {
            case .unrecognized: error = L("templateImport.error.unrecognized")
            case .noFields: error = L("templateImport.error.noFields")
            case .badXML: error = L("templateImport.error.badXML")
            case .template: error = L("templateImport.error.template")
            }
        } catch {
            preview = nil
            self.error = L("templateImport.error.unrecognized")
        }
    }

    private func confirm() {
        guard let p = preview, let repo = model.repository else { return }
        do {
            try repo.saveTemplate(p.template)
            switch mode {
            case .project(let pid):
                let sum = try repo.appendTemplate(p.template, projectId: pid, actor: model.reviewer)
                model.reload(); model.reloadProjects()
                model.toast = LF("templateImport.appended", sum.fieldsAdded)
            case .library:
                model.toast = LF("templateImport.saved", p.template.name)
            }
            onDone(p.template)
            dismiss()
        } catch {
            self.error = AppErrorText.message(error)
        }
    }
}

/// The Files picker; in story mode and in the b23 UI test an in-app list of Documents/示例文件 (the XCUITest cannot
/// drive the system picker). The same completion runs either way.
struct TemplateFilePicker: ViewModifier {
    @Binding var isPresented: Bool
    let onPick: (URL) -> Void

    func body(content: Content) -> some View {
        if StoryMode.isOn || B23Fixture.inAppPicker {
            content.sheet(isPresented: $isPresented) {
                StoryFilePicker(types: TemplateFileImportSheet.fileTypes, multiple: false) { urls in
                    isPresented = false
                    if let u = urls.first { DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { onPick(u) } }
                }
            }
        } else {
            content.fileImporter(isPresented: $isPresented, allowedContentTypes: TemplateFileImportSheet.fileTypes) { r in
                if case .success(let u) = r { onPick(u) }
            }
        }
    }
}
