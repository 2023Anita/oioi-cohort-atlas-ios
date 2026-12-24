// OiOi Cohort Atlas · settings: language, reviewer name, on-device model, demo data, storage & privacy, about.

import SwiftUI
import UniformTypeIdentifiers
import CohortCore
import CohortStore

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(AppLanguage.self) private var language
    @Environment(\.dismiss) private var dismiss
    @State private var models = ModelManager.shared
    @State private var reviewer = ""
    @State private var showingSetup = false
    @State private var pendingDelete: PendingDelete?
    @State private var reviewers: [Reviewer] = []
    /// b20 (A22): internal variable codes on the working pages.
    @AppStorage(FieldCodes.key) private var showCodes = false

    var body: some View {
        NavigationStack {
            Form {
                // b31: 许可 (paid model only): status, unlock options, department code, Restore Purchases.
                LicenceSettingsSection()
                // b20 (A29): the on-device model's state first (it sat on the second / third screen).
                modelSection
                Section(L("settings.language")) {
                    Picker(L("settings.language"), selection: Binding(get: { language.selection ?? "" }, set: { language.select($0.isEmpty ? nil : $0) })) {
                        Text(L("settings.language.system")).tag("")
                        ForEach(AppLanguages.all, id: \.self) { code in Text(AppLanguages.nativeNames[code] ?? code).tag(code) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
                GuideSettingsSection()
                Section {
                    TextField(L("settings.reviewer"), text: $reviewer)
                        .onSubmit { model.reviewer = reviewer }
                } header: {
                    Text(L("settings.reviewer"))
                } footer: {
                    Text(L("settings.reviewer.footer")).font(Theme.caption)
                }
                if !reviewers.isEmpty {
                    Section {
                        ForEach(reviewers) { r in
                            Picker(selection: Binding(get: { r.role }, set: { role in
                                var u = r; u.role = role
                                try? model.repository?.saveReviewer(u)
                                loadReviewers()
                            })) {
                                ForEach(ReviewerRole.allCases, id: \.self) { role in Text(L("reviewerRole.\(role.rawValue)")).tag(role) }
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(r.displayName).font(Theme.body)
                                    Text(r.id).font(Theme.mono(.caption2)).foregroundStyle(Theme.textTertiary)
                                }
                            }
                        }
                    } header: {
                        Text(L("settings.reviewers"))
                    } footer: {
                        Text(L("settings.reviewers.footer")).font(Theme.caption)
                    }
                }
                Section {
                    Toggle(L("settings.showFieldCodes"), isOn: $showCodes).accessibilityIdentifier("settings.showFieldCodes")
                } footer: {
                    Text(L("settings.showFieldCodes.footer")).font(Theme.caption)
                }
                Section {
                    NavigationLink { SynonymListView() } label: { Label(L("synonyms.title"), systemImage: "character.book.closed") }
                } footer: {
                    Text(L("synonyms.settings.footer")).font(Theme.caption)
                }
                Section(L("settings.demo")) {
                    Button(L("settings.demo.install")) {
                        model.perform({ try $0.installDemo(actor: model.reviewer) }, toast: L("demo.installed"))
                        if let demo = model.projects.first(where: \.isDemo) { model.select(demo.id) }
                    }
                    Text(L("settings.demo.footer")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                }
                // b13: 备份与恢复 (P0-1), 安全 — passcode + app lock (P0-3).
                BackupSettingsSection()
                SecuritySettingsSection()
                Section(L("settings.privacy")) {
                    Label(L("settings.privacy.local"), systemImage: "lock.iphone").font(Theme.body)
                    Label(L("settings.privacy.noCloud"), systemImage: "icloud.slash").font(Theme.body)
                    Label(L("settings.privacy.deid"), systemImage: "person.crop.circle.badge.minus").font(Theme.body)
                    Text(L("notice.backup")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                }
                Section(L("settings.about")) {
                    ResearchNotice().listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                    KeyValueRow(key: L("settings.version"), value: (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "") + " (" + (Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "") + ")", mono: true)
                    Link(L("settings.privacyPolicy"), destination: URL(string: "https://2023anita.github.io/oioi-cohort-atlas-ios/privacy.html")!)
                    Link(L("settings.support"), destination: URL(string: "https://2023anita.github.io/oioi-cohort-atlas-ios/support.html")!)
                    Text(L("settings.medgemmaNotice")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                }
            }
            .canvas()
            .navigationTitle(L("settings.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("common.done")) { model.reviewer = reviewer; dismiss() }
                        .accessibilityIdentifier("settings.done")   // b26: the sheet's top (UI tests: Settings is open)
                }
            }
            .onAppear { reviewer = model.reviewer; models.refresh(); loadReviewers() }
            .sheet(isPresented: $showingSetup, onDismiss: { models.refresh() }) { ModelSetupView() }
            .confirmDelete($pendingDelete)
        }
    }

    private func loadReviewers() { reviewers = (try? model.repository?.reviewers()) ?? [] }

    @ViewBuilder private var modelSection: some View {
        Section {
            if models.previousLoadTerminated {
                Text(L("model.error.terminatedDuringLoad")).font(Theme.caption).foregroundStyle(Theme.critical)
            }
            switch models.state {
            case .unsupported:
                Text(LF("model.unsupported", Double(ModelManager.physicalMemory) / 1_073_741_824)).font(Theme.body).foregroundStyle(Theme.textSecondary)
                Text(L("model.unsupported.rules")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
            case .notInstalled, .failed:
                if case .failed(let m) = models.state { ModelFailureText(message: m) }
                if !ModelManager.runtimeAvailable {
                    Text(L("model.runtimeMissing")).font(Theme.caption).foregroundStyle(Theme.caution)
                }
                Text(L("model.explain")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                let resumable = models.canResume && models.termsAccepted && models.mirrorsReady && !models.downloadRestartsFromZero
                Button(resumable ? L("model.resume") : L("model.setup.open")) {
                    if resumable { models.download() } else { showingSetup = true }
                }
                .accessibilityIdentifier("settings.modelSetup")
            case .downloading, .verifying:
                ModelProgressRows(models: models)
            case .installed(let size):
                KeyValueRow(key: L("model.installed"), value: ByteCountFormatter.string(fromByteCount: size, countStyle: .file), mono: true)
                Toggle(L("model.use"), isOn: Binding(get: { models.enabled }, set: { models.enabled = $0 }))
                    .disabled(!ModelManager.runtimeAvailable)
                if !ModelManager.runtimeAvailable { Text(L("model.runtimeMissing")).font(Theme.caption).foregroundStyle(Theme.caution) }
                Text(L("model.useNote")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                Button(L("model.setup.termsAgain")) { showingSetup = true }.font(Theme.caption)
                Button(L("model.delete"), role: .destructive) {
                    pendingDelete = PendingDelete(title: L("model.delete"), message: L("confirm.deleteModel.message"), button: L("model.delete"), undoable: false) { models.delete() }
                }
            }
        } header: {
            Text(L("model.title"))
        } footer: {
            Text(L("model.footer")).font(Theme.caption)
        }
        if case .installed = models.state {
            Section {
                if models.testing {
                    HStack { ProgressView(); Text(L("model.testing")).font(Theme.body) }
                } else {
                    Button(L("model.test"), systemImage: "speedometer") { Task { await models.runDeviceTest() } }
                        .disabled(!ModelManager.runtimeAvailable)
                }
                if let t = models.lastTest { ModelTestRows(test: t) } else { Text(L("model.test.none")).font(Theme.caption).foregroundStyle(Theme.textSecondary) }
            } header: {
                Text(L("model.test.header"))
            } footer: {
                Text(L("model.test.footer")).font(Theme.caption)
            }
        }
    }
}
