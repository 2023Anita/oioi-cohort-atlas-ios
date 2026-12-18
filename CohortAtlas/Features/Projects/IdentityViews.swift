// OiOi Cohort Atlas · b12 身份对照表 screens (patient-linkage-proposal.md §11):
//  • patient page: 身份对照 已登记 ✓ / 未登记 (never a value) and 待确认的住院 (新建第 N 次住院, a person confirms);
//  • project settings → 身份对照表: on/off, medical record number as a primary fingerprint, 身份管理员 (owner + at
//    most two), 恢复码 (recovery file + code, kept offline), restore on a new device, 销毁对照表.
// Only identity-admin devices hold the table; other members see what the table does for them, never the table.

import SwiftUI
import UniformTypeIdentifiers
import CohortCore
import CohortStore

// MARK: - patient page

struct PatientIdentityStatusRow: View {
    @Environment(AppModel.self) private var model
    let patient: Patient
    @State private var entering = false
    @State private var typed = ""

    var body: some View {
        let admin = model.isIdentityAdmin
        let registered = admin && (model.linker?.isRegistered(patientId: patient.id) ?? false)
        Group {
            if model.project?.isDemo == true {
                // b19 (C): demo data says why nothing shows.
                KeyValueRow(key: L("identity.status.title"), value: L("identity.demo"))
            } else if !admin {
                // b19 (C): why this device shows no name, and how to become the identity admin.
                VStack(alignment: .leading, spacing: 6) {
                    Text(L("identity.notAdmin.title")).font(Theme.body.weight(.semibold)).foregroundStyle(Theme.textPrimary)
                    Text(L("identity.notAdmin.detail")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if model.canEnableIdentity {
                        Button(L("identity.notAdmin.enable")) { model.enableIdentityHere() }
                            .font(Theme.body.weight(.semibold))
                            .buttonStyle(.borderless)
                            .accessibilityIdentifier("identity.enableHere")
                    }
                }
                .padding(.vertical, 2)
            } else if registered {
                KeyValueRow(key: L("identity.status.title"), value: L("identity.status.registered"))
            } else {
                Button { entering = true } label: {
                    HStack {
                        Text(L("identity.status.title")).font(Theme.body).foregroundStyle(Theme.textSecondary)
                        Spacer()
                        Text(L("identity.status.unregistered")).font(Theme.body).foregroundStyle(Theme.caution)
                        Image(systemName: "plus.circle").foregroundStyle(Theme.accent)
                    }
                }
                .buttonStyle(.plain)
                .disabled(model.readOnly)
            }
        }
        .accessibilityIdentifier("patient.identity.status")
        .alert(L("identity.register.title"), isPresented: $entering) {
            TextField(L("identity.typedId.placeholder"), text: $typed)
                .keyboardType(.asciiCapable).textInputAutocapitalization(.characters).autocorrectionDisabled()
            Button(L("common.save")) { register() }
            Button(L("common.cancel"), role: .cancel) { typed = "" }
        } message: {
            Text(L("identity.typedId.message"))
        }
    }

    private func register() {
        let raw = typed
        typed = ""
        guard let linker = model.linker else { return }
        do {
            try linker.registerNationalId(raw, patientId: patient.id)
            model.identityRevision += 1
            model.toast = L("identity.register.done")
        } catch {
            model.errorMessage = IdentityText.error(error)
        }
    }
}

/// b19 (C, v2 #3): who the patient is, on the identity-admin device — full name + 住院号 by default, masked in privacy
/// mode (one switch for screenshots / screen sharing / demos). Never in exports or sync.
struct PatientIdentityHeader: View {
    @Environment(AppModel.self) private var model
    let patient: Patient

