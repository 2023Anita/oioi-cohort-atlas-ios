// OiOi Cohort Atlas · P2 协作: department space (members, roles, invite codes), nearby auto-sync, change packages
// by AirDrop / Files, conflicts, sync log, and second-centre analysis tables. No server, no iCloud.

import SwiftUI
import UniformTypeIdentifiers
import VisionKit
import CohortCore
import CohortStore

/// Readable text for any error the app shows (b7: one place for sync, store, nearby and cohort errors).
enum AppErrorText {
    @MainActor static func message(_ e: Error) -> String { SyncText.error(e) }
}

enum SyncText {
    @MainActor static func role(_ r: SpaceRole?) -> String { r.map { L("space.role.\($0.rawValue)") } ?? L("space.role.none") }

    @MainActor static func error(_ e: Error) -> String {
        if let s = e as? SyncError {
            switch s {
            case .unknownSpace: return L("sync.error.unknownSpace")
            case .alreadyMember: return L("sync.error.alreadyMember")
            case .notOwner: return L("sync.error.notOwner")
            case .projectAlreadyShared: return L("sync.error.alreadyShared")
            case .keyUnavailable: return L("sync.error.key")
            case .authorNotMember: return L("sync.error.notMember")
            case .badSignature: return L("sync.error.tampered")
            case .removedFromSpace: return L("sync.error.removed")
            case .cannotRemoveOwner: return L("sync.error.notOwner")
            case .noConflict: return L("sync.error.unreadable")
            case .malformedPackage: return L("sync.error.unreadable")
            }
        }
        if let r = e as? RepositoryError {
            switch r {
            case .readOnly: return L("access.readOnly.error")
            case .fieldBlockPending: return L("access.fieldBlockPending")
            case .fieldBlockFull: return L("access.fieldBlockFull")
            case .projectNotFound: return L("error.repo.projectNotFound")
            case .duplicateDocument: return L("error.repo.duplicateDocument")
            case .frozenFieldRename: return L("error.repo.frozenFieldRename")
            case .encounterNotFound, .patientNotFound, .documentNotFound, .fieldNotFound, .reviewItemNotFound: return L("error.repo.notFound")
            case .transferEncounterMismatch: return L("error.repo.transferMismatch")
            case .invalidStayTimes: return L("error.repo.invalidStayTimes")
            case .fieldHasData: return L("error.repo.fieldHasData")
            case .invalidFieldKey: return L("error.repo.invalidFieldKey")
            case .duplicateFieldKey: return L("error.repo.duplicateFieldKey")
            case .invalidSynonym: return L("error.repo.invalidSynonym")
            case .dateShiftLocked: return L("projectSettings.dateShift.locked")
            case .emptyProjectName: return L("projectSettings.name.empty")
            }
        }
        if let n = e as? NearbySyncError {
            switch n {
            case .removedMember: return L("sync.error.removed")
            case .notAMember, .badProof: return L("sync.error.notMember")
            case .wrongSpace: return L("sync.error.unknownSpace")
            default: return L("nearby.error.interrupted")
            }
        }
        if let q = e as? CohortQueryError {
            switch q {
            case .badFile: return L("cohort.error.badFile")
            case .emptyName: return L("cohort.error.emptyName")
            }
        }
        if let c = e as? SyncCryptoError {
            switch c {
            case .inviteExpired: return L("sync.error.inviteExpired")
            case .badInvite: return L("sync.error.badInvite")
            case .decryptFailed, .badSignature: return L("sync.error.tampered")
            default: return L("sync.error.key")
            }
        }
        if let c = e as? CenterExchangeError {
            switch c {
            case .noCenterCode: return L("center.error.noCode")
            case .checksum: return L("center.error.checksum")
            case .identifiersFound: return L("center.error.identifiers")
            case .sameCenter: return L("center.error.sameCenter")
            case .badFile: return L("center.error.badFile")
            }
        }
        // b13 (P0-1): backup / restore.
        if let b = e as? LibraryBackupError {
            switch b {
            case .notABackup: return L("backup.error.notABackup")
            case .badCode: return L("backup.error.badCode")
            case .damaged: return L("backup.error.damaged")
            case .unsupportedVersion: return L("backup.error.newer")
            }
        }
        if let r = e as? LibraryRestore.RestoreError {
            switch r {
            case .noDatabase, .databaseDamaged: return L("backup.error.damaged")
            }
        }
        // Anything else (file system, PDF, database): one plain sentence, the system's wording as the detail.
        let detail = (e as? LocalizedError)?.errorDescription ?? (e as NSError).localizedDescription
        return LF("error.generic", detail)
    }

