// OiOi Cohort Atlas · P2 sync transports. The same sealed, end-to-end encrypted packages travel over:
//   • files (AirDrop / Files / share sheet)               → SyncPackageTransport, store-and-forward
//   • nearby devices (Multipeer Connectivity, same Wi-Fi / Bluetooth) → SyncPeerChannel, live, both ways
//   • later: a hospital-intranet relay (not built) — implements SyncPackageTransport (POST / GET opaque
//     packages per space) or SyncPeerChannel; it only ever sees ciphertext.
// The nearby exchange below is transport-neutral: a membership handshake (HMAC with the space key + Ed25519
// signature by a roster member), then one incremental package each way and an acknowledgement.

import Foundation

/// Store-and-forward transport (files now; an intranet relay later).
public protocol SyncPackageTransport: Sendable {
    var name: String { get }
    /// Hand over one sealed package (opaque bytes) for a space, optionally for one member device.
    func deliver(_ package: Data, spaceId: String, recipientDeviceId: String?) async throws
    /// Packages for this space after `cursor` (nil = from the start) and the new cursor.
    func fetch(spaceId: String, after cursor: String?) async throws -> (packages: [Data], cursor: String?)
}

/// Live, ordered, reliable channel to one peer.
public protocol SyncPeerChannel: Sendable {
    var peerLabel: String { get }
    func send(_ data: Data) async throws
    func receive() async throws -> Data
}

public struct SyncImportSummary: Codable, Sendable, Hashable {
    public var packageId: String = ""
    public var authorDeviceId: String = ""
    public var authorName: String = ""
    public var inserted = 0
    public var updated = 0
    public var deleted = 0
    public var duplicates = 0
    public var stale = 0
    public var conflicts = 0
    public var rejected = 0
    public var files = 0
    public var filesDeduplicated = 0
    /// Documents another member added whose PDF (same SHA-256) is already a document here: kept once, with its
    /// facts from the first copy only (no double-counted results).
    public var duplicateDocuments = 0
    public var membersChanged = 0
    public var alreadyImported = false
    public var projectId: String?
    /// b13 (P0-4): redacted PDF copies sent / received, originals received sealed to this device (owner), PDFs withheld
    /// because no redacted copy could be made.
    public var redactedFiles = 0
    public var originalsReceived = 0
    public var filesWithheld = 0
    /// b29: patients a member deleted that went here with this package (the app drops their identity rows). Not
    /// stored with the sync log.
    public var deletedPatientIds: [String] = []
    public init() {}
    public var changed: Int { inserted + updated + deleted }

    enum CodingKeys: String, CodingKey {
        case packageId, authorDeviceId, authorName, inserted, updated, deleted, duplicates, stale, conflicts, rejected, files
        case filesDeduplicated, duplicateDocuments, membersChanged, alreadyImported, projectId, redactedFiles, originalsReceived, filesWithheld
    }

    /// Tolerant decoding: sync-log rows written before b13 lack the newer counters.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func i(_ k: CodingKeys) throws -> Int { try c.decodeIfPresent(Int.self, forKey: k) ?? 0 }
        packageId = try c.decodeIfPresent(String.self, forKey: .packageId) ?? ""
        authorDeviceId = try c.decodeIfPresent(String.self, forKey: .authorDeviceId) ?? ""
        authorName = try c.decodeIfPresent(String.self, forKey: .authorName) ?? ""
        inserted = try i(.inserted); updated = try i(.updated); deleted = try i(.deleted); duplicates = try i(.duplicates)
        stale = try i(.stale); conflicts = try i(.conflicts); rejected = try i(.rejected); files = try i(.files)
        filesDeduplicated = try i(.filesDeduplicated); duplicateDocuments = try i(.duplicateDocuments); membersChanged = try i(.membersChanged)
        alreadyImported = try c.decodeIfPresent(Bool.self, forKey: .alreadyImported) ?? false
        projectId = try c.decodeIfPresent(String.self, forKey: .projectId)
        redactedFiles = try i(.redactedFiles); originalsReceived = try i(.originalsReceived); filesWithheld = try i(.filesWithheld)
    }
}

