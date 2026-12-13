// OiOi Cohort Atlas · project overview: key figures, the workflow as a checklist, and the next useful step.

import SwiftUI
import CohortCore

struct OverviewView: View {
    @Environment(AppModel.self) private var model
    @State private var showImport = false
    @State private var showDictionary = false
    @State private var editing = false
    @State private var showTransfers = false

    var body: some View {
        let s = model.snapshot
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let p = s?.project {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(p.name).font(Theme.largeTitle).foregroundStyle(Theme.textPrimary)
                        HStack(spacing: 8) {
                            if !p.centerCode.isEmpty { Pill(text: p.centerCode, tint: Theme.accent) }
                            if p.isDemo { Pill(text: L("projects.demoBadge"), tint: Theme.caution) }
                            Text(p.ethicsApprovalRef.isEmpty ? L("project.ethicsMissing") : LF("project.ethicsValue", p.ethicsApprovalRef))
                                .font(Theme.caption).foregroundStyle(p.ethicsApprovalRef.isEmpty ? Theme.caution : Theme.textSecondary)
                        }
                    }
                }

                ReadOnlyBanner()
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: Theme.gap)], spacing: Theme.gap) {
                    StatTile(label: L("overview.patients"), value: "\(s?.patients.count ?? 0)")
                    StatTile(label: L("overview.fields"), value: "\(s?.fields.count ?? 0)")
                    StatTile(label: L("overview.completeness"), value: "\(Int((model.completeness * 100).rounded()))%",
                             caption: L("overview.completeness.caption"))
                    StatTile(label: L("overview.toReview"), value: "\(model.pendingLabs.count + model.pendingEvents.count)",
                             tint: model.pendingLabs.isEmpty ? Theme.textPrimary : Theme.caution)
                    StatTile(label: L("overview.documents"), value: "\(s?.documents.count ?? 0)")
                    StatTile(label: L("overview.version"), value: s?.versions.first?.label ?? "—",
                             caption: s?.versions.first.map { $0.versionId } ?? L("overview.noVersion"))
                }

                VStack(alignment: .leading, spacing: 0) {
                    Overline(text: L("overview.workflow")).padding(.bottom, 8)
                    step(1, L("workflow.dictionary"), done: !(s?.fields.isEmpty ?? true)) { showDictionary = true }.editAction()
                    Divider().overlay(Theme.hairline)
                    step(2, L("workflow.importTable"), done: !(s?.patients.isEmpty ?? true)) { showImport = true }.editAction()
                    Divider().overlay(Theme.hairline)
                    step(3, L("workflow.documents"), done: !(s?.documents.isEmpty ?? true)) { model.section = .documents }
                    Divider().overlay(Theme.hairline)
                    step(4, L("workflow.review"), done: model.pendingLabs.isEmpty && !(s?.labs.isEmpty ?? true)) { model.section = .review }
                    Divider().overlay(Theme.hairline)
                    step(5, L("workflow.qc"), done: !model.qcIssues.contains { $0.severity == .error }) { model.section = .qc }
                    Divider().overlay(Theme.hairline)
                    step(6, L("workflow.freeze"), done: !(s?.versions.isEmpty ?? true)) { model.section = .versions }
                    Divider().overlay(Theme.hairline)
                    step(7, L("workflow.export"), done: false) { model.section = .export }
                }
                .card()

                if let top = model.missingStats.first, top.unexplained > 0 {
                    VStack(alignment: .leading, spacing: 8) {
                        Overline(text: L("overview.nextBest"))
                        Text(LF("overview.nextBest.text", model.field(top.fieldKey)?.displayLabel ?? top.label, top.unexplained, top.fillable))
                            .font(Theme.body).foregroundStyle(Theme.textPrimary)
                        Button(L("overview.openMissing")) { model.section = .missing }.buttonStyle(.secondary)
                    }
                    .card()
                }

                ResearchNotice(compact: true)
            }
            .padding(Theme.gutter)
        }
        .navigationTitle(L("section.overview"))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button(L("workflow.dictionary"), systemImage: "list.bullet.rectangle") { showDictionary = true }.editAction()
                    Button(L("workflow.importTable"), systemImage: "tablecells") { showImport = true }.editAction()
                    Button(L("transferImport.title"), systemImage: "bed.double") { showTransfers = true }.editAction()
                    Button(L("project.edit"), systemImage: "pencil") { editing = true }.editAction()
                } label: { Image(systemName: "ellipsis.circle") }
                .accessibilityLabel(L("overview.actions"))
                .accessibilityIdentifier("overview.menu")
            }
        }
        .sheet(isPresented: $showImport) { TableImportView().appLanguage() }
        .sheet(isPresented: $showDictionary) { DictionaryImportView().appLanguage() }
        .sheet(isPresented: $showTransfers) { TransferImportView().appLanguage() }
        .sheet(isPresented: $editing) { if let p = s?.project { EditProjectSheet(project: p).appLanguage() } }
    }

    private func step(_ n: Int, _ title: String, done: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                ZStack {
                    Circle().strokeBorder(done ? Theme.success : Theme.hairline, lineWidth: 1).frame(width: 24, height: 24)
                    if done { Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.success) }
                    else { Text("\(n)").font(Theme.mono(.caption)).foregroundStyle(Theme.textSecondary) }
                }
                Text(title).font(Theme.body).foregroundStyle(Theme.textPrimary)
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(Theme.textTertiary)
            }
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct EditProjectSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var project: Project

    var body: some View {
        NavigationStack {
            Form {
                TextField(L("project.name"), text: $project.name)
                TextField(L("project.centerCode"), text: $project.centerCode).textInputAutocapitalization(.characters)
                TextField(L("project.ethicsRef"), text: $project.ethicsApprovalRef)
                TextField(L("project.summary"), text: $project.summary, axis: .vertical).lineLimit(2...5)
            }
            .canvas()
            .navigationTitle(L("project.edit"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("common.cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("common.save")) {
                        model.perform({ try $0.updateProject(project, actor: model.reviewer) })
                        dismiss()
                    }
                }
            }
        }
    }
}
