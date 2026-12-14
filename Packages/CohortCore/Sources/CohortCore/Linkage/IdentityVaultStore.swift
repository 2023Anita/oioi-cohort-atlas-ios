// OiOi Cohort Atlas · b12 identity linkage — where the 身份对照表 lives.
//  • Its own file per project (Identity/<projectId>.idvault), apart from the research database: ChaCha20-Poly1305
//    under the project's file key (AAD = project id), Data Protection Complete and excluded from backups on Apple
//    platforms. Never synced, never exported.
//  • Keys in the Keychain (this device only) through `IdentityKeyStore`; the tests use an in-memory store.
//  • Recovery: a 26-character recovery code (130 bits, Crockford base32) + a recovery file sealed under a key derived
//    from that code (HKDF-SHA256, random salt). Both are needed on a new device; the file alone is useless.
//  • Destroy: file and keys deleted; nothing can link new records any more; the research database is untouched.

import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

public protocol IdentityKeyStore: Sendable {
    func read(projectId: String) -> IdentityKeys?
    func write(_ keys: IdentityKeys, projectId: String) throws
    func delete(projectId: String)
}

/// Test / preview key store (not persistent).
public final class MemoryIdentityKeyStore: IdentityKeyStore, @unchecked Sendable {
    private var keys: [String: IdentityKeys] = [:]
    private let lock = NSLock()
    public init() {}
    public func read(projectId: String) -> IdentityKeys? { lock.lock(); defer { lock.unlock() }; return keys[projectId] }
    public func write(_ k: IdentityKeys, projectId: String) throws { lock.lock(); keys[projectId] = k; lock.unlock() }
    public func delete(projectId: String) { lock.lock(); keys[projectId] = nil; lock.unlock() }
}

public enum IdentityVaultError: Error, Equatable, Sendable {
    case noVault, noKey, damaged, badRecoveryCode, wrongProject, badRecoveryFile
}

public struct IdentityVaultStore: Sendable {
    public let directory: URL
    public let keyStore: IdentityKeyStore

    public init(directory: URL, keyStore: IdentityKeyStore) {
        self.directory = directory; self.keyStore = keyStore
    }

    public func url(projectId: String) -> URL {
        directory.appendingPathComponent(String(projectId.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" }) + ".idvault")
    }

    /// The table is on this device and its key is in the Keychain.
    public func exists(projectId: String) -> Bool {
        FileManager.default.fileExists(atPath: url(projectId: projectId).path) && keyStore.read(projectId: projectId) != nil
    }

    public func keys(projectId: String) throws -> IdentityKeys {
        guard let k = keyStore.read(projectId: projectId), k.isValid else { throw IdentityVaultError.noKey }
        return k
    }

    /// Turn the table on for a project: new keys, empty table with this device as the first identity admin.
    @discardableResult
    public func create(projectId: String, owner: IdentityAdmin, settings: LinkageSettings = LinkageSettings()) throws -> IdentityVault {
        let k = IdentityKeys.generate()
        try keyStore.write(k, projectId: projectId)
        let v = IdentityVault(projectId: projectId, owner: owner, settings: settings)
        try save(v)
        return v
    }

    public func load(projectId: String) throws -> IdentityVault {
        let u = url(projectId: projectId)
        guard FileManager.default.fileExists(atPath: u.path) else { throw IdentityVaultError.noVault }
        let k = try keys(projectId: projectId)
        let sealed = try Data(contentsOf: u)
        do {
            let box = try ChaChaPoly.SealedBox(combined: sealed)
            let plain = try ChaChaPoly.open(box, using: SymmetricKey(data: k.fileKey), authenticating: Data(projectId.utf8))
            let v = try Self.decoder.decode(IdentityVault.self, from: plain)
            guard v.projectId == projectId else { throw IdentityVaultError.wrongProject }
            return v
        } catch let e as IdentityVaultError { throw e } catch { throw IdentityVaultError.damaged }
    }

    public func save(_ v: IdentityVault) throws {
        let k = try keys(projectId: v.projectId)
        let plain = try Self.encoder.encode(v)
        let box = try ChaChaPoly.seal(plain, using: SymmetricKey(data: k.fileKey), authenticating: Data(v.projectId.utf8))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let u = url(projectId: v.projectId)
        #if os(iOS) || os(visionOS)
        try box.combined.write(to: u, options: [.atomic, .completeFileProtection])
        #else
        try box.combined.write(to: u, options: [.atomic])
        #endif
        Self.protect(u)
    }

    /// Load, change, save.
    @discardableResult
    public func update(projectId: String, _ change: (inout IdentityVault) throws -> Void) throws -> IdentityVault {
        var v = try load(projectId: projectId)
        try change(&v)
        try save(v)
        return v
    }

    /// 销毁对照表: the file and the keys are gone; cannot be undone (only a recovery file + code made earlier could
    /// bring it back, which is why the app tells the person to discard those too).
    public func destroy(projectId: String) {
        try? FileManager.default.removeItem(at: url(projectId: projectId))
        keyStore.delete(projectId: projectId)
    }

    /// Data Protection Complete and no backup (iCloud / Finder) on Apple platforms.
    static func protect(_ u: URL) {
        #if canImport(Darwin)
        var u = u
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? u.setResourceValues(values)
        #if os(iOS) || os(visionOS)
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: u.path)
        #endif
        #endif
    }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]; e.dateEncodingStrategy = .secondsSince1970; return e
    }()
    static let decoder: JSONDecoder = {
        let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970; return d
    }()

    // MARK: recovery

    /// Seal the table and its keys into a recovery file for `code`. Records when the code was made.
    public func makeRecoveryFile(projectId: String, code: String, now: Date = Date()) throws -> Data {
        let v = try update(projectId: projectId) { $0.recoveryCodeCreatedAt = now }
        let payload = RecoveryPayload(vault: v, keys: try keys(projectId: projectId))
        return try IdentityRecovery.seal(try Self.encoder.encode(payload), code: code, projectId: projectId)
    }

    /// Restore on this device from a recovery file and its code; `me` is added as an identity admin when there is
    /// room (an existing admin restoring a new phone, or a designated second / third admin).
    @discardableResult
    public func restore(file: Data, code: String, projectId: String, me: IdentityAdmin?) throws -> IdentityVault {
        let plain = try IdentityRecovery.open(file, code: code, projectId: projectId)
        guard let payload = try? Self.decoder.decode(RecoveryPayload.self, from: plain), payload.keys.isValid else {
            throw IdentityVaultError.badRecoveryFile
        }
        guard payload.vault.projectId == projectId else { throw IdentityVaultError.wrongProject }
        try keyStore.write(payload.keys, projectId: projectId)
        var v = payload.vault
        if let me, !v.isAdmin(deviceId: me.deviceId), v.admins.count < IdentityVault.maxAdmins { v.admins.append(me) }
        try save(v)
        return v
    }

    struct RecoveryPayload: Codable { var vault: IdentityVault; var keys: IdentityKeys }
}

