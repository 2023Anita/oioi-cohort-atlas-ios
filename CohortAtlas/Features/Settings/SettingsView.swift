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
    @State private var token = ""
    @State private var importingModel = false
    @State private var reviewers: [Reviewer] = []

    var body: some View {
        NavigationStack {
            Form {
                Section(L("settings.language")) {
                    Picker(L("settings.language"), selection: Binding(get: { language.selection ?? "" }, set: { language.select($0.isEmpty ? nil : $0) })) {
                        Text(L("settings.language.system")).tag("")
                        ForEach(AppLanguages.all, id: \.self) { code in Text(AppLanguages.nativeNames[code] ?? code).tag(code) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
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
                modelSection
                Section(L("settings.demo")) {
                    Button(L("settings.demo.install")) {
                        model.perform({ try $0.installDemo(actor: model.reviewer) }, toast: L("demo.installed"))
                        if let demo = model.projects.first(where: \.isDemo) { model.select(demo.id) }
                    }
                    Text(L("settings.demo.footer")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                }
                Section(L("settings.privacy")) {
                    Label(L("settings.privacy.local"), systemImage: "lock.iphone").font(Theme.body)
                    Label(L("settings.privacy.noCloud"), systemImage: "icloud.slash").font(Theme.body)
                    Label(L("settings.privacy.deid"), systemImage: "person.crop.circle.badge.minus").font(Theme.body)
                    Text(L("notice.backup")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                }
                Section(L("settings.about")) {
                    ResearchNotice().listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                    KeyValueRow(key: L("settings.version"), value: (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "") + " (" + (Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "") + ")", mono: true)
                    Link(L("settings.privacyPolicy"), destination: URL(string: "https://oioi-academy.com/cohort-atlas/privacy.html")!)
                    Link(L("settings.support"), destination: URL(string: "https://oioi-academy.com/cohort-atlas/support.html")!)
                    Text(L("settings.medgemmaNotice")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                }
            }
            .canvas()
            .navigationTitle(L("settings.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("common.done")) { model.reviewer = reviewer; dismiss() } } }
            .onAppear { reviewer = model.reviewer; models.refresh(); loadReviewers() }
            .fileImporter(isPresented: $importingModel, allowedContentTypes: [.data]) { result in
                if case .success(let url) = result { models.importModel(from: url) }
            }
        }
    }

    private func loadReviewers() { reviewers = (try? model.repository?.reviewers()) ?? [] }

    @ViewBuilder private var modelSection: some View {
        Section {
            switch models.state {
            case .unsupported:
                Text(LF("model.unsupported", Double(ModelManager.physicalMemory) / 1_073_741_824)).font(Theme.body).foregroundStyle(Theme.textSecondary)
                Text(L("model.unsupported.rules")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
            case .notInstalled, .failed:
                if case .failed(let m) = models.state {
                    Text(m == "auth" ? L("model.authFailed") : LF("model.failed", m)).font(Theme.caption).foregroundStyle(Theme.critical)
                }
                if !ModelManager.runtimeAvailable {
                    Text(L("model.runtimeMissing")).font(Theme.caption).foregroundStyle(Theme.caution)
                }
                Text(L("model.explain")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                Link(L("model.terms"), destination: ModelManager.termsURL)
                Toggle(isOn: Binding(get: { models.termsAccepted }, set: { models.termsAccepted = $0 })) {
                    Text(L("model.acceptTerms")).font(Theme.caption)
                }
                .tint(Theme.accent)
                if models.hasToken {
                    HStack {
                        Label(L("model.tokenSaved"), systemImage: "key").font(Theme.caption).foregroundStyle(Theme.textSecondary)
                        Spacer()
                        Button(L("model.tokenDelete"), role: .destructive) { models.deleteToken(); token = "" }.font(Theme.caption).buttonStyle(.borderless)
                    }
                }
                SecureField(models.hasToken ? L("model.tokenReplace") : L("model.token"), text: $token)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Button(models.canResume ? L("model.resume") : L("model.download")) { models.saveToken(token); token = ""; models.download() }
                    .disabled(!models.termsAccepted || (token.isEmpty && !models.hasToken))
                Text(L("model.downloadNote")).font(Theme.caption).foregroundStyle(Theme.textTertiary)
                Button(L("model.importFile")) { importingModel = true }.disabled(!models.termsAccepted)
            case .downloading(let p):
                VStack(alignment: .leading, spacing: 8) {
                    Text(LF("model.downloading", Int((p * 100).rounded()))).font(Theme.body)
                    Meter(fraction: p)
                    Text(LF("model.downloadSize", ByteCountFormatter.string(fromByteCount: Int64(p * Double(ModelManager.expectedBytes)), countStyle: .file),
                            ByteCountFormatter.string(fromByteCount: ModelManager.expectedBytes, countStyle: .file)))
                        .font(Theme.mono(.caption2)).foregroundStyle(Theme.textTertiary)
                }
                Button(L("model.pause")) { models.pause() }
                Button(L("common.cancel"), role: .destructive) { models.cancel() }
            case .installed(let size):
                KeyValueRow(key: L("model.installed"), value: ByteCountFormatter.string(fromByteCount: size, countStyle: .file), mono: true)
                Toggle(L("model.use"), isOn: Binding(get: { models.enabled }, set: { models.enabled = $0 }))
                    .disabled(!ModelManager.runtimeAvailable)
                if !ModelManager.runtimeAvailable { Text(L("model.runtimeMissing")).font(Theme.caption).foregroundStyle(Theme.caution) }
                Text(L("model.useNote")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                Button(L("model.delete"), role: .destructive) { models.delete() }
            }
        } header: {
            Text(L("model.title"))
        } footer: {
            Text(L("model.footer")).font(Theme.caption)
        }
    }
}
