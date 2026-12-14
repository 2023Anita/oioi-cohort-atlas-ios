// OiOi Cohort Atlas · P2 department space: roster, invites, change records and the sealed package format.
// A space = one hospital + department sharing one project. Roles: owner (creates the space, invites, removes
// members, rotates the key), editor (录入: adds documents, extracts, reviews, edits values) and viewer (只读).
// Roles are enforced by every receiving device: data records only count when the package author is an
// owner / editor in the roster; roster changes only count when signed by the owner (or a self-join that carries
// a valid owner-signed invite).

import Foundation

public enum SpaceRole: String, Codable, Sendable, CaseIterable, Comparable {
    case owner, editor, viewer
    public var canWrite: Bool { self != .viewer }
    private var rank: Int { switch self { case .owner: 0; case .editor: 1; case .viewer: 2 } }
    public static func < (a: SpaceRole, b: SpaceRole) -> Bool { a.rank < b.rank }
}

/// Genesis of a space, signed by the owner device. Carried in every invite so a joiner learns the owner key.
public struct SpaceGenesis: Codable, Sendable, Hashable {
    public var spaceId: String
    public var projectId: String
    public var projectName: String
    public var hospital: String
    public var department: String
    public var ownerDeviceId: String
    public var ownerSigningKey: Data
    public var createdAt: Date
    public var signature: Data

    public var signedBytes: Data {
        Data("genesis|\(spaceId)|\(projectId)|\(hospital)|\(department)|\(ownerDeviceId)|\(ownerSigningKey.base64URL)|\(Int(createdAt.timeIntervalSince1970))".utf8)
    }
    public var isValid: Bool { SyncCrypto.verify(signature, message: signedBytes, publicKey: ownerSigningKey) }

    public static func make(spaceId: String = NewID.make(), projectId: String, projectName: String, hospital: String, department: String,
                            owner: DeviceIdentity, at: Date = Date()) throws -> SpaceGenesis {
        var g = SpaceGenesis(spaceId: spaceId, projectId: projectId, projectName: projectName, hospital: hospital, department: department,
                             ownerDeviceId: owner.deviceId, ownerSigningKey: owner.signingPublicKey,
                             createdAt: Date(timeIntervalSince1970: at.timeIntervalSince1970.rounded(.down)), signature: Data())
        g.signature = try owner.sign(g.signedBytes)
        return g
    }
}

/// Owner-signed permission to join with one role until a time (and for up to `maxUses` devices).
public struct InviteToken: Codable, Sendable, Hashable {
    public var inviteId: String
    public var spaceId: String
    public var role: SpaceRole
    public var expiresAt: Date
    public var maxUses: Int
    public var createdAt: Date
    public var signature: Data

    public init(inviteId: String, spaceId: String, role: SpaceRole, expiresAt: Date, maxUses: Int, createdAt: Date, signature: Data) {
        self.inviteId = inviteId; self.spaceId = spaceId; self.role = role; self.expiresAt = expiresAt; self.maxUses = maxUses
        self.createdAt = createdAt; self.signature = signature
    }

    public var signedBytes: Data {
        Data("invite|\(inviteId)|\(spaceId)|\(role.rawValue)|\(Int(expiresAt.timeIntervalSince1970))|\(maxUses)|\(Int(createdAt.timeIntervalSince1970))".utf8)
    }
    public func isValid(ownerKey: Data) -> Bool { SyncCrypto.verify(signature, message: signedBytes, publicKey: ownerKey) }
}

/// What an invite code / QR carries. The space key is inside: anyone holding the code can read the space's
/// packages, so it is shared like a password (in person, AirDrop, QR on the owner's screen).
public struct InvitePayload: Codable, Sendable, Hashable {
    public var version: Int
    public var genesis: SpaceGenesis
    public var token: InviteToken
    public var keyEpoch: Int
    public var spaceKey: Data

    public static let prefix = "OIOICA1."

    public init(version: Int, genesis: SpaceGenesis, token: InviteToken, keyEpoch: Int, spaceKey: Data) {
        self.version = version; self.genesis = genesis; self.token = token; self.keyEpoch = keyEpoch; self.spaceKey = spaceKey
    }

    public var code: String { Self.prefix + ((try? CanonicalJSON.encode(self)) ?? Data()).base64URL }

