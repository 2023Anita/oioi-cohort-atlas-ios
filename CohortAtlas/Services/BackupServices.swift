// OiOi Cohort Atlas · b13 app services:
//  • PDFRedactor (P0-4): the copy of a PDF that leaves this device in a department package. Every page is rendered to
//    an image; each line whose text the de-identifier changes (name, ID, admission number, phone, address … labelled
//    with or without a colon) is covered by a black box; the pages are written again as images only — no text layer,
//    so nothing under the boxes can be selected or copied. The original never leaves the uploading device except
//    sealed to the space owner (identity admin).
//  • BackupCodeStore (P0-1): the backup recovery code of this device in the Keychain (this device only), so later
//    backups use the code the person wrote down when the first backup was made.
//  • LibraryBackupRunner (P0-1): makes the encrypted .cohortbackup off the main thread and restores one.

import Foundation
import PDFKit
import UIKit
import Security
import CohortCore
import CohortStore

enum PDFRedactor {
    /// Long side of each rendered page in pixels (readable small print, moderate size).
    static let longSide: CGFloat = 2000

    struct RenderedPage {
        let image: UIImage
        let size: CGSize
        let boxes: [SourceBox]
    }

    /// Lines on a page that carry an identifier (normalised boxes, origin top-left), or nil when one cannot be located.
    static func identifierBoxes(_ lines: [TextLine]) -> [SourceBox]? {
        var out: [SourceBox] = []
        for l in lines where Deidentifier.scrub(l.text).replacements > 0 {
            guard let b = l.box else { return nil }
            out.append(b)
        }
        return out
    }

    static func renderPage(_ page: PDFPage, index: Int) -> RenderedPage? {
        let b = page.bounds(for: .mediaBox)
        guard b.width > 0, b.height > 0 else { return nil }
        let scale = longSide / max(b.width, b.height)
        let image = page.thumbnail(of: CGSize(width: b.width * scale, height: b.height * scale), for: .mediaBox)
        guard let cg = image.cgImage else { return nil }
        var lines = DocumentPipeline.textLayerLines(page, index: index)
        if lines.map(\.text).joined().count < DocumentPipeline.minTextLayerChars {
            guard let ocr = try? OCRService.recognize(cg, page: index) else { return nil }
            lines = ocr
        }
        guard let boxes = identifierBoxes(lines) else { return nil }
        return RenderedPage(image: image, size: b.size, boxes: boxes)
    }

    /// The redacted copy, or nil when it cannot be made (the file is then withheld from the package).
    static func redact(_ data: Data) -> Data? {
        guard let pdf = PDFDocument(data: data), pdf.pageCount > 0 else { return nil }
        var pages: [RenderedPage] = []
        for i in 0..<pdf.pageCount {
            guard let page = pdf.page(at: i), let r = renderPage(page, index: i + 1) else { return nil }
            pages.append(r)
        }
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842))
        return renderer.pdfData { ctx in
            for p in pages {
                let rect = CGRect(origin: .zero, size: p.size)
                ctx.beginPage(withBounds: rect, pageInfo: [:])
                p.image.draw(in: rect)
                ctx.cgContext.setFillColor(UIColor.black.cgColor)
                for bx in p.boxes {
                    let r = CGRect(x: CGFloat(bx.x) * p.size.width, y: CGFloat(bx.y) * p.size.height,
                                   width: CGFloat(bx.width) * p.size.width, height: CGFloat(bx.height) * p.size.height)
                    ctx.cgContext.fill(r.insetBy(dx: -4, dy: -3))
                }
            }
        }
    }

    /// A stored file is a redacted copy received from another member.
    static func isRedactedCopy(_ doc: Document) -> Bool { doc.storedPath.hasSuffix(DirectoryFileStore.redactedSuffix) }
}

enum BackupCodeStore {
    static let service = "com.oioiacademy.cohortatlas.backup"
    /// UI tests: kept in memory only.
    nonisolated(unsafe) static var testCode: String?

