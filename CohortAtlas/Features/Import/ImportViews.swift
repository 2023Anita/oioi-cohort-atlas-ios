// OiOi Cohort Atlas · import an existing spreadsheet (xlsx / csv) and a field dictionary (JSON or REDCap CSV).
// Identifier columns are shown struck through and are never stored. The user checks the column → field
// mapping before anything is written.

import SwiftUI
import UniformTypeIdentifiers
import CohortCore
import CohortStore

struct TableImportView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var picking = !StoryMode.isOn && AppModel.devicePasscodeSet   // story mode: the list is a sheet, opened by the button
    @State private var sheets: [XLSXSheet] = []
    @State private var sheetIndex = 0
    @State private var plan: ImportPlan?
    @State private var fileName = ""
    @State private var templateData: Data?
    @State private var keepAsTemplate = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Group {
                if !model.mayImportRealRecords {
                    // b13 (P0-3): no device passcode → no real patient tables (demo projects excepted).
                    ScrollView { PasscodeRequiredCard().padding(Theme.gutter) }
                } else if let plan {
                    mappingForm(plan)
                } else {
                    VStack(spacing: 16) {
                        EmptyStateView(symbol: "tablecells", title: L("import.table.title"), message: L("import.table.message"))
                        Button(L("import.chooseFile")) { picking = true }.buttonStyle(.primary)
                        if let error { Text(error).font(Theme.caption).foregroundStyle(Theme.critical).multilineTextAlignment(.center) }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .canvas()
            .navigationTitle(L("workflow.importTable"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("common.cancel")) { dismiss() } }
                if plan != nil {
                    ToolbarItem(placement: .confirmationAction) { Button(L("import.run")) { run() } }
                }
            }
            .storyFileImporter(isPresented: $picking, allowedContentTypes: [.spreadsheetXLSX, .commaSeparatedText, .plainText, .xlsLegacy]) { result in
                load(result)
            }
        }
    }

    @ViewBuilder private func mappingForm(_ plan: ImportPlan) -> some View {
        let fields = model.snapshot?.fields ?? []
        Form {
            Section {
                KeyValueRow(key: L("import.file"), value: fileName)
                if sheets.count > 1 {
                    Picker(L("import.sheet"), selection: $sheetIndex) {
                        ForEach(sheets.indices, id: \.self) { i in Text(sheets[i].name).tag(i) }
                    }
                    .onChange(of: sheetIndex) { _, i in self.plan = TableImporter.plan(CohortCore.Table.fromGrid(sheets[i].grid, name: sheets[i].name), fields: fields) }
                }
                KeyValueRow(key: L("import.rows"), value: "\(plan.table.rows.count)", mono: true)
                if templateData != nil {
                    Toggle(L("import.keepTemplate"), isOn: $keepAsTemplate)
                }
            }
            if !plan.droppedIdentifierColumns.isEmpty {
                Section {
                    ForEach(Array(plan.droppedIdentifierColumns.enumerated()), id: \.offset) { _, c in
                        HStack {
                            Text(c.header).strikethrough().foregroundStyle(Theme.textSecondary)
                            Spacer()
                            Pill(text: L("identifier.\(c.kind.rawValue)"), tint: Theme.critical)
                        }
                    }
                } header: {
                    Text(L("import.identifiers"))
                } footer: {
                    Text(L("import.identifiers.footer")).font(Theme.caption)
                }
            }
            Section {
                Picker(L("import.recordId"), selection: Binding(get: { self.plan?.recordIdColumn ?? -1 }, set: { self.plan?.recordIdColumn = $0 < 0 ? nil : $0 })) {
                    Text(L("import.rowNumber")).tag(-1)
                    ForEach(plan.mappings, id: \.column) { m in Text(m.header).tag(m.column) }
                }
            } footer: {
                Text(L("import.recordId.footer")).font(Theme.caption)
            }
            Section(L("import.mapping")) {
                ForEach(plan.mappings.indices, id: \.self) { i in
                    let m = plan.mappings[i]
                    Picker(selection: Binding(get: { self.plan?.mappings[i].fieldKey ?? "" },
                                              set: { self.plan?.mappings[i].fieldKey = $0.isEmpty ? nil : $0 })) {
                        Text(L("import.skip")).tag("")
                        ForEach(fields) { f in Text("\(f.displayId) \(f.displayLabel)").tag(f.key) }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(m.header).font(Theme.body)
                            if let sample = plan.table.rows.first(where: { m.column < $0.count && !$0[m.column].isEmpty })?[m.column] {
                                Text(sample).font(Theme.mono(.caption)).foregroundStyle(Theme.textTertiary).lineLimit(1)
                            }
                        }
                    }
                }
            }
        }
    }

    private func load(_ result: Result<URL, Error>) {
        guard case .success(let url) = result else { return }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else { error = L("import.unreadable"); return }
        fileName = url.lastPathComponent
        let fields = model.snapshot?.fields ?? []
        do {
            if url.pathExtension.lowercased() == "csv" || url.pathExtension.lowercased() == "txt" {
                let text = String(decoding: data, as: UTF8.self)
                let t = CohortCore.Table.fromGrid(CSV.parse(text), name: url.deletingPathExtension().lastPathComponent)
                sheets = []
                plan = TableImporter.plan(t, fields: fields)
            } else {
                sheets = try XLSX.read(data).filter { !$0.grid.isEmpty }
                // Start on the sheet whose header matches the most fields.
                let scored = sheets.enumerated().map { i, s in
                    (i, TableImporter.plan(CohortCore.Table.fromGrid(s.grid, name: s.name), fields: fields).mappings.filter { $0.fieldKey != nil }.count)
                }
                sheetIndex = scored.max { $0.1 < $1.1 }?.0 ?? 0
                templateData = data
                keepAsTemplate = model.snapshot?.project.templateKey == "pleural_supplement_v1"
                plan = TableImporter.plan(CohortCore.Table.fromGrid(sheets[sheetIndex].grid, name: sheets[sheetIndex].name), fields: fields)
            }
            error = nil
        } catch XLSXError.legacyXLS {
            error = L("import.legacyXLS")
        } catch {
            self.error = L("import.unreadable")
        }
    }

    private func run() {
        guard let plan, let s = model.snapshot else { return }
        let prefix = s.project.centerCode.isEmpty ? "P" : s.project.centerCode
        let result = TableImporter.run(plan, fields: s.fields, projectId: s.project.id, existing: s.patients,
                                       studyCodePrefix: prefix, actor: model.reviewer)
        model.perform({ repo in
            try repo.importTable(result, projectId: s.project.id, source: fileName, actor: model.reviewer)
            if keepAsTemplate, let t = templateData {
                var settings = s.settings
                settings.templateFile = t
                settings.templateFileName = fileName
                try repo.saveSettings(settings)
            }
        }, toast: LF("import.done", result.newPatients.count, result.values.count, result.issues.count))
        dismiss()
    }
}

