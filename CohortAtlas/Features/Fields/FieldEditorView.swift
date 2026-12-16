// OiOi Cohort Atlas · field dictionary editor (P1): add or edit a variable — names in 5 languages, type, unit,
// coding table, allowed range, definition, extraction hint, source lab item. The Field ID is assigned once and
// never changes; every saved change is a new revision in the field history. A field that holds data keeps its
// variable name (rename = new field + deprecate the old one).

import SwiftUI
import CohortCore
import CohortStore

struct FieldEditorView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var field: FieldDefinition
    let isNew: Bool
    /// b16: editing a field of a draft template (designer): the edited field goes back to the draft, nothing is stored.
    var draftSave: ((FieldDefinition) -> Void)? = nil

    @State private var codes: [EditableCode] = []
    @State private var minText = ""
    @State private var maxText = ""
    @State private var labelJa = ""
    @State private var labelDe = ""
    @State private var labelHant = ""
    @State private var note = ""
    @State private var error: String?
    @State private var keyLocked = false
    @State private var loaded = false

    struct EditableCode: Identifiable, Hashable {
        let id = UUID()
        var code: String
        var label: String
        var labelEn: String
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    KeyValueRow(key: L("field.fieldId"), value: field.displayId, mono: true)
                    TextField(L("field.key"), text: $field.key)
                        .font(Theme.mono(.body)).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .disabled(keyLocked)
                    TextField(L("field.group"), text: $field.group)
                } header: {
                    Text(L("field.editor.identity"))
                } footer: {
                    Text(keyLocked ? L("field.editor.keyLocked") : L("field.editor.keyFooter")).font(Theme.caption)
                }
                Section {
                    TextField(AppLanguages.nativeNames["zh-Hans"] ?? "zh-Hans", text: $field.label)
                    TextField(AppLanguages.nativeNames["en"] ?? "en", text: $field.labelEn)
                    TextField(AppLanguages.nativeNames["ja"] ?? "ja", text: $labelJa)
                    TextField(AppLanguages.nativeNames["de"] ?? "de", text: $labelDe)
                    TextField(AppLanguages.nativeNames["zh-Hant"] ?? "zh-Hant", text: $labelHant)
                } header: {
                    Text(L("field.labels"))
                } footer: {
                    Text(L("field.editor.labelsFooter")).font(Theme.caption)
                }
                Section(L("field.properties")) {
                    Picker(L("field.type"), selection: $field.type) {
                        ForEach(FieldType.allCases, id: \.self) { t in Text(L("fieldType.\(t.rawValue)")).tag(t) }
                    }
                    TextField(L("field.unit"), text: $field.unit).autocorrectionDisabled()
                    if field.type == .number || field.type == .integer {
                        TextField(L("field.min"), text: $minText).keyboardType(.numbersAndPunctuation)
                        TextField(L("field.max"), text: $maxText).keyboardType(.numbersAndPunctuation)
                    }
                    Picker(L("field.requirement"), selection: $field.requirement) {
                        ForEach(Requirement.allCases, id: \.self) { r in Text(L("requirement.\(r.rawValue)")).tag(r) }
                    }
                    Picker(L("field.collection"), selection: $field.collection) {
                        ForEach(CollectionMethod.allCases, id: \.self) { c in Text(L("collection.\(c.rawValue)")).tag(c) }
                    }
                    Toggle(L("field.instances.repeated"), isOn: $field.repeated)
                }
                if field.type == .categorical || field.type == .boolean || !codes.isEmpty {
                    Section {
                        ForEach($codes) { $c in
                            VStack(alignment: .leading, spacing: 6) {
                                TextField(L("field.code"), text: $c.code).font(Theme.mono(.body)).textInputAutocapitalization(.never).autocorrectionDisabled()
                                TextField(L("field.codeLabel"), text: $c.label)
                                TextField(L("field.codeLabelEn"), text: $c.labelEn)
                            }
                            .padding(.vertical, 2)
                        }
                        .onDelete { codes.remove(atOffsets: $0) }
                        Button(L("field.addCode"), systemImage: "plus") { codes.append(EditableCode(code: "", label: "", labelEn: "")) }
                    } header: {
                        Text(L("field.coding"))
                    } footer: {
                        Text(L("field.editor.codesFooter")).font(Theme.caption)
                    }
                }
                Section {
                    TextField(L("field.definition"), text: $field.definition, axis: .vertical).lineLimit(2...6)
                    TextField(L("field.condition"), text: $field.condition, axis: .vertical).lineLimit(1...4)
                    TextField(L("field.hint"), text: $field.extractionHint, axis: .vertical).lineLimit(1...4)
                } header: {
                    Text(L("field.editor.definition"))
                } footer: {
                    Text(L("field.editor.hintFooter")).font(Theme.caption)
                }
                Section {
                    Picker(L("field.labItem"), selection: Binding(get: { field.labItemId ?? 0 }, set: { id in
                        field.labItemId = id == 0 ? nil : id
                        if let item = model.labDictionary.item(id: id) {
                            field.specimen = item.specimen
                            if field.unit.isEmpty { field.unit = item.unit }
                        }
                    })) {
                        Text(L("field.labItem.none")).tag(0)
                        ForEach(model.labDictionary.labItems + model.labDictionary.observationItems, id: \.id) { it in
                            Text("\(it.abbreviation) · \(AppLanguage.shared.code.hasPrefix("zh") ? it.nameZh : it.name)").tag(it.id)
                        }
                    }
                } footer: {
                    Text(L("field.editor.itemFooter")).font(Theme.caption)
                }
                if !isNew && draftSave == nil {
                    Section {
                        TextField(L("field.editor.note"), text: $note)
                    } footer: {
                        Text(LF("field.editor.revisionFooter", field.revision)).font(Theme.caption)
                    }
                }
                if let e = error {
                    Section { Text(e).font(Theme.caption).foregroundStyle(Theme.critical) }
                }
            }
            .canvas()
            .navigationTitle(isNew ? L("field.new") : L("field.edit"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("common.cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("common.save")) { save() }
                        .disabled((draftSave == nil && field.key.trimmingCharacters(in: .whitespaces).isEmpty) || field.label.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear(perform: load)
        }
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        codes = (field.codingTable?.codes ?? []).map { EditableCode(code: $0.code, label: $0.label, labelEn: $0.labelEn) }
        if field.type == .boolean && codes.isEmpty {
            codes = [EditableCode(code: "1", label: "是", labelEn: "Yes"), EditableCode(code: "0", label: "否", labelEn: "No")]
        }
        minText = field.minValue.map(Num.text) ?? ""
        maxText = field.maxValue.map(Num.text) ?? ""
        labelJa = field.labels["ja"] ?? ""
        labelDe = field.labels["de"] ?? ""
        labelHant = field.labels["zh-Hant"] ?? ""
        if !isNew && draftSave == nil { keyLocked = (try? model.repository?.fieldHasData(projectId: field.projectId, key: field.key)) ?? true }
    }

    private func save() {
        var f = field
        f.key = isNew || !keyLocked ? FieldDictionaryLoader.sanitizeKey(f.key) : f.key
        f.label = f.label.trimmingCharacters(in: .whitespaces)
        f.labelEn = f.labelEn.trimmingCharacters(in: .whitespaces)
        var labels: [String: String] = [:]
        for (k, v) in [("ja", labelJa), ("de", labelDe), ("zh-Hant", labelHant)] {
            let t = v.trimmingCharacters(in: .whitespaces)
            if !t.isEmpty { labels[k] = t }
        }
        f.labels = labels
        f.minValue = Num.parse(minText)
        f.maxValue = Num.parse(maxText)
        if let lo = f.minValue, let hi = f.maxValue, lo > hi { error = L("field.editor.rangeError"); return }
        let cleaned = codes.map { Code(code: $0.code.trimmingCharacters(in: .whitespaces), label: $0.label.trimmingCharacters(in: .whitespaces),
                                       labelEn: $0.labelEn.trimmingCharacters(in: .whitespaces)) }
            .filter { !$0.code.isEmpty }
        if Set(cleaned.map(\.code)).count != cleaned.count { error = L("field.editor.duplicateCode"); return }
        f.codingTable = cleaned.isEmpty ? nil : CodingTable(id: f.codingTable?.id ?? NewID.make(), name: f.key,
                                                            codes: cleaned.map { var c = $0; if c.label.isEmpty { c.label = c.code }; return c })
        if let draftSave {
            draftSave(f)
            dismiss()
            return
        }
        guard let repo = model.repository else { return }
        do {
            _ = try repo.saveField(f, actor: model.reviewer, note: note.trimmingCharacters(in: .whitespaces))
            model.reload()
            model.toast = isNew ? LF("field.created", f.key) : L("field.saved")
            dismiss()
        } catch let e as RepositoryError {
            switch e {
            case .invalidFieldKey: error = L("field.error.invalidKey")
            case .duplicateFieldKey: error = L("field.error.duplicateKey")
            case .fieldHasData, .frozenFieldRename: error = L("field.error.keyInUse")
            default: error = String(describing: e)
            }
        } catch {
            self.error = AppErrorText.message(error)
        }
    }
}
