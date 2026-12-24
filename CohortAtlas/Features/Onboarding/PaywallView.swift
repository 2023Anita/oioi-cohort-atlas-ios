// OiOi Cohort Atlas · b31 unlock screen (paid model): 7-day free trial ($0 "7-day Trial", terms stated before it
// starts — guideline 3.1.1), the full version as a one-time purchase (Family Sharing), a department seat code (sold
// to institutions outside the app — 3.1.3(c); no price, link or call to action here), Restore Purchases.
// Also: 输入科室授权码 (b30 activation), Settings → 许可, and the 今天 banner. Existing data is never locked.

import SwiftUI
import CohortCore

struct PaywallView: View {
    var onClose: () -> Void
    @State private var licence = LicenceManager.shared
    @State private var gate = InviteGate.shared
    @State private var showCode = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    features
                    if licence.trialOffered { trialCard }
                    fullCard
                    if gate.available { departmentCard }
                    if let m = licence.message {
                        Label(m, systemImage: "info.circle").font(Theme.caption).foregroundStyle(Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("paywall.message")
                    }
                    footer
                }
                .padding(Theme.gutter)
                .frame(maxWidth: 600)
                .frame(maxWidth: .infinity)
            }
            .canvas()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L("paywall.later"), action: onClose).accessibilityIdentifier("paywall.close")
                }
            }
        }
        .sheet(isPresented: $showCode) { DepartmentCodeSheet().appLanguage().tint(Theme.accent) }
        .task { if licence.items.isEmpty { await licence.loadProducts() } }
        .overlay(alignment: .topLeading) { LicenceProbe(id: "paywall.state") }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: "lock.open")
                .font(.system(size: 28, weight: .regular))
                .foregroundStyle(Theme.accent)
                .frame(width: 54, height: 54)
                .background(Theme.accentSoft, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
                .accessibilityHidden(true)
            Text(L("paywall.title")).font(Theme.largeTitle).foregroundStyle(Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader).accessibilityIdentifier("paywall.title")
            if let r = reasonText {
                Text(r).font(Theme.body).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("paywall.reason")
            }
            Label(licence.statusText, systemImage: licence.status.isLocked ? "lock" : "checkmark.seal")
                .font(Theme.caption.weight(.semibold))
                .foregroundStyle(licence.status.isLocked ? Theme.caution : Theme.success)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(licence.status.isLocked ? Theme.cautionSoft : Theme.successSoft, in: Capsule())
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("paywall.status")
        }
    }

    private var reasonText: String? {
        switch licence.reason {
        case .addRecords, .extract, .newProject: L("paywall.reason.\(licence.reason.rawValue)")
        case .welcome: L("paywall.reason.welcome")
        default: nil
        }
    }

    private var features: some View {
        VStack(alignment: .leading, spacing: 10) {
            point("doc.viewfinder", L("paywall.feature.extract"))
            point("list.bullet.rectangle", L("paywall.feature.fields"))
            point("checkmark.rectangle.stack", L("paywall.feature.review"))
            point("square.and.arrow.up", L("paywall.feature.export"))
            point("person.2.wave.2", L("paywall.feature.sync"))
        }
        .card()
    }

    private var trialCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("paywall.trial.title")).font(Theme.title).foregroundStyle(Theme.textPrimary)
                .accessibilityIdentifier("paywall.trial.title")
            Text(LFA("paywall.trial.terms", [licence.fullPrice])).font(Theme.body).foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("paywall.trial.terms")
            Button {
                Task { await licence.buy(LicenceProduct.trial) }
            } label: {
                HStack(spacing: 8) {
                    if licence.busy == "trial" { ProgressView() }
                    Text(L("paywall.trial.start"))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.secondary)
            .disabled(licence.busy != nil || licence.items[LicenceProduct.trial] == nil)
            .accessibilityIdentifier("paywall.trial")
        }
        .card()
    }

    private var fullCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("paywall.full.title")).font(Theme.title).foregroundStyle(Theme.textPrimary)
            Text(licence.fullPrice).font(.system(size: 30, weight: .semibold, design: .rounded)).foregroundStyle(Theme.textPrimary)
                .accessibilityIdentifier("paywall.price")
            Label(L("paywall.full.once"), systemImage: "infinity").font(Theme.body).foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Label(L("paywall.full.family"), systemImage: "person.3").font(Theme.body).foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("paywall.family")
            if licence.productsFailed {
                Text(L("paywall.error.products")).font(Theme.caption).foregroundStyle(Theme.critical)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button {
                Task { await licence.buy(LicenceProduct.full) }
            } label: {
                HStack(spacing: 8) {
                    if licence.busy == "full" { ProgressView().tint(.white) }
                    Text(L("paywall.full.buy"))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.primary)
            .disabled(licence.busy != nil || !licence.canPurchase || licence.status.isPermanentOrLicensed)
            .accessibilityIdentifier("paywall.buy")
        }
        .card()
    }

    private var departmentCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("paywall.dept.title")).font(Theme.overline).foregroundStyle(Theme.textTertiary)
            Text(L("paywall.dept.body")).font(Theme.body).foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Button { showCode = true } label: {
                Label(L("paywall.dept.enter"), systemImage: "building.2").lineLimit(nil).frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.quiet)
            .accessibilityIdentifier("paywall.dept")
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Button {
                    Task { await licence.restore() }
                } label: {
                    HStack(spacing: 6) {
                        if licence.busy == "restore" { ProgressView() }
                        Text(L("paywall.restore")).lineLimit(nil)
                    }
                }
                .buttonStyle(.quiet)
                .disabled(licence.busy != nil)
                .accessibilityIdentifier("paywall.restore")
                Spacer(minLength: 0)
                Button(L("paywall.later"), action: onClose).buttonStyle(.quiet).accessibilityIdentifier("paywall.later")
            }
            Text(L("paywall.footnote")).font(Theme.caption).foregroundStyle(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func point(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).foregroundStyle(Theme.accent).frame(width: 22).accessibilityHidden(true)
            Text(text).font(Theme.body).foregroundStyle(Theme.textPrimary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// 输入科室授权码: the b30 activation (one POST, offline credential), now with the seat's end date.
struct DepartmentCodeSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var gate = InviteGate.shared
    @State private var licence = LicenceManager.shared
    @State private var code = ""
    @State private var done = false
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text(L("dept.title")).font(Theme.largeTitle).foregroundStyle(Theme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("dept.title")
                    Text(L("dept.subtitle")).font(Theme.body).foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if done { success } else { form }
                }
                .padding(Theme.gutter)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .canvas()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L("common.cancel")) { dismiss() }.accessibilityIdentifier("dept.cancel")
                }
            }
        }
        .onAppear { gate.error = nil }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("dept.field")).font(Theme.overline).foregroundStyle(Theme.textTertiary)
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
                .accessibilityLabel(L("dept.field"))
                .accessibilityIdentifier("dept.code")
            if let msg = gate.errorText {
                Label(msg, systemImage: gate.error == .network ? "wifi.exclamationmark" : "exclamationmark.circle")
                    .font(Theme.caption).foregroundStyle(Theme.critical)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("dept.error")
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
            .accessibilityIdentifier("dept.activate")
            Label(L("invite.privacy"), systemImage: "lock.shield")
                .font(Theme.caption).foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .card()
    }

    private var success: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(L("dept.success.title"), systemImage: "checkmark.seal.fill")
                .font(Theme.title).foregroundStyle(Theme.success)
                .accessibilityIdentifier("dept.success")
            Text(licence.statusText).font(Theme.body).foregroundStyle(Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("dept.success.status")
            Text(L("dept.success.message")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Button { dismiss(); Task { await licence.departmentActivated() } } label: {
                Text(L("common.done")).frame(maxWidth: .infinity)
            }
            .buttonStyle(.primary)
            .accessibilityIdentifier("dept.done")
        }
        .card()
    }

    private func activate() {
        focused = false
        Task {
            await gate.activate(code)
            if gate.justActivated {
                gate.finishActivation()
                await licence.refresh()
                done = true
            }
        }
    }
}