    /// Decode and check an invite code (signature, space, expiry). `now` is injectable for tests.
    public static func decode(_ code: String, now: Date = Date()) throws -> InvitePayload {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: " ", with: "")
        guard trimmed.hasPrefix(prefix), let data = Data(base64URL: String(trimmed.dropFirst(prefix.count))),
              let p = try? CanonicalJSON.decode(InvitePayload.self, from: data), p.version == 1, p.spaceKey.count == 32
        else { throw SyncCryptoError.badInvite }
        guard p.genesis.isValid, p.token.spaceId == p.genesis.spaceId, p.token.isValid(ownerKey: p.genesis.ownerSigningKey)
        else { throw SyncCryptoError.badInvite }
        guard p.token.expiresAt > now else { throw SyncCryptoError.inviteExpired }
        return p
    }
}

/// One roster entry (a member device). Valid when signed by the owner, or self-signed by the member with an
/// owner-signed invite whose role matches and which had not expired when they joined.
public struct MemberRecord: Codable, Sendable, Hashable {
    public var spaceId: String
    public var deviceId: String
    public var displayName: String
    public var role: SpaceRole
    public var signingKey: Data
    public var agreementKey: Data
    public var joinedAt: Date
    public var invite: InviteToken?
    public var revokedAt: Date?
    /// Monotonic per member; the highest valid revision wins (owner edits bump it).
    public var revision: Int
    public var signerDeviceId: String
    public var signature: Data
    /// b7: block of Field IDs this member may assign to new variables (owner-assigned, owner-signed):
    /// F(600000 + block × 1000) … F(600000 + block × 1000 + 999). The owner keeps the numbers below 600000.
    /// nil on b6 entries and on self-joins until the owner's next exchange assigns one.
    public var fieldBlock: Int?

    public init(spaceId: String, deviceId: String, displayName: String, role: SpaceRole, signingKey: Data, agreementKey: Data,
                joinedAt: Date, invite: InviteToken?, revokedAt: Date?, revision: Int, signerDeviceId: String, signature: Data,
                fieldBlock: Int? = nil) {
        self.spaceId = spaceId; self.deviceId = deviceId; self.displayName = displayName; self.role = role; self.signingKey = signingKey
        self.agreementKey = agreementKey; self.joinedAt = joinedAt; self.invite = invite; self.revokedAt = revokedAt; self.revision = revision
        self.signerDeviceId = signerDeviceId; self.signature = signature; self.fieldBlock = fieldBlock
    }

    public var signedBytes: Data {
        let inv = invite.map { "\($0.inviteId)|\($0.signature.base64URL)" } ?? "-"
        let rev = revokedAt.map { String(Int($0.timeIntervalSince1970)) } ?? "-"
        // The block is appended only when set, so b6 signatures (no block) stay valid.
        let fb = fieldBlock.map { "|fb\($0)" } ?? ""
        return Data("member|\(spaceId)|\(deviceId)|\(displayName)|\(role.rawValue)|\(signingKey.base64URL)|\(agreementKey.base64URL)|\(Int(joinedAt.timeIntervalSince1970))|\(inv)|\(rev)|\(revision)|\(signerDeviceId)\(fb)".utf8)
    }

    /// Field ID range of a member block (b7).
    public static let memberFieldBase = 600_000
    public static let memberFieldBlockSize = 1_000
    public static func fieldRange(block: Int) -> ClosedRange<Int> {
        let lo = memberFieldBase + block * memberFieldBlockSize
        return lo ... lo + memberFieldBlockSize - 1
    }

    public func isValid(genesis: SpaceGenesis) -> Bool {
        guard spaceId == genesis.spaceId else { return false }
        if signerDeviceId == genesis.ownerDeviceId {
            return SyncCrypto.verify(signature, message: signedBytes, publicKey: genesis.ownerSigningKey)
        }
        // Self-join: signed by the member's own key, backed by an owner-signed invite.
        guard signerDeviceId == deviceId, revokedAt == nil, let inv = invite, inv.spaceId == spaceId,
              inv.isValid(ownerKey: genesis.ownerSigningKey), inv.role == role, joinedAt <= inv.expiresAt, role != .owner
        else { return false }
        return SyncCrypto.verify(signature, message: signedBytes, publicKey: signingKey)
    }