    @MainActor static func summary(_ s: SyncImportSummary) -> String {
        LF("sync.summary", s.inserted, s.updated, s.deleted, s.files, s.duplicates + s.duplicateDocuments, s.conflicts, s.rejected)
    }

    @MainActor static func phase(_ p: String) -> String { L("nearby.phase.\(p)") }
}

struct SharingView: View {
    @Environment(AppModel.self) private var model
    @State private var info: SpaceInfo?
    @State private var showCreate = false
    @State private var showJoin = false
    @State private var showInvite = false
    @State private var packageURL: URL?
    @State private var importing = false
    @State private var lastSummary: SyncImportSummary?
    @State private var removing: MemberRecord?
    @State private var pendingDelete: PendingDelete?
    // centre
    @State private var centerURL: URL?
    @State private var mergedURL: URL?
    @State private var importingCenter = false
    @State private var centers: [CenterImport] = []
    @State private var report: CenterMatchReport?
    @State private var duplicateCodes: [String] = []

    var body: some View {
        List {
            spaceSection
            if let info {
                nearbySection(info)
                packageSection(info)
                Section {
                    NavigationLink { ConflictListView(spaceId: info.space.id).tabBarClearance() } label: {
                        HStack {
                            Label(L("sync.conflicts"), systemImage: "arrow.triangle.branch")
                            Spacer()
                            if info.openConflicts > 0 { Pill(text: "\(info.openConflicts)", tint: Theme.caution) }
                        }
                    }
                    .accessibilityIdentifier("sharing.conflicts")
                    NavigationLink { SyncLogView(spaceId: info.space.id).tabBarClearance() } label: { Label(L("sync.log"), systemImage: "list.bullet.rectangle.portrait") }
                } footer: { Text(L("sync.conflicts.footer")).font(Theme.caption) }
            }
            centerSection
        }
        .listStyle(.insetGrouped)
        .confirmDelete($pendingDelete)
        .navigationTitle(L("section.sharing"))
        .onAppear(perform: reload)
        .onChange(of: model.syncRevision) { _, _ in reload() }
        .onChange(of: model.selectedProjectId) { _, _ in reload() }
        .sheet(isPresented: $showCreate, onDismiss: reload) { CreateSpaceSheet().appLanguage() }
        .sheet(isPresented: $showJoin, onDismiss: reload) { JoinSpaceSheet(initialCode: "").appLanguage() }
        .sheet(isPresented: $showInvite) { if let info { InviteSheet(spaceId: info.space.id).appLanguage() } }
        .sheet(item: Binding(get: { report.map { ReportBox(report: $0) } }, set: { report = $0?.report })) { box in
            CenterReportView(report: box.report).appLanguage()
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [UTType(filenameExtension: SealedPackage.fileExtension) ?? .data, .data]) { r in
            if case .success(let url) = r { importPackage(url) }
        }
        .confirmationDialog(L("space.remove.confirm"), isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
            Button(L("space.remove"), role: .destructive) {
                if let m = removing, let sid = info?.space.id { act { try $0.removeMember(spaceId: sid, deviceId: m.deviceId, me: model.device) } }
                removing = nil
            }
        } message: { Text(L("space.remove.footer")) }
    }

    // MARK: space

