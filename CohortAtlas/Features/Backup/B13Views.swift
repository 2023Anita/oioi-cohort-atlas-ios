// OiOi Cohort Atlas · b13 screens (P0 before real patient data):
//  P0-1 备份与恢复 (whole-library encrypted backup with a recovery code, restore / 换机迁移), "距上次备份" in Settings;
//  P0-2 the full-screen startup failure (never an empty app: "请勿删除 App", 重试 / 导出诊断信息 / 从备份恢复);
//  P0-3 passcode warning, app lock (Face ID / passcode on opening or after N minutes), privacy cover;
//  P0-4 a document's provenance (遮盖版 PDF on members' devices, the original name on identity-admin devices) and the
//       preview of what a package carries;
//  P0-5 the review state on the export page;
//  P0-6 删除记录 (tombstones) and the 销毁证明 export.

import SwiftUI
import UniformTypeIdentifiers
import LocalAuthentication
import PDFKit
import CohortCore
import CohortStore

extension UTType {
    /// Encrypted whole-library backup (.cohortbackup), declared in Info.plist.
    static let cohortBackup = UTType(exportedAs: "com.oioiacademy.cohortatlas.librarybackup", conformingTo: .data)
}

// MARK: - P0-3 passcode

/// No device passcode: Data Protection cannot encrypt the files; real records are blocked (demo projects work).
struct PasscodeWarningBanner: View {
    @Environment(AppModel.self) private var model
    /// Show even outside a project (new-project form).
    var force = false
    var body: some View {
        if !AppModel.devicePasscodeSet && (force || model.project?.isDemo == false) {
            VStack(alignment: .leading, spacing: 6) {
                Label(L("passcode.warning.title"), systemImage: "lock.open.trianglebadge.exclamationmark")
                    .font(Theme.headline).foregroundStyle(Theme.critical)
                Text(L("passcode.warning.body")).font(Theme.caption).foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Button(L("passcode.openSettings")) { openSystemSettings() }
                    .buttonStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .card(padding: 14)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("passcode.warning")
        }
    }
}

/// Shown instead of the import choices when the device has no passcode.
struct PasscodeRequiredCard: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(L("passcode.required.title"), systemImage: "lock.trianglebadge.exclamationmark")
                .font(Theme.title).foregroundStyle(Theme.critical)
            Text(L("passcode.required.body")).font(Theme.body).foregroundStyle(Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Text(L("passcode.required.demo")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Button(L("passcode.openSettings")) { openSystemSettings() }.buttonStyle(.primary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("passcode.required")
    }
}

@MainActor private func openSystemSettings() {
    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
}

// MARK: - P0-3 app lock and privacy cover

@MainActor
@Observable
final class AppLock {
    static let shared = AppLock()
    /// The lock screen is up (Face ID / passcode needed).
    var locked = false
    /// The privacy cover is up (app inactive / in the app switcher).
    var covered = false
    var authenticating = false
    var failed = false
    private var backgroundAt: Date?
    var revision = 0

    /// Off in UI tests (simulators have no passcode; screens are shown directly).
    var active: Bool { !AppModel.isUITest }

    var enabled: Bool {
        get { _ = revision; return UserDefaults.standard.bool(forKey: "ca.lock.enabled") }
        set { UserDefaults.standard.set(newValue, forKey: "ca.lock.enabled"); revision += 1 }
    }
    /// Minutes away before the lock applies again (0 = every time the app is left).
    var minutes: Int {
        get { _ = revision; return UserDefaults.standard.object(forKey: "ca.lock.minutes") as? Int ?? 0 }
        set { UserDefaults.standard.set(newValue, forKey: "ca.lock.minutes"); revision += 1 }
    }
    static let minuteChoices = [0, 1, 5, 15]

    /// At launch: locked when the lock is on.
    func launch() {
        guard active, enabled else { return }
        locked = true
        PrivacyWindow.update(locked: locked, covered: covered)
    }

    func phaseChanged(_ phase: ScenePhase) {
        guard active else { return }
        switch phase {
        case .inactive: covered = true
        case .background:
            covered = true
            if backgroundAt == nil { backgroundAt = Date() }
        case .active:
            covered = false
            // Only a return from the background asks again (the Face ID sheet itself makes the app inactive for a moment;
            // a cancelled prompt must not reopen by itself — the lock screen's button does).
            let fromBackground = backgroundAt != nil
            if enabled, let t = backgroundAt, Date().timeIntervalSince(t) >= Double(minutes * 60) { locked = true }
            backgroundAt = nil
            if locked && fromBackground { Task { await unlock() } }
        @unknown default: break
        }
        PrivacyWindow.update(locked: locked, covered: covered)
    }

    func unlock() async {
        guard locked, !authenticating else { return }
        authenticating = true
        failed = false
        defer { authenticating = false }
        let ctx = LAContext()
        var error: NSError?
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            // The passcode was removed meanwhile: nothing to check against; the banner warns about it.
            locked = false
            PrivacyWindow.update(locked: locked, covered: covered)
            return
        }
        do {
            if try await ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: L("lock.reason")) { locked = false }
        } catch {
            failed = true
        }
        PrivacyWindow.update(locked: locked, covered: covered)
    }

