// OiOi Cohort Atlas · import ward stays (transfers) from a spreadsheet: one row per stay with a study record id,
// a department, an in-time and optionally an out-time, a responsible department, a care-unit type, the admission
// sequence and admit / discharge times (MIMIC-IV transfers + admissions). Identifier columns are dropped, the
// detected column roles are shown before anything is written, and facts are re-placed into stays afterwards.

import SwiftUI
import UniformTypeIdentifiers
import CohortCore
import CohortStore

struct TransferImportView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var picking = !StoryMode.isOn
    @State private var plan: TransferImportPlan?
    @State private var fileName = ""
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Group {
                if let plan {
                    review(plan)
                } else {
                    VStack(spacing: 16) {
                        EmptyStateView(symbol: "bed.double", title: L("transferImport.title"), message: L("transferImport.message"))
                        Button(L("import.chooseFile")) { picking = true }.buttonStyle(.primary)
                        if let error { Text(error).font(Theme.caption).foregroundStyle(Theme.critical).multilineTextAlignment(.center) }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .canvas()
            .navigationTitle(L("transferImport.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("common.cancel")) { dismiss() } }
                if plan != nil {
                    ToolbarItem(placement: .confirmationAction) { Button(L("import.run")) { run() } }
                }
            }
            .storyFileImporter(isPresented: $picking, allowedContentTypes: [.spreadsheetXLSX, .commaSeparatedText, .plainText]) { load($0) }
        }
    }

    @ViewBuilder private func review(_ plan: TransferImportPlan) -> some View {
        Form {
            Section {
                KeyValueRow(key: L("import.file"), value: fileName)
                KeyValueRow(key: L("import.rows"), value: "\(plan.table.rows.count)", mono: true)
            }
            Section {
                ForEach(Array(plan.roles.enumerated()), id: \.offset) { _, r in
                    KeyValueRow(key: L("transferImport.role.\(r.role)"), value: r.header)
                }
            } header: {
                Text(L("transferImport.columns"))
            } footer: {
                Text(L("transferImport.columns.footer")).font(Theme.caption)
            }
            if !plan.droppedIdentifierColumns.isEmpty {
                Section(L("import.identifiers")) {
                    ForEach(plan.droppedIdentifierColumns, id: \.self) { h in Text(h).strikethrough().foregroundStyle(Theme.textSecondary) }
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
        do {
            let tables: [CohortCore.Table]
            if ["csv", "txt"].contains(url.pathExtension.lowercased()) {
                tables = [CohortCore.Table.fromGrid(CSV.parse(String(decoding: data, as: UTF8.self)), name: url.deletingPathExtension().lastPathComponent)]
            } else {
                tables = try XLSX.read(data).filter { !$0.grid.isEmpty }.map { CohortCore.Table.fromGrid($0.grid, name: $0.name) }
            }
            plan = tables.lazy.compactMap { TransferImporter.plan($0) }.first
            error = plan == nil ? L("transferImport.noColumns") : nil
        } catch XLSXError.legacyXLS {
            error = L("import.legacyXLS")
        } catch {
            self.error = L("import.unreadable")
        }
    }

    private func run() {
        guard let plan, let s = model.snapshot else { return }
        let prefix = s.project.centerCode.isEmpty ? "P" : s.project.centerCode
        let result = TransferImporter.run(plan, projectId: s.project.id, patients: s.patients, encounters: s.encounters,
                                          transfers: s.transfers, studyCodePrefix: prefix, actor: model.reviewer,
                                          shiftPolicy: s.project.dateShiftPolicy)
        model.perform({ try $0.importTransfers(result, projectId: s.project.id, source: fileName, actor: model.reviewer) },
                      toast: LF("transferImport.done", result.transfers.count, result.newEncounters.count, result.issues.count))
        dismiss()
    }
}
