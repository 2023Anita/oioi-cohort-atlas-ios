// OiOi Cohort Atlas · b30 one-time invite codes (方案 A). Pure logic, tested on Linux.
//
// First launch of a NEW install shows 输入邀请码. The app sends {code, install_id} once to the invite Worker
// (server/invite), which marks the code used and returns an Ed25519-signed credential bound to the random install
// id. The app keeps the credential in the Keychain and from then on checks it offline against the public key built
// into the app — no further network. Nothing personal or medical is ever sent.
//
// Who never sees the page:
//   • the gate is not configured in this build (no server URL / public key)  → .disabled
//   • existing users: projects / patients / records already on the device, or the welcome already completed → .exempt(.legacy)
//   • members joining a department space by its invite QR (the space owner already passed the gate) → .exempt(.member)
//   • restoring an in-app library backup (换机) → .exempt(.restored)
// An exemption, once granted, is remembered (Keychain + defaults) so deleting every project later does not lock anyone out.

import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

public enum InviteExemption: String, Codable, Sendable, CaseIterable {
    case legacy, member, restored
}

public enum InviteGateState: Equatable, Sendable {
    /// No server / public key in this build: no gate at all.
    case disabled
    case exempt(InviteExemption)
    /// A credential that verifies offline for this install.
    case activated
    /// New install: 输入邀请码.
    case required

    public var blocks: Bool { self == .required }
}

/// The credential the Worker issues: base64url(payload) "." base64url(Ed25519 signature over the payload bytes).
public struct InviteCredential: Equatable, Sendable {
    public struct Payload: Codable, Equatable, Sendable {
        public var v: Int
        public var kid: String
        public var iid: String
        public var ch: String
        public var iat: Int
        /// b31: licence end (unix s) = the code's expires_at (department contract end); nil = never (App Review code).
        public var exp: Int?
    }
    public let token: String
    public let payload: Payload

    /// Verifies the signature with the key named by `kid` and that it was issued to this install. nil = not valid.
    public static func verify(_ token: String, installId: String, publicKeys: [String: Data]) -> InviteCredential? {
        let parts = token.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, let body = Data(base64URL: String(parts[0])), let sig = Data(base64URL: String(parts[1])),
              sig.count == 64, let p = try? JSONDecoder().decode(Payload.self, from: body),
              p.v == 1, p.iid == installId, let raw = publicKeys[p.kid], raw.count == 32,
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw),
              key.isValidSignature(sig, for: body)
        else { return nil }
        return InviteCredential(token: token.trimmingCharacters(in: .whitespacesAndNewlines), payload: p)
    }
}

public enum InviteGatePolicy {
    public struct Inputs: Sendable {
        public var configured: Bool
        public var installId: String
        public var publicKeys: [String: Data]
        public var storedToken: String?
        public var storedExemption: InviteExemption?
        /// Projects (hence patients / records) in the library, or a department space joined.
        public var hasExistingData: Bool
        /// The welcome (使用须知) was completed on this install before.
        public var hasSeenIntro: Bool
        public init(configured: Bool, installId: String, publicKeys: [String: Data], storedToken: String?,
                    storedExemption: InviteExemption?, hasExistingData: Bool, hasSeenIntro: Bool) {
            self.configured = configured; self.installId = installId; self.publicKeys = publicKeys
            self.storedToken = storedToken; self.storedExemption = storedExemption
            self.hasExistingData = hasExistingData; self.hasSeenIntro = hasSeenIntro
        }
    }

    /// The state, and an exemption to remember now (nil = nothing new to store).
    public static func decide(_ i: Inputs) -> (state: InviteGateState, remember: InviteExemption?) {
        // Existing users are remembered as such in every build, configured or not, so a later build with the gate
        // switched on never locks out someone who used the app before it.
        let legacyNow = i.storedExemption == nil && (i.hasExistingData || i.hasSeenIntro)
        let remember: InviteExemption? = legacyNow ? .legacy : nil
        guard i.configured else { return (.disabled, remember) }
        if let e = i.storedExemption { return (.exempt(e), nil) }
        if let t = i.storedToken, InviteCredential.verify(t, installId: i.installId, publicKeys: i.publicKeys) != nil {
            return (.activated, remember)
        }
        if legacyNow { return (.exempt(.legacy), .legacy) }
        return (.required, nil)
    }
}