    var body: some View {
        if model.isIdentityAdmin && model.project?.isDemo != true {
            VStack(alignment: .leading, spacing: 6) {
                if let line = model.identityLine(patient.id) {
                    Text(line).font(.system(.headline, weight: .semibold)).monospacedDigit().foregroundStyle(Theme.textPrimary)
                        .accessibilityIdentifier("patient.identity.line")
                } else {
                    Text(L("identity.noneRead")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                        .accessibilityIdentifier("patient.identity.none")
                }
                PrivacyModeToggle()
            }
            .padding(.vertical, 2)
        }
    }
}

/// b19 (v2 #3): 隐私模式 — names and admission numbers masked on every page.
struct PrivacyModeToggle: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        // b20 (A26): the note sits on its own line under the switch (it ran into the switch).
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: Binding(get: { model.privacyMode }, set: { model.privacyMode = $0 })) {
                Label(L("identity.privacy"), systemImage: model.privacyMode ? "eye.slash" : "eye")
                    .font(Theme.body)
            }
            .tint(Theme.accent)
            .frame(minHeight: 44)
            .accessibilityIdentifier("identity.privacy")
            if model.privacyMode {
                Text(L("identity.privacy.onNote")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct PatientAdmissionsToConfirmSection: View {
    @Environment(AppModel.self) private var model
    let patient: Patient

    private struct Item: Identifiable {
        let id: String
        let text: String
    }

    private var items: [Item] {
        _ = model.identityRevision
        guard model.isIdentityAdmin, let list = try? model.linker?.admissionsToConfirm(patientId: patient.id) else { return [] }
        return list.compactMap { entry -> Item? in
            guard case .createNew(let admit, let discharge, let seq) = entry.hint else { return nil }
            let name = model.document(entry.documentId)?.fileName ?? ""
            let dates = DayMath.iso(admit, time: false) + (discharge.map { " – " + DayMath.iso($0, time: false) } ?? "")
            return Item(id: entry.documentId, text: LF("identity.admission.new", seq, dates, name))
        }
    }

    var body: some View {
        let list = items
        if !list.isEmpty {
            Section {
                ForEach(list) { item in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(item.text).font(Theme.body).foregroundStyle(Theme.textPrimary).fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 16) {
                            Button(L("identity.admission.confirm")) { confirm(item.id) }
                                .accessibilityIdentifier("identity.admission.confirm")
                            Button(L("identity.admission.dismiss")) { dismiss(item.id) }
                                .foregroundStyle(Theme.textSecondary)
                        }
                        .font(Theme.caption.weight(.semibold))
                        .buttonStyle(.borderless)
                        .disabled(model.readOnly)
                    }
                    .padding(.vertical, 2)
                }
            } header: {
                Text(L("identity.admission.header"))
            } footer: {
                Text(L("identity.admission.footer")).font(Theme.caption)
            }
        }
    }

    private func confirm(_ documentId: String) {
        guard let linker = model.linker else { return }
        model.perform({ _ in _ = try linker.confirmNewAdmission(documentId: documentId, actor: model.reviewer) },
                      toast: L("identity.admission.created"))
        model.identityRevision += 1
    }

    private func dismiss(_ documentId: String) {
        guard let linker = model.linker else { return }
        try? linker.dismissAdmission(documentId: documentId)
        model.identityRevision += 1
    }
}

// MARK: - project settings → 身份对照表

struct IdentityLinkageView: View {
    @Environment(AppModel.self) private var model
    let projectId: String

    @State private var vault: IdentityVault?
    @State private var confirmDestroy = false
    @State private var restoring = false
    @State private var error: String?

    private var linker: IdentityLinker? {
        model.repository.map { IdentityLinker(repository: $0, vaults: IdentityVaults.store, projectId: projectId) }
    }
    private var access: ProjectAccess { (try? model.repository?.access(projectId: projectId)) ?? .local }
    private var canEnable: Bool { !access.readOnly && (access.role == nil || access.role == .owner) }