public struct HandshakeContext: Sendable {
    public var me: DeviceIdentity
    public var genesis: SpaceGenesis
    public var members: [MemberRecord]
    public var keys: [Int: Data]
    public var currentEpoch: Int
    public init(me: DeviceIdentity, genesis: SpaceGenesis, members: [MemberRecord], keys: [Int: Data], currentEpoch: Int) {
        self.me = me; self.genesis = genesis; self.members = members; self.keys = keys; self.currentEpoch = currentEpoch
    }
    public var myMember: MemberRecord? { members.first { $0.deviceId == me.deviceId } }
}

/// The device side of an exchange (implemented by the store; mocked in tests).
public protocol SyncEndpoint: Sendable {
    func handshakeContext(spaceId: String) throws -> HandshakeContext
    /// Incremental package for one peer (nil when there is nothing new for it).
    func makePackage(spaceId: String, forPeer deviceId: String) throws -> (data: Data, throughSeq: Int)?
    func importPackage(_ data: Data) throws -> SyncImportSummary
    /// The peer confirmed it stored everything up to `throughSeq`.
    func acknowledge(spaceId: String, peer deviceId: String, throughSeq: Int, at: Date) throws
    /// A peer proved membership with a roster entry we had not seen (self-join backed by an invite).
    func learn(member: MemberRecord, spaceId: String) throws
}

public enum NearbySyncError: Error, Equatable, Sendable {
    case protocolError(String), wrongSpace, notAMember, removedMember, badProof, timeout
    /// b7: the channel closed (peer out of range, app sent to the background) before the exchange finished.
    case disconnected
    /// b7: the peer could not store our package (it sent `reject(reason: "import …")`).
    case peerFailed(String)
}

/// Wire messages of the nearby exchange (JSON).
public enum NearbyMessage: Codable, Sendable {
    case hello(spaceId: String, deviceId: String, nonce: Data, epoch: Int, member: MemberRecord)
    case proof(mac: Data, signature: Data)
    case package(data: Data?, throughSeq: Int)
    case ack(throughSeq: Int, changed: Int, conflicts: Int)
    case reject(reason: String)

    public func encoded() throws -> Data { try CanonicalJSON.encode(self) }
    public static func decode(_ d: Data) throws -> NearbyMessage {
        do { return try CanonicalJSON.decode(NearbyMessage.self, from: d) } catch { throw NearbySyncError.protocolError("decode") }
    }
}

public enum NearbyHandshake {
    /// Advertised in Bonjour discovery info: reveals neither space id nor key; equal only for devices holding
    /// the same space key (so the app only invites peers of its own spaces).
    public static func discoveryTag(spaceId: String, spaceKey: Data) -> String {
        SyncCrypto.hmac(Data("discover|\(spaceId)".utf8), spaceKey: spaceKey, purpose: "discover").prefix(8)
            .map { String(format: "%02x", $0) }.joined()
    }

    static func transcript(spaceId: String, fromId: String, toId: String, fromNonce: Data, toNonce: Data) -> Data {
        Data("proof|\(spaceId)|\(fromId)|\(toId)|\(fromNonce.base64URL)|\(toNonce.base64URL)".utf8)
    }

    public static func proof(ctx: HandshakeContext, epoch: Int, peerId: String, myNonce: Data, peerNonce: Data) throws -> NearbyMessage {
        guard let key = ctx.keys[epoch] else { throw NearbySyncError.badProof }
        let t = transcript(spaceId: ctx.genesis.spaceId, fromId: ctx.me.deviceId, toId: peerId, fromNonce: myNonce, toNonce: peerNonce)
        return .proof(mac: SyncCrypto.hmac(t, spaceKey: key, purpose: "proof"), signature: try ctx.me.sign(t))
    }

    /// Checks the peer's proof: knows the space key (HMAC), holds the signing key of an active roster member.
    public static func verify(ctx: HandshakeContext, epoch: Int, peerMember: MemberRecord, peerNonce: Data, myNonce: Data,
                              mac: Data, signature: Data) throws {
        guard let key = ctx.keys[epoch] else { throw NearbySyncError.badProof }
        let t = transcript(spaceId: ctx.genesis.spaceId, fromId: peerMember.deviceId, toId: ctx.me.deviceId, fromNonce: peerNonce, toNonce: myNonce)
        guard SyncCrypto.hmacValid(mac, message: t, spaceKey: key, purpose: "proof") else { throw NearbySyncError.badProof }
        // Roster as we know it, plus the peer's own entry when it is a valid self-join we have not seen.
        let roster = Roster.merge(ctx.members, [peerMember], genesis: ctx.genesis)
        guard let entry = roster.first(where: { $0.deviceId == peerMember.deviceId }) else { throw NearbySyncError.notAMember }
        if entry.revokedAt != nil { throw NearbySyncError.removedMember }
        guard SyncCrypto.verify(signature, message: t, publicKey: entry.signingKey) else { throw NearbySyncError.badProof }
    }
}

