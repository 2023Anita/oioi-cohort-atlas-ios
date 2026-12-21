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
    /// b27: a template deleted from this list (asks first, then the 10-second undo window).
    @State private var pendingDelete: PendingDelete?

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
                        // b27: a list of choices instead of an inline Picker (which cannot be swiped): templates saved
                        // or imported on this device can be deleted with a left swipe (or a long press); built-ins cannot.
                        ForEach(Template.allCases) { t in
                            choiceRow(L("project.template.\(t.rawValue)"), id: t.rawValue, selected: libraryId == nil && template == t) {
                                template = t; libraryId = nil
                            }
                        }
                        ForEach(library) { t in
                            let deletable = TemplateDeletion.canDelete(t)
                            choiceRow(t.displayName(AppLanguage.shared.code), id: t.id, selected: libraryId == t.id) { libraryId = t.id }
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    if deletable {
                                        Button(role: .destructive) { askDelete(t) } label: { Label(L("common.delete"), systemImage: "trash") }
                                            .accessibilityIdentifier("newProject.template.swipeDelete")
                                        .tint(Theme.critical)
                                    }
                                }
                                .contextMenu {
                                    if deletable {
                                        Button(role: .destructive) { askDelete(t) } label: { Label(L("common.delete"), systemImage: "trash") }
                                    }
                                }
                        }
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
                        VStack(alignment: .leading, spacing: 6) {
                            Text(libraryId.flatMap { id in library.first { $0.id == id }?.displaySummary(AppLanguage.shared.code) }
                                 ?? L("project.template.\(template.rawValue).footer")).font(Theme.caption)
                            if library.contains(where: TemplateDeletion.canDelete) {
                                Text(L("templates.swipeHint")).font(Theme.caption).accessibilityIdentifier("newProject.template.swipeHint")
                            }
                        }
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
            .confirmDelete($pendingDelete)
            .safeAreaInset(edge: .bottom, spacing: 0) { UndoBar() }
            .onChange(of: model.pendingDeleteIds) { _, _ in stored = (try? model.repository?.storedTemplates()) ?? [] }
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

    private var library: [ProjectTemplate] { TemplateLibrary.builtIn + stored.filter { !model.isPendingDelete($0.id) } }

    /// One starting point: tap to choose (a checkmark on the chosen one).
    private func choiceRow(_ title: String, id: String, selected: Bool, choose: @escaping () -> Void) -> some View {
        Button(action: choose) {
            HStack(spacing: 10) {
                Text(title).font(Theme.body).foregroundStyle(Theme.textPrimary).multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if selected { Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(Theme.accent).accessibilityHidden(true) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("newProject.template.\(id)")
    }

    /// b27: asks first (confirm.deleteTemplate); a chosen template that is deleted falls back to the default (空白).
    /// Projects already made from it keep their own copy of the fields and rules.
    private func askDelete(_ t: ProjectTemplate) {
        guard TemplateDeletion.canDelete(t) else { return }
        pendingDelete = PendingDelete(title: LF("confirm.deleteTemplate.title", t.displayName(AppLanguage.shared.code)),
                                      message: L("confirm.deleteTemplate.message"), entityId: t.id,
                                      afterConfirm: {
                                          let next = TemplateDeletion.selectionAfterDelete(selected: libraryId, deleted: t.id)
                                          if next == nil && libraryId == t.id { template = .empty }
                                          libraryId = next
                                      }) { [repo = model.repository] in
            _ = try? repo?.deleteTemplate(id: t.id)
        }
    }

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
