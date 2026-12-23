// OiOi Cohort Atlas · synonym table (P1): how lab items, units and drugs are printed in local records → one
// canonical form (谷丙转氨酶 = ALT, 毫摩尔/升 = mmol/L, 罗氏芬 = 头孢曲松). Bundled defaults, the user's own rows and
// names learned in review. Used by the rule extractor, the model output and the evaluation; stored on this device.

import SwiftUI
import CohortCore
import CohortStore

struct SynonymListView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var kind: SynonymKind = .labItem
    @State private var query = ""
    @State private var table = SynonymTable(entries: [])
    @State private var editing: SynonymEntry?

    var body: some View {
        let rows = table.entries(kind).filter {
            query.isEmpty || $0.term.localizedCaseInsensitiveContains(query) || targetText($0).localizedCaseInsensitiveContains(query)
        }
        List {
            Section {
                Picker(L("synonyms.kind"), selection: $kind) {
                    ForEach(SynonymKind.allCases, id: \.self) { k in Text(L("synonymKind.\(k.rawValue)")).tag(k) }
                }
                .adaptiveSegmented()
            } footer: {
                Text(L("synonyms.footer")).font(Theme.caption)
            }
            Section(LF("synonyms.count", rows.count)) {
                ForEach(rows) { e in
                    Button { editing = e } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(e.term).strikethrough(!e.enabled).font(Theme.body)
                                    .foregroundStyle(e.enabled ? Theme.textPrimary : Theme.textTertiary)
                                Text("→ " + targetText(e)).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                            }
                            Spacer()
                            Pill(text: L("synonymSource.\(e.source.rawValue)"),
                                 tint: e.source == .builtIn ? Theme.textSecondary : e.source == .learned ? Theme.success : Theme.accent)
                        }
                    }
                    .swipeActions {
                        Button(e.enabled ? L("synonyms.disable") : L("synonyms.enable")) {
                            act { try $0.setSynonymEnabled(e, enabled: !e.enabled) }
                        }
                        .tint(Theme.caution)
                        if e.source != .builtIn {
                            Button(L("common.delete"), role: .destructive) { act { try $0.deleteSynonym(id: e.id) } }
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .canvas()
        .pinnedSearchable(text: $query, prompt: L("synonyms.search"))   // b29: not under the tab bar
        .navigationTitle(L("synonyms.title"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button(L("common.done")) { dismiss() } }
            ToolbarItem(placement: .primaryAction) {
                Button { editing = SynonymEntry(id: "new-" + NewID.make(), kind: kind, term: "", target: kind == .labItem ? "\(model.labDictionary.labItems.first?.id ?? 900001)" : "") }
                label: { Image(systemName: "plus") }
                .accessibilityLabel(L("synonyms.add"))
            }
        }
        .onAppear(perform: reload)
        .sheet(item: $editing, onDismiss: reload) { e in SynonymEditor(entry: e).appLanguage() }
    }

    private func reload() { table = (try? model.repository?.synonymTable()) ?? .builtIn }

    private func act(_ f: (CohortRepository) throws -> Void) {
        model.perform(f)
        reload()
    }

    private func targetText(_ e: SynonymEntry) -> String {
        guard e.kind == .labItem else { return e.target + (e.note.isEmpty || e.kind != .drug ? "" : " (\(e.note))") }
        guard let id = e.itemId, let item = model.labDictionary.item(id: id) else { return e.target }
        let name = AppLanguage.shared.code.hasPrefix("zh") ? item.nameZh : item.name
        return "\(item.abbreviation) · \(name) (\(item.id))"
    }
}

struct SynonymEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var entry: SynonymEntry
    @State private var error: String?

    private var isNew: Bool { entry.id.hasPrefix("new-") }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if isNew {
                        Picker(L("synonyms.kind"), selection: $entry.kind) {
                            ForEach(SynonymKind.allCases, id: \.self) { k in Text(L("synonymKind.\(k.rawValue)")).tag(k) }
                        }
                    } else {
                        KeyValueRow(key: L("synonyms.kind"), value: L("synonymKind.\(entry.kind.rawValue)"))
                    }
                    TextField(L("synonyms.term"), text: $entry.term).autocorrectionDisabled()
                    if entry.kind == .labItem {
                        Picker(L("synonyms.target"), selection: Binding(get: { Int(entry.target) ?? 0 }, set: { entry.target = String($0) })) {
                            ForEach(model.labDictionary.labItems + model.labDictionary.observationItems, id: \.id) { it in
                                Text("\(it.abbreviation) · \(AppLanguage.shared.code.hasPrefix("zh") ? it.nameZh : it.name) (\(L("specimen.\(it.specimen.rawValue)")))").tag(it.id)
                            }
                        }
                    } else {
                        TextField(entry.kind == .unit ? L("synonyms.target.unit") : L("synonyms.target.drug"), text: $entry.target).autocorrectionDisabled()
                    }
                    TextField(L("synonyms.note"), text: $entry.note)
                    Toggle(L("synonyms.enabled"), isOn: $entry.enabled)
                } footer: {
                    Text(entry.source == .builtIn ? L("synonyms.builtIn.footer") : L("synonyms.editor.footer")).font(Theme.caption)
                }
                if let e = error { Section { Text(e).font(Theme.caption).foregroundStyle(Theme.critical) } }
                if !isNew && entry.source != .builtIn {
                    Section {
                        Button(L("common.delete"), role: .destructive) {
                            try? model.repository?.deleteSynonym(id: entry.id)
                            model.reload()
                            dismiss()
                        }
                    }
                }
            }
            .canvas()
            .navigationTitle(isNew ? L("synonyms.add") : L("synonyms.edit"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("common.cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button(L("common.save")) { save() } }
            }
        }
    }

    private func save() {
        var e = entry
        if isNew { e.id = NewID.make(); e.source = .user }
        do {
            try model.repository?.saveSynonym(e)
            model.reload()
            model.toast = L("synonyms.saved")
            dismiss()
        } catch {
            self.error = L("synonyms.invalid")
        }
    }
}