    var body: some View {
        Form {
            Section {
                Text(L("identity.intro")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Toggle(isOn: Binding(get: { vault != nil }, set: { on in if on { enable() } else { confirmDestroy = true } })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("identity.enable")).font(Theme.body)
                        Text(vault != nil ? L("identity.enable.on") : (canEnable ? L("identity.enable.off") : L("identity.enable.ownerOnly")))
                            .font(Theme.caption).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .tint(Theme.accent)
                .disabled(vault == nil && !canEnable)
                .accessibilityIdentifier("identity.enable")
            } header: {
                Text(L("identity.title"))
            }
            if let v = vault {
                enabledSections(v)
            } else {
                Section {
                    Button { restoring = true } label: { Label(L("identity.restore.open"), systemImage: "arrow.down.doc") }
                        .accessibilityIdentifier("identity.restore.open")
                } footer: {
                    Text(L("identity.restore.footer")).font(Theme.caption)
                }
            }
            if let error {
                Section { Text(error).font(Theme.caption).foregroundStyle(Theme.critical) }
            }
        }
        .canvas()
        .navigationTitle(L("identity.title"))
        .navigationBarTitleDisplayMode(.inline)
        .alert(L("identity.destroy.title"), isPresented: $confirmDestroy) {
            Button(L("identity.destroy.button"), role: .destructive) { destroy() }
            Button(L("common.cancel"), role: .cancel) {}
        } message: {
            Text(L("identity.destroy.message"))
        }
        .sheet(isPresented: $restoring, onDismiss: load) {
            IdentityRestoreSheet(projectId: projectId).appLanguage()
        }
        .onAppear(perform: load)
    }

    @ViewBuilder
    private func enabledSections(_ v: IdentityVault) -> some View {
        Section {
            KeyValueRow(key: L("identity.stats.registered"), value: String(v.registeredCount), mono: true)
            KeyValueRow(key: L("identity.stats.pending"), value: String(v.pending.values.filter { $0.decision.kind != .automatic }.count), mono: true)
            Toggle(isOn: Binding(get: { v.settings.medicalRecordNumberEnabled }, set: { setMRN($0) })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("identity.mrn")).font(Theme.body)
                    Text(L("identity.mrn.detail")).font(Theme.caption).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .tint(Theme.accent)
            .accessibilityIdentifier("identity.mrn")
        } header: {
            Text(L("identity.section.matching"))
        } footer: {
            Text(L("identity.matching.footer")).font(Theme.caption)
        }
        Section {
            ForEach(v.admins) { a in
                HStack {
                    Image(systemName: a.isOwner ? "person.badge.key.fill" : "person.badge.key").foregroundStyle(Theme.accent)
                    Text(a.displayName).font(Theme.body)
                    Spacer()
                    Text(a.deviceId == model.device.deviceId ? L("identity.admin.thisDevice") : (a.isOwner ? L("identity.admin.owner") : L("identity.admin.member")))
                        .font(Theme.caption).foregroundStyle(Theme.textSecondary)
                }
                .accessibilityElement(children: .combine)
            }
            NavigationLink { IdentityAdminsView(projectId: projectId) } label: {
                Label(L("identity.admins.manage"), systemImage: "person.2.badge.key")
            }
            .accessibilityIdentifier("identity.admins")
        } header: {
            Text(L("identity.section.admins"))
        } footer: {
            Text(L("identity.admins.footer")).font(Theme.caption)
        }
        Section {
            NavigationLink { RecoveryCodeView(projectId: projectId) } label: {
                Label(L("identity.recovery.make"), systemImage: "key.viewfinder")
            }
            .accessibilityIdentifier("identity.recovery")
            if let at = v.recoveryCodeCreatedAt {
                KeyValueRow(key: L("identity.recovery.last"), value: DayMath.iso(at, time: false), mono: true)
            } else {
                Label(L("identity.recovery.none"), systemImage: "exclamationmark.triangle").font(Theme.caption).foregroundStyle(Theme.caution)
            }
        } header: {
            Text(L("identity.section.recovery"))
        } footer: {
            Text(L("identity.recovery.footer")).font(Theme.caption)
        }
        Section {
            Button(role: .destructive) { confirmDestroy = true } label: { Label(L("identity.destroy.button"), systemImage: "trash") }
                .accessibilityIdentifier("identity.destroy")
        } footer: {
            Text(L("identity.destroy.footer")).font(Theme.caption)
        }
    }

    private func load() {
        vault = (linker?.isActive ?? false) ? (try? linker?.vault()) : nil
    }

    private func enable() {
        guard canEnable else { return }
        do {
            try IdentityVaults.store.create(projectId: projectId, owner: model.myAdminRecord)
            model.identityRevision += 1
            load()
            model.toast = L("identity.enabled")
        } catch {
            self.error = IdentityText.error(error)
        }
    }

    private func setMRN(_ on: Bool) {
        do {
            vault = try IdentityVaults.store.update(projectId: projectId) { $0.settings.medicalRecordNumberEnabled = on }
            model.identityRevision += 1
        } catch {
            self.error = IdentityText.error(error)
        }
    }

    private func destroy() {
        IdentityVaults.store.destroy(projectId: projectId)
        if let repo = model.repository {
            try? repo.logIdentityTableDestroyed(projectId: projectId, actor: model.reviewer)
        }
        model.identityRevision += 1
        load()
        model.toast = L("identity.destroyed")
    }
}

// MARK: 身份管理员

struct IdentityAdminsView: View {
    @Environment(AppModel.self) private var model
    let projectId: String
    @State private var vault: IdentityVault?
    @State private var error: String?

