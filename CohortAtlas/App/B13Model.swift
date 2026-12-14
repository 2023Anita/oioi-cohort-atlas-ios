// OiOi Cohort Atlas · b13 app state (P0 items before real patient data):
//  • P0-1 backup / restore of the whole library, "距上次备份 N 天";
//  • P0-3 device passcode check (real records only on a device with a passcode);
//  • P0-4 stored names for older documents (original names go to the identity table, nowhere else);
//  • P0-6 deleting a project deletes its files, leaves a tombstone, and a launch sweep removes orphan files.

import Foundation
import SwiftUI
import LocalAuthentication
import CohortCore
import CohortStore

extension AppModel {
    // MARK: P0-3 passcode

    /// The device has a passcode (or Face ID / Touch ID with a passcode): Data Protection actually encrypts the files.
    /// UI tests and hosted tests run on simulators without one; they count as protected unless -CA_NO_PASSCODE.
    nonisolated static var devicePasscodeSet: Bool {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-CA_NO_PASSCODE") { return false }
        if isUITest || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return true }
        var error: NSError?
        return LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: &error)
    }

    /// Real (non-demo) records may be added to the selected project. Demo projects always work.
    var mayImportRealRecords: Bool { project?.isDemo == true || Self.devicePasscodeSet }

    // MARK: P0-1 backup bookkeeping

    var lastBackupAt: Date? {
        get { _ = backupRevision; return UserDefaults.standard.object(forKey: "ca.lastBackupAt") as? Date }
        set { UserDefaults.standard.set(newValue, forKey: "ca.lastBackupAt"); backupRevision += 1 }
    }

    /// Non-demo projects exist on this device (the backup reminder only matters then).
    var hasStudyData: Bool { projects.contains { !$0.isDemo } }

    // MARK: launch maintenance

    /// After a successful open: remove orphan files (P0-6) and give older documents stored names (P0-4). Not in UI tests
    /// (their database is in memory; the files folder is the simulator's).
    func afterLaunchMaintenance() {
        guard !Self.isUITest, let repo = repository else { return }
        sweepOrphanFiles(repo)
        anonymizeLegacyFileNames(repo)
    }

    func sweepOrphanFiles(_ repo: CohortRepository) {
        guard let root = try? StorageLocation.root(),
              let referenced = try? repo.referencedFilePaths(), let hashes = try? repo.referencedDocumentHashes() else { return }
        let orphans = OrphanFiles.find(root: root, referenced: referenced, documentHashes: hashes)
        guard !orphans.isEmpty else { return }
        let r = OrphanFiles.delete(orphans)
        lastOrphanSweep = (r.deleted, r.failed)
    }

    func anonymizeLegacyFileNames(_ repo: CohortRepository) {
        guard let docs = try? repo.documentsWithOriginalNames(), !docs.isEmpty else { return }
        let originals = (try? repo.renameToStoredNames(docs, language: AppLanguage.shared.code, actor: reviewer)) ?? [:]
        // The original names go to the identity table of their project when this device holds one; else they are dropped.
        let byProject = Dictionary(grouping: docs.filter { originals[$0.id] != nil }, by: \.projectId)
        for (pid, list) in byProject where IdentityVaults.store.exists(projectId: pid) {
            _ = try? IdentityVaults.store.update(projectId: pid) { v in
                for d in list { if let n = originals[d.id] { v.rememberOriginalName(documentId: d.id, name: n) } }
            }
        }
        identityRevision += 1
        reload()
    }

    /// P0-4: remember the picked file's own name in the identity table (identity-admin device only).
    func rememberOriginalName(_ name: String, documentId: String, projectId: String) {
        guard IdentityVaults.store.exists(projectId: projectId) else { return }
        _ = try? IdentityVaults.store.update(projectId: projectId) { $0.rememberOriginalName(documentId: documentId, name: name) }
    }

    /// The original file name of a document, on an identity-admin device.
    func originalFileName(_ doc: Document) -> String? {
        _ = identityRevision
        guard IdentityVaults.store.exists(projectId: doc.projectId) else { return nil }
        return (try? IdentityVaults.store.load(projectId: doc.projectId))?.originalName(documentId: doc.id)
    }

    // MARK: P0-6 delete a project completely

    /// Delete a project: database rows (with a tombstone outside the project), its original files, cached redacted
    /// copies and its identity table on this device. Returns the tombstone.
    @discardableResult
    func deleteProjectCompletely(id: String) -> ProjectTombstone? {
        guard let repo = repository else { return nil }
        do {
            let hashes = (try? repo.snapshot(projectId: id).documents.map(\.sha256)) ?? []
            let del = try repo.deleteProject(id: id, actor: reviewer, deviceId: device.deviceId)
            let root = (try? StorageLocation.root()) ?? files.root
            let r = OrphanFiles.deleteProjectFiles(del.filePaths, root: root, hashes: hashes)
            let hadVault = IdentityVaults.store.exists(projectId: id)
            if hadVault { IdentityVaults.store.destroy(projectId: id) }
            try? repo.recordFileDestruction(tombstoneId: del.tombstone.id, deleted: r.deleted, failed: r.failed, identityTableDestroyed: hadVault)
            reload(); reloadProjects()
            identityRevision += 1
            return (try? repo.tombstones())?.first { $0.id == del.tombstone.id } ?? del.tombstone
        } catch {
            errorMessage = AppErrorText.message(error)
            return nil
        }
    }

    // MARK: P0-2 diagnostics

    /// Plain-text diagnostics for support: no patient data, no file names — only versions, sizes and the error.
    func diagnosticsText() -> String {
        let fm = FileManager.default
        var lines: [String] = []
        let info = Bundle.main.infoDictionary
        lines.append("OiOi Cohort Atlas diagnostics")
        lines.append("time_utc: \(DayMath.iso(Date()))")
        lines.append("app: \(info?["CFBundleShortVersionString"] as? String ?? "") (\(info?["CFBundleVersion"] as? String ?? ""))")
        lines.append("system: \(UIDevice.current.systemName) \(UIDevice.current.systemVersion) · \(UIDevice.current.model)")
        lines.append("schema_expected: \(AppDatabase.schemaVersion)")
        lines.append("protected_data_available: \(UIApplication.shared.isProtectedDataAvailable)")
        lines.append("device_passcode: \(Self.devicePasscodeSet)")
        lines.append("startup_error: \(startupError ?? "none")")
        if let root = try? StorageLocation.root() {
            for name in ["cohort.sqlite", "cohort.sqlite-wal", "cohort.sqlite-shm"] {
                let u = root.appendingPathComponent(name)
                let size = (try? fm.attributesOfItem(atPath: u.path)[.size] as? NSNumber)?.int64Value
                lines.append("\(name): \(size.map { "\($0) bytes" } ?? "missing")")
            }
            let files = (try? fm.contentsOfDirectory(atPath: root.appendingPathComponent("Files").path)) ?? []
            lines.append("files_folder_entries: \(files.count)")
            let snaps = (try? fm.contentsOfDirectory(atPath: root.appendingPathComponent("Snapshots").path)) ?? []
            lines.append("migration_snapshots: \(snaps.count)")
            let pre = ((try? fm.contentsOfDirectory(atPath: root.path)) ?? []).filter { $0.hasPrefix("PreRestore-") }
            lines.append("pre_restore_folders: \(pre.count)")
            if let free = try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage {
                lines.append("free_space_bytes: \(free)")
            }
        }
        lines.append("last_backup_utc: \(lastBackupAt.map { DayMath.iso($0) } ?? "never")")
        return lines.joined(separator: "\n") + "\n"
    }
}