    /// Turning the lock on asks once, so nobody locks themselves out by accident.
    func setEnabled(_ on: Bool) async {
        guard on else { enabled = false; return }
        let ctx = LAContext()
        var error: NSError?
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else { enabled = false; return }
        if (try? await ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: L("lock.reason.enable"))) == true { enabled = true }
    }
}

/// The lock screen / privacy cover in a window of its own above the app (and above any sheet), so neither the app
/// switcher snapshot nor a person picking up the device sees a record.
@MainActor
enum PrivacyWindow {
    private static var window: UIWindow?

    static func update(locked: Bool, covered: Bool) {
        guard locked || covered else {
            window?.isHidden = true
            window = nil
            return
        }
        if window == nil {
            guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
            let w = UIWindow(windowScene: scene)
            w.windowLevel = .alert + 1
            window = w
        }
        let content: AnyView = locked ? AnyView(LockScreenView().appLanguage()) : AnyView(PrivacyCoverView().appLanguage())
        window?.rootViewController = UIHostingController(rootView: content)
        window?.isHidden = false
    }
}

/// Brand cover while the app is inactive (app switcher, screen sharing, Control Centre): no record is visible.
struct PrivacyCoverView: View {
    var body: some View {
        ZStack {
            Theme.canvas.ignoresSafeArea()
            VStack(spacing: 14) {
                Image(systemName: "lock.shield").font(.system(size: 44, weight: .light)).foregroundStyle(Theme.accent)
                Text(L("app.name")).font(Theme.title).foregroundStyle(Theme.textPrimary)
                Text(L("lock.cover")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
            }
        }
        .accessibilityIdentifier("privacy.cover")
    }
}

struct LockScreenView: View {
    @State private var lock = AppLock.shared
    var body: some View {
        ZStack {
            Theme.canvas.ignoresSafeArea()
            VStack(spacing: 16) {
                Image(systemName: "faceid").font(.system(size: 48, weight: .light)).foregroundStyle(Theme.accent)
                Text(L("lock.title")).font(Theme.title).foregroundStyle(Theme.textPrimary)
                Text(L("lock.body")).font(Theme.body).foregroundStyle(Theme.textSecondary).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                if lock.failed { Text(L("lock.failed")).font(Theme.caption).foregroundStyle(Theme.caution) }
                Button(L("lock.unlock")) { Task { await lock.unlock() } }
                    .buttonStyle(.primary)
                    .disabled(lock.authenticating)
                    .accessibilityIdentifier("lock.unlock")
            }
            .frame(maxWidth: 360)
            .padding(32)
        }
        // Keep the children's own identifiers (lock.unlock); without .contain the container id replaces them.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lock.screen")
    }
}

/// Settings → 安全: passcode state and the app lock.
struct SecuritySettingsSection: View {
    @State private var lock = AppLock.shared
    var body: some View {
        Section {
            HStack {
                Label(L("security.passcode"), systemImage: AppModel.devicePasscodeSet ? "lock.fill" : "lock.open")
                Spacer()
                Text(AppModel.devicePasscodeSet ? L("security.passcode.on") : L("security.passcode.off"))
                    .font(Theme.caption).foregroundStyle(AppModel.devicePasscodeSet ? Theme.success : Theme.critical)
            }
            .accessibilityIdentifier("security.passcode")
            Toggle(L("lock.toggle"), isOn: Binding(get: { lock.enabled }, set: { on in Task { await lock.setEnabled(on) } }))
                .disabled(!AppModel.devicePasscodeSet)
                .accessibilityIdentifier("lock.toggle")
            Picker(L("lock.after"), selection: Binding(get: { lock.minutes }, set: { lock.minutes = $0 })) {
                ForEach(AppLock.minuteChoices, id: \.self) { m in
                    Text(m == 0 ? L("lock.after.immediately") : LF("lock.after.minutes", m)).tag(m)
                }
            }
            .disabled(!lock.enabled)
            .accessibilityIdentifier("lock.after")
        } header: {
            Text(L("security.header"))
        } footer: {
            Text(AppModel.devicePasscodeSet ? L("security.footer") : L("passcode.warning.body")).font(Theme.caption)
        }
    }
}

// MARK: - P0-1 backup and restore

/// Settings → 备份与恢复.
struct BackupSettingsSection: View {
    @Environment(AppModel.self) private var model
    @State private var showBackup = false
    @State private var showRestore = false
    var body: some View {
        Section {
            KeyValueRow(key: L("backup.last"), value: model.lastBackupAt.map { LocalTime.text($0) } ?? L("backup.never"), mono: model.lastBackupAt != nil,
                        note: LibraryBackup.daysSince(model.lastBackupAt).map { LF("next.backup.days", $0) })
            Button { showBackup = true } label: { Label(L("backup.make"), systemImage: "externaldrive.badge.plus") }
                .disabled(model.repository == nil)
                .accessibilityIdentifier("backup.open")
            Button { showRestore = true } label: { Label(L("restore.open"), systemImage: "arrow.counterclockwise.circle") }
                .accessibilityIdentifier("restore.open")
            NavigationLink { TombstonesView() } label: { Label(L("tombstones.title"), systemImage: "archivebox") }
                .accessibilityIdentifier("tombstones.open")
        } header: {
            Text(L("backup.header"))
        } footer: {
            Text(L("backup.footer")).font(Theme.caption)
        }
        .sheet(isPresented: $showBackup) { BackupSheet().appLanguage() }
        .sheet(isPresented: $showRestore) { RestoreSheet().appLanguage() }
    }
}

struct BackupSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    /// A new code shown once before the first backup (or after 更换恢复码).
    @State private var newCode: String?
    @State private var wroteDown = false
    @State private var result: (url: URL, manifest: BackupManifest)?
    @State private var working = false
    @State private var error: String?
    @State private var confirmNewCode = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(L("backup.intro")).font(Theme.body).fixedSize(horizontal: false, vertical: true)
                    Label(L("backup.contains"), systemImage: "doc.on.doc").font(Theme.caption).foregroundStyle(Theme.textSecondary)
                    Label(L("backup.notContains"), systemImage: "person.text.rectangle").font(Theme.caption).foregroundStyle(Theme.textSecondary)
                }
                if let code = newCode {
                    Section {
                        Text(code).font(Theme.mono(.title3)).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .accessibilityIdentifier("backup.code")
                        Text(L("backup.code.explain")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Toggle(L("backup.code.wroteDown"), isOn: $wroteDown).accessibilityIdentifier("backup.code.ack")
                    } header: {
                        Text(L("backup.code.header"))
                    }
                }
                if let r = result {
                    Section {
                        Label(L("backup.done"), systemImage: "checkmark.seal").foregroundStyle(Theme.success)
                        KeyValueRow(key: L("backup.projects"), value: "\(r.manifest.projects.count)", mono: true)
                        KeyValueRow(key: L("backup.files"), value: "\(r.manifest.fileCount)", mono: true)
                        KeyValueRow(key: L("backup.size"), value: ByteCountFormatter.string(fromByteCount: r.manifest.totalBytes, countStyle: .file), mono: true)
                        ShareLink(item: r.url) { Label(L("backup.save"), systemImage: "square.and.arrow.up") }
                            .accessibilityIdentifier("backup.share")
                        Text(L("backup.save.explain")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityIdentifier("backup.result")
                } else {
                    Section {
                        Button(working ? L("backup.making") : L("backup.make")) { Task { await make() } }
                            .buttonStyle(.primary)
                            .disabled(working || (newCode != nil && !wroteDown))
                            .accessibilityIdentifier("backup.make")
                        if BackupCodeStore.read() != nil && newCode == nil {
                            Button(L("backup.code.renew"), role: .destructive) { confirmNewCode = true }
                                .font(Theme.caption)
                        }
                    } footer: {
                        Text(BackupCodeStore.read() == nil && newCode == nil ? L("backup.code.first") : L("backup.code.same")).font(Theme.caption)
                    }
                }
                if let error {
                    Section { Text(error).font(Theme.caption).foregroundStyle(Theme.critical) }
                }
            }
            .canvas()
            .navigationTitle(L("backup.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("common.done")) { dismiss() } } }
            .onAppear { if BackupCodeStore.read() == nil && newCode == nil { newCode = LibraryBackup.makeCode() } }
            .alert(L("backup.code.renew"), isPresented: $confirmNewCode) {
                Button(L("backup.code.renew.confirm"), role: .destructive) { newCode = LibraryBackup.makeCode(); wroteDown = false }
                Button(L("common.cancel"), role: .cancel) {}
            } message: { Text(L("backup.code.renew.message")) }
        }
    }

    private func make() async {
        guard let code = newCode ?? BackupCodeStore.read() else { return }
        working = true
        error = nil
        defer { working = false }
        do {
            let r = try await model.makeBackup(code: code)
            if newCode != nil { BackupCodeStore.write(code); newCode = nil }
            result = (r.0, r.1)
        } catch {
            self.error = AppErrorText.message(error)
        }
    }
}

struct RestoreSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var picking = false
    @State private var file: URL?
    @State private var code = ""
    @State private var adoptIdentity = true
    @State private var confirming = false
    @State private var working = false
    @State private var error: String?
    @State private var restored: BackupManifest?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(L("restore.intro")).font(Theme.body).fixedSize(horizontal: false, vertical: true)
                }
                if let m = restored {
                    Section {
                        Label(L("restore.done"), systemImage: "checkmark.seal").foregroundStyle(Theme.success)
                        Text(LF("restore.done.detail", m.projects.count, m.fileCount, DayMath.iso(m.createdAt))).font(Theme.caption)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityIdentifier("restore.result")
                } else {
                    Section(L("restore.step.file")) {
                        Button { picking = true } label: {
                            Label(file?.lastPathComponent ?? L("restore.chooseFile"), systemImage: "doc.badge.arrow.up")
                        }
                        .accessibilityIdentifier("restore.chooseFile")
                    }
                    Section {
                        TextField(L("restore.code.placeholder"), text: $code)
                            .font(Theme.mono(.body))
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("restore.code")
                        Toggle(L("restore.adopt"), isOn: $adoptIdentity)
                        Text(L("restore.adopt.explain")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } header: {
                        Text(L("restore.step.code"))
                    }
                    Section {
                        Button(working ? L("restore.working") : L("restore.start")) { confirming = true }
                            .buttonStyle(.primary)
                            .disabled(working || file == nil || IdentityRecovery.normalize(code) == nil)
                            .accessibilityIdentifier("restore.start")
                    } footer: {
                        Text(L("restore.replaceNote")).font(Theme.caption)
                    }
                }
                if let error {
                    Section { Text(error).font(Theme.caption).foregroundStyle(Theme.critical) }
                }
            }
            .canvas()
            .navigationTitle(L("restore.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("common.done")) { dismiss() } } }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.cohortBackup, .data]) { r in
                if case .success(let u) = r { file = u }
            }
            .alert(L("restore.confirm.title"), isPresented: $confirming) {
                Button(L("restore.confirm.replace"), role: .destructive) { Task { await restore() } }
                Button(L("common.cancel"), role: .cancel) {}
            } message: {
                Text(model.projects.isEmpty ? L("restore.confirm.empty") : LF("restore.confirm.message", model.projects.count))
            }
        }
    }

    private func restore() async {
        guard let file else { return }
        working = true
        error = nil
        model.busy = L("restore.working")
        defer { working = false; model.busy = nil }
        do {
            restored = try await model.restoreLibrary(from: file, code: code, adoptIdentity: adoptIdentity)
            model.toast = L("restore.done")
        } catch {
            self.error = AppErrorText.message(error)
        }
    }
}