    /// Members of the department space who are not identity admins yet.
    private var candidates: [MemberRecord] {
        guard let repo = model.repository, let space = try? repo.space(projectId: projectId),
              let info = try? repo.spaceInfo(spaceId: space.id, me: model.device) else { return [] }
        let admins = Set(vault?.admins.map(\.deviceId) ?? [])
        return info.members.filter { $0.revokedAt == nil && !admins.contains($0.deviceId) && $0.role != .viewer }
    }

    var body: some View {
        List {
            Section {
                ForEach(vault?.admins ?? []) { a in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(a.displayName).font(Theme.body)
                        Text(a.isOwner ? L("identity.admin.owner") : L("identity.admin.member")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                    }
                    .swipeActions {
                        if !a.isOwner {
                            Button(role: .destructive) { remove(a.deviceId) } label: { Label(L("common.delete"), systemImage: "trash") }
                        }
                    }
                }
            } header: {
                Text(LF("identity.admins.count", vault?.admins.count ?? 0, IdentityVault.maxAdmins))
            } footer: {
                Text(L("identity.admins.handover")).font(Theme.caption)
            }
            Section {
                if (vault?.admins.count ?? 0) >= IdentityVault.maxAdmins {
                    Text(L("identity.error.tooManyAdmins")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                } else if candidates.isEmpty {
                    Text(L("identity.admins.noCandidates")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ForEach(candidates, id: \.deviceId) { m in
                        Button { add(m) } label: { Label(m.displayName, systemImage: "plus.circle") }
                            .disabled(model.readOnly)
                    }
                }
            } header: {
                Text(L("identity.admins.add"))
            }
            if let error {
                Section { Text(error).font(Theme.caption).foregroundStyle(Theme.critical) }
            }
        }
        .listStyle(.insetGrouped)
        .canvas()
        .navigationTitle(L("identity.section.admins"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { vault = try? IdentityVaults.store.load(projectId: projectId) }
    }

    private func add(_ m: MemberRecord) {
        do {
            vault = try IdentityVaults.store.update(projectId: projectId) {
                try $0.addAdmin(IdentityAdmin(deviceId: m.deviceId, displayName: m.displayName, isOwner: false))
            }
            model.identityRevision += 1
            model.toast = LF("identity.admins.added", m.displayName)
        } catch {
            self.error = IdentityText.error(error)
        }
    }

    private func remove(_ deviceId: String) {
        do {
            vault = try IdentityVaults.store.update(projectId: projectId) { try $0.removeAdmin(deviceId: deviceId) }
            model.identityRevision += 1
        } catch {
            self.error = IdentityText.error(error)
        }
    }
}

// MARK: 恢复码

struct RecoveryCodeView: View {
    @Environment(AppModel.self) private var model
    let projectId: String
    @State private var code: String?
    @State private var fileURL: URL?
    @State private var error: String?

    var body: some View {
        List {
            Section {
                Text(L("identity.recovery.intro")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let code {
                Section {
                    Text(code)
                        .font(Theme.mono(.title3, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 8)
                        .accessibilityIdentifier("identity.recovery.code")
                } header: {
                    Text(L("identity.recovery.codeHeader"))
                } footer: {
                    Text(L("identity.recovery.codeFooter")).font(Theme.caption)
                }
                if let fileURL {
                    Section {
                        ShareLink(item: fileURL) { Label(L("identity.recovery.saveFile"), systemImage: "square.and.arrow.up") }
                            .accessibilityIdentifier("identity.recovery.share")
                    } footer: {
                        Text(L("identity.recovery.fileFooter")).font(Theme.caption)
                    }
                }
            } else {
                Section {
                    Button { make() } label: { Label(L("identity.recovery.generate"), systemImage: "key.fill") }
                        .accessibilityIdentifier("identity.recovery.generate")
                }
            }
            if let error {
                Section { Text(error).font(Theme.caption).foregroundStyle(Theme.critical) }
            }
        }
        .listStyle(.insetGrouped)
        .canvas()
        .navigationTitle(L("identity.section.recovery"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if AppModel.isUITest && code == nil { make() } }
        .onDisappear {
            // The recovery file is only for sharing out; do not leave a copy in the app's temporary folder.
            if let fileURL { try? FileManager.default.removeItem(at: fileURL) }
        }
    }

    private func make() {
        let c = IdentityRecovery.makeCode()
        do {
            let data = try IdentityVaults.store.makeRecoveryFile(projectId: projectId, code: c)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("CohortAtlas-identity-recovery.idrecovery")
            try data.write(to: url, options: [.atomic, .completeFileProtection])
            code = c
            fileURL = url
            model.identityRevision += 1
        } catch {
            self.error = IdentityText.error(error)
        }
    }
}

// MARK: restore on this device

struct IdentityRestoreSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let projectId: String
    @State private var picking = false
    @State private var fileData: Data?
    @State private var fileName = ""
    @State private var code = ""
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(L("identity.restore.intro")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button { picking = true } label: {
                        Label(fileData == nil ? L("identity.restore.pickFile") : fileName, systemImage: "doc")
                    }
                    TextField(L("identity.restore.code"), text: $code)
                        .textInputAutocapitalization(.characters).autocorrectionDisabled()
                        .font(Theme.mono())
                }
                if let error {
                    Section { Text(error).font(Theme.caption).foregroundStyle(Theme.critical) }
                }
            }
            .canvas()
            .navigationTitle(L("identity.restore.open"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("common.cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("identity.restore.button")) { restore() }.disabled(fileData == nil || code.isEmpty)
                }
            }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.data]) { result in
                guard case .success(let url) = result else { return }
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                fileData = try? Data(contentsOf: url)
                fileName = url.lastPathComponent
            }
        }
    }

    private func restore() {
        guard let data = fileData else { return }
        do {
            try IdentityVaults.store.restore(file: data, code: code, projectId: projectId, me: model.myAdminRecord)
            code = ""
            fileData = nil
            model.identityRevision += 1
            model.toast = L("identity.restored")
            dismiss()
        } catch {
            self.error = IdentityText.error(error)
        }
    }
}

// MARK: - new patient (decision 4, 2026-12-14)

/// 新增患者 / 新建患者. A typed ID with a valid GB 11643 check digit fills 性别 and 出生年 at once; from a 待归档
/// record, the record's own valid ID did (IdentityProbe.derived…). The person can still change both. The research
/// database gets only the sex and the birth year; the ID itself is never stored (the table keeps its fingerprint).
struct NewPatientSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    /// nil = typed by a person (patient list); a document id = 新建患者 from that 待归档 record.
    let documentId: String?
    var onCreated: (Patient) -> Void = { _ in }

    /// Memory only; cleared when the sheet goes away.
    @State private var typedId = ""
    /// b20 (A4): 姓名 and 住院号, memory only; they go into this device's encrypted identity table, never the research
    /// database. At least one of 姓名 / 住院号 / 身份证号 is needed on an identity-admin device.
    @State private var typedName = ""
    @State private var typedNumber = ""
    @State private var sex: Sex = .unknown
    @State private var birthYear = ""
    @State private var filledFromId = false
    @State private var prepared = false

    private var year: Int? {
        guard let y = Int(birthYear.trimmingCharacters(in: .whitespaces)), (1880...2100).contains(y) else { return nil }
        return y
    }
    private var yearInvalid: Bool { !birthYear.trimmingCharacters(in: .whitespaces).isEmpty && year == nil }
    private static func blank(_ s: String) -> Bool { s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    /// b20 (A4): typed by a person on the identity-admin device → 姓名, 住院号 or 身份证号 first.
    private var needsIdentifier: Bool {
        documentId == nil && model.isIdentityAdmin && Self.blank(typedName) && Self.blank(typedNumber) && Self.blank(typedId)
    }
    /// The owner's own project without the identity table: turn it on first (one tap in the form) so the patient can be
    /// found again by name / 住院号. Demo data and members who cannot turn it on create as before.
    private var needsIdentityTable: Bool {
        documentId == nil && !model.isIdentityAdmin && model.project?.isDemo != true && model.canEnableIdentity
    }

    var body: some View {
        NavigationStack {
            Form {
                if documentId == nil && model.isIdentityAdmin {
                    Section {
                        LabeledContent(L("patients.add.name")) {
                            TextField(L("patients.add.name.placeholder"), text: $typedName)
                                .multilineTextAlignment(.trailing).autocorrectionDisabled()
                                .accessibilityIdentifier("patients.add.name")
                        }
                        LabeledContent(L("patients.add.number")) {
                            TextField(L("patients.add.number.placeholder"), text: $typedNumber)
                                .multilineTextAlignment(.trailing)
                                .keyboardType(.asciiCapable).textInputAutocapitalization(.characters).autocorrectionDisabled()
                                .font(Theme.mono(.body))
                                .accessibilityIdentifier("patients.add.number")
                        }
                        TextField(L("identity.typedId.placeholder"), text: $typedId)
                            .keyboardType(.asciiCapable).textInputAutocapitalization(.characters).autocorrectionDisabled()
                            .font(Theme.mono(.body))
                            .accessibilityIdentifier("patients.add.nationalId")
                    } header: {
                        Text(L("patients.add.identifiers"))
                    } footer: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(L("patients.add.identifiers.message")).font(Theme.caption)
                            if needsIdentifier {
                                Text(L("patients.add.needIdentifier")).font(Theme.caption).foregroundStyle(Theme.caution)
                                    .accessibilityIdentifier("patients.add.needIdentifier")
                            }
                        }
                    }
                } else if documentId == nil && model.project?.isDemo != true && model.canEnableIdentity {
                    // b20 (A4): the owner turns the identity table on right here, then types 姓名 / 住院号.
                    Section {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(L("patients.add.enableFirst")).font(Theme.body).foregroundStyle(Theme.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                            Button(L("identity.notAdmin.enable")) { model.enableIdentityHere() }
                                .font(Theme.body.weight(.semibold)).buttonStyle(.borderless)
                                .accessibilityIdentifier("patients.add.enableIdentity")
                        }
                        .padding(.vertical, 2)
                    } header: {
                        Text(L("patients.add.identifiers"))
                    }
                }
                Section {
                    Picker(L("patients.sex"), selection: $sex) {
                        ForEach([Sex.male, .female, .other, .unknown], id: \.self) { s in Text(L("sex.\(s.rawValue)")).tag(s) }
                    }
                    .accessibilityIdentifier("patients.add.sex")
                    LabeledContent(L("patients.birthYearLabel")) {
                        TextField("", text: $birthYear)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .font(Theme.mono(.body))
                            .accessibilityIdentifier("patients.add.birthYear")
                    }
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        if filledFromId {
                            Text(documentId == nil ? L("patients.add.fromId") : L("patients.add.fromRecord"))
                                .font(Theme.caption).foregroundStyle(Theme.accent)
                                .accessibilityIdentifier("patients.add.derived")
                        }
                        if yearInvalid { Text(L("patients.add.badYear")).font(Theme.caption).foregroundStyle(Theme.caution) }
                        Text(L("patients.add.message")).font(Theme.caption)
                    }
                }
            }
            .canvas()
            .navigationTitle(documentId == nil ? L("patients.add") : L("identity.newPatient"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L("common.cancel")) { clearTyped(); dismiss() }.accessibilityIdentifier("patients.add.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("common.create")) { create() }
                        .disabled(yearInvalid || model.readOnly || needsIdentifier || needsIdentityTable)
                        .accessibilityIdentifier("patients.add.create")
                }
            }
            .onChange(of: typedId) { _, raw in
                // Filled when the ID becomes valid; what the person changes afterwards stays.
                if let d = IdentityDemographics(nationalId: raw) {
                    sex = d.sex; birthYear = String(d.birthYear); filledFromId = true
                } else if filledFromId {
                    filledFromId = false
                }
            }
            .onAppear { prepare() }
            .onDisappear { clearTyped() }
        }
    }