struct DictionaryImportView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var picking = false
    @State private var preview: FieldDictionary?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(L("dictionary.message")).font(Theme.body).foregroundStyle(Theme.textSecondary)
                    Button(L("dictionary.chooseFile")) { picking = true }
                    Button(L("dictionary.useBundled")) { loadBundled() }
                }
                if let error { Text(error).foregroundStyle(Theme.critical).font(Theme.caption) }
                if let d = preview {
                    Section(LF("dictionary.preview", d.fields.count)) {
                        ForEach(d.fields.prefix(80)) { f in
                            HStack {
                                Text(f.label).font(Theme.body)
                                Spacer()
                                Text(L("fieldType.\(f.type.rawValue)")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                                if f.requirement == .required { Pill(text: L("requirement.required"), tint: Theme.accent) }
                            }
                        }
                    }
                }
            }
            .canvas()
            .navigationTitle(L("workflow.dictionary"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("common.cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("dictionary.apply")) { apply() }.disabled(preview == nil)
                }
            }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.json, .commaSeparatedText]) { result in
                guard case .success(let url) = result else { return }
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                guard let data = try? Data(contentsOf: url), let pid = model.snapshot?.project.id else { return }
                parse(data, csv: url.pathExtension.lowercased() == "csv", projectId: pid)
            }
        }
    }

    private func loadBundled() {
        guard let url = Bundle.main.url(forResource: "pleural_supplement_field_dictionary", withExtension: "json"),
              let data = try? Data(contentsOf: url), let pid = model.snapshot?.project.id else { return }
        parse(data, csv: false, projectId: pid)
    }

    private func parse(_ data: Data, csv: Bool, projectId: String) {
        do {
            preview = csv ? try FieldDictionaryLoader.load(redcapCSV: String(decoding: data, as: UTF8.self), projectId: projectId)
                          : try FieldDictionaryLoader.load(json: data, projectId: projectId, existing: model.snapshot?.fields ?? [])
            error = nil
        } catch {
            preview = nil
            self.error = L("dictionary.invalid")
        }
    }

    private func apply() {
        guard let d = preview, let pid = model.snapshot?.project.id else { return }
        model.perform({ repo in
            _ = try repo.applyDictionary(d, projectId: pid, actor: model.reviewer)
        }, toast: LF("dictionary.applied", d.fields.count))
        dismiss()
    }
}

extension UTType {
    static let spreadsheetXLSX = UTType("org.openxmlformats.spreadsheetml.sheet") ?? .data
    static let xlsLegacy = UTType("com.microsoft.excel.xls") ?? .data
}