public struct NearbyExchangeResult: Sendable, Hashable {
    public var peerDeviceId: String
    public var peerName: String
    public var sentBytes: Int
    public var received: SyncImportSummary?
    public var peerChanged: Int
    public var peerConflicts: Int
}

/// One full nearby exchange on an established channel. Both sides run the same steps (each message is sent
/// before the matching one is awaited, so the order cannot deadlock).
public enum NearbyExchange {
    public static func run(channel: SyncPeerChannel, endpoint: SyncEndpoint, spaceId: String,
                           progress: (@Sendable (String) -> Void)? = nil) async throws -> NearbyExchangeResult {
        do {
            return try await exchange(channel: channel, endpoint: endpoint, spaceId: spaceId, progress: progress)
        } catch {
            // b7: whatever failed on this side (unknown space, store error, bad proof), tell the peer so it never waits
            // for a message that will not come. Best effort: the link may already be gone.
            if !(error is NearbySyncError && (error as! NearbySyncError) == .disconnected) {
                try? await channel.send(NearbyMessage.reject(reason: String(describing: error)).encoded())
            }
            throw error
        }
    }

    static func exchange(channel: SyncPeerChannel, endpoint: SyncEndpoint, spaceId: String,
                         progress: (@Sendable (String) -> Void)?) async throws -> NearbyExchangeResult {
        let ctx = try endpoint.handshakeContext(spaceId: spaceId)
        guard let mine = ctx.myMember, mine.revokedAt == nil else { throw NearbySyncError.notAMember }
        let nonce = SyncCrypto.randomBytes(16)
        try await channel.send(NearbyMessage.hello(spaceId: spaceId, deviceId: ctx.me.deviceId, nonce: nonce,
                                                   epoch: ctx.currentEpoch, member: mine).encoded())
        let hm = try NearbyMessage.decode(try await channel.receive())
        if case let .reject(reason) = hm { throw NearbySyncError.peerFailed(reason) }
        guard case let .hello(peerSpace, peerId, peerNonce, peerEpoch, peerMember) = hm else { throw NearbySyncError.protocolError("hello") }
        guard peerSpace == spaceId else {
            try? await channel.send(NearbyMessage.reject(reason: "space").encoded())
            throw NearbySyncError.wrongSpace
        }
        guard peerMember.deviceId == peerId else { throw NearbySyncError.notAMember }
        let epoch = min(peerEpoch, ctx.currentEpoch)
        progress?("handshake")
        try await channel.send(try NearbyHandshake.proof(ctx: ctx, epoch: epoch, peerId: peerId, myNonce: nonce, peerNonce: peerNonce).encoded())
        let msg = try NearbyMessage.decode(try await channel.receive())
        if case let .reject(reason) = msg { throw reason == "space" ? NearbySyncError.wrongSpace : NearbySyncError.peerFailed(reason) }
        guard case let .proof(mac, sig) = msg else { throw NearbySyncError.protocolError("proof") }
        do {
            try NearbyHandshake.verify(ctx: ctx, epoch: epoch, peerMember: peerMember, peerNonce: peerNonce, myNonce: nonce, mac: mac, signature: sig)
        } catch {
            try? await channel.send(NearbyMessage.reject(reason: "proof").encoded())
            throw error
        }
        if !ctx.members.contains(where: { $0.deviceId == peerId }) { try endpoint.learn(member: peerMember, spaceId: spaceId) }

        // Packages both ways.
        let pkg = try endpoint.makePackage(spaceId: spaceId, forPeer: peerId)
        progress?("sending")
        try await channel.send(NearbyMessage.package(data: pkg?.data, throughSeq: pkg?.throughSeq ?? 0).encoded())
        let pm = try NearbyMessage.decode(try await channel.receive())
        if case let .reject(reason) = pm { throw NearbySyncError.peerFailed(reason) }
        guard case let .package(theirs, _) = pm else { throw NearbySyncError.protocolError("package") }
        progress?("importing")
        var summary: SyncImportSummary?
        if let theirs {
            do { summary = try endpoint.importPackage(theirs) } catch {
                // b7: tell the peer instead of leaving it waiting for an acknowledgement; it keeps the rows unacknowledged.
                try? await channel.send(NearbyMessage.reject(reason: "import \(error)").encoded())
                throw error
            }
        }
        try await channel.send(NearbyMessage.ack(throughSeq: 0, changed: summary?.changed ?? 0, conflicts: summary?.conflicts ?? 0).encoded())
        let am = try NearbyMessage.decode(try await channel.receive())
        if case let .reject(reason) = am { throw NearbySyncError.peerFailed(reason) }
        guard case let .ack(_, peerChanged, peerConflicts) = am else { throw NearbySyncError.protocolError("ack") }
        try endpoint.acknowledge(spaceId: spaceId, peer: peerId, throughSeq: pkg?.throughSeq ?? -1, at: Date())
        progress?("done")
        return NearbyExchangeResult(peerDeviceId: peerId, peerName: peerMember.displayName, sentBytes: pkg?.data.count ?? 0,
                                    received: summary, peerChanged: peerChanged, peerConflicts: peerConflicts)
    }
}