    static func read() -> String? {
        if AppModel.isUITest { return testCode }
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: "code", kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    static func write(_ code: String) {
        if AppModel.isUITest { testCode = code; return }
        delete()
        let add: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                  kSecAttrAccount as String: "code", kSecValueData as String: Data(code.utf8),
                                  kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                                  kSecAttrSynchronizable as String: false]
        SecItemAdd(add as CFDictionary, nil)
    }

    static func delete() {
        if AppModel.isUITest { testCode = nil; return }
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: "code"]
        SecItemDelete(q as CFDictionary)
    }
}

enum LibraryBackupRunner {
    /// File name of a new backup: CohortAtlas-backup-2026-12-14-0930.cohortbackup.
    static func fileName(_ now: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd-HHmm"
        return "CohortAtlas-backup-\(f.string(from: now)).\(LibraryBackup.fileExtension)"
    }

    /// Make the backup (off the main thread). The device identity goes in so a new phone can take over this device's
    /// place in department spaces (换机迁移).
    static func make(database: AppDatabase, code: String, device: DeviceIdentity, appVersion: String) async throws -> (URL, BackupManifest) {
        let root = try StorageLocation.root()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("backup", isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(fileName())
        let identity = try JSONEncoder().encode(device)
        let deviceName = await MainActor.run { UIDevice.current.name }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("backup-work-\(NewID.make())", isDirectory: true)
        let m = try await Task.detached(priority: .userInitiated) {
            try LibraryBackupService.make(database: database, root: root, to: url, code: code, appVersion: appVersion, deviceName: deviceName,
                                          extras: [(LibraryBackup.deviceIdentityEntry, identity)], workDirectory: work)
        }.value
        return (url, m)
    }
}

extension AppModel {
    /// P0-1 restore: check the backup with its code, unseal it into a staging folder, then replace the library (the
    /// current one moves to PreRestore-<time>) and open it. `adoptIdentity` = take over the backed-up device's place
    /// in department spaces (换机迁移; the old device should no longer sync).
    func restoreLibrary(from url: URL, code: String, adoptIdentity: Bool) async throws -> BackupManifest {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let root = try StorageLocation.root()
        let staging = root.appendingPathComponent("RestoreStaging", isDirectory: true)
        // Copy the picked file first (a security-scoped file may go away while we read it).
        let local = FileManager.default.temporaryDirectory.appendingPathComponent("restore-\(NewID.make()).\(LibraryBackup.fileExtension)")
        try? FileManager.default.removeItem(at: local)
        try FileManager.default.copyItem(at: url, to: local)
        defer { try? FileManager.default.removeItem(at: local) }
        let manifest = try await Task.detached(priority: .userInitiated) {
            try LibraryRestore.stage(backup: local, code: code, staging: staging)
        }.value
        closeDatabase()
        do {
            try LibraryRestore.swapIn(staging: staging, root: root)
        } catch {
            try? FileManager.default.removeItem(at: staging)
            openDatabase(); reloadProjects(); select(projects.first?.id)
            throw error
        }
        if adoptIdentity, let data = LibraryRestore.meta(LibraryBackup.deviceIdentityEntry, staging: staging),
           let id = try? JSONDecoder().decode(DeviceIdentity.self, from: data) {
            adoptDeviceIdentity(id)
        }
        try? FileManager.default.removeItem(at: staging)
        openDatabase()
        reloadProjects()
        select(projects.first?.id)
        hasSeenIntro = true
        showIntro = false
        InviteGate.shared.noteRestored(hasData: !projects.isEmpty)   // b30: 换机 from the invite page
        lastBackupAt = manifest.createdAt
        return manifest
    }

    /// P0-1: make a backup now with this device's backup code.
    func makeBackup(code: String) async throws -> (URL, BackupManifest) {
        guard let db = repository?.db else { throw LibraryRestore.RestoreError.noDatabase }
        busy = L("backup.making")
        defer { busy = nil }
        let r = try await LibraryBackupRunner.make(database: db, code: code, device: device, appVersion: appVersion)
        lastBackupAt = r.1.createdAt
        return r
    }
}
