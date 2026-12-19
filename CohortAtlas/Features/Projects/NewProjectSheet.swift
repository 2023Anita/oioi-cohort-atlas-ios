// OiOi Cohort Atlas · new project: name, centre code (study-code prefix), ethics approval reference, and a
// starting point — empty, the built-in Wang-score template, or the 补录模板 field dictionary bundled with the app.

import SwiftUI
import CohortCore
import CohortStore

struct NewProjectSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var center = ""
    @State private var ethics = ""
    /// b20 (A13): starts blank (a 呼吸科 project began as 胸腔积液 · Wang 评分).
    @State private var template: Template = .empty
    @FocusState private var nameFocused: Bool
    /// A library template (bundled or saved on this device) chosen instead of one of the three starting points.
    @State private var libraryId: String?
    @State private var stored: [ProjectTemplate] = []
    @State private var shiftPolicy: DateShiftPolicy = .applyOnImport
    /// b16: 让本机大模型设计 (the designer creates the project on 确定).
    @State private var showDesigner = false
    /// b23: 从文件导入模板 — saved to 我的模板 and chosen as the starting point.
    @State private var showFileImport = false

    enum Template: String, CaseIterable, Identifiable {
        case empty, wang, supplement
        var id: String { rawValue }
    }

    var body: some View {
        NavigationStack {
            Form {
                // b10: a guided three-step form — 1 name → 2 starting template (with a variable preview) →
                // 3 date shift (recommended default + one line). Steps 2 and 3 open once the project has a name.
                // b13 (P0-3): checked again when a project is made — without a passcode real records cannot be added.
                if !AppModel.devicePasscodeSet {
                    Section { PasscodeWarningBanner(force: true) }
                }
                Section {
                    TextField(L("project.name"), text: $name)
                        .focused($nameFocused)
                        .submitLabel(.next)
                        .onSubmit { nameFocused = false }   // b20 (A13): 回车 shows step 2 / 3 (the keyboard covered them)
                        .accessibilityIdentifier("newProject.name")
                    TextField(L("project.centerCode"), text: $center)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                    TextField(L("project.ethicsRef"), text: $ethics)
                } header: {
                    stepHeader(1, L("newProject.step.name"))
                } footer: {
                    Text(hasName ? L("project.ethicsFooter") : L("newProject.step.name.hint")).font(Theme.caption)
                }
                if hasName {
                    Section {
                        // b16 (b20 A13: first row): describe the study in one sentence; the on-device model drafts the field dictionary.
                        Button { showDesigner = true } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Label(L("designer.entry.new"), systemImage: "sparkles").font(Theme.body)
                                Text(L("designer.entry.new.detail")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .accessibilityIdentifier("newProject.designer")
                        Button { showFileImport = true } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Label(L("templateImport.entry"), systemImage: "doc.badge.plus").font(Theme.body)
                                Text(L("templateImport.entry.detail")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .accessibilityIdentifier("newProject.importFile")
                        Picker(L("project.template"), selection: Binding(get: { libraryId ?? template.rawValue }, set: { v in
                            if let t = Template(rawValue: v) { template = t; libraryId = nil } else { libraryId = v }
                        })) {
                            ForEach(Template.allCases) { t in Text(L("project.template.\(t.rawValue)")).tag(t.rawValue) }
                            ForEach(library) { t in Text(t.displayName(AppLanguage.shared.code)).tag(t.id) }
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                        let preview = previewLabels
                        if !preview.isEmpty {
                            DisclosureGroup(LF("newProject.preview", preview.count)) {
                                ForEach(Array(preview.enumerated()), id: \.offset) { _, label in
                                    Text(label).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .font(Theme.body)
                            .accessibilityIdentifier("newProject.preview")
                        }
                    } header: {
                        stepHeader(2, L("newProject.step.template"))
                    } footer: {
                        Text(libraryId.flatMap { id in library.first { $0.id == id }?.displaySummary(AppLanguage.shared.code) }
                             ?? L("project.template.\(template.rawValue).footer")).font(Theme.caption)
                    }
                    Section {
                        Picker(L("project.dateShift"), selection: $shiftPolicy) {
                            ForEach(DateShiftPolicy.allCases, id: \.self) { p in Text(L("dateShift.\(p.rawValue)")).tag(p) }
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                        DisclosureGroup(L("newProject.dateShift.more")) {
                            Text(L("dateShift.\(shiftPolicy.rawValue).footer")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .font(Theme.body)
                    } header: {
                        stepHeader(3, L("newProject.step.dateShift"))
                    } footer: {
                        Text(L("newProject.dateShift.short")).font(Theme.caption)
                    }
                }
            }
            .canvas()
            .scrollDismissesKeyboard(.immediately)
            .onAppear { stored = (try? model.repository?.storedTemplates()) ?? [] }
            .navigationTitle(L("projects.new"))
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showFileImport) {
                TemplateFileImportSheet(mode: .library) { t in
                    stored = (try? model.repository?.storedTemplates()) ?? []
                    libraryId = t.id
                }
                .appLanguage()
            }
            .sheet(isPresented: $showDesigner) {
                TemplateDesignerView(mode: .newProject(name: name, center: center, ethics: ethics, policy: shiftPolicy)) { dismiss() }
                    .appLanguage()
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("common.cancel")) { dismiss() }.accessibilityIdentifier("newProject.cancel") }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("common.create")) { create() }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                        .accessibilityIdentifier("newProject.create")
                }
            }
        }
    }

    private var library: [ProjectTemplate] { TemplateLibrary.builtIn + stored }

    private var hasName: Bool { !name.trimmingCharacters(in: .whitespaces).isEmpty }

    private func stepHeader(_ n: Int, _ title: String) -> some View {
        Text(LF("newProject.step", n, 3) + " · " + title)
    }

    /// Variable labels of the chosen starting point (preview before creating the project).
    private var previewLabels: [String] {
        let fields: [FieldDefinition]
        if let id = libraryId, let t = library.first(where: { $0.id == id }) { fields = t.fields }
        else {
            switch template {
            case .empty: fields = []
            case .wang: fields = StudyTemplates.pleuralWang(projectId: "")
            case .supplement:
                if let url = Bundle.main.url(forResource: "pleural_supplement_field_dictionary", withExtension: "json"),
                   let data = try? Data(contentsOf: url),
                   let dict = try? FieldDictionaryLoader.load(json: data, projectId: "") { fields = dict.fields } else { fields = [] }
            }
        }
        return fields.map { "F\($0.fieldNumber)  \($0.displayLabel)" }
    }

    private func create() {
        if let id = libraryId, let t = library.first(where: { $0.id == id }) {
            model.createProject(from: t, name: name, centerCode: center, ethics: ethics, policy: shiftPolicy)
            dismiss()
            return
        }
        let p = Project(name: name.trimmingCharacters(in: .whitespaces), ethicsApprovalRef: ethics,
                        centerCode: center.trimmingCharacters(in: .whitespaces).uppercased(),
                        templateKey: template == .wang ? StudyTemplates.pleuralWangKey : template == .supplement ? "pleural_supplement_v1" : nil,
                        dateShiftPolicy: shiftPolicy)
        var fields: [FieldDefinition] = []
        var rules: [DerivationRule] = []
        var qc = QCConfig()
        switch template {
        case .empty: break
        case .wang:
            fields = StudyTemplates.pleuralWang(projectId: p.id)
            rules = StudyTemplates.pleuralWangRules(projectId: p.id)
            qc = StudyTemplates.pleuralWangQC
        case .supplement:
            if let url = Bundle.main.url(forResource: "pleural_supplement_field_dictionary", withExtension: "json"),
               let data = try? Data(contentsOf: url),
               let dict = try? FieldDictionaryLoader.load(json: data, projectId: p.id) {
                fields = dict.fields
            }
        }
        model.perform({ try $0.createProject(p, fields: fields, rules: rules, qc: qc, actor: model.reviewer) },
                      toast: L("project.created"))
        model.select(p.id)
        model.section = .overview
        dismiss()
    }
}
