// OiOi Cohort Atlas · P2 department space crypto (end-to-end; no server, no iCloud).
//   • Each device: an Ed25519 signing key (authorship of packages, roster records, handshake) and an X25519
//     key-agreement key (receives a new space key when the owner rotates it after removing a member).
//   • Each space: a 256-bit symmetric key per epoch. Packages are sealed with ChaCha20-Poly1305 under a key
//     derived (HKDF-SHA256) from the space key and the package id; the clear header is bound as AAD and the
//     whole package is signed by the author device.
//   • Invite codes carry the space key (they ARE the secret — share them like a password) plus an
//     owner-signed invite token (role, expiry, use limit) that other members verify.
// CryptoKit on Apple platforms, swift-crypto (same API) on Linux for the core tests.

import Foundation
#if canImport(CryptoKit)
import CryptoKit
public typealias SyncSHA256 = CryptoKit.SHA256
#else
import Crypto
public typealias SyncSHA256 = Crypto.SHA256
#endif

public enum SyncCryptoError: Error, Equatable, Sendable {
    case badKey, badSignature, decryptFailed, badInvite, inviteExpired, wrongSpace, notWrappedForThisDevice
}

public enum SyncCrypto {
    public static func randomKey() -> Data { SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) } }

    public static func randomBytes(_ n: Int) -> Data {
        var g = SystemRandomNumberGenerator()
        return Data((0..<n).map { _ in UInt8.random(in: 0...255, using: &g) })
    }

    /// Fast SHA-256 hex (CryptoKit) — record hashes are computed for every synced row on each scan.
    public static func sha256Hex(_ data: Data) -> String {
        SyncSHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func derive(_ key: Data, info: String, salt: String = "oioi-cohort-atlas/sync/v1") -> SymmetricKey {
        HKDF<SyncSHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: key), salt: Data(salt.utf8),
                                   info: Data(info.utf8), outputByteCount: 32)
    }

    // MARK: symmetric

    /// ChaCha20-Poly1305 (nonce ‖ ciphertext ‖ tag), key derived from the space key for this purpose.
    public static func seal(_ plain: Data, spaceKey: Data, purpose: String, aad: Data) throws -> Data {
        let box = try ChaChaPoly.seal(plain, using: derive(spaceKey, info: purpose), authenticating: aad)
        return box.combined
    }

    public static func open(_ sealed: Data, spaceKey: Data, purpose: String, aad: Data) throws -> Data {
        do {
            let box = try ChaChaPoly.SealedBox(combined: sealed)
            return try ChaChaPoly.open(box, using: derive(spaceKey, info: purpose), authenticating: aad)
        } catch { throw SyncCryptoError.decryptFailed }
    }

    public static func hmac(_ message: Data, spaceKey: Data, purpose: String) -> Data {
        Data(HMAC<SyncSHA256>.authenticationCode(for: message, using: derive(spaceKey, info: "hmac|" + purpose)))
    }

    public static func hmacValid(_ mac: Data, message: Data, spaceKey: Data, purpose: String) -> Bool {
        HMAC<SyncSHA256>.isValidAuthenticationCode(mac, authenticating: message, using: derive(spaceKey, info: "hmac|" + purpose))
    }

    // MARK: signatures

    public static func sign(_ message: Data, signingKey: Data) throws -> Data {
        guard let k = try? Curve25519.Signing.PrivateKey(rawRepresentation: signingKey) else { throw SyncCryptoError.badKey }
        return try k.signature(for: message)
    }

    public static func verify(_ signature: Data, message: Data, publicKey: Data) -> Bool {
        guard let k = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey) else { return false }
        return k.isValidSignature(signature, for: message)
    }

    // MARK: key wrap to one member (ephemeral X25519 → HKDF → ChaChaPoly)

    public static func wrap(_ secret: Data, toAgreementKey publicKey: Data, context: String) throws -> Data {
        guard let recipient = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: publicKey) else { throw SyncCryptoError.badKey }
        let eph = Curve25519.KeyAgreement.PrivateKey()
        let shared = try eph.sharedSecretFromKeyAgreement(with: recipient)
        let key = shared.hkdfDerivedSymmetricKey(using: SyncSHA256.self, salt: Data("oioi-wrap".utf8),
                                                 sharedInfo: Data(context.utf8), outputByteCount: 32)
        let box = try ChaChaPoly.seal(secret, using: key)
        return eph.publicKey.rawRepresentation + box.combined
    }

    public static func unwrap(_ wrapped: Data, agreementKey: Data, context: String) throws -> Data {
        guard wrapped.count > 32,
              let me = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: agreementKey),
              let eph = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: wrapped.prefix(32)) else { throw SyncCryptoError.badKey }
        do {
            let shared = try me.sharedSecretFromKeyAgreement(with: eph)
            let key = shared.hkdfDerivedSymmetricKey(using: SyncSHA256.self, salt: Data("oioi-wrap".utf8),
                                                     sharedInfo: Data(context.utf8), outputByteCount: 32)
            return try ChaChaPoly.open(ChaChaPoly.SealedBox(combined: wrapped.dropFirst(32)), using: key)
        } catch { throw SyncCryptoError.decryptFailed }
    }
}

/// This device's identity in every space (one per device). The app keeps it in the Keychain
/// (this device only); tests create one in memory.
public struct DeviceIdentity: Codable, Sendable, Hashable {
    public var deviceId: String
    public var signingKey: Data
    public var agreementKey: Data

    public init(deviceId: String = NewID.make()) {
        self.deviceId = deviceId
        signingKey = Curve25519.Signing.PrivateKey().rawRepresentation
        agreementKey = Curve25519.KeyAgreement.PrivateKey().rawRepresentation
    }

    public var signingPublicKey: Data {
        (try? Curve25519.Signing.PrivateKey(rawRepresentation: signingKey).publicKey.rawRepresentation) ?? Data()
    }
    public var agreementPublicKey: Data {
        (try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: agreementKey).publicKey.rawRepresentation) ?? Data()
    }
    public func sign(_ message: Data) throws -> Data { try SyncCrypto.sign(message, signingKey: signingKey) }
}

/// Canonical JSON (sorted keys, dates as seconds) — what is hashed and signed.
public enum CanonicalJSON {
    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .secondsSince1970
        e.dataEncodingStrategy = .base64
        return try e.encode(value)
    }
    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        d.dataDecodingStrategy = .base64
        return try d.decode(type, from: data)
    }
}

extension Data {
    public var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
    public init?(base64URL s: String) {
        var t = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while t.count % 4 != 0 { t += "=" }
        self.init(base64Encoded: t)
    }
}