// MARK: - P0-2 startup failure

struct StartupFailureView: View {
    @Environment(AppModel.self) private var model
    @State private var diagnostics: URL?
    @State private var showRestore = false
    @State private var retrying = false

    var body: some View {
        ZStack {
            Theme.canvas.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Image(systemName: "externaldrive.badge.exclamationmark").font(.system(size: 44, weight: .light)).foregroundStyle(Theme.caution)
                    Text(L("startup.title")).font(Theme.largeTitle).foregroundStyle(Theme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("startup.title")
                    Text(L("startup.doNotDelete")).font(Theme.headline).foregroundStyle(Theme.critical)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(model.startupWhileLocked ? L("startup.locked") : L("startup.body")).font(Theme.body).foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    VStack(spacing: 10) {
                        Button(retrying ? L("startup.retrying") : L("startup.retry")) {
                            retrying = true
                            model.retryOpen()
                            retrying = false
                        }
                        .buttonStyle(.primary).frame(maxWidth: .infinity)
                        .accessibilityIdentifier("startup.retry")
                        Button(L("startup.diagnostics")) { diagnostics = writeDiagnostics() }
                            .buttonStyle(.secondary).frame(maxWidth: .infinity)
                            .accessibilityIdentifier("startup.diagnostics")
                        if let d = diagnostics {
                            ShareLink(item: d) { Label(L("startup.diagnostics.share"), systemImage: "square.and.arrow.up") }
                        }
                        Button(L("restore.open")) { showRestore = true }
                            .buttonStyle(.quiet).frame(maxWidth: .infinity)
                            .accessibilityIdentifier("startup.restore")
                    }
                    if let e = model.startupError {
                        Text(e).font(Theme.mono(.caption2)).foregroundStyle(Theme.textTertiary).textSelection(.enabled)
                            .lineLimit(6)
                    }
                }
                .frame(maxWidth: 520, alignment: .leading)
                .padding(32)
                .frame(maxWidth: .infinity)
            }
        }
        .sheet(isPresented: $showRestore) { RestoreSheet().appLanguage() }
        .accessibilityIdentifier("startup.failure")
    }

    private func writeDiagnostics() -> URL? {
        try? ExportService.write(Data(model.diagnosticsText().utf8), name: "CohortAtlas-diagnostics-\(DayMath.iso(Date(), time: false)).txt")
    }
}