/// What the invite page shows for a failed activation.
public enum InviteActivationError: Error, Equatable, Sendable {
    case network          // no connection / timeout / server unreachable
    case invalidFormat    // not OIOI-XXXX-XXXX (checked before sending)
    case invalid          // 404 code_invalid
    case used             // 409 code_used
    case expired          // 410 code_expired
    case revoked          // 410 code_revoked
    case rateLimited(retryAfter: Int)
    case server           // anything else, or a credential that does not verify

    public var key: String {
        switch self {
        case .network: "invite.error.network"
        case .invalidFormat: "invite.error.format"
        case .invalid: "invite.error.invalid"
        case .used: "invite.error.used"
        case .expired: "invite.error.expired"
        case .revoked: "invite.error.revoked"
        case .rateLimited: "invite.error.rateLimited"
        case .server: "invite.error.server"
        }
    }
}

public enum InviteCode {
    /// Same alphabet as the Worker (server/invite/src/core.js) and tools/invite_codes.py: no 0/O, 1/I/L.
    public static let alphabet = Set("23456789ABCDEFGHJKMNPQRSTUVWXYZ")

    /// "oioi xk7m-9pqr" / "XK7M9PQR" → "OIOI-XK7M-9PQR"; nil when it cannot be a code.
    public static func normalize(_ input: String) -> String? {
        var s = input.uppercased().filter { !" \t\n-_–—·.".contains($0) }
        if s.hasPrefix("OIOI") { s.removeFirst(4) }
        guard s.count == 8, s.allSatisfy({ alphabet.contains($0) }) else { return nil }
        return "OIOI-\(s.prefix(4))-\(s.suffix(4))"
    }

    /// JSON body of POST /activate.
    public static func requestBody(code: String, installId: String) -> Data {
        (try? JSONSerialization.data(withJSONObject: ["code": code, "install_id": installId], options: [.sortedKeys])) ?? Data()
    }

    /// Reads the Worker's answer. Success = a credential that verifies for this install with the built-in key.
    public static func parse(status: Int, body: Data, retryAfter: String?, installId: String,
                             publicKeys: [String: Data]) -> Result<InviteCredential, InviteActivationError> {
        let obj = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        if status == 200, obj?["ok"] as? Bool == true, let token = obj?["credential"] as? String {
            if let c = InviteCredential.verify(token, installId: installId, publicKeys: publicKeys) { return .success(c) }
            return .failure(.server)
        }
        switch (status, obj?["error"] as? String) {
        case (404, "code_invalid"): return .failure(.invalid)
        case (409, _): return .failure(.used)
        case (410, "code_expired"): return .failure(.expired)
        case (410, "code_revoked"): return .failure(.revoked)
        case (429, _): return .failure(.rateLimited(retryAfter: Int(retryAfter ?? "") ?? 600))
        default: return .failure(.server)
        }
    }
}

/// In-memory stand-in for the Worker (same rules, same credential format) for UI tests and the Linux tests:
/// the app's -CA_INVITE mode routes POST /activate here through a URLProtocol instead of the network.
public final class InviteMockServer: @unchecked Sendable {
    public struct Code: Sendable {
        public var maxUses: Int?
        public var expired = false
        public var revoked = false
        public var used = 0
        public var installs: [String: Int] = [:]
        /// b31: department contract end (unix s): signed into the credential as exp; past it no new activation.
        public var expiresAt: Int?
        public init(maxUses: Int? = 1, expired: Bool = false, revoked: Bool = false, expiresAt: Int? = nil) {
            self.maxUses = maxUses; self.expired = expired; self.revoked = revoked; self.expiresAt = expiresAt
        }
    }
    private let lock = NSLock()
    private var codes: [String: Code]
    private let key: Curve25519.Signing.PrivateKey
    public let kid: String
    public var publicKey: Data { key.publicKey.rawRepresentation }
    public var now: () -> Int = { Int(Date().timeIntervalSince1970) }