/// Settings → 许可: status, unlock options, department code, Restore Purchases.
struct LicenceSettingsSection: View {
    @State private var licence = LicenceManager.shared
    @State private var gate = InviteGate.shared
    @State private var showOptions = false
    @State private var showCode = false

    var body: some View {
        if licence.enabled {
            Section {
                Label(licence.statusText, systemImage: licence.status.isLocked ? "lock" : "checkmark.seal")
                    .font(Theme.body)
                    .foregroundStyle(licence.status.isLocked ? Theme.caution : Theme.textPrimary)
                    .accessibilityIdentifier("licence.settings.status")
                if !licence.status.isPermanentOrLicensed {
                    Button(L("licence.options")) { licence.reason = .settings; licence.message = nil; showOptions = true }
                        .accessibilityIdentifier("licence.settings.options")
                }
                if gate.available {
                    Button(L("paywall.dept.enter")) { showCode = true }.accessibilityIdentifier("licence.settings.dept")
                }
                Button {
                    Task { await licence.restore() }
                } label: {
                    HStack {
                        Text(L("paywall.restore"))
                        if licence.busy == "restore" { Spacer(); ProgressView() }
                    }
                }
                .disabled(licence.busy != nil)
                .accessibilityIdentifier("licence.settings.restore")
                if let m = licence.message, !showOptions {
                    Text(m).font(Theme.caption).foregroundStyle(Theme.textSecondary).accessibilityIdentifier("licence.settings.message")
                }
            } header: {
                Text(L("licence.section"))
            } footer: {
                Text(L("licence.section.footer")).font(Theme.caption)
            }
            .sheet(isPresented: $showOptions) { PaywallView { showOptions = false }.appLanguage().tint(Theme.accent) }
            .sheet(isPresented: $showCode) { DepartmentCodeSheet().appLanguage().tint(Theme.accent) }
        }
    }
}

/// 今天: trial days left, or the locked line (data stays viewable / exportable).
struct LicenceBanner: View {
    @State private var licence = LicenceManager.shared

    var body: some View {
        if licence.enabled, licence.resolved, let text = line {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: licence.status.isLocked ? "lock" : "hourglass")
                    .foregroundStyle(licence.status.isLocked ? Theme.caution : Theme.accent)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text(licence.statusText).font(Theme.headline).foregroundStyle(Theme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let text {
                        Text(text).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Button(L("licence.options")) { licence.open(.banner) }
                        .font(Theme.caption.weight(.semibold))
                        .accessibilityIdentifier("licence.banner.options")
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .background(licence.status.isLocked ? Theme.cautionSoft : Theme.accentSoft,
                        in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("licence.banner")
        }
    }

    /// nil = no banner; .some(nil) = the status line only.
    private var line: String?? {
        switch licence.status {
        case .locked: .some(L("licence.banner.locked"))
        case .full(.trial): .some(nil)
        default: nil
        }
    }
}

/// UI tests: the licence state as an invisible label.
struct LicenceProbe: View {
    var id = "licence.state"
    @State private var licence = LicenceManager.shared
    var body: some View {
        if AppModel.isUITest {
            Text(licence.resolved ? licence.status.probe : "unresolved").font(.system(size: 1)).foregroundStyle(.clear)
                .frame(width: 1, height: 1).allowsHitTesting(false).accessibilityIdentifier(id)
        }
    }
}