// MARK: - P0-6 tombstones

struct TombstonesView: View {
    @Environment(AppModel.self) private var model
    @State private var tombstones: [ProjectTombstone] = []
    @State private var shareURL: URL?

    var body: some View {
        List {
            if tombstones.isEmpty {
                Text(L("tombstones.empty")).font(Theme.body).foregroundStyle(Theme.textSecondary)
            }
            ForEach(tombstones) { t in
                VStack(alignment: .leading, spacing: 6) {
                    Text(t.projectName).font(Theme.headline)
                    Text(LF("tombstones.row", DayMath.iso(t.deletedAt), t.deletedBy.isEmpty ? "—" : t.deletedBy)).font(Theme.caption)
                        .foregroundStyle(Theme.textSecondary)
                    Text(LF("tombstones.counts", t.patientCount, t.documentCount, t.filesDeleted, t.filesListed, t.auditCount)).font(Theme.mono(.caption2))
                        .foregroundStyle(Theme.textTertiary)
                    if !t.filesDestroyed {
                        Text(L("tombstones.filesLeft")).font(Theme.caption).foregroundStyle(Theme.caution)
                    }
                    Button(L("tombstones.certificate")) { shareURL = certificate(t) }
                        .buttonStyle(.secondary)
                        .accessibilityIdentifier("tombstones.certificate")
                }
                .padding(.vertical, 4)
            }
            if let u = shareURL {
                Section {
                    ShareLink(item: u) { Label(LF("export.share", u.lastPathComponent), systemImage: "square.and.arrow.up") }
                }
            }
            Section {
                Text(L("tombstones.footer")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(L("tombstones.title"))
        .onAppear { tombstones = (try? model.repository?.tombstones()) ?? [] }
        .accessibilityIdentifier("tombstones.list")
    }

    /// 销毁证明: certificate (Markdown) + the archived audit log, zipped.
    private func certificate(_ t: ProjectTombstone) -> URL? {
        let base = "destruction-certificate_" + Exporter.safeFileName(t.projectName) + "_" + DayMath.iso(t.deletedAt, time: false)
        let files = [ZipEntry(name: base + "/certificate.md", data: Data(DestructionCertificate.markdown(t, appVersion: model.appVersion).utf8)),
                     ZipEntry(name: base + "/audit_log.csv", data: Data(t.auditCSV.utf8))]
        return try? ExportService.write(Zip.write(files), name: base + ".zip")
    }
}

// MARK: - P0-4 provenance of a document

struct DocumentProvenanceRows: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var hSize
    let doc: Document
    @State private var preview = false

    var body: some View {
        // iPhone: the toolbar pushes the inline title (the stored name) out of the bar, so it is shown here.
        if hSize != .regular {
            KeyValueRow(key: L("import.file"), value: doc.fileName, mono: true)
                .accessibilityIdentifier("documents.storedName")
        }
        if PDFRedactor.isRedactedCopy(doc) {
            Label(L("documents.redactedCopy"), systemImage: "eye.slash").font(Theme.caption).foregroundStyle(Theme.caution)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("documents.redactedCopy")
        } else if model.space != nil {
            Button { preview = true } label: {
                Label(L("documents.previewRedacted"), systemImage: "eye.slash")
            }
            .font(Theme.caption)
            .accessibilityIdentifier("documents.previewRedacted")
            .sheet(isPresented: $preview) { RedactedPreviewView(doc: doc).appLanguage() }
        }
        if let name = model.originalFileName(doc) {
            KeyValueRow(key: L("documents.originalName"), value: name, note: L("documents.originalName.note"))
        }
    }
}

/// What a department package carries for this PDF: the redacted copy (identifier lines covered, no text layer).
struct RedactedPreviewView: View {
    @Environment(\.dismiss) private var dismiss
    let doc: Document
    @State private var url: URL?
    @State private var failed = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Text(L("documents.previewRedacted.explain")).font(Theme.caption).foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(Theme.gutter)
                if let url {
                    PDFPageView(url: url, page: 1, highlight: nil).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if failed {
                    Text(L("documents.previewRedacted.failed")).font(Theme.body).foregroundStyle(Theme.caution).padding()
                    Spacer()
                } else {
                    ProgressView().frame(maxHeight: .infinity)
                }
            }
            .canvas()
            .navigationTitle(L("documents.previewRedacted"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("common.done")) { dismiss() } } }
            .accessibilityIdentifier("redacted.preview")
            .task { await render() }
        }
    }

    private func render() async {
        guard let src = DocumentPipeline.fileURL(doc) else { failed = true; return }
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("redacted-preview-\(doc.id).pdf")
        let ok = await Task.detached(priority: .userInitiated) { () -> Bool in
            guard let data = try? Data(contentsOf: src), let r = PDFRedactor.redact(data) else { return false }
            return (try? r.write(to: out, options: [.atomic, .completeFileProtection])) != nil
        }.value
        if ok { url = out } else { failed = true }
    }
}