    public static func selfJoin(spaceId: String, me: DeviceIdentity, name: String, invite: InviteToken, at: Date = Date()) throws -> MemberRecord {
        var m = MemberRecord(spaceId: spaceId, deviceId: me.deviceId, displayName: name, role: invite.role,
                             signingKey: me.signingPublicKey, agreementKey: me.agreementPublicKey,
                             joinedAt: Date(timeIntervalSince1970: at.timeIntervalSince1970.rounded(.down)), invite: invite,
                             revokedAt: nil, revision: 1, signerDeviceId: me.deviceId, signature: Data())
        m.signature = try me.sign(m.signedBytes)
        return m
    }

    /// Owner-signed copy (owner's own entry, role change, removal).
    public func signedByOwner(_ owner: DeviceIdentity) throws -> MemberRecord {
        var m = self
        m.signerDeviceId = owner.deviceId
        m.signature = try owner.sign(m.signedBytes)
        return m
    }
}

/// A new space key for epoch N, wrapped for each remaining member's agreement key; signed by the owner.
/// Travels in the clear header of packages (the wraps are themselves encrypted per member).
public struct KeyEpochRecord: Codable, Sendable, Hashable {
    public var spaceId: String
    public var epoch: Int
    public var wrapped: [String: Data]
    public var createdAt: Date
    public var signature: Data
    /// b7: devices removed from the space when this key was made (so a device not in `wrapped` can tell "removed"
    /// from "joined later, waiting for the owner to wrap the key"). nil on b6 records; signed only when present.
    public var removed: [String]?

    public var signedBytes: Data {
        let w = wrapped.keys.sorted().map { "\($0)=\(wrapped[$0]!.base64URL)" }.joined(separator: ",")
        let rm = removed.map { "|rm=" + $0.sorted().joined(separator: ",") } ?? ""
        return Data("epoch|\(spaceId)|\(epoch)|\(w)|\(Int(createdAt.timeIntervalSince1970))\(rm)".utf8)
    }
    public func isValid(genesis: SpaceGenesis) -> Bool {
        spaceId == genesis.spaceId && SyncCrypto.verify(signature, message: signedBytes, publicKey: genesis.ownerSigningKey)
    }
    public static func context(spaceId: String, epoch: Int) -> String { "space-key|\(spaceId)|\(epoch)" }

    public static func make(spaceId: String, epoch: Int, key: Data, members: [MemberRecord], owner: DeviceIdentity, at: Date = Date(),
                            removed: [String]? = nil) throws -> KeyEpochRecord {
        var w: [String: Data] = [:]
        for m in members where m.revokedAt == nil {
            w[m.deviceId] = try SyncCrypto.wrap(key, toAgreementKey: m.agreementKey, context: context(spaceId: spaceId, epoch: epoch))
        }
        var r = KeyEpochRecord(spaceId: spaceId, epoch: epoch, wrapped: w,
                               createdAt: Date(timeIntervalSince1970: at.timeIntervalSince1970.rounded(.down)), signature: Data(),
                               removed: removed ?? members.filter { $0.revokedAt != nil }.map(\.deviceId).sorted())
        r.signature = try owner.sign(r.signedBytes)
        return r
    }

    public func unwrap(for me: DeviceIdentity) throws -> Data {
        guard let w = wrapped[me.deviceId] else { throw SyncCryptoError.notWrappedForThisDevice }
        return try SyncCrypto.unwrap(w, agreementKey: me.agreementKey, context: Self.context(spaceId: spaceId, epoch: epoch))
    }
}

/// One synced row. `key` is the sync identity (row id, or a natural key for values / fields / rules, whose ids
/// differ between devices). `hash` is the SHA-256 of `payload`; `ancestors` are earlier hashes this version
/// was made from (newest first), which is how a receiver tells fast-forward, stale and concurrent edits apart.
public struct SyncRecord: Codable, Sendable, Hashable {
    public var entity: String
    public var key: String
    public var projectId: String
    public var payload: Data
    public var hash: String
    public var version: Int
    public var ancestors: [String]
    public var authorDeviceId: String
    public var createdByDeviceId: String
    public var modifiedAt: Date
    public var deleted: Bool

    public init(entity: String, key: String, projectId: String, payload: Data, hash: String, version: Int, ancestors: [String],
                authorDeviceId: String, createdByDeviceId: String, modifiedAt: Date, deleted: Bool) {
        self.entity = entity; self.key = key; self.projectId = projectId; self.payload = payload; self.hash = hash
        self.version = version; self.ancestors = ancestors; self.authorDeviceId = authorDeviceId
        self.createdByDeviceId = createdByDeviceId; self.modifiedAt = modifiedAt; self.deleted = deleted
    }
}

