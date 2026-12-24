// OiOi Cohort Atlas · app state. One repository (GRDB, on the device only), the selected project and its
// snapshot. Every mutation goes through the repository (audited) and then reloads the snapshot; at P0 scale
// (hundreds of patients, tens of thousands of values) a full reload is a few milliseconds.

import Foundation
import Observation
import SwiftUI
import CohortCore
import CohortStore

enum ProjectSection: String, CaseIterable, Identifiable, Hashable {
    /// b15: 今天 (home) and 待处理 (review + missing + conflicts in one queue) come first.
    case today, inbox
    case overview, patients, fields, missing, documents, review, qc, cohort, versions, export, evaluation, sharing
    var id: String { rawValue }
    /// Sections that are one page (no list → detail).
    var isPage: Bool {
        self == .today || self == .inbox || self == .overview || self == .versions || self == .export || self == .evaluation
            || self == .sharing || self == .cohort
    }
    var symbol: String {
        switch self {
        case .today: "sun.max"
        case .inbox: "tray"
        case .overview: "square.grid.2x2"
        case .patients: "person.2"
        case .fields: "list.bullet.rectangle"
        case .missing: "chart.bar.xaxis"
        case .documents: "doc.text"
        case .review: "checkmark.rectangle.stack"
        case .qc: "exclamationmark.shield"
        case .cohort: "line.3.horizontal.decrease.circle"
        case .versions: "clock.arrow.circlepath"
        case .export: "square.and.arrow.up"
        case .evaluation: "gauge.with.dots.needle.33percent"
        case .sharing: "person.2.wave.2"
        }
    }
    @MainActor var title: String { L("section.\(rawValue)") }
}

@MainActor
@Observable
final class AppModel {
    /// b13: `var` so a restore (or a retry after a failed start) can close and reopen the database.
    private(set) var repository: CohortRepository?
    /// b13 (P0-2): why the database could not be opened at launch; shown full screen (StartupFailureView).
    private(set) var startupError: String?
    /// b13 (P0-2): the start failed while the device was locked (Data Protection): retried by itself on unlock.
    private(set) var startupWhileLocked = false
    /// b13 (P0-1): a database copy made right before this launch's migrations (kept in Snapshots/).
    private(set) var migrationSnapshot: URL?