    @ViewBuilder private var spaceSection: some View {
        if let info {
            Section {
                LabeledContent(L("space.hospital"), value: info.genesis.hospital)
                LabeledContent(L("space.department"), value: info.genesis.department)
                LabeledContent(L("space.myRole"), value: SyncText.role(info.myRole))
                if info.myRole == .viewer {
                    Label(L("space.viewer.banner"), systemImage: "eye").font(Theme.caption).foregroundStyle(Theme.caution)
                }
                if info.myRole == nil {
                    Label(L("sync.error.removed"), systemImage: "person.crop.circle.badge.xmark").font(Theme.caption).foregroundStyle(Theme.critical)
                }
                // b7: which Field IDs this device gives new variables.
                if let r = model.access.fieldRange {
                    LabeledContent(L("access.fieldRange"), value: "F\(r.lowerBound) – F\(r.upperBound)").accessibilityIdentifier("sharing.fieldRange")
                } else if model.access.fieldBlockPending {
                    Label(L("access.fieldBlockPending"), systemImage: "number.circle").font(Theme.caption).foregroundStyle(Theme.caution)
                } else if info.myRole == .owner {
                    LabeledContent(L("access.fieldRange"), value: L("access.fieldRange.owner"))
                }
                if !duplicateCodes.isEmpty {
                    Label(LF("access.duplicateCodes", duplicateCodes.joined(separator: ", ")), systemImage: "exclamationmark.triangle")
                        .font(Theme.caption).foregroundStyle(Theme.caution)
                }
                ForEach(info.members, id: \.deviceId) { m in memberRow(m, info: info) }
                if info.myRole == .owner {
                    Button { showInvite = true } label: { Label(L("space.invite"), systemImage: "qrcode") }
                        .accessibilityIdentifier("sharing.invite")
                }
            } header: {
                Overline(text: L("space.title"))
            } footer: {
                Text(L("space.footer")).font(Theme.caption)
            }
        } else {
            Section {
                Text(L("space.intro")).font(Theme.body).foregroundStyle(Theme.textSecondary)
                Button { showCreate = true } label: { Label(L("space.create"), systemImage: "person.2.badge.plus") }
                    .accessibilityIdentifier("sharing.create")
                Button { showJoin = true } label: { Label(L("space.join"), systemImage: "qrcode.viewfinder") }
                    .accessibilityIdentifier("sharing.join")
            } header: {
                Overline(text: L("space.title"))
            } footer: {
                Text(L("space.privacy")).font(Theme.caption)
            }
        }
    }

    @ViewBuilder private func memberRow(_ m: MemberRecord, info: SpaceInfo) -> some View {
        HStack(spacing: 10) {
            Image(systemName: m.deviceId == model.device.deviceId ? "person.crop.circle.fill" : "person.crop.circle")
                .foregroundStyle(m.revokedAt == nil ? Theme.accent : Theme.textTertiary)
            VStack(alignment: .leading, spacing: 2) {
                Text(m.displayName + (m.deviceId == model.device.deviceId ? L("space.me") : "")).font(Theme.body)
                    .strikethrough(m.revokedAt != nil)
                Group {
                    if m.revokedAt != nil { Text(L("space.removed")) }
                    else if m.deviceId == model.device.deviceId { Text(L("space.thisDevice")) }
                    else if let t = info.lastSynced(m.deviceId) { Text(LF("space.lastSynced", t.formatted(date: .abbreviated, time: .shortened))) }
                    else { Text(L("space.neverSynced")) }
                }
                .font(Theme.caption).foregroundStyle(Theme.textSecondary)
            }
            Spacer()
            Pill(text: SyncText.role(m.role), tint: m.role == .owner ? Theme.accent : Theme.textSecondary)
        }
        .contextMenu {
            if info.myRole == .owner, m.deviceId != model.device.deviceId, m.revokedAt == nil {
                Button(L("space.makeEditor")) { act { try $0.setRole(spaceId: info.space.id, deviceId: m.deviceId, role: .editor, me: model.device) } }
                Button(L("space.makeViewer")) { act { try $0.setRole(spaceId: info.space.id, deviceId: m.deviceId, role: .viewer, me: model.device) } }
                Button(L("space.remove"), role: .destructive) { removing = m }
            }
        }
    }

    // MARK: nearby

