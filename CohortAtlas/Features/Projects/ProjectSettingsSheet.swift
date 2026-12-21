// OiOi Cohort Atlas · b9 project settings for an existing project (long-press a project in the list, or 概览 →
// 项目设置): title and the other basics, the starting template (switching only appends the new template's
// missing variables — nothing is deleted or deactivated), and the date-shift policy (locked once patients or
// documents exist; the store refuses the change too — CohortRepository.setDateShiftPolicy / updateProject).

import SwiftUI
import CohortCore
import CohortStore

/// A starting template that can be appended to an existing project.
struct TemplateOption: Identifiable, Hashable {
    let template: ProjectTemplate
    let title: String
    var id: String { template.id }

    /// Wang score set and the hospital supplement dictionary (the new-project starting points) + the template library.
    @MainActor static func all(stored: [ProjectTemplate]) -> [TemplateOption] {
        var out: [TemplateOption] = []
        let wang = ProjectTemplate(id: StudyTemplates.pleuralWangKey, name: L("project.template.wang"), source: .builtIn,
                                   fields: StudyTemplates.pleuralWang(projectId: ""), rules: StudyTemplates.pleuralWangRules(projectId: ""),
                                   qc: StudyTemplates.pleuralWangQC)
        out.append(TemplateOption(template: wang, title: L("project.template.wang")))
        if let url = Bundle.main.url(forResource: "pleural_supplement_field_dictionary", withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let dict = try? FieldDictionaryLoader.load(json: data, projectId: "") {
            let t = ProjectTemplate(id: "pleural_supplement_v1", name: L("project.template.supplement"), source: .builtIn, fields: dict.fields)
            out.append(TemplateOption(template: t, title: L("project.template.supplement")))
        }
        for t in TemplateLibrary.builtIn + stored {
            out.append(TemplateOption(template: t, title: t.displayName(AppLanguage.shared.code)))
        }
        return out
    }

    @MainActor static func title(of key: String?, in options: [TemplateOption]) -> String {
        guard let key, !key.isEmpty else { return L("project.template.empty") }
        // b27: a template deleted from the library — the project keeps its own copy of the fields and rules.
        return options.first { $0.id == key }?.title ?? L("projectSettings.template.deleted")
    }
}

struct ProjectSettingsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let projectId: String

    @State private var loaded = false
    @State private var name = ""
    @State private var center = ""
    @State private var ethics = ""
    @State private var summary = ""
    @State private var templateKey: String?
    @State private var policy: DateShiftPolicy = .applyOnImport
    @State private var locked = false
    @State private var readOnly = false
    @State private var fields: [FieldDefinition] = []
    @State private var options: [TemplateOption] = []
    @State private var chosenId: String?
    @State private var confirming: TemplateOption?
    /// b16: 用本机大模型修改模板.
    @State private var showDesigner = false
    /// b23: 从文件导入模板 (REDCap CSV / ODM XML / template JSON → preview → append).
    @State private var showFileImport = false
    @State private var error: String?

    private var chosen: TemplateOption? { chosenId.flatMap { id in options.first { $0.id == id } } }
    private func toAdd(_ o: TemplateOption) -> Int { ProjectAdjust.missingFields(of: o.template, in: fields).count }
    private var nameValid: Bool { ProjectAdjust.normalizedName(name) != nil }
    private var identityOn: Bool { _ = model.identityRevision; return IdentityVaults.store.exists(projectId: projectId) }