/// A source PDF inside a package (deduplicated by SHA-256).
public struct SyncFile: Codable, Sendable, Hashable {
    /// SHA-256 of the original PDF (the document's `sha256`, the key every device dedups on).
    public var sha256: String
    /// The bytes sent: the original (b6–b12 packages), or since b13 a redacted copy.
    public var data: Data
    /// b13 (P0-4): `data` is a redacted copy (identifier lines covered in black, re-rendered, no text layer).
    public var redacted: Bool?
    /// b13: SHA-256 of `data` when it is a redacted copy.
    public var contentSHA256: String?
    /// b13: the original, sealed to one device (ephemeral X25519 → HKDF → ChaChaPoly, `SyncCrypto.wrap`) — the space
    /// owner, who is the default identity admin. No other device can open it.
    public var sealedOriginal: Data?
    public var sealedFor: String?

    public init(sha256: String, data: Data, redacted: Bool? = nil, contentSHA256: String? = nil, sealedOriginal: Data? = nil, sealedFor: String? = nil) {
        self.sha256 = sha256; self.data = data; self.redacted = redacted; self.contentSHA256 = contentSHA256
        self.sealedOriginal = sealedOriginal; self.sealedFor = sealedFor
    }

    public var isRedacted: Bool { redacted == true }

    /// Context bound into the sealed original (space + file), so it cannot be moved to another file or space.
    public static func originalContext(spaceId: String, sha256: String) -> String { "oioi-ca/original/v1|\(spaceId)|\(sha256)" }
}

/// Decrypted body of a package.
public struct SyncPayload: Codable, Sendable {
    public var members: [MemberRecord]
    public var records: [SyncRecord]
    public var files: [SyncFile]
    /// Highest local change number included (the receiver acknowledges it back on a live channel).
    public var throughSeq: Int
    public init(members: [MemberRecord], records: [SyncRecord], files: [SyncFile], throughSeq: Int) {
        self.members = members; self.records = records; self.files = files; self.throughSeq = throughSeq
    }
}

/// Clear header of a package: who wrote it, for which space and key epoch, and the author's own roster entry
/// (lets a receiver verify a member it has not met yet).
public struct SyncPackageHeader: Codable, Sendable {
    public var format: String
    public var version: Int
    public var packageId: String
    public var spaceId: String
    public var keyEpoch: Int
    public var authorDeviceId: String
    public var author: MemberRecord
    public var epochs: [KeyEpochRecord]
    public var createdAt: Date
    public var recordCount: Int
    public var fileCount: Int
    /// Device the package was made for ("" = anyone in the space, e.g. a file shared by AirDrop).
    public var recipientDeviceId: String

    public static let formatName = "oioi-cohort-atlas/sync-package"

    public init(format: String, version: Int, packageId: String, spaceId: String, keyEpoch: Int, authorDeviceId: String, author: MemberRecord,
                epochs: [KeyEpochRecord], createdAt: Date, recordCount: Int, fileCount: Int, recipientDeviceId: String) {
        self.format = format; self.version = version; self.packageId = packageId; self.spaceId = spaceId; self.keyEpoch = keyEpoch
        self.authorDeviceId = authorDeviceId; self.author = author; self.epochs = epochs; self.createdAt = createdAt
        self.recordCount = recordCount; self.fileCount = fileCount; self.recipientDeviceId = recipientDeviceId
    }
}

/// Binary package: magic ‖ header length (UInt32 BE) ‖ header JSON ‖ signature length (UInt16 BE) ‖ signature ‖
/// ciphertext. Signature (Ed25519, author device) covers SHA-256(header JSON ‖ ciphertext); ciphertext is
/// ChaCha20-Poly1305 of the payload JSON with the header JSON as associated data.
public struct SealedPackage: Sendable {
    public var header: SyncPackageHeader
    public var headerBytes: Data
    public var signature: Data
    public var ciphertext: Data

    public static let magic = Data("OIOICASYNC1\n".utf8)
    public static let fileExtension = "cohortsync"