    @ViewBuilder private func nearbySection(_ info: SpaceInfo) -> some View {
        Section {
            Toggle(isOn: Binding(get: { info.space.autoSync }, set: { on in
                act { try $0.setAutoSync(spaceId: info.space.id, on) }
                model.nearby.refresh()
            })) {
                Label(L("nearby.toggle"), systemImage: "antenna.radiowaves.left.and.right")
            }
            .accessibilityIdentifier("sharing.nearby")
            if info.space.autoSync {
                HStack {
                    Text(model.nearby.running ? L("nearby.searching") : L("nearby.off")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                    Spacer()
                    if model.nearby.running { ProgressView().controlSize(.small) }
                }
                ForEach(model.nearby.peers.values.sorted { $0.id < $1.id }) { p in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(p.name).font(Theme.body)
                            Spacer()
                            Text(SyncText.phase(p.phase)).font(Theme.caption).foregroundStyle(p.phase == "error" ? Theme.critical : Theme.textSecondary)
                        }
                        if let f = p.fraction, p.phase != "done" { ProgressView(value: f) }
                        if !p.lastResult.isEmpty { Text(p.lastResult).font(Theme.caption).foregroundStyle(Theme.textTertiary).lineLimit(2) }
                    }
                }
            }
        } header: {
            Overline(text: L("nearby.title"))
        } footer: {
            Text(L("nearby.footer")).font(Theme.caption)
        }
    }

    // MARK: packages

    @ViewBuilder private func packageSection(_ info: SpaceInfo) -> some View {
        Section {
            if info.myRole?.canWrite == true {
                Button { export(full: false) } label: { Label(L("sync.export"), systemImage: "square.and.arrow.up.on.square") }
                    .accessibilityIdentifier("sharing.export")
                Button { export(full: true) } label: { Label(L("sync.exportFull"), systemImage: "shippingbox") }
            }
            Button { importing = true } label: { Label(L("sync.import"), systemImage: "square.and.arrow.down.on.square") }
                .accessibilityIdentifier("sharing.import")
            if let url = model.uiTestFixtureURL {
                // UI tests only: hands the waiting package to the same handler iOS calls for an opened .cohortsync file.
                Button("UI test: open \(url.lastPathComponent)") { model.open(url: url) }.accessibilityIdentifier("uitest.openFixture")
            }
            if let url = packageURL {
                ShareLink(item: url) { Label(LF("export.share", url.lastPathComponent), systemImage: "square.and.arrow.up") }
            }
            if let s = lastSummary ?? model.lastImport {
                Text(s.alreadyImported ? L("sync.import.already") : SyncText.summary(s)).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                    .accessibilityIdentifier("sync.lastImport")
            }
            // b13 (P0-4): what leaves this device.
            Label(L("sync.redactedPolicy"), systemImage: "eye.slash").font(Theme.caption).foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("sync.redactedPolicy")
        } header: {
            Overline(text: L("sync.packages"))
        } footer: {
            Text(L("sync.packages.footer")).font(Theme.caption)
        }
    }

    // MARK: centre

    @ViewBuilder private var centerSection: some View {
        Section {
            LabeledContent(L("center.code"), value: model.project?.centerCode.isEmpty == false ? model.project!.centerCode : L("center.code.none"))
            Button { exportCenter() } label: { Label(L("center.export"), systemImage: "tablecells") }
                .accessibilityIdentifier("sharing.centerExport")
            if let url = centerURL { ShareLink(item: url) { Label(LF("export.share", url.lastPathComponent), systemImage: "square.and.arrow.up") } }
            Button { importingCenter = true } label: { Label(L("center.import"), systemImage: "tray.and.arrow.down") }
            ForEach(centers.filter { !model.isPendingDelete($0.id) }) { c in
                NavigationLink {
                    CenterDetailView(importId: c.id).tabBarClearance()
                } label: {
                    HStack {
                        Text(c.centerCode).font(Theme.mono(.body))
                        Spacer()
                        Text(LF("center.row", c.rows, c.matchReport?.matchedFields ?? 0, c.matchReport?.mismatches.count ?? 0))
                            .font(Theme.caption).foregroundStyle(Theme.textSecondary)
                    }
                }
                .swipeActions { Button(L("common.delete"), role: .destructive) {
                    pendingDelete = PendingDelete(title: LF("confirm.deleteCenter.title", c.centerCode), message: L("confirm.deleteCenter.message"),
                                                  entity: "centerImport", entityId: c.id, label: c.centerCode) {
                        act { try $0.deleteCenterImport(id: c.id) }
                    }
                } }
            }
            if !centers.isEmpty {
                NavigationLink { CenterSummaryView().tabBarClearance() } label: { Label(L("center.summary"), systemImage: "chart.bar.doc.horizontal") }
                    .accessibilityIdentifier("sharing.centerSummary")
                Button { exportMerged() } label: { Label(L("center.merged"), systemImage: "square.stack.3d.down.right") }
                if let url = mergedURL { ShareLink(item: url) { Label(LF("export.share", url.lastPathComponent), systemImage: "square.and.arrow.up") } }
            }
        } header: {
            Overline(text: L("center.title"))
        } footer: {
            Text(L("center.footer")).font(Theme.caption)
        }
        .storyFileImporter(isPresented: $importingCenter, allowedContentTypes: [.zip]) { r in
            if case .success(let url) = r { importCenter(url) }
        }
    }

    // MARK: actions

    private func reload() {
        info = model.space.flatMap { model.spaceInfo($0.id) }
        centers = model.project.flatMap { try? model.repository?.centerImports(projectId: $0.id) } ?? []
        duplicateCodes = model.project.flatMap { try? model.repository?.duplicateStudyCodes(projectId: $0.id) } ?? []
    }

    private func act(_ f: (CohortRepository) throws -> Void) {
        guard let repo = model.repository else { return }
        do { try f(repo); model.syncRevision += 1; reload() } catch { model.errorMessage = SyncText.error(error) }
    }

    private func export(full: Bool) {
        guard let repo = model.repository, let info else { return }
        do {
            guard let pk = try repo.makePackage(spaceId: info.space.id, forPeer: "files", full: full, me: model.device, files: model.files) else {
                model.toast = L("sync.export.nothing"); return
            }
            let name = Exporter.safeFileName(model.project?.name ?? "space") + "_" + (full ? "full_" : "") +
                DayMath.iso(Date()).replacingOccurrences(of: " ", with: "_").replacingOccurrences(of: ":", with: "") + "." + SealedPackage.fileExtension
            packageURL = try ExportService.write(pk.data, name: name)
            model.toast = pk.filesWithheld > 0 ? LF("sync.export.withheld", pk.records, pk.files, pk.filesWithheld) : LF("sync.export.done", pk.records, pk.files)
            reload()
        } catch { model.errorMessage = SyncText.error(error) }
    }

    private func importPackage(_ url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else { model.errorMessage = L("sync.error.unreadable"); return }
        lastSummary = model.importSyncPackage(data)
        reload()
    }

    private func exportCenter() {
        guard let repo = model.repository, let p = model.project else { return }
        do {
            let (zip, t) = try repo.exportCenterTable(projectId: p.id, appVersion: model.appVersion)
            centerURL = try ExportService.write(zip, name: "\(p.centerCode)_analysis_\(DayMath.iso(Date(), time: false)).zip")
            model.toast = LF("center.exported", t.rows.count, t.manifest.fields.count)
        } catch { model.errorMessage = SyncText.error(error) }
    }

    private func importCenter(_ url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let repo = model.repository, let p = model.project, let data = try? Data(contentsOf: url) else { return }
        do { report = try repo.importCenterTable(data, projectId: p.id, actor: model.reviewer); reload() }
        catch { model.errorMessage = SyncText.error(error) }
    }

    private func exportMerged() {
        guard let repo = model.repository, let p = model.project else { return }
        do {
            let csv = try repo.mergedCenterTable(projectId: p.id)
            mergedURL = try ExportService.write(Data(("\u{FEFF}" + csv).utf8), name: Exporter.safeFileName(p.name) + "_multicenter_\(DayMath.iso(Date(), time: false)).csv")
        } catch { model.errorMessage = SyncText.error(error) }
    }
}