    var projects: [Project] = []
    var selectedProjectId: String?
    /// b15: the app opens on 今天. UI tests keep 概览 (the flows written before b15 start there) unless launched with
    /// -CA_SECTION <section>.
    var section: ProjectSection? = AppModel.isUITest ? .overview : .today
    var snapshot: ProjectSnapshot?
    var qcIssues: [QCIssue] = []
    /// b15: the one 待处理 queue (review + missing + conflicts, counted once) and 项目动态 for the 今天 page.
    var workQueue: WorkQueue = .empty
    var activity: [ProjectActivity] = []
    /// b15: the patient page scrolls to this variable and shows 来自待处理 · 第 n / N 条 · 回到队列.
    var patientFocus: PatientFocus?
    /// b15: ask the 待处理 page to open the 修正卡 at this item (今天 → 开始处理 / 先处理 / 回到队列).
    var inboxOpenItem: String?
    /// b15 fix: the 修正卡 sheet is on screen (the open request above is kept until it has stayed up).
    var inboxCardShown = false
    var inboxBucket: WorkBucket?
    /// b19: 待处理 narrowed to one patient / record (opened from the read-only patient page or record page).
    var inboxFilter: WorkFilter?
    /// b19: bumped when privacy mode changes (names / admission numbers masked).
    var privacyRevision = 0
    /// b15: bumped when the 继续上次 place changes.
    var lastWorkRevision = 0
    /// b7: what this device may do in the selected project (viewer / removed member = read-only).
    var access: ProjectAccess = .local
    var readOnly: Bool { access.readOnly }
    var missingStats: [FieldMissingStat] = []
    var labDictionary: LabDictionary = .builtIn
    var busy: String?
    /// b17: background extraction (replaces the modal 正在抽取… overlay).
    let extraction = ExtractionQueue()
    var toast: String?
    /// b26: height of the floating bottom chrome on iPhone (tab bar, and the reminder / toast / undo bars stacked on
    /// it), so every page can scroll its last row above it (TabBarClearance).
    var bottomChrome: CGFloat = 0
    /// b26: the 待处理 reminder bar (抽取完成 / 还有 N 条待处理): closable, tap → 待处理, at most once per session
    /// (a session starts at launch or when the app comes back from the background).
    var inboxNudge: InboxNudgeKind?
    @ObservationIgnored var nudgeShownThisSession = false
    /// b26: the 待处理 list's top row per segment, kept across tab switches.
    @ObservationIgnored var inboxAnchors: [String: String] = [:]
    /// b26: bumped with every reload; the review context, the id lookups and the shown queue are cached against it.
    @ObservationIgnored var dataRevision = 0
    @ObservationIgnored var reviewContextCache: (rev: Int, ctx: ReviewContext)?
    @ObservationIgnored var lookupCache: SnapshotLookup?
    @ObservationIgnored var shownQueueCache: (rev: Int, filter: WorkFilter?, queue: WorkQueue)?
    @ObservationIgnored var batchCache: (rev: Int, filter: WorkFilter?, readOnly: Bool, threshold: Double, items: [WorkItem])?
    /// Settings sheet; lives here so it survives the RootView rebuild on a language switch.
    var showSettings = false
    /// b11 fix: review focus mode (list hidden too) is its own flag; the sidebar alone also folds away on its own
    /// when a detail opens on a narrow iPad (portrait), which must not hide the review list.
    var reviewFocus = false
    /// First-run notice: presented from CohortAtlasApp outside the language-keyed rebuild, and its "I understand"
    /// toggle lives here, so switching the language on that screen neither resets the toggle nor re-presents it.
    var showIntro = false
    var introAcknowledged = false
    /// b10: page the welcome opens on (0 = first of three). UI tests start on the last page (notices + start
    /// buttons, as before b10) unless launched with -CA_WELCOME; Settings → 使用指南 replays from page 0.
    var introStartPage = (AppModel.isUITest && !ProcessInfo.processInfo.arguments.contains("-CA_WELCOME")) ? 2 : 0
    /// b10: unified 添加病历 sheet, the patient it was opened for (nil = decide after import) and the running import.
    var showAddRecords = false
    /// b10: new-project form (opened from the welcome as well as from the project list).
    var showNewProject = false
    var addRecordsPatientId: String?
    var importRun: ImportRun?
    /// b10: the 上手清单 card is hidden for this project set (Settings → 使用指南 shows it again).
    var checklistHidden: Bool {
        get { _ = checklistRevision; return UserDefaults.standard.bool(forKey: "ca.checklist.hidden") }
        set { UserDefaults.standard.set(newValue, forKey: "ca.checklist.hidden"); checklistRevision += 1 }
    }
    var checklistRevision = 0
    var errorMessage: String?
    /// b11: the undo bar (review decision or confirmed delete), items hidden while their delete waits, the item the
    /// global search opens once its section is shown, and the last export for the 下一步 board.
    var undoOffer: UndoOffer?
    var pendingDeleteIds: Set<String> = []
    var pendingDetail: DetailSelection?
    var lastExport: (at: Date, changedSince: Bool)?
    /// b13: backup / restore sheets (presented from CohortAtlasApp so they also work on the startup-failure screen and
    /// the welcome), bumped when a backup was made, and the result of the launch's orphan-file sweep.
    var showBackup = false
    var showRestore = false
    var backupRevision = 0
    var lastOrphanSweep: (deleted: Int, failed: Int)?

    /// Who reviews (stored locally; written into the audit log). Defaults to the device owner placeholder.
    var reviewer: String {
        get { UserDefaults.standard.string(forKey: "ca.reviewer") ?? L("reviewer.default") }
        set { UserDefaults.standard.set(newValue, forKey: "ca.reviewer") }
    }

    var hasSeenIntro: Bool {
        get { UserDefaults.standard.bool(forKey: "ca.introSeen") }
        set { UserDefaults.standard.set(newValue, forKey: "ca.introSeen") }
    }

