// OiOi Cohort Atlas · b13 (P0-1) encrypted whole-library backup (.cohortbackup).
// The research database and the original PDFs are excluded from iCloud / Finder backups on purpose (no PHI in
// iCloud), so a lost phone, a new phone or a failed migration needs the app's own backup. One file holds:
//   • db/cohort.sqlite   — an SQLite online-backup copy of the research database (consistent while the app runs)
//   • files/…            — the original PDFs (Files/ as stored)
//   • meta/…             — device identity (optional, for 换机迁移), app settings
// and a manifest (app / schema version, projects with their counts, every entry's size and SHA-256).
//
// Encryption reuses the b12 recovery idea: a 26-character recovery code (130 bits, Crockford base32, shown once and
// written down) → HKDF-SHA256 (random salt) → ChaCha20-Poly1305. The file alone is useless; the code alone carries
// nothing. Entries are sealed in 1 MiB chunks (each chunk's position bound as associated data), so a backup with
// thousands of PDFs is written and read as a stream, never held in memory whole.
// Not in a backup: the 身份对照表 (its own recovery file + code, never exported) and the model file (download again).
//
// Layout: "OIOICABK1" ‖ salt(16) ‖ u32 header length ‖ sealed header (JSON manifest) ‖ for each entry, its chunks:
//         u32 length ‖ sealed chunk.

import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

public struct BackupManifest: Codable, Sendable, Hashable {
    public struct ProjectSummary: Codable, Sendable, Hashable {
        public var id: String
        public var name: String
        public var patients: Int
        public var documents: Int
        public var isDemo: Bool
        public init(id: String, name: String, patients: Int, documents: Int, isDemo: Bool) {
            self.id = id; self.name = name; self.patients = patients; self.documents = documents; self.isDemo = isDemo
        }
    }
    public struct Entry: Codable, Sendable, Hashable {
        public var name: String
        public var size: Int64
        public var sha256: String
        public init(name: String, size: Int64, sha256: String) { self.name = name; self.size = size; self.sha256 = sha256 }
    }
    public var format: String = "oioi-cohort-atlas/library-backup"
    public var version: Int = 1
    public var backupId: String
    public var createdAt: Date
    public var appVersion: String
    public var schemaVersion: String
    public var deviceName: String
    public var projects: [ProjectSummary]
    public var entries: [Entry]

    public init(backupId: String = NewID.make(), createdAt: Date = Date(), appVersion: String, schemaVersion: String, deviceName: String,
                projects: [ProjectSummary], entries: [Entry] = []) {
        self.backupId = backupId; self.createdAt = createdAt; self.appVersion = appVersion; self.schemaVersion = schemaVersion
        self.deviceName = deviceName; self.projects = projects; self.entries = entries
    }

    public var fileCount: Int { entries.filter { $0.name.hasPrefix(LibraryBackup.filesPrefix) }.count }
    public var totalBytes: Int64 { entries.reduce(0) { $0 + $1.size } }
}

public enum LibraryBackupError: Error, Equatable, Sendable {
    /// Not a .cohortbackup file (or cut short before its header).
    case notABackup
    /// The recovery code is malformed or does not open this backup.
    case badCode
    /// An entry is missing, cut short or does not match its SHA-256.
    case damaged(String)
    case unsupportedVersion(Int)
}

public enum LibraryBackup {
    public static let fileExtension = "cohortbackup"
    static let magic = Data("OIOICABK1".utf8)
    static let chunkSize = 1 << 20
    public static let databaseEntry = "db/cohort.sqlite"
    public static let filesPrefix = "files/"
    public static let deviceIdentityEntry = "meta/device-identity.json"
    public static let settingsEntry = "meta/settings.json"

    /// New recovery code for backups (same form as the b12 identity-table code: 26 characters in groups of five).
    public static func makeCode() -> String { IdentityRecovery.makeCode() }