private struct ReportBox: Identifiable { let report: CenterMatchReport; var id: String { report.centerCode } }

// MARK: - sheets

struct CreateSpaceSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var hospital = ""
    @State private var department = ""
    @State private var name = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(L("space.hospital"), text: $hospital).accessibilityIdentifier("space.hospital")
                    TextField(L("space.department"), text: $department).accessibilityIdentifier("space.department")
                    TextField(L("space.myName"), text: $name)
                } footer: { Text(L("space.create.footer")).font(Theme.caption) }
            }
            .canvas()
            .onAppear { if name.isEmpty { name = model.reviewer } }
            .navigationTitle(L("space.create")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("common.cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("common.create")) {
                        guard let pid = model.project?.id, let repo = model.repository else { return }
                        do {
                            try repo.createSpace(projectId: pid, hospital: hospital.trimmingCharacters(in: .whitespaces),
                                                 department: department.trimmingCharacters(in: .whitespaces),
                                                 myName: name.trimmingCharacters(in: .whitespaces), me: model.device)
                            model.syncRevision += 1
                            model.nearby.refresh()
                            model.toast = L("space.created")
                            dismiss()
                        } catch { model.errorMessage = SyncText.error(error) }
                    }
                    .disabled(hospital.trimmingCharacters(in: .whitespaces).isEmpty || department.trimmingCharacters(in: .whitespaces).isEmpty
                              || name.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityIdentifier("space.createConfirm")
                }
            }
        }
    }
}

