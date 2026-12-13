// OiOi Cohort Atlas · frozen versions (citable releases with content hash and changelog) and the audit log.

import SwiftUI
import CohortCore
import CohortStore

struct VersionsView: View {
    @Environment(AppModel.self) private var model
    @State private var freezing = false
    @State private var note = ""
    @State private var major = false
    @State private var audit: [AuditEntry] = []
    @State private var tab = 0

    var body: some View {
        let versions = model.snapshot?.versions ?? []
        List {
            Section {
                Picker("", selection: $tab) {
                    Text(L("versions.releases")).tag(0)
                    Text(L("versions.audit")).tag(1)
                }
                .adaptiveSegmented()
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }
            if tab == 0 {
                Section {
                    Button(L("versions.freeze")) { freezing = true }.buttonStyle(.primary).accessibilityIdentifier("versions.freeze")
                        .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                } footer: {
                    Text(L("versions.freeze.footer")).font(Theme.caption)
                }
                ForEach(versions) { v in
                    Section {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(v.label).font(Theme.title)
                                Spacer()
                                Text(DayMath.iso(v.frozenAt)).font(Theme.mono(.caption)).foregroundStyle(Theme.textSecondary)
                            }
                            Text(v.versionId).font(Theme.mono(.caption)).foregroundStyle(Theme.accent).textSelection(.enabled)
                            Text(LF("versions.counts", v.patientCount, v.valueCount, v.fieldCount)).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                            if let m = v.metadata {
                                Text(LF("versions.meta", m.appVersion.isEmpty ? "—" : m.appVersion, m.dictionaryVersion, m.schemaVersion, m.rules.count))
                                    .font(Theme.mono(.caption2)).foregroundStyle(Theme.textTertiary)
                                if !m.modelVersions.isEmpty {
                                    Text(LF("versions.models", m.modelVersions.joined(separator: ", "))).font(Theme.mono(.caption2)).foregroundStyle(Theme.textTertiary).lineLimit(2)
                                }
                                if m.staleDerivedValues > 0 {
                                    Text(LF("versions.stale", m.staleDerivedValues)).font(Theme.caption).foregroundStyle(Theme.caution)
                                }
                            }
                            Text(v.changelog).font(Theme.caption).foregroundStyle(Theme.textPrimary).padding(.top, 4)
                        }
                        .padding(.vertical, 4)
                    }
                }
            } else {
                Section {
                    ForEach(audit) { a in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(L("audit.\(a.action.rawValue)")).font(Theme.body.weight(.medium))
                                Text(a.entity).font(Theme.caption).foregroundStyle(Theme.textTertiary)
                                Spacer()
                                Text(DayMath.iso(a.at)).font(Theme.mono(.caption2)).foregroundStyle(Theme.textTertiary)
                            }
                            if !a.field.isEmpty || !a.newValue.isEmpty {
                                Text([a.field, a.oldValue.isEmpty ? "" : "\(a.oldValue) →", a.newValue].filter { !$0.isEmpty }.joined(separator: " "))
                                    .font(Theme.mono(.caption)).foregroundStyle(Theme.textSecondary).lineLimit(2)
                            }
                            Text(a.actor + (a.note.isEmpty ? "" : " · " + a.note)).font(Theme.caption).foregroundStyle(Theme.textTertiary).lineLimit(2)
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(L("section.versions"))
        .task(id: tab) { loadAudit() }
        .sheet(isPresented: $freezing) {
            NavigationStack {
                Form {
                    Toggle(L("versions.major"), isOn: $major)
                    TextField(L("versions.note"), text: $note, axis: .vertical).lineLimit(3...6)
                }
                .canvas()
                .navigationTitle(L("versions.freeze"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(L("common.cancel")) { freezing = false } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(L("versions.freezeConfirm")) {
                            guard let pid = model.project?.id else { return }
                            model.perform({ _ = try $0.freeze(projectId: pid, major: major, note: note, actor: model.reviewer, appVersion: model.appVersion) }, toast: L("versions.frozen"))
                            note = ""; freezing = false
                        }
                    }
                }
            }
            .appLanguage()
            .presentationDetents([.medium])
        }
    }

    private func loadAudit() {
        guard tab == 1, let pid = model.project?.id else { return }
        audit = (try? model.repository?.audit(projectId: pid)) ?? []
    }
}