    public init(codes: [String: Code], kid: String = "k1", key: Curve25519.Signing.PrivateKey = .init()) {
        self.codes = codes; self.kid = kid; self.key = key
    }

    /// Synthetic codes used by the UI tests (B30UITests) and their screenshots.
    public static func uiTestServer() -> InviteMockServer {
        InviteMockServer(codes: [
            "OIOI-TEST-GD26": Code(),                       // fresh: activates
            "OIOI-USED-2K26": Code(maxUses: 1),             // already used by another install
            "OIOI-EXPD-2K26": Code(expired: true),
            "OIOI-RVKD-2K26": Code(revoked: true),
            "OIOI-REVW-2K26": Code(maxUses: nil),           // App Review: unlimited
            // b31: a department seat (5-seat pack, one code each) until the contract ends in a year.
            "OIOI-SEAT-2K27": Code(expiresAt: Int(Date().timeIntervalSince1970) + 365 * 86_400),
        ].reduce(into: [:]) { d, kv in
            var c = kv.value
            if kv.key == "OIOI-USED-2K26" { c.used = 1; c.installs["someone-else-000000000000"] = 0 }
            d[kv.key] = c
        })
    }

    public func handle(body: Data) -> (status: Int, body: Data) {
        func out(_ status: Int, _ o: [String: Any]) -> (Int, Data) {
            (status, (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])) ?? Data())
        }
        let o = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        guard let iid = o?["install_id"] as? String, iid.count >= 16 else { return out(400, ["ok": false, "error": "bad_request"]) }
        guard let code = (o?["code"] as? String).flatMap(InviteCode.normalize) else { return out(404, ["ok": false, "error": "code_invalid"]) }
        lock.lock(); defer { lock.unlock() }
        guard var c = codes[code] else { return out(404, ["ok": false, "error": "code_invalid"]) }
        if c.revoked { return out(410, ["ok": false, "error": "code_revoked"]) }
        let ch = SyncCrypto.sha256Hex(Data("oioi-invite/v1:\(code)".utf8))
        if let iat = c.installs[iid] { return out(200, ["ok": true, "credential": credential(iid: iid, ch: ch, iat: iat, exp: c.expiresAt), "restored": true]) }
        if c.expired || (c.expiresAt.map { $0 <= now() } ?? false) { return out(410, ["ok": false, "error": "code_expired"]) }
        if let m = c.maxUses, c.used >= m { return out(409, ["ok": false, "error": "code_used"]) }
        let iat = now()
        c.used += 1; c.installs[iid] = iat; codes[code] = c
        return out(200, ["ok": true, "credential": credential(iid: iid, ch: ch, iat: iat, exp: c.expiresAt)])
    }

    /// b31 UI tests: a credential this server "issued earlier" for an install (e.g. a department seat that has ended).
    public func issue(installId: String, code: String = "OIOI-TEST-GD26", iat: Int, exp: Int?) -> String {
        credential(iid: installId, ch: SyncCrypto.sha256Hex(Data("oioi-invite/v1:\(code)".utf8)), iat: iat, exp: exp)
    }

    private func credential(iid: String, ch: String, iat: Int, exp: Int? = nil) -> String {
        // Field order fixed to match the Worker's JSON.stringify output (not required for verification).
        let tail = exp.map { ",\"exp\":\($0)" } ?? ""
        let payload = Data("{\"v\":1,\"kid\":\"\(kid)\",\"iid\":\"\(iid)\",\"ch\":\"\(ch)\",\"iat\":\(iat)\(tail)}".utf8)
        let sig = (try? key.signature(for: payload)) ?? Data()
        return "\(payload.base64URL).\(sig.base64URL)"
    }
}