struct JoinSpaceSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let initialCode: String
    @State private var code = ""
    @State private var name = ""
    @State private var scanning = false

    private var preview: Result<InvitePayload, Error> { Result { try InvitePayload.decode(QRCode.inviteCode(from: code)) } }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(L("space.join.code"), text: $code, axis: .vertical)
                        .lineLimit(3...6).font(Theme.mono(.caption)).autocorrectionDisabled().textInputAutocapitalization(.never)
                        .accessibilityIdentifier("join.code")
                    HStack {
                        Button(L("space.join.paste")) { code = UIPasteboard.general.string ?? code }
                        Spacer()
                        if DataScannerViewController.isSupported {
                            Button { scanning = true } label: { Label(L("space.join.scan"), systemImage: "qrcode.viewfinder") }
                        }
                    }
                    .buttonStyle(.borderless)
                    TextField(L("space.myName"), text: $name)
                } footer: { Text(L("space.join.footer")).font(Theme.caption) }
                if !code.isEmpty {
                    Section {
                        switch preview {
                        case .success(let p):
                            LabeledContent(L("space.hospital"), value: p.genesis.hospital)
                            LabeledContent(L("space.department"), value: p.genesis.department)
                            LabeledContent(L("space.project"), value: p.genesis.projectName)
                            LabeledContent(L("space.myRole"), value: SyncText.role(p.token.role))
                            LabeledContent(L("space.invite.expires"), value: p.token.expiresAt.formatted(date: .abbreviated, time: .shortened))
                        case .failure(let e):
                            Text(SyncText.error(e)).font(Theme.caption).foregroundStyle(Theme.critical)
                        }
                    }
                }
            }
            .canvas()
            .onAppear {
                if code.isEmpty { code = initialCode }
                if name.isEmpty { name = model.reviewer }
            }
            .sheet(isPresented: $scanning) {
                QRScannerView { text in code = QRCode.inviteCode(from: text); scanning = false }.ignoresSafeArea()
            }
            .navigationTitle(L("space.join")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("common.cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("space.join.confirm")) { join() }
                        .disabled((try? preview.get()) == nil || name.trimmingCharacters(in: .whitespaces).isEmpty)
                        .accessibilityIdentifier("join.confirm")
                }
            }
        }
    }

    private func join() {
        guard let repo = model.repository else { return }
        do {
            let s = try repo.joinSpace(code: QRCode.inviteCode(from: code), myName: name.trimmingCharacters(in: .whitespaces), me: model.device)
            model.reloadProjects()
            model.select(s.projectId)
            model.section = .sharing
            model.syncRevision += 1
            model.nearby.refresh()
            model.toast = L("space.joined")
            InviteGate.shared.noteJoinedSpace()   // b30: a member invited by an owner who passed the gate
            dismiss()
        } catch { model.errorMessage = SyncText.error(error) }
    }
}

struct InviteSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let spaceId: String
    @State private var role: SpaceRole = .editor
    @State private var days = 7
    @State private var uses = 1
    @State private var invite: InvitePayload?
    /// Rendered once per invite (b7: rebuilding the QR on every redraw kept the main thread busy).
    @State private var qr: UIImage?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker(L("space.invite.role"), selection: $role) {
                        Text(SyncText.role(.editor)).tag(SpaceRole.editor)
                        Text(SyncText.role(.viewer)).tag(SpaceRole.viewer)
                    }
                    Picker(L("space.invite.valid"), selection: $days) {
                        ForEach([1, 7, 30], id: \.self) { d in Text(LF("space.invite.days", d)).tag(d) }
                    }
                    Stepper(LF("space.invite.uses", uses), value: $uses, in: 1...30)
                    Button(L("space.invite.make")) { make() }.accessibilityIdentifier("invite.make")
                }
                if let invite {
                    Section {
                        if let img = qr {
                            Image(uiImage: img).interpolation(.none).resizable().scaledToFit().frame(maxWidth: 260).frame(maxWidth: .infinity)
                                .accessibilityLabel(L("space.invite.qr"))
                        }
                        Text(invite.code).font(Theme.mono(.caption2)).textSelection(.enabled).lineLimit(4).accessibilityIdentifier("invite.code")
                        Button(L("space.invite.copy")) { UIPasteboard.general.string = invite.code; model.toast = L("space.invite.copied") }
                            .accessibilityIdentifier("invite.copy")
                        ShareLink(item: invite.code) { Label(L("space.invite.share"), systemImage: "square.and.arrow.up") }
                    } footer: {
                        Text(LF("space.invite.footer", invite.token.expiresAt.formatted(date: .abbreviated, time: .shortened))).font(Theme.caption)
                    }
                }
            }
            .canvas()
            .navigationTitle(L("space.invite")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("common.done")) { dismiss() } } }
        }
    }

    private func make() {
        do {
            invite = try model.repository?.makeInvite(spaceId: spaceId, role: role, validDays: days, maxUses: uses, me: model.device)
            qr = invite.flatMap { QRCode.image(QRCode.joinURL(code: $0.code)) }
        } catch { model.errorMessage = SyncText.error(error) }
    }
}

