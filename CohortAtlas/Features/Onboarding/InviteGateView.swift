// OiOi Cohort Atlas · b30 输入邀请码: shown instead of the app on the first launch of a new install when this build
// has an invite server configured (InviteServices.swift). Existing users, department-space members joining by QR
// and a restore from a library backup do not need a code.

import SwiftUI
import CohortCore

struct InviteGateView: View {
    @Environment(AppModel.self) private var model
    @Environment(AppLanguage.self) private var language
    @State private var gate = InviteGate.shared
    @State private var code = ""
    @State private var showJoin = false
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    header
                    if gate.justActivated { success } else { form }
                    if !gate.justActivated { others }
                }
                .padding(Theme.gutter)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .canvas()
            .toolbar { ToolbarItem(placement: .topBarTrailing) { LanguageMenu() } }
            .navigationBarTitleDisplayMode(.inline)
        }
        .sheet(isPresented: $showJoin) { JoinSpaceSheet(initialCode: model.pendingInviteCode ?? "").appLanguage() }
        .onChange(of: model.pendingInviteCode) { _, c in if c != nil { showJoin = true } }
        .onChange(of: showJoin) { _, open in if !open { model.pendingInviteCode = nil } }
        // Only a department-space invite link is taken while the gate is up (files wait until the app is open).
        .onOpenURL { url in if url.scheme == QRCode.joinScheme { model.open(url: url) } }
        .overlay(alignment: .topLeading) {
            if AppModel.isUITest {
                Text(gate.probe).font(.system(size: 1)).foregroundStyle(.clear).frame(width: 1, height: 1)
                    .allowsHitTesting(false).accessibilityIdentifier("invite.state")
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: "ticket")
                .font(.system(size: 30, weight: .regular))
                .foregroundStyle(Theme.accent)
                .frame(width: 56, height: 56)
                .background(Theme.accentSoft, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
                .accessibilityHidden(true)
            Text(L("app.name")).font(Theme.headline).foregroundStyle(Theme.textSecondary)
            Text(L("invite.title")).font(Theme.largeTitle).foregroundStyle(Theme.textPrimary)
                .accessibilityAddTraits(.isHeader).accessibilityIdentifier("invite.title")
            Text(L("invite.subtitle")).font(Theme.body).foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("invite.field.label")).font(Theme.overline).foregroundStyle(Theme.textTertiary)
            TextField("OIOI-XXXX-XXXX", text: $code)
                .font(Theme.mono(.title3, weight: .semibold))
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .keyboardType(.asciiCapable)
                .submitLabel(.go)
                .focused($focused)
                .onSubmit(activate)
                .padding(.horizontal, 14).padding(.vertical, 12)
                .background(Theme.well, in: RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous)
                    .strokeBorder(gate.error == nil ? Theme.hairline : Theme.critical, lineWidth: gate.error == nil ? Theme.hairlineWidth : 1))
                .onChange(of: code) { _, _ in if gate.error != nil { gate.error = nil } }
                .accessibilityLabel(L("invite.field.label"))
                .accessibilityIdentifier("invite.code")
            if let msg = gate.errorText {
                Label(msg, systemImage: gate.error == .network ? "wifi.exclamationmark" : "exclamationmark.circle")
                    .font(Theme.caption).foregroundStyle(Theme.critical)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("invite.error")
            }
            Button(action: activate) {
                HStack(spacing: 8) {
                    if gate.busy { ProgressView().tint(.white) }
                    Text(gate.busy ? L("invite.activating") : L("invite.activate"))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.primary)
            .disabled(gate.busy || code.trimmingCharacters(in: .whitespaces).isEmpty)
            .accessibilityIdentifier("invite.activate")
            Label(L("invite.privacy"), systemImage: "lock.shield")
                .font(Theme.caption).foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("invite.privacy")
        }
        .card()
    }

    private var success: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(L("invite.success.title"), systemImage: "checkmark.seal.fill")
                .font(Theme.title).foregroundStyle(Theme.success)
                .accessibilityIdentifier("invite.success")
            Text(L("invite.success.message")).font(Theme.body).foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Button { gate.finishActivation() } label: { Text(L("invite.continue")).frame(maxWidth: .infinity) }
                .buttonStyle(.primary)
                .accessibilityIdentifier("invite.continue")
        }
        .card()
    }

    private var others: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("invite.other.title")).font(Theme.overline).foregroundStyle(Theme.textTertiary)
            Button { showJoin = true } label: {
                Label(L("invite.joinSpace"), systemImage: "qrcode.viewfinder").lineLimit(nil).frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.quiet)
            .accessibilityIdentifier("invite.joinSpace")
            Button { model.showRestore = true } label: {
                Label(L("invite.restore"), systemImage: "arrow.counterclockwise.icloud").lineLimit(nil).frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.quiet)
            .accessibilityIdentifier("invite.restore")
            // b30: German wrapped to three lines and was cut at two (ellipsis) — no line limit here.
            Text(L("invite.noCode")).font(Theme.caption).foregroundStyle(Theme.textTertiary)
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
        }
    }

    private func activate() {
        focused = false
        Task { await gate.activate(code) }
    }
}
