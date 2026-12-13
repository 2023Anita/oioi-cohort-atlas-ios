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
    @State private var template: Template = .wang
    /// A library template (bundled or saved on this device) chosen instead of one of the three starting points.
    @State private var libraryId: String?
    @State private var stored: [ProjectTemplate] = []
    @State private var shiftPolicy: DateShiftPolicy = .applyOnImport

    enum Template: String, CaseIterable, Identifiable {
        case empty, wang, supplement
        var id: String { rawValue }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(L("project.name"), text: $name)
                    TextField(L("project.centerCode"), text: $center)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                    TextField(L("project.ethicsRef"), text: $ethics)
                } footer: {
                    Text(L("project.ethicsFooter")).font(Theme.caption)
                }
                Section {
                    Picker(L("project.template"), selection: Binding(get: { libraryId ?? template.rawValue }, set: { v in
                        if let t = Template(rawValue: v) { template = t; libraryId = nil } else { libraryId = v }
                    })) {
                        ForEach(Template.allCases) { t in Text(L("project.template.\(t.rawValue)")).tag(t.rawValue) }
                        ForEach(library) { t in Text(t.displayName(AppLanguage.shared.code)).tag(t.id) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } header: {
                    Text(L("project.template"))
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
                } header: {
                    Text(L("project.dateShift"))
                } footer: {
                    Text(L("dateShift.\(shiftPolicy.rawValue).footer")).font(Theme.caption)
                }
            }
            .canvas()
            .onAppear { stored = (try? model.repository?.storedTemplates()) ?? [] }
            .navigationTitle(L("projects.new"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("common.cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("common.create")) { create() }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    private var library: [ProjectTemplate] { TemplateLibrary.builtIn + stored }

    private func create() {
        if let id = libraryId, let t = library.first(where: { $0.id == id }) {
            let p = Project(name: name.trimmingCharacters(in: .whitespaces), ethicsApprovalRef: ethics,
                            centerCode: center.trimmingCharacters(in: .whitespaces).uppercased(), templateKey: t.id,
                            dateShiftPolicy: shiftPolicy)
            let inst = t.instantiate(projectId: p.id)
            model.perform({ repo in
                try repo.createProject(p, fields: inst.fields, rules: inst.rules, qc: inst.qc, actor: model.reviewer)
                for e in t.synonyms { try? repo.saveSynonym(SynonymEntry(kind: e.kind, term: e.term, target: e.target, note: e.note)) }
            }, toast: L("project.created"))
            model.select(p.id)
            model.section = .overview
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
