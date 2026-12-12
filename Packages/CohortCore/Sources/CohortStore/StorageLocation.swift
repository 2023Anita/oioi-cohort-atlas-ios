// OiOi Cohort Atlas · where data lives on the device.
//   Application Support/CohortAtlas/            ← excluded from iCloud / iTunes backup (5.1.3(ii): no PHI in iCloud)
//     cohort.sqlite (+ -wal, -shm)              ← NSFileProtectionComplete
//     Files/<documentId>.<ext>                  ← original PDFs / scans, NSFileProtectionComplete
// Being excluded from backup means a lost device loses the data: the app says so and offers export.

import Foundation

public enum StorageLocation {
    public static func root(fileManager: FileManager = .default) throws -> URL {
        let base = try fileManager.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let dir = base.appendingPathComponent("CohortAtlas", isDirectory: true)
        try prepare(dir, fileManager: fileManager)
        return dir
    }

    public static func filesDirectory(fileManager: FileManager = .default) throws -> URL {
        let dir = try root(fileManager: fileManager).appendingPathComponent("Files", isDirectory: true)
        try prepare(dir, fileManager: fileManager)
        return dir
    }

    public static func databaseURL(fileManager: FileManager = .default) throws -> URL {
        try root(fileManager: fileManager).appendingPathComponent("cohort.sqlite")
    }

    /// Create the directory, set complete protection, exclude from backup.
    public static func prepare(_ dir: URL, fileManager: FileManager = .default) throws {
        if !fileManager.fileExists(atPath: dir.path) {
            try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        #if os(iOS) || os(visionOS)
        try fileManager.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: dir.path)
        #endif
        #if canImport(Darwin)
        var url = dir
        var rv = URLResourceValues()
        rv.isExcludedFromBackup = true
        try url.setResourceValues(rv)
        #endif
    }

    /// Apply protection to a file written by us (documents, exports before sharing).
    public static func protect(_ file: URL, fileManager: FileManager = .default) {
        #if os(iOS) || os(visionOS)
        try? fileManager.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: file.path)
        #endif
        #if canImport(Darwin)
        var url = file
        var rv = URLResourceValues()
        rv.isExcludedFromBackup = true
        try? url.setResourceValues(rv)
        #endif
    }
}