/// QR scanner (VisionKit) for invite codes.
struct QRScannerView: UIViewControllerRepresentable {
    var onCode: (String) -> Void
    func makeUIViewController(context: Context) -> DataScannerViewController {
        let vc = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], qualityLevel: .balanced,
                                           isHighlightingEnabled: true)
        vc.delegate = context.coordinator
        try? vc.startScanning()
        return vc
    }
    func updateUIViewController(_ vc: DataScannerViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(onCode: onCode) }
    @MainActor final class Coordinator: NSObject, @preconcurrency DataScannerViewControllerDelegate {
        let onCode: (String) -> Void
        init(onCode: @escaping (String) -> Void) { self.onCode = onCode }
        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            for item in addedItems { if case .barcode(let b) = item, let s = b.payloadStringValue { dataScanner.stopScanning(); onCode(s); return } }
        }
    }
}

// MARK: - conflicts and log

struct ConflictListView: View {
    @Environment(AppModel.self) private var model
    let spaceId: String
    @State private var items: [SyncConflict] = []
    @State private var names: [String: String] = [:]

    var body: some View {
        List {
            ForEach(items) { c in
                NavigationLink { ConflictDetailView(conflict: c, names: names) { reload() }.tabBarClearance() } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(LF("conflict.title", L("sync.entity.\(c.entity)"), shortKey(c))).font(Theme.body)
                        Text(LF("conflict.authors", names[c.localRecord?.authorDeviceId ?? ""] ?? L("space.thisDevice"),
                                names[c.incomingRecord?.authorDeviceId ?? ""] ?? "?"))
                            .font(Theme.caption).foregroundStyle(Theme.textSecondary)
                        if c.reason == "fieldIdCollision" { Text(L("conflict.fieldId")).font(Theme.caption).foregroundStyle(Theme.caution) }
                    }
                }
            }
        }
        .overlay { if items.isEmpty { EmptyStateView(symbol: "checkmark.seal", title: L("conflict.none.title"), message: L("conflict.none.message")) } }
        .navigationTitle(L("sync.conflicts"))
        .onAppear(perform: reload)
    }

    private func shortKey(_ c: SyncConflict) -> String {
        if c.entity == "fieldValue" {
            let p = c.key.split(separator: "|").map(String.init)
            if p.count >= 2 { return "\(model.patient(p[0])?.studyCode ?? "?") · \(model.field(p[1])?.displayLabel ?? p[1])" }
        }
        return String(c.key.prefix(18))
    }

    private func reload() {
        items = (try? model.repository?.conflicts(spaceId: spaceId)) ?? []
        if let i = model.spaceInfo(spaceId) { names = Dictionary(uniqueKeysWithValues: i.members.map { ($0.deviceId, $0.displayName) }) }
    }
}