    private func prepare() {
        guard !prepared else { return }
        prepared = true
        if let documentId, let probe = model.linker?.pending(documentId: documentId)?.probe {
            if let s = probe.derivedSex { sex = s }
            if let y = probe.derivedBirthYear { birthYear = String(y) }
            filledFromId = probe.derivedSex != nil || probe.derivedBirthYear != nil
        }
        // UI tests (-CA_B12_TYPED_ID): the synthetic ID is typed in for the screenshot.
        if AppModel.isUITest, documentId == nil, let raw = AppModel.launchValue("-CA_B12_TYPED_ID") { typedId = raw }
    }

    private func clearTyped() { typedId = ""; typedName = ""; typedNumber = "" }

    private func create() {
        let raw = typedId
        let name = typedName, number = typedNumber
        clearTyped()
        let y = year
        if let linker = model.linker, linker.isActive {
            do {
                let p: Patient
                if let documentId {
                    p = try linker.createPatient(forDocument: documentId, sex: sex, birthYear: .some(y), actor: model.reviewer)
                } else {
                    p = try linker.createPatient(typedNationalId: raw, name: name, hospitalNumber: number, requireIdentifier: true,
                                                 sex: sex, birthYear: .some(y), actor: model.reviewer)
                }
                model.identityRevision += 1
                model.reload(); model.reloadProjects()
                if documentId != nil { model.toast = LF("identity.newPatient.done", p.studyCode) }
                else if !Self.blank(name) || !Self.blank(number) { model.toast = LF("patients.add.done", p.studyCode) }
                if !Self.blank(number) || !Self.blank(name) { _ = LinkageService.resolveInbox(model: model) }
                onCreated(p)
                dismiss()
            } catch {
                model.errorMessage = IdentityText.error(error)
            }
            return
        }
        guard let s = model.snapshot else { return }
        let prefix = s.project.centerCode.isEmpty ? "P" : s.project.centerCode
        // b7: in a department space each member numbers inside its own block (A01-M2-0001), so codes never collide.
        let code = (try? model.repository?.nextStudyCode(projectId: s.project.id)) ?? Deidentifier.studyCode(prefix: prefix, index: s.patients.count + 1)
        let p = Patient(projectId: s.project.id, studyCode: code, sex: sex, birthYear: y,
                        dateShiftDays: Deidentifier.dateShift(seed: Deidentifier.randomSeed()))
        model.perform({ try $0.addPatient(p, actor: model.reviewer) })
        onCreated(p)
        dismiss()
    }
}