    var body: some View {
        NavigationStack {
            Form {
                if readOnly {
                    Section { Label(L("access.readOnly.banner"), systemImage: "lock.fill").font(Theme.caption).foregroundStyle(Theme.textSecondary) }
                }
                Section {
                    // b20 (A24): each field keeps its name beside the value (中心代码 / 伦理批件 showed only "DEMO / DEMO").
                    LabeledContent(L("project.name")) {
                        TextField(L("project.name"), text: $name).multilineTextAlignment(.trailing).accessibilityIdentifier("projectSettings.name")
                    }
                    LabeledContent(L("project.centerCode")) {
                        TextField(L("project.centerCode"), text: $center).multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.characters).autocorrectionDisabled()
                    }
                    LabeledContent(L("project.ethicsRef")) {
                        TextField(L("project.ethicsRef"), text: $ethics).multilineTextAlignment(.trailing)
                    }
                    TextField(L("project.summary"), text: $summary, axis: .vertical).lineLimit(2...5)
                } header: {
                    Text(L("projectSettings.section.basics"))
                } footer: {
                    if !nameValid { Text(L("projectSettings.name.empty")).font(Theme.caption).foregroundStyle(Theme.critical) }
                }

                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L("projectSettings.template.current")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                        Text(TemplateOption.title(of: templateKey, in: options)).font(Theme.body).foregroundStyle(Theme.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                    Picker(L("projectSettings.template.switchTo"), selection: $chosenId) {
                        Text(L("projectSettings.template.choose")).tag(String?.none)
                        ForEach(options.filter { $0.id != templateKey }) { o in Text(o.title).tag(String?.some(o.id)) }
                    }
                    .pickerStyle(.navigationLink)
                    .accessibilityIdentifier("projectSettings.template.picker")
                    if let o = chosen {
                        let n = toAdd(o)
                        if n > 0 {
                            Button { confirming = o } label: {
                                Label(LF("projectSettings.template.append", n), systemImage: "plus.rectangle.on.rectangle")
                            }
                            .disabled(readOnly)
                            .accessibilityIdentifier("projectSettings.template.append")
                        } else {
                            Text(L("projectSettings.template.nothingToAdd")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                        }
                    }
                    // b23: a template file (REDCap data dictionary CSV, CDISC ODM 1.3 XML, the app's JSON) → preview → append.
                    Button { showFileImport = true } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Label(L("templateImport.entry"), systemImage: "doc.badge.plus").font(Theme.body)
                            Text(L("templateImport.entry.detail")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .disabled(readOnly)
                    .accessibilityIdentifier("projectSettings.template.importFile")
                    // b16: change the field dictionary with the on-device model (changes listed and confirmed one by one).
                    Button { showDesigner = true } label: {
                        Label(L("designer.entry.project"), systemImage: "sparkles")
                    }
                    .disabled(readOnly)
                    .accessibilityIdentifier("projectSettings.template.designer")
                } header: {
                    Text(L("projectSettings.template.header"))
                } footer: {
                    Text(L("projectSettings.template.footer")).font(Theme.caption)
                }

                Section {
                    if locked {
                        VStack(alignment: .leading, spacing: 4) {
                            Label(L("projectSettings.dateShift.lockedBadge"), systemImage: "lock.fill")
                                .font(Theme.caption).foregroundStyle(Theme.textSecondary)
                            Text(L("dateShift.\(policy.rawValue)")).font(Theme.body).foregroundStyle(Theme.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("projectSettings.dateShift.locked")
                    } else {
                        Picker(L("project.dateShift"), selection: $policy) {
                            ForEach(DateShiftPolicy.allCases, id: \.self) { p in Text(L("dateShift.\(p.rawValue)")).tag(p) }
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                        .disabled(readOnly)
                        .accessibilityIdentifier("projectSettings.dateShift.picker")
                    }
                } header: {
                    Text(L("project.dateShift"))
                } footer: {
                    Text(locked ? L("projectSettings.dateShift.locked") : L("dateShift.\(policy.rawValue).footer")).font(Theme.caption)
                }

                // b12: 身份对照表 (same-patient linkage across admissions) — its own screen.
                Section {
                    NavigationLink { IdentityLinkageView(projectId: projectId) } label: {
                        HStack {
                            Label(L("identity.title"), systemImage: "person.text.rectangle")
                            Spacer()
                            Text(identityOn ? L("identity.state.on") : L("identity.state.off"))
                                .font(Theme.caption).foregroundStyle(Theme.textSecondary)
                        }
                    }
                    .accessibilityIdentifier("projectSettings.identity")
                } footer: {
                    Text(L("identity.settings.footer")).font(Theme.caption)
                }

                if let error {
                    Section { Text(error).font(Theme.caption).foregroundStyle(Theme.critical) }
                }
            }
            .canvas()
            .navigationTitle(L("projectSettings.title"))
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showDesigner) {
                TemplateDesignerView(mode: .project(projectId: projectId)).appLanguage()
            }
            .sheet(isPresented: $showFileImport, onDismiss: load) {
                TemplateFileImportSheet(mode: .project(projectId: projectId)).appLanguage()
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L("common.cancel")) { dismiss() }.accessibilityIdentifier("projectSettings.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("common.save")) { save() }.disabled(!nameValid || readOnly || !loaded)
                        .accessibilityIdentifier("projectSettings.save")
                }
            }
            .alert(confirming.map { LF("projectSettings.template.confirm.title", $0.title) } ?? "",
                   isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }), presenting: confirming) { o in
                Button(L("projectSettings.template.confirm.button")) { append(o) }
                Button(L("common.cancel"), role: .cancel) { confirming = nil }
            } message: { o in
                Text(LF("projectSettings.template.confirm.message", toAdd(o), fields.count))
            }
            .onAppear(perform: load)
        }
    }

    private func load() {
        guard let repo = model.repository else { return }
        do {
            let s = try repo.snapshot(projectId: projectId)
            if !loaded {
                name = s.project.name; center = s.project.centerCode; ethics = s.project.ethicsApprovalRef
                summary = s.project.summary; policy = s.project.dateShiftPolicy
            }
            templateKey = s.project.templateKey
            fields = s.fields
            locked = try repo.isDateShiftLocked(projectId: projectId)
            if locked { policy = s.project.dateShiftPolicy }
            readOnly = (try? repo.access(projectId: projectId).readOnly) == true
            options = TemplateOption.all(stored: (try? repo.storedTemplates()) ?? [])
            loaded = true
        } catch {
            self.error = AppErrorText.message(error)
        }
    }

    private func append(_ o: TemplateOption) {
        confirming = nil
        guard let repo = model.repository else { return }
        do {
            let sum = try repo.appendTemplate(o.template, projectId: projectId, actor: model.reviewer)
            chosenId = nil
            load()
            model.reload(); model.reloadProjects()
            model.toast = LF("projectSettings.template.appended", sum.fieldsAdded)
        } catch {
            self.error = AppErrorText.message(error)
        }
    }

    private func save() {
        guard let repo = model.repository else { return }
        do {
            // Re-read so a template appended in this sheet (templateKey) is not overwritten.
            var p = try repo.snapshot(projectId: projectId).project
            p.name = name
            p.centerCode = center.trimmingCharacters(in: .whitespaces).uppercased()
            p.ethicsApprovalRef = ethics.trimmingCharacters(in: .whitespaces)
            p.summary = summary
            if !locked { p.dateShiftPolicy = policy }
            try repo.updateProject(p, actor: model.reviewer)
            model.reload(); model.reloadProjects()
            model.toast = L("projectSettings.saved")
            dismiss()
        } catch {
            self.error = AppErrorText.message(error)
        }
    }
}