/// In-memory channel pair (tests, previews). Messages are delivered in order.
public final class MemoryChannel: SyncPeerChannel, @unchecked Sendable {
    public let peerLabel: String
    private let lock = NSLock()
    private var inbox: [Data] = []
    private var waiters: [CheckedContinuation<Data, Error>] = []
    weak var other: MemoryChannel?
    /// Tamper hook: transforms every outgoing message (tests flip a byte).
    public var tamper: (@Sendable (Data) -> Data)?
    public private(set) var sentBytes = 0
    /// b7 failure injection: after this many sent messages the link drops (both ends see `disconnected`).
    public var dropAfterMessages: Int?
    private var sentMessages = 0
    private var closed = false

    init(label: String) { peerLabel = label }

    public static func pair() -> (MemoryChannel, MemoryChannel) {
        let a = MemoryChannel(label: "B"), b = MemoryChannel(label: "A")
        a.other = b; b.other = a
        return (a, b)
    }

    public func send(_ data: Data) async throws {
        let d = tamper?(data) ?? data
        let drop: Bool = lock.withLock {
            if closed { return true }
            sentMessages += 1
            if let n = dropAfterMessages, sentMessages > n { return true }
            sentBytes += d.count
            return false
        }
        if drop { close(); other?.close(); throw NearbySyncError.disconnected }
        other?.deliver(d)
    }

    /// Drop the link: pending and later receives fail with `disconnected`.
    public func close() {
        lock.lock()
        closed = true
        let ws = waiters; waiters = []
        lock.unlock()
        for w in ws { w.resume(throwing: NearbySyncError.disconnected) }
    }

    func deliver(_ d: Data) {
        lock.lock()
        if closed { lock.unlock(); return }
        if !waiters.isEmpty { let w = waiters.removeFirst(); lock.unlock(); w.resume(returning: d); return }
        inbox.append(d); lock.unlock()
    }

    public func receive() async throws -> Data {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Data, Error>) in
            lock.lock()
            if !inbox.isEmpty { let d = inbox.removeFirst(); lock.unlock(); c.resume(returning: d); return }
            if closed { lock.unlock(); c.resume(throwing: NearbySyncError.disconnected); return }
            waiters.append(c); lock.unlock()
        }
    }
}

/// Files transport: one sealed package per file in a folder (what AirDrop / Files hand over).
public struct FolderPackageTransport: SyncPackageTransport {
    public let folder: URL
    public var name: String { "files" }
    public init(folder: URL) { self.folder = folder }

    public func deliver(_ package: Data, spaceId: String, recipientDeviceId: String?) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = "\(spaceId.prefix(8))_\(Int(Date().timeIntervalSince1970 * 1000))_\(NewID.make().prefix(6)).\(SealedPackage.fileExtension)"
        try package.write(to: folder.appendingPathComponent(name), options: .atomic)
    }

    public func fetch(spaceId: String, after cursor: String?) async throws -> (packages: [Data], cursor: String?) {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { $0.hasPrefix(String(spaceId.prefix(8))) && $0.hasSuffix(SealedPackage.fileExtension) }.sorted()
        let new = names.filter { cursor == nil || $0 > cursor! }
        return (try new.map { try Data(contentsOf: folder.appendingPathComponent($0)) }, new.last ?? cursor)
    }
}