    static func key(code: String, salt: Data) throws -> SymmetricKey {
        guard let c = IdentityRecovery.normalize(code) else { throw LibraryBackupError.badCode }
        return HKDF<SyncSHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: Data(c.utf8)), salt: salt,
                                          info: Data("oioi-ca/library-backup/v1".utf8), outputByteCount: 32)
    }

    static func u32(_ n: Int) -> Data {
        let v = UInt32(n).bigEndian
        return withUnsafeBytes(of: v) { Data($0) }
    }

    static func readU32(_ d: Data) -> Int {
        d.reduce(0) { ($0 << 8) | Int($1) }
    }

    static func chunkAAD(entry: Int, chunk: Int, last: Bool) -> Data {
        magic + Data("|\(entry)|\(chunk)|\(last ? 1 : 0)".utf8)
    }

    // MARK: write

    /// Write a backup of `sources` (entry name → file on disk) to `url`. Hashes are computed in a first pass, the
    /// sealed stream is written in a second. Returns the manifest with every entry.
    @discardableResult
    public static func write(to url: URL, code: String, manifest: BackupManifest, sources: [(name: String, file: URL)]) throws -> BackupManifest {
        let salt = SyncCrypto.randomBytes(16)
        let k = try key(code: code, salt: salt)
        var m = manifest
        m.entries = try sources.map { s in
            let (size, sha) = try hashFile(s.file)
            return BackupManifest.Entry(name: s.name, size: size, sha256: sha)
        }
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let out = try FileHandle(forWritingTo: url)
        defer { try? out.close() }
        let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]; enc.dateEncodingStrategy = .secondsSince1970
        let header = try ChaChaPoly.seal(try enc.encode(m), using: k, authenticating: magic + Data("|header".utf8)).combined
        try out.write(contentsOf: magic + salt + u32(header.count) + header)
        for (i, s) in sources.enumerated() {
            let input = try FileHandle(forReadingFrom: s.file)
            defer { try? input.close() }
            var chunkIndex = 0
            var pending = try input.read(upToCount: chunkSize) ?? Data()
            repeat {
                let next = pending.count == chunkSize ? (try input.read(upToCount: chunkSize) ?? Data()) : Data()
                let last = next.isEmpty
                let sealed = try ChaChaPoly.seal(pending, using: k, authenticating: chunkAAD(entry: i, chunk: chunkIndex, last: last)).combined
                try out.write(contentsOf: u32(sealed.count) + sealed)
                chunkIndex += 1
                pending = next
                if last { break }
            } while true
        }
        return m
    }

    static func hashFile(_ url: URL) throws -> (Int64, String) {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        var hasher = SyncSHA256()
        var size: Int64 = 0
        while let d = try h.read(upToCount: chunkSize), !d.isEmpty {
            hasher.update(data: d)
            size += Int64(d.count)
        }
        return (size, hasher.finalize().map { String(format: "%02x", $0) }.joined())
    }

    // MARK: read

    struct Reader {
        let handle: FileHandle
        let key: SymmetricKey
        let manifest: BackupManifest

        func exactly(_ n: Int, _ what: String) throws -> Data {
            guard n >= 0, let d = try handle.read(upToCount: n), d.count == n else { throw LibraryBackupError.damaged(what) }
            return d
        }
    }

    static func open(_ url: URL, code: String) throws -> Reader {
        guard let h = try? FileHandle(forReadingFrom: url) else { throw LibraryBackupError.notABackup }
        guard let head = try h.read(upToCount: magic.count + 16 + 4), head.count == magic.count + 20, head.prefix(magic.count) == magic else {
            try? h.close(); throw LibraryBackupError.notABackup
        }
        let salt = head.dropFirst(magic.count).prefix(16)
        let len = readU32(head.suffix(4))
        guard len > 0, len < 64 << 20, let sealed = try h.read(upToCount: len), sealed.count == len else {
            try? h.close(); throw LibraryBackupError.notABackup
        }
        let k: SymmetricKey
        do { k = try key(code: code, salt: Data(salt)) } catch { try? h.close(); throw error }
        let plain: Data
        do {
            plain = try ChaChaPoly.open(ChaChaPoly.SealedBox(combined: sealed), using: k, authenticating: magic + Data("|header".utf8))
        } catch { try? h.close(); throw LibraryBackupError.badCode }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .secondsSince1970
        guard let m = try? dec.decode(BackupManifest.self, from: plain) else { try? h.close(); throw LibraryBackupError.damaged("manifest") }
        guard m.version <= 1 else { try? h.close(); throw LibraryBackupError.unsupportedVersion(m.version) }
        return Reader(handle: h, key: k, manifest: m)
    }

    /// The manifest only (checks the code; nothing is written).
    public static func readManifest(_ url: URL, code: String) throws -> BackupManifest {
        let r = try open(url, code: code)
        try? r.handle.close()
        return r.manifest
    }

    /// Unseal every entry into `directory` (entry names become relative paths) and check each SHA-256. Nothing outside
    /// `directory` is written; a damaged backup throws and leaves a partial folder for the caller to remove.
    @discardableResult
    public static func extract(_ url: URL, code: String, to directory: URL) throws -> BackupManifest {
        let r = try open(url, code: code)
        defer { try? r.handle.close() }
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        for (i, e) in r.manifest.entries.enumerated() {
            guard let rel = safeRelativePath(e.name) else { throw LibraryBackupError.damaged(e.name) }
            let dest = directory.appendingPathComponent(rel)
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            fm.createFile(atPath: dest.path, contents: nil)
            let out = try FileHandle(forWritingTo: dest)
            var hasher = SyncSHA256()
            var size: Int64 = 0
            var chunk = 0
            var done = false
            while !done {
                let len = readU32(try r.exactly(4, e.name))
                guard len > 0, len <= chunkSize + 64 else { try? out.close(); throw LibraryBackupError.damaged(e.name) }
                let sealed = try r.exactly(len, e.name)
                let box = try? ChaChaPoly.SealedBox(combined: sealed)
                if let box, let plain = try? ChaChaPoly.open(box, using: r.key, authenticating: chunkAAD(entry: i, chunk: chunk, last: false)) {
                    hasher.update(data: plain); size += Int64(plain.count); try out.write(contentsOf: plain)
                } else if let box, let plain = try? ChaChaPoly.open(box, using: r.key, authenticating: chunkAAD(entry: i, chunk: chunk, last: true)) {
                    hasher.update(data: plain); size += Int64(plain.count); try out.write(contentsOf: plain)
                    done = true
                } else {
                    try? out.close(); throw LibraryBackupError.damaged(e.name)
                }
                chunk += 1
            }
            try out.close()
            let sha = hasher.finalize().map { String(format: "%02x", $0) }.joined()
            guard size == e.size, sha == e.sha256 else { throw LibraryBackupError.damaged(e.name) }
        }
        return r.manifest
    }

    /// Entry name → safe relative path (no absolute paths, no "..").
    static func safeRelativePath(_ name: String) -> String? {
        let parts = name.split(separator: "/").map(String.init)
        guard !parts.isEmpty, !name.hasPrefix("/"), !parts.contains(".."), !parts.contains("."), !parts.contains(where: \.isEmpty) else { return nil }
        return parts.joined(separator: "/")
    }

    /// Days since the last backup (nil = never), for the 下一步 board.
    public static func daysSince(_ last: Date?, now: Date = Date()) -> Int? {
        guard let last else { return nil }
        return max(0, Int(now.timeIntervalSince(last) / 86_400))
    }

    /// When the 下一步 board asks for a backup: never backed up, or 7 days or more since the last one, and there is
    /// study data (non-demo projects) on the device.
    public static func reminderDue(lastBackup: Date?, hasStudyData: Bool, now: Date = Date(), everyDays: Int = 7) -> Bool {
        guard hasStudyData else { return false }
        guard let d = daysSince(lastBackup, now: now) else { return true }
        return d >= everyDays
    }
}