public enum IdentityRecovery {
    static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")   // Crockford base32 (no I, L, O, U)
    static let magic = Data("OIOICAID1".utf8)

    /// 26 characters (130 bits) in groups of 4/5 for writing down: "7K2Q-M9XA-…".
    public static func makeCode() -> String {
        var g = SystemRandomNumberGenerator()
        let chars = (0..<26).map { _ in alphabet[Int.random(in: 0..<alphabet.count, using: &g)] }
        var out = ""
        for (i, c) in chars.enumerated() {
            if i > 0 && i % 5 == 0 { out.append("-") }
            out.append(c)
        }
        return out
    }

    /// Canonical code: upper-case, separators and spaces removed, O→0, I/L→1 (Crockford). Nil when malformed.
    public static func normalize(_ raw: String) -> String? {
        var s = ""
        for c in raw.uppercased() {
            switch c {
            case "-", " ", "\n", "\t": continue
            case "O": s.append("0")
            case "I", "L": s.append("1")
            default: s.append(c)
            }
        }
        guard s.count == 26, s.allSatisfy({ alphabet.contains($0) }) else { return nil }
        return s
    }

    static func key(code: String, salt: Data, projectId: String) throws -> SymmetricKey {
        guard let c = normalize(code) else { throw IdentityVaultError.badRecoveryCode }
        return HKDF<SyncSHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: Data(c.utf8)), salt: salt,
                                          info: Data("oioi-ca/idvault-recovery/v1|\(projectId)".utf8), outputByteCount: 32)
    }

    static func seal(_ plain: Data, code: String, projectId: String) throws -> Data {
        let salt = SyncCrypto.randomBytes(16)
        let box = try ChaChaPoly.seal(plain, using: try key(code: code, salt: salt, projectId: projectId), authenticating: magic + Data(projectId.utf8))
        return magic + salt + box.combined
    }

    static func open(_ file: Data, code: String, projectId: String) throws -> Data {
        guard file.count > magic.count + 16, file.prefix(magic.count) == magic else { throw IdentityVaultError.badRecoveryFile }
        let salt = file.dropFirst(magic.count).prefix(16)
        let k = try key(code: code, salt: Data(salt), projectId: projectId)
        do {
            let box = try ChaChaPoly.SealedBox(combined: file.dropFirst(magic.count + 16))
            return try ChaChaPoly.open(box, using: k, authenticating: magic + Data(projectId.utf8))
        } catch { throw IdentityVaultError.badRecoveryCode }
    }
}
