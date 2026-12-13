// OiOi Cohort Atlas · template library (P1): bundled study designs (synthetic examples) and the user's own,
// applied to the current project, saved from it, or exchanged as template JSON. A template holds the field
// catalog, derivation and QC rules and synonyms — never patient data.

import SwiftUI
import UniformTypeIdentifiers
import CohortCore
import CohortStore

struct TemplateLibraryView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var stored: [ProjectTemplate] = []
    @State private var shareURL: URL?
    @State private var applying: ProjectTemplate?
    @State private var saving = false
    @State private var newName = ""
    @State private var importing = false
    @State private var message: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(L("templates.intro")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                }
                Section(L("templates.builtIn")) {
                    ForEach(TemplateLibrary.builtIn) { t in row(t) }
                }
                Section(L("templates.mine")) {
                    if stored.isEmpty { Text(L("templates.mine.empty")).font(Theme.caption).foregroundStyle(Theme.textSecondary) }
                    ForEach(stored) { t in row(t) }
                }
                if let url = shareURL {
                    Section {
                        ShareLink(item: url) { Label(LF("export.share", url.lastPathComponent), systemImage: "square.and.arrow.up") }
                    }
                }
                if let m = message {
                    Section { Text(m).font(Theme.caption).foregroundStyle(Theme.textSecondary) }
                }
            }
            .listStyle(.insetGrouped)
            .canvas()
            .navigationTitle(L("templates.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("common.done")) { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button(L("templates.saveCurrent"), systemImage: "square.and.arrow.down.on.square") {
                            newName = (model.project?.name ?? "") + " " + L("templates.suffix"); saving = true
                        }
                        .disabled(model.snapshot?.fields.isEmpty ?? true)
                        Button(L("templates.import"), systemImage: "doc.badge.plus") { importing = true }
                    } label: { Image(systemName: "plus.circle") }
                    .accessibilityLabel(L("templates.add"))
                }
            }
            .onAppear(perform: reload)
            .alert(L("templates.saveCurrent"), isPresented: $saving) {
                TextField(L("templates.name"), text: $newName)
                Button(L("common.cancel"), role: .cancel) {}
                Button(L("common.save")) { saveCurrent() }
            } message: {
                Text(L("templates.saveCurrent.message"))
            }
            .confirmationDialog(applying.map { LF("templates.apply.title", $0.displayName(AppLanguage.shared.code)) } ?? "",
                                isPresented: Binding(get: { applying != nil }, set: { if !$0 { applying = nil } }), titleVisibility: .visible) {
                Button(L("templates.apply")) { if let t = applying { apply(t) } }
                Button(L("common.cancel"), role: .cancel) { applying = nil }
            } message: {
                Text(L("templates.apply.message"))
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
                guard case .success(let url) = result else { return }
                importFile(url)
            }
        }
    }

    @ViewBuilder private func row(_ t: ProjectTemplate) -> some View {
        let lang = AppLanguage.shared.code
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(t.displayName(lang)).font(Theme.headline)
                Spacer()
                if t.source == .builtIn { Pill(text: L("templates.synthetic"), tint: Theme.accent) }
            }
            if !t.displaySummary(lang).isEmpty {
                Text(t.displaySummary(lang)).font(Theme.caption).foregroundStyle(Theme.textSecondary).lineLimit(4)
            }
            Text(LF("templates.counts", t.fields.count, t.rules.count)).font(Theme.mono(.caption)).foregroundStyle(Theme.textTertiary)
            HStack(spacing: 16) {
                Button(L("templates.apply")) { applying = t }.disabled(model.project == nil)
                Button(L("templates.export")) { export(t) }
                if t.source != .builtIn {
                    Button(L("common.delete"), role: .destructive) {
                        try? model.repository?.deleteTemplate(id: t.id); reload()
                    }
                }
            }
            .buttonStyle(.borderless)
            .font(Theme.body)
        }
        .padding(.vertical, 4)
    }

    private func reload() { stored = (try? model.repository?.storedTemplates()) ?? [] }

    private func apply(_ t: ProjectTemplate) {
        guard let pid = model.project?.id, let repo = model.repository else { return }
        do {
            let s = try repo.applyTemplate(t, projectId: pid, actor: model.reviewer)
            model.reload()
            message = LF("templates.applied", s.fieldsAdded, s.fieldsUpdated, s.rulesAdded)
            model.toast = message
        } catch {
            message = L("templates.invalid")
        }
        applying = nil
    }

    private func export(_ t: ProjectTemplate) {
        do { shareURL = try ExportService.write(t.json(), name: Exporter.safeFileName(t.displayName(AppLanguage.shared.code)) + ".cohort-template.json") }
        catch { model.errorMessage = error.localizedDescription }
    }

    private func saveCurrent() {
        guard let pid = model.project?.id, let repo = model.repository else { return }
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        do {
            let t = try repo.template(fromProject: pid, name: name, summary: model.project?.summary ?? "", appVersion: model.appVersion)
            try repo.saveTemplate(t)
            reload()
            message = L("templates.saved")
        } catch {
            message = L("templates.invalid")
        }
    }

    private func importFile(_ url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else { message = L("templates.invalid"); return }
        do {
            var t = try ProjectTemplate.decode(data)
            if t.source == .builtIn || TemplateLibrary.builtIn(id: t.id) != nil { t.id = NewID.make() }
            t.source = .imported
            try model.repository?.saveTemplate(t)
            reload()
            message = LF("templates.imported", t.name)
        } catch {
            message = L("templates.invalid")
        }
    }
}
