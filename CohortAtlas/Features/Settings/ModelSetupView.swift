// OiOi Cohort Atlas · one screen to get the on-device model: what it is, the HAI-DEF terms summary, the §3.2 use
// restrictions as in-app terms (HAI-DEF Terms §3.1: enforceable provision + copy of the agreement + NOTICE), and one
// button "Agree and download". The Hugging Face token and the Files import sit under "Advanced" as fallbacks.

import SwiftUI
import UniformTypeIdentifiers
import CohortCore

struct ModelSetupView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var models = ModelManager.shared
    @State private var showAdvanced = false
    @State private var token = ""
    @State private var importing = false
    @State private var legalText: LegalDoc?

    enum LegalDoc: String, Identifiable {
        case terms = "HAI-DEF-Terms", policy = "HAI-DEF-Prohibited-Use-Policy", notice = "NOTICE-HAI-DEF"
        var id: String { rawValue }
        var text: String {
            Bundle.main.url(forResource: rawValue, withExtension: "txt").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(L("model.setup.intro")).font(Theme.body)
                    Text(L("model.footer")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                }
                Section(L("model.setup.summary.header")) {
                    bullet(L("model.setup.summary.1"))
                    bullet(L("model.setup.summary.2"))
                    bullet(L("model.setup.summary.3"))
                    bullet(L("model.setup.summary.4"))
                }
                Section {
                    Text(L("model.setup.restrictions.intro")).font(Theme.body.weight(.semibold))
                    bullet(L("model.setup.restrictions.1"))
                    bullet(L("model.setup.restrictions.2"))
                    bullet(L("model.setup.restrictions.3"))
                    Text(L("model.setup.restrictions.note")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                } header: {
                    Text(L("model.setup.restrictions.header"))
                }
                Section {
                    Button(L("model.setup.fullTerms")) { legalText = .terms }
                    Button(L("model.setup.policy")) { legalText = .policy }
                    Link(L("model.setup.onlineTerms"), destination: models.termsURL)
                    Text(models.noticeText).font(Theme.mono(.caption2)).foregroundStyle(Theme.textSecondary).textSelection(.enabled)
                } header: {
                    Text(L("model.setup.notice.header"))
                }
                downloadSection
                Section {
                    DisclosureGroup(L("model.setup.advanced"), isExpanded: $showAdvanced) {
                        Text(L("model.setup.advanced.footer")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                        if models.hasToken {
                            HStack {
                                Label(L("model.tokenSaved"), systemImage: "key").font(Theme.caption).foregroundStyle(Theme.textSecondary)
                                Spacer()
                                Button(L("model.tokenDelete"), role: .destructive) { models.deleteToken(); token = "" }
                                    .font(Theme.caption).buttonStyle(.borderless)
                            }
                        }
                        SecureField(models.hasToken ? L("model.tokenReplace") : L("model.token"), text: $token)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                        Button(L("model.setup.hfDownload")) {
                            models.termsAccepted = true
                            models.saveToken(token); token = ""
                            models.downloadFromHuggingFace()
                        }
                        .disabled(isBusy || (token.isEmpty && !models.hasToken))
                        Button(L("model.importFile")) { models.termsAccepted = true; importing = true }.disabled(isBusy)
                        Text(L("model.setup.advanced.agree")).font(Theme.caption).foregroundStyle(Theme.textTertiary)
                    }
                }
            }
            .canvas()
            .navigationTitle(L("model.setup.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("common.done")) { dismiss() } } }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
                if case .success(let url) = result { models.importModel(from: url) }
            }
            .sheet(item: $legalText) { doc in
                NavigationStack {
                    ScrollView {
                        Text(doc.text).font(Theme.mono(.caption)).textSelection(.enabled).padding()
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .navigationTitle(doc == .terms ? "HAI-DEF Terms of Use" : doc == .policy ? "Prohibited Use Policy" : "NOTICE")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("common.done")) { legalText = nil } } }
                }
            }
        }
    }

    private var isBusy: Bool {
        switch models.state {
        case .downloading, .verifying: true
        default: false
        }
    }

    private func bullet(_ s: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("•").font(Theme.body).foregroundStyle(Theme.accent)
            Text(s).font(Theme.body).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var downloadSection: some View {
        Section {
            switch models.state {
            case .unsupported:
                Text(LF("model.unsupported", Double(ModelManager.physicalMemory) / 1_073_741_824)).font(Theme.body).foregroundStyle(Theme.textSecondary)
            case .installed(let size):
                Label(L("model.installed") + " · " + ByteCountFormatter.string(fromByteCount: size, countStyle: .file), systemImage: "checkmark.circle")
                    .foregroundStyle(Theme.accent)
            case .downloading, .verifying:
                ModelProgressRows(models: models)
            case .notInstalled, .failed:
                if case .failed(let m) = models.state { ModelFailureText(message: m) }
                Button {
                    models.agreeAndDownload()
                } label: {
                    Text(models.canResume && models.termsAccepted && !models.downloadRestartsFromZero ? L("model.resume") : L("model.setup.agree"))
                        .frame(maxWidth: .infinity).font(Theme.body.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .disabled(!models.mirrorsReady)
                .accessibilityIdentifier("model.agree")
                if models.mirrorsReady {
                    Label(L("model.setup.wifi"), systemImage: "wifi").font(Theme.body.weight(.semibold)).foregroundStyle(Theme.accent)
                }
                Text(models.mirrorsReady ? (models.downloadRestartsFromZero ? L("model.setup.agreeNote.background") : L("model.setup.agreeNote")) : L("model.setup.mirrorsPending"))
                    .font(Theme.caption).foregroundStyle(models.mirrorsReady ? Theme.textSecondary : Theme.caution)
                if !ModelManager.runtimeAvailable {
                    Text(L("model.runtimeMissing")).font(Theme.caption).foregroundStyle(Theme.caution)
                }
            }
        } footer: {
            if models.termsAccepted, let at = UserDefaults.standard.object(forKey: "ca.model.termsAcceptedAt") as? Date {
                Text(LF("model.setup.agreed", at.formatted(date: .abbreviated, time: .shortened))).font(Theme.caption)
            }
        }
    }
}

/// Download progress (shared by Settings and the setup screen).
struct ModelProgressRows: View {
    let models: ModelManager
    var body: some View {
        if case .verifying = models.state {
            HStack { ProgressView(); Text(L("model.verifying")).font(Theme.body) }
        } else if case .downloading(let p) = models.state {
            VStack(alignment: .leading, spacing: 8) {
                Text(LF("model.downloading", Int((p * 100).rounded()))).font(Theme.body)
                Meter(fraction: p)
                if let d = models.downloadDetail {
                    Text(LF("model.downloadSize", ByteCountFormatter.string(fromByteCount: d.done, countStyle: .file),
                            ByteCountFormatter.string(fromByteCount: d.total, countStyle: .file)))
                        .font(Theme.mono(.caption2)).foregroundStyle(Theme.textTertiary)
                    Text(LF("model.downloadPart", d.part, d.parts, d.mirror)).font(Theme.mono(.caption2)).foregroundStyle(Theme.textTertiary)
                }
            }
            if models.downloadRestartsFromZero {
                Text(L("model.backgroundNote")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
            } else {
                Button(L("model.pause")) { models.pause() }
            }
            Button(L("common.cancel"), role: .destructive) { models.cancel() }
        }
    }
}

/// A download failure in words.
struct ModelFailureText: View {
    let message: String
    var body: some View {
        let text: String = switch message {
        case "auth": L("model.authFailed")
        case "disk": L("model.failed.disk")
        case "sha256", "size": L("model.failed.sha")
        case "config", "url": L("model.setup.mirrorsPending")
        default: LF("model.failed", message)
        }
        Text(text).font(Theme.caption).foregroundStyle(Theme.critical)
    }
}

/// Last device test: load time, memory, tokens / s, or the reason it failed.
struct ModelTestRows: View {
    let test: ModelDeviceTest
    var body: some View {
        let m = test.metrics
        if let kind = m.errorKind {
            Text(L(kind.messageKey)).font(Theme.caption).foregroundStyle(Theme.critical)
            if let e = m.errorMessage, !e.isEmpty { Text(LF("model.error.detail", e)).font(Theme.mono(.caption2)).foregroundStyle(Theme.textTertiary).lineLimit(4) }
        }
        if let l = m.loadSeconds { KeyValueRow(key: L("model.test.load"), value: LF("model.seconds", l), mono: true) }
        if let t = m.timeToFirstTokenSeconds { KeyValueRow(key: L("model.test.ttft"), value: LF("model.seconds", t), mono: true) }
        if let r = m.prefillTokensPerSecond { KeyValueRow(key: L("model.test.prefill"), value: LF("model.tokPerSec", r), mono: true) }
        if let r = m.decodeTokensPerSecond { KeyValueRow(key: L("model.test.decode"), value: LF("model.tokPerSec", r), mono: true) }
        if let a = test.answerSeconds { KeyValueRow(key: L("model.test.answerTime"), value: LF("model.seconds", a), mono: true) }
        if let a = m.availableMemoryBeforeBytes { KeyValueRow(key: L("model.test.memAvailable"), value: ByteCountFormatter.string(fromByteCount: a, countStyle: .memory), mono: true) }
        if let p = m.peakFootprintBytes { KeyValueRow(key: L("model.test.memPeak"), value: ByteCountFormatter.string(fromByteCount: p, countStyle: .memory), mono: true) }
        KeyValueRow(key: L("model.test.device"), value: test.deviceModel + " · " + ByteCountFormatter.string(fromByteCount: test.physicalMemoryBytes, countStyle: .memory), mono: true)
        if !test.answerPreview.isEmpty {
            Text(test.answerPreview).font(Theme.mono(.caption2)).foregroundStyle(Theme.textTertiary).lineLimit(4)
        }
    }
}