struct ConflictDetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let conflict: SyncConflict
    let names: [String: String]
    var onDone: () -> Void

    private func dict(_ r: SyncRecord?) -> [String: String] {
        guard let r, let o = (try? JSONSerialization.jsonObject(with: r.payload)) as? [String: Any] else { return [:] }
        return o.mapValues { v in
            if v is NSNull { return "—" }
            if let d = try? JSONSerialization.data(withJSONObject: v, options: [.fragmentsAllowed, .sortedKeys]) { return String(decoding: d, as: UTF8.self) }
            return "\(v)"
        }
    }

    var body: some View {
        let a = dict(conflict.localRecord), b = dict(conflict.incomingRecord)
        let keys = Set(a.keys).union(b.keys).filter { a[$0] != b[$0] }.sorted()
        List {
            Section {
                ForEach(keys, id: \.self) { k in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(k).font(Theme.mono(.caption)).foregroundStyle(Theme.textTertiary)
                        HStack(alignment: .top) {
                            VStack(alignment: .leading) { Overline(text: L("conflict.mine")); Text(a[k] ?? "—").font(Theme.body) }
                            Spacer()
                            VStack(alignment: .trailing) {
                                Overline(text: names[conflict.incomingRecord?.authorDeviceId ?? ""] ?? L("conflict.theirs"))
                                Text(b[k] ?? "—").font(Theme.body).multilineTextAlignment(.trailing)
                            }
                        }
                    }
                }
                if conflict.incomingRecord?.deleted == true { Text(L("conflict.theyDeleted")).font(Theme.caption) }
                if conflict.localRecord?.deleted == true { Text(L("conflict.iDeleted")).font(Theme.caption) }
            } header: { Text(LF("conflict.title", L("sync.entity.\(conflict.entity)"), String(conflict.key.prefix(24)))) }
            Section {
                Button(L("conflict.keepMine")) { resolve(false) }.accessibilityIdentifier("conflict.keepMine")
                Button(L("conflict.takeTheirs")) { resolve(true) }.accessibilityIdentifier("conflict.takeTheirs")
            } footer: { Text(L("conflict.footer")).font(Theme.caption) }
        }
        .navigationTitle(L("conflict.detail"))
    }

    private func resolve(_ theirs: Bool) {
        do {
            try model.repository?.resolveConflict(id: conflict.id, takeIncoming: theirs, me: model.device, files: model.files)
            model.reload(); model.syncRevision += 1
            onDone(); dismiss()
        } catch { model.errorMessage = SyncText.error(error) }
    }
}

struct SyncLogView: View {
    @Environment(AppModel.self) private var model
    let spaceId: String
    @State private var items: [SyncLogEntry] = []
    @State private var names: [String: String] = [:]

    var body: some View {
        List(items) { e in
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(L("sync.log.\(e.kind)")).font(Theme.body)
                    Spacer()
                    Text(e.at.formatted(date: .abbreviated, time: .shortened)).font(Theme.mono(.caption)).foregroundStyle(Theme.textTertiary)
                }
                if !e.peer.isEmpty { Text(names[e.peer] ?? (e.peer == "files" ? L("sync.log.files") : String(e.peer.prefix(8)))).font(Theme.caption).foregroundStyle(Theme.textSecondary) }
                if e.kind == "import", let s = e.importSummary { Text(SyncText.summary(s)).font(Theme.caption).foregroundStyle(Theme.textSecondary) }
                if !e.note.isEmpty && e.kind != "import" { Text(e.note).font(Theme.caption).foregroundStyle(Theme.textTertiary) }
            }
        }
        .navigationTitle(L("sync.log"))
        .onAppear {
            items = (try? model.repository?.syncLog(spaceId: spaceId)) ?? []
            if let i = model.spaceInfo(spaceId) { names = Dictionary(uniqueKeysWithValues: i.members.map { ($0.deviceId, $0.displayName) }) }
        }
    }
}

struct CenterReportView: View {
    @Environment(\.dismiss) private var dismiss
    let report: CenterMatchReport

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent(L("center.code"), value: report.centerCode)
                    LabeledContent(L("center.report.rows"), value: "\(report.rows)")
                    LabeledContent(L("center.report.matched"), value: "\(report.matchedFields)")
                }
                ForEach(CenterMismatchKind.allCases, id: \.self) { k in
                    let items = report.mismatches.filter { $0.kind == k }
                    if !items.isEmpty {
                        Section {
                            ForEach(Array(items.enumerated()), id: \.offset) { _, m in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(m.key.isEmpty ? m.remoteKey : m.key).font(Theme.mono(.body))
                                    let d = [m.detail, m.count > 0 ? LF("center.report.count", m.count) : ""].filter { !$0.isEmpty && $0 != "-" }.joined(separator: " · ")
                                    if !d.isEmpty { Text(d).font(Theme.caption).foregroundStyle(Theme.textSecondary) }
                                }
                            }
                        } header: { Text(L("center.mismatch.\(k.rawValue)")) }
                    }
                }
                if report.mismatches.isEmpty { Section { Label(L("center.report.clean"), systemImage: "checkmark.seal").foregroundStyle(Theme.success) } }
            }
            .navigationTitle(L("center.report.title")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("common.done")) { dismiss() } } }
        }
    }
}
