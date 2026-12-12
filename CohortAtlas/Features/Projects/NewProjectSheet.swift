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
                    Picker(L("project.template"), selection: $template) {
                        ForEach(Template.allCases) { t in Text(L("project.template.\(t.rawValue)")).tag(t) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } header: {
                    Text(L("project.template"))
                } footer: {
                    Text(L("project.template.\(template.rawValue).footer")).font(Theme.caption)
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

    private func create() {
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