    /// UI tests: fresh in-memory database and first-run screen on every launch (launch argument -CA_UITEST).
    nonisolated static let isUITest = ProcessInfo.processInfo.arguments.contains("-CA_UITEST")
    /// b7 UI tests: value after a launch argument (e.g. -CA_UITEST_FIXTURE viewer).
    nonisolated static func launchValue(_ flag: String) -> String? {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: flag), i + 1 < a.count else { return nil }
        return a[i + 1]
    }

    // MARK: P2 department space
    /// This device's identity (Keychain, this device only).
    @ObservationIgnored private(set) var device: DeviceIdentity = DeviceKeychain.identity()
    @ObservationIgnored let files: DirectoryFileStore = AppFileStore.make()
    @ObservationIgnored private var nearbyService: NearbySyncService?
    /// Nearby auto-sync (Multipeer Connectivity), started while the app is in the foreground.
    var nearby: NearbySyncService {
        if let n = nearbyService { return n }
        let n = NearbySyncService(model: self)
        nearbyService = n
        return n
    }
    /// Bumped after any sync change so space screens reload.
    var syncRevision = 0
    /// b12: bumped after any change of the identity table (screens that show 已登记 / suggestions reload).
    var identityRevision = 0
    /// Invite code opened from a QR / link (oioicohortatlas://join?c=…), shown in the join sheet.
    var pendingInviteCode: String?
    /// b7: summary of the last package imported (AirDrop / Files / opened document), shown on the 协作 page.
    var lastImport: SyncImportSummary?
    /// b7 UI test (-CA_UITEST_FIXTURE syncfile): the package file waiting to be opened.
    var uiTestFixtureURL: URL?

    init() {
        StoryMode.prepare()
        // b16: an import that was interrupted (app killed while unpacking) leaves no unpacked records behind.
        ArchiveExpander.sweep()
        if Self.isUITest {
            // b22 relaunch test (-CA_B22_DISKDB): a database on disk that outlives the process.
            repository = try? CohortRepository(B22Fixture.keepsJournal ? B22Fixture.diskDatabase() : AppDatabase.inMemory())
            startupError = nil
            UserDefaults.standard.set(false, forKey: "ca.introSeen")
            reloadProjects()
            B22MainProbe.shared.start()
            if let fixture = Self.launchValue("-CA_UITEST_FIXTURE") { installUITestFixture(fixture) }
            // b13 UI test: the startup-failure screen as a real start would show it.
            if Self.launchValue("-CA_B13_SCREEN") == "startup" {
                startupError = "SQLiteError(26): file is not a database — UI test (synthetic)"
            }
            if let s = Self.launchValue("-CA_SECTION").flatMap(ProjectSection.init(rawValue:)) { section = s }
            // b30 UI test (-CA_INVITE legacy): an existing library (the demo project) → no invite page.
            if InviteConfig.uiTestScenario == "legacy" { _ = try? repository?.installDemo(actor: "uitest"); reloadProjects() }
            // b31 UI tests (-CA_STORE …): an existing library (legacy), or a demo project to try the locked state on.
            if let s = LicenceConfig.uiTestScenario, s != "new" && s != "pending" && s != "department" {
                _ = try? repository?.installDemo(actor: "uitest"); reloadProjects()
                select(projects.first?.id)
                if s != "legacy" { section = .today }
            }
            InviteGate.shared.launch(hasExistingData: !projects.isEmpty, hasSeenIntro: hasSeenIntro); LicenceManager.shared.launch(hasExistingData: !projects.isEmpty, hasSeenIntro: hasSeenIntro)
            return
        }
        openDatabase()
        reloadProjects()
        if let first = projects.first { select(first.id) }
        if repository != nil { afterLaunchMaintenance() }
        // b30: decided only with the library open (a start that failed decides on retryOpen).
        if repository != nil { InviteGate.shared.launch(hasExistingData: !projects.isEmpty, hasSeenIntro: hasSeenIntro); LicenceManager.shared.launch(hasExistingData: !projects.isEmpty, hasSeenIntro: hasSeenIntro) }
    }

    /// Open the research database (b13: a snapshot is kept first when migrations are pending). On failure the app shows
    /// StartupFailureView instead of an empty library.
    func openDatabase() {
        do {
            let url = try StorageLocation.databaseURL()
            let snaps = try StorageLocation.root().appendingPathComponent("Snapshots", isDirectory: true)
            try? StorageLocation.prepare(snaps)
            let (db, snap) = try AppDatabase.openWithSnapshot(at: url, snapshotDirectory: snaps)
            repository = CohortRepository(db)
            StorageLocation.protect(url)
            migrationSnapshot = snap
            startupError = nil
            startupWhileLocked = false
            try? repository?.bindDevice(device)      // b7: spaces joined before b7 learn this device's id
        } catch {
            repository = nil
            startupError = String(describing: error)
            startupWhileLocked = !UIApplication.shared.isProtectedDataAvailable
        }
    }

    /// b13 (P0-2): try again (button, or by itself when the device is unlocked).
    func retryOpen() {
        openDatabase()
        reloadProjects()
        select(projects.first?.id)
        if repository != nil { afterLaunchMaintenance() }
        if repository != nil { InviteGate.shared.launch(hasExistingData: !projects.isEmpty, hasSeenIntro: hasSeenIntro); LicenceManager.shared.launch(hasExistingData: !projects.isEmpty, hasSeenIntro: hasSeenIntro) }
    }

    /// b13 (P0-1 restore): close the database so its files can be replaced.
    func closeDatabase() {
        finishUndoWindow()
        nearbyService?.stop()
        try? repository?.db.writer.close()
        repository = nil
        snapshot = nil
        projects = []
    }

    /// b13 (P0-1): this device takes over the department-space identity of the device a backup came from (换机迁移).
    func adoptDeviceIdentity(_ id: DeviceIdentity) {
        DeviceKeychain.replace(id)
        device = id
    }


    /// In-memory model for previews and UI tests.
    init(preview: Bool) {
        repository = try? CohortRepository(AppDatabase.inMemory())
        startupError = nil
        if preview { _ = try? repository?.installDemo(actor: "preview") }
        reloadProjects()
        if let first = projects.first { select(first.id) }
    }

    var project: Project? { snapshot?.project }

    /// New project from a library template (bundled or stored): fields with their Field IDs, rules, QC, synonyms.
    @discardableResult
    func createProject(from t: ProjectTemplate, name: String, centerCode: String, ethics: String, policy: DateShiftPolicy) -> Project {
        let p = Project(name: name.trimmingCharacters(in: .whitespaces), ethicsApprovalRef: ethics,
                        centerCode: centerCode.trimmingCharacters(in: .whitespaces).uppercased(), templateKey: t.id, dateShiftPolicy: policy)
        let inst = t.instantiate(projectId: p.id)
        perform({ repo in
            try repo.createProject(p, fields: inst.fields, rules: inst.rules, qc: inst.qc, actor: reviewer)
            for e in t.synonyms { try? repo.saveSynonym(SynonymEntry(kind: e.kind, term: e.term, target: e.target, note: e.note)) }
        }, toast: L("project.created"))
        select(p.id)
        section = .overview
        return p
    }

    // MARK: sync helpers

    var space: SyncSpace? { project.flatMap { try? repository?.space(projectId: $0.id) } }

    func spaceInfo(_ spaceId: String) -> SpaceInfo? { try? repository?.spaceInfo(spaceId: spaceId, me: device) }

    /// Import a sealed package (AirDrop / Files / opened document). Returns the summary, or nil on error.
    @discardableResult
    func importSyncPackage(_ data: Data) -> SyncImportSummary? {
        guard let repo = repository else { return nil }
        do {
            let s = try repo.importPackage(data, me: device, files: files)
            if let pid = s.projectId { _ = try? repo.runDerivations(projectId: pid, actor: "rule") }
            reloadProjects()
            if selectedProjectId == nil || s.projectId == selectedProjectId { select(s.projectId ?? selectedProjectId) } else { reload() }
            syncRevision += 1
            toast = s.alreadyImported ? L("sync.import.already") : LF("sync.import.done", s.authorName, s.changed, s.files, s.conflicts)
            lastImport = s
            // b12: on an identity-admin device, records members uploaded are linked as soon as they arrive.
            if !s.alreadyImported, s.projectId == selectedProjectId, isIdentityAdmin { LinkageService.resolveInbox(model: self) }
            return s
        } catch {
            errorMessage = SyncText.error(error)
            return nil
        }
    }

    func importSyncPackage(url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else { errorMessage = L("sync.error.unreadable"); return }
        importSyncPackage(data)
    }

    /// A link opened from outside: a join QR (oioicohortatlas://join?c=…) or a .cohortsync package.
    func open(url: URL) {
        if url.scheme == QRCode.joinScheme { pendingInviteCode = QRCode.inviteCode(from: url.absoluteString); return }
        // b16: a .zip / PDF / image handed over by another app goes into 添加病历 of the selected project.
        let ext = url.pathExtension.lowercased()
        if url.isFileURL, ext == "zip" || ext == "pdf" || ["jpg", "jpeg", "png", "heic", "heif", "tif", "tiff"].contains(ext) {
            guard project != nil, !readOnly else { errorMessage = L("addRecords.open.noProject"); return }
            addRecordsPatientId = nil
            RecordImport.begin(urls: [url], model: self, patientId: nil)
            return
        }
        if url.pathExtension == SealedPackage.fileExtension {
            importSyncPackage(url: url)
            // b7: show where it landed (the space page with the import summary).
            if lastImport != nil { section = .sharing }
        }
    }

    func reloadProjects() {
        projects = (try? repository?.projects()) ?? []
    }

    func select(_ projectId: String?) {
        if projectId != selectedProjectId { inboxFilter = nil; inboxAnchors = [:] }
        selectedProjectId = projectId
        reload()
        autoEnableIdentityIfOwner()   // b19 (proposal C)
        if projectId != nil { extraction.recover(model: self) }   // b22 (P6): the queue after a force quit
    }

    func reload() {
        B22MainProbe.shared.time("reload") { reloadNow() }
    }

    private func reloadNow() {
        guard let repo = repository, let id = selectedProjectId else {
            dataRevision &+= 1
            snapshot = nil; access = .local; workQueue = .empty; activity = []; return
        }
        do {
            // b29: a patient whose delete waits in its undo window is left out everywhere at once (list, 待处理, badge, 一键抽取).
            let s = try B22MainProbe.shared.time("reload.snapshot") { try repo.snapshot(projectId: id) }.hidingPatients(pendingDeleteIds)
            dataRevision &+= 1
            snapshot = s
            access = (try? repo.access(projectId: id)) ?? .local
            labDictionary = (try? repo.labDictionary()) ?? .builtIn
            lastExport = try? repo.lastExport(projectId: id)
            let unextracted = Set(s.documents.filter { $0.extractedAt == nil }.compactMap(\.patientId))
            var factHints: [String: Set<String>] = [:]
            for f in s.fields { if let item = f.labItemId { factHints[f.key] = Set(s.labs.filter { $0.itemId == item }.map(\.patientId)) } }
            // Deprecated fields keep their data but are not asked for any more.
            missingStats = B22MainProbe.shared.time("reload.missing") { MissingAnalysis.analyze(fields: s.fields.filter { !$0.isDeprecated }, patients: s.patients, values: s.values,
                                                   fillableHints: unextracted, factHints: factHints) }
            qcIssues = B22MainProbe.shared.time("reload.qc") { QCEngine.run(fields: s.fields, values: s.values, labs: s.labs, config: s.settings.qc, dictionary: labDictionary,
                                    events: s.events, documents: s.documents, encounters: s.encounters, transfers: s.transfers,
                                    observations: s.observations, patients: s.patients) }
            // b15: one queue, recomputed with every reload (a save, an import, a sync), so 今天 / 待处理 / the badge agree.
            let conflicts = (try? repo.workConflicts(projectId: id)) ?? []
            workQueue = B22MainProbe.shared.time("reload.workQueue") { WorkQueue.build(fields: s.fields, patients: s.patients, values: s.values, labs: s.labs, events: s.events,
                                        observations: s.observations, qc: qcIssues, missing: missingStats, conflicts: conflicts,
                                        hidden: rowsOfPendingRecordDeletes(s), rules: s.rules) }
            activity = (try? repo.projectActivity(projectId: id)) ?? []
            dataRevision &+= 1
        } catch {
            dataRevision &+= 1
            snapshot = nil
            errorMessage = AppErrorText.message(error)
        }
    }

    /// Run a repository action, then reload. Errors surface as an alert.
    func perform(_ action: (CohortRepository) throws -> Void, toast: String? = nil) {
        guard let repo = repository else { return }
        do {
            try B22MainProbe.shared.time("perform.action") { try action(repo) }
            reload()
            reloadProjects()
            if let t = toast { self.toast = t }
        } catch {
            errorMessage = AppErrorText.message(error)
        }
    }

    // MARK: convenience lookups

    /// b26: by index (SnapshotLookup), the first match as before.
    func patient(_ id: String) -> Patient? {
        guard let s = snapshot else { return nil }
        if let i = lookup?.patients[id], s.patients.indices.contains(i), s.patients[i].id == id { return s.patients[i] }
        return s.patients.first { $0.id == id }
    }
    /// b11: a field or document whose delete is waiting in the undo window is treated as gone.
    func field(_ key: String) -> FieldDefinition? {
        guard let s = snapshot else { return nil }
        // b26: the indexed first field with this key; a pending delete (or a stale index) falls back to the scan.
        if let i = lookup?.fields[key], s.fields.indices.contains(i), s.fields[i].key == key, !pendingDeleteIds.contains(s.fields[i].id) {
            return s.fields[i]
        }
        return s.fields.first { $0.key == key && !pendingDeleteIds.contains($0.id) }
    }
    func document(_ id: String?) -> Document? { id.flatMap { i in snapshot?.documents.first { $0.id == i && !pendingDeleteIds.contains($0.id) } } }
    /// Projects shown in the list (one being deleted is hidden during its undo window).
    var visibleProjects: [Project] { projects.filter { !pendingDeleteIds.contains($0.id) } }
    func values(patientId: String) -> [FieldValue] { snapshot?.values.filter { $0.patientId == patientId } ?? [] }

    /// Admissions → ward stays → facts for one patient, from the loaded snapshot.
    func timeline(patientId: String) -> PatientTimeline? {
        guard let s = snapshot else { return nil }
        let hidden = pendingDeleteIds.union(rowsOfPendingRecordDeletes(s))   // b28: and what a hidden record holds
        return PatientTimeline.build(patientId: patientId, encounters: s.encounters.filter { !hidden.contains($0.id) },
                                     transfers: s.transfers.filter { !hidden.contains($0.id) }, labs: s.labs.filter { !hidden.contains($0.id) },
                                     events: s.events.filter { !hidden.contains($0.id) }, documents: s.documents.filter { !hidden.contains($0.id) },
                                     observations: s.observations.filter { !hidden.contains($0.id) })
    }

    /// App version recorded on frozen versions and exports.
    var appVersion: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "" }

    /// Display name of a reviewer id ("rv-…"), falling back to the stored text for older rows.
    func reviewerName(_ id: String?) -> String? { snapshot?.reviewerName(id) ?? id }

    /// Item name (lab or observation) in the in-app language.
    func itemName(_ id: Int?) -> String {
        guard let id, let item = labDictionary.item(id: id) else { return id.map { "#\($0)" } ?? "—" }
        return AppLanguage.shared.code.hasPrefix("zh") ? item.nameZh : item.name
    }

    var pendingLabs: [LabResult] {
        (snapshot?.labs ?? []).filter { $0.reviewStatus == .pending }.sorted { $0.confidence < $1.confidence }
    }

    var pendingEvents: [ClinicalEvent] {
        (snapshot?.events ?? []).filter { $0.reviewStatus == .pending }.sorted { $0.confidence < $1.confidence }
    }

    /// Completeness over required + conditional fields (baseline).
    var completeness: Double {
        let stats = missingStats.filter { $0.requirement == .required || $0.requirement == .conditional }
        let total = stats.reduce(0) { $0 + $1.patients }
        guard total > 0 else { return 0 }
        return Double(stats.reduce(0) { $0 + $1.present + $1.coded.values.reduce(0, +) }) / Double(total)
    }
}
