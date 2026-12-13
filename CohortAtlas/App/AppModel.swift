// OiOi Cohort Atlas · app state. One repository (GRDB, on the device only), the selected project and its
// snapshot. Every mutation goes through the repository (audited) and then reloads the snapshot; at P0 scale
// (hundreds of patients, tens of thousands of values) a full reload is a few milliseconds.

import Foundation
import Observation
import SwiftUI
import CohortCore
import CohortStore

enum ProjectSection: String, CaseIterable, Identifiable, Hashable {
    case overview, patients, fields, missing, documents, review, qc, versions, export, evaluation, sharing
    var id: String { rawValue }
    /// Sections that are one page (no list → detail).
    var isPage: Bool { self == .overview || self == .versions || self == .export || self == .evaluation || self == .sharing }
    var symbol: String {
        switch self {
        case .overview: "square.grid.2x2"
        case .patients: "person.2"
        case .fields: "list.bullet.rectangle"
        case .missing: "chart.bar.xaxis"
        case .documents: "doc.text"
        case .review: "checkmark.rectangle.stack"
        case .qc: "exclamationmark.shield"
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
    let repository: CohortRepository?
    let startupError: String?

    var projects: [Project] = []
    var selectedProjectId: String?
    var section: ProjectSection? = .overview
    var snapshot: ProjectSnapshot?
    var qcIssues: [QCIssue] = []
    var missingStats: [FieldMissingStat] = []
    var labDictionary: LabDictionary = .builtIn
    var busy: String?
    var toast: String?
    /// Settings sheet; lives here so it survives the RootView rebuild on a language switch.
    var showSettings = false
    /// First-run notice: presented from CohortAtlasApp outside the language-keyed rebuild, and its "I understand"
    /// toggle lives here, so switching the language on that screen neither resets the toggle nor re-presents it.
    var showIntro = false
    var introAcknowledged = false
    var errorMessage: String?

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

    // MARK: P2 department space
    /// This device's identity (Keychain, this device only).
    @ObservationIgnored let device: DeviceIdentity = DeviceKeychain.identity()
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
    /// Invite code opened from a QR / link (oioicohortatlas://join?c=…), shown in the join sheet.
    var pendingInviteCode: String?

    init() {
        if Self.isUITest {
            repository = try? CohortRepository(AppDatabase.inMemory())
            startupError = nil
            UserDefaults.standard.set(false, forKey: "ca.introSeen")
            reloadProjects()
            return
        }
        do {
            let url = try StorageLocation.databaseURL()
            repository = CohortRepository(try AppDatabase.open(at: url))
            StorageLocation.protect(url)
            startupError = nil
        } catch {
            repository = nil
            startupError = String(describing: error)
        }
        reloadProjects()
        if let first = projects.first { select(first.id) }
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
        if url.pathExtension == SealedPackage.fileExtension { importSyncPackage(url: url) }
    }

    func reloadProjects() {
        projects = (try? repository?.projects()) ?? []
    }

    func select(_ projectId: String?) {
        selectedProjectId = projectId
        reload()
    }

    func reload() {
        guard let repo = repository, let id = selectedProjectId else { snapshot = nil; return }
        do {
            let s = try repo.snapshot(projectId: id)
            snapshot = s
            labDictionary = (try? repo.labDictionary()) ?? .builtIn
            let unextracted = Set(s.documents.filter { $0.extractedAt == nil }.compactMap(\.patientId))
            var factHints: [String: Set<String>] = [:]
            for f in s.fields { if let item = f.labItemId { factHints[f.key] = Set(s.labs.filter { $0.itemId == item }.map(\.patientId)) } }
            // Deprecated fields keep their data but are not asked for any more.
            missingStats = MissingAnalysis.analyze(fields: s.fields.filter { !$0.isDeprecated }, patients: s.patients, values: s.values,
                                                   fillableHints: unextracted, factHints: factHints)
            qcIssues = QCEngine.run(fields: s.fields, values: s.values, labs: s.labs, config: s.settings.qc, dictionary: labDictionary,
                                    events: s.events, documents: s.documents, encounters: s.encounters, transfers: s.transfers,
                                    observations: s.observations, patients: s.patients)
        } catch {
            snapshot = nil
            errorMessage = error.localizedDescription
        }
    }

    /// Run a repository action, then reload. Errors surface as an alert.
    func perform(_ action: (CohortRepository) throws -> Void, toast: String? = nil) {
        guard let repo = repository else { return }
        do {
            try action(repo)
            reload()
            reloadProjects()
            if let t = toast { self.toast = t }
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        }
    }

    // MARK: convenience lookups

    func patient(_ id: String) -> Patient? { snapshot?.patients.first { $0.id == id } }
    func field(_ key: String) -> FieldDefinition? { snapshot?.fields.first { $0.key == key } }
    func document(_ id: String?) -> Document? { id.flatMap { i in snapshot?.documents.first { $0.id == i } } }
    func values(patientId: String) -> [FieldValue] { snapshot?.values.filter { $0.patientId == patientId } ?? [] }

    /// Admissions → ward stays → facts for one patient, from the loaded snapshot.
    func timeline(patientId: String) -> PatientTimeline? {
        guard let s = snapshot else { return nil }
        return PatientTimeline.build(patientId: patientId, encounters: s.encounters, transfers: s.transfers, labs: s.labs,
                                     events: s.events, documents: s.documents, observations: s.observations)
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