    public static func seal(_ payload: SyncPayload, header: SyncPackageHeader, spaceKey: Data, author: DeviceIdentity) throws -> SealedPackage {
        let hb = try CanonicalJSON.encode(header)
        let plain = try CanonicalJSON.encode(payload)
        let ct = try SyncCrypto.seal(plain, spaceKey: spaceKey, purpose: "package|" + header.packageId, aad: hb)
        let sig = try author.sign(Self.signedDigest(hb, ct))
        return SealedPackage(header: header, headerBytes: hb, signature: sig, ciphertext: ct)
    }

    static func signedDigest(_ hb: Data, _ ct: Data) -> Data {
        var h = SyncSHA256()
        h.update(data: hb); h.update(data: ct)
        return Data(h.finalize())
    }

    public func signatureValid(publicKey: Data) -> Bool {
        SyncCrypto.verify(signature, message: Self.signedDigest(headerBytes, ciphertext), publicKey: publicKey)
    }

    public func open(spaceKey: Data) throws -> SyncPayload {
        let plain = try SyncCrypto.open(ciphertext, spaceKey: spaceKey, purpose: "package|" + header.packageId, aad: headerBytes)
        return try CanonicalJSON.decode(SyncPayload.self, from: plain)
    }

    public var data: Data {
        var d = Self.magic
        var n = UInt32(headerBytes.count).bigEndian
        d.append(Data(bytes: &n, count: 4)); d.append(headerBytes)
        var s = UInt16(signature.count).bigEndian
        d.append(Data(bytes: &s, count: 2)); d.append(signature)
        d.append(ciphertext)
        return d
    }

    public static func parse(_ data: Data) throws -> SealedPackage {
        let bytes = [UInt8](data)
        let m = magic.count
        guard bytes.count > m + 6, Data(bytes[0..<m]) == magic else { throw SyncCryptoError.decryptFailed }
        let hl = Int(bytes[m]) << 24 | Int(bytes[m + 1]) << 16 | Int(bytes[m + 2]) << 8 | Int(bytes[m + 3])
        let hs = m + 4
        guard hl > 0, bytes.count > hs + hl + 2 else { throw SyncCryptoError.decryptFailed }
        let hb = Data(bytes[hs..<(hs + hl)])
        let sl = Int(bytes[hs + hl]) << 8 | Int(bytes[hs + hl + 1])
        let ss = hs + hl + 2
        guard bytes.count >= ss + sl else { throw SyncCryptoError.decryptFailed }
        let sig = Data(bytes[ss..<(ss + sl)])
        let ct = Data(bytes[(ss + sl)...])
        guard let header = try? CanonicalJSON.decode(SyncPackageHeader.self, from: hb), header.format == SyncPackageHeader.formatName
        else { throw SyncCryptoError.decryptFailed }
        return SealedPackage(header: header, headerBytes: hb, signature: sig, ciphertext: ct)
    }
}

/// Roster bookkeeping shared by the store and the nearby handshake.
public enum Roster {
    /// Highest valid revision per device.
    public static func merge(_ current: [MemberRecord], _ incoming: [MemberRecord], genesis: SpaceGenesis) -> [MemberRecord] {
        var by: [String: MemberRecord] = Dictionary(current.map { ($0.deviceId, $0) }, uniquingKeysWith: { a, b in a.revision >= b.revision ? a : b })
        for m in incoming where m.isValid(genesis: genesis) {
            if let old = by[m.deviceId] {
                // A self-join never overrides an owner-signed entry (e.g. a removal) of the same device.
                if m.signerDeviceId != genesis.ownerDeviceId && old.signerDeviceId == genesis.ownerDeviceId { continue }
                if m.revision > old.revision || (m.revision == old.revision && m.signerDeviceId == genesis.ownerDeviceId && old.signerDeviceId != genesis.ownerDeviceId) {
                    by[m.deviceId] = m
                }
            } else {
                by[m.deviceId] = m
            }
        }
        return by.values.sorted { ($0.role, $0.joinedAt) < ($1.role, $1.joinedAt) }
    }

    /// Active role of a device (nil = unknown or removed).
    public static func role(of deviceId: String, in members: [MemberRecord], genesis: SpaceGenesis) -> SpaceRole? {
        if deviceId == genesis.ownerDeviceId { return .owner }
        guard let m = members.first(where: { $0.deviceId == deviceId }), m.revokedAt == nil else { return nil }
        return m.role
    }
}