// MARK: - P0-5 review state on the export page

struct ExportReviewStateSection: View {
    @Environment(AppModel.self) private var model
    let chosen: Set<String>
    let reviewedOnly: Bool
    let useVersion: Bool

    var body: some View {
        let pending = CohortRepository.pendingReviewCount(model.snapshot?.values ?? [], fieldKeys: chosen)
        // b20 (A11): the pills read the same numbers as 待处理 / 概览; the line below names the chosen variables' own.
        let reviewAll = model.pendingReviewCount
        let qc = model.openQCCount
        Section {
            HStack(spacing: 10) {
                Pill(text: LF("export.review.pending", reviewAll), tint: reviewAll > 0 ? Theme.caution : Theme.success)
                Pill(text: LF("export.review.qc", qc), tint: qc > 0 ? Theme.caution : Theme.success)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("export.review.counts")
            Text(useVersion ? L("export.review.version") : reviewedOnly
                 ? (pending > 0 ? LF("export.review.excluded", pending) : L("export.review.allReviewed"))
                 : (pending > 0 ? LF("export.review.included", pending) : L("export.review.allReviewed")))
                .font(Theme.caption)
                .foregroundStyle(!reviewedOnly && pending > 0 && !useVersion ? Theme.caution : Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        } header: {
            Text(L("export.review.header"))
        }
    }
}
