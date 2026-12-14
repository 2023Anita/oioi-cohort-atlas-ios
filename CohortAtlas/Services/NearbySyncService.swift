// OiOi Cohort Atlas · P2 nearby auto-sync over Multipeer Connectivity (same Wi-Fi, peer-to-peer Wi-Fi or
// Bluetooth; no server, no internet). While the app is in the foreground it advertises one discovery tag per
// department space with auto-sync on (an HMAC of the space id under the space key: equal only between members),
// invites peers showing a common tag, and runs NearbyExchange on the session: membership handshake (HMAC + roster
// signature), then one incremental end-to-end encrypted package each way (facts, review state, PDFs). The
// Multipeer session is itself encrypted (.required); the packages are sealed with the space key on top of it.

import Foundation
@preconcurrency import MultipeerConnectivity
import UIKit
import CohortCore
import CohortStore

struct NearbyPeerStatus: Identifiable, Hashable {
    var id: String
    var name: String
    var phase: String
    var fraction: Double?
    var lastResult: String
    var lastSyncAt: Date?
}

@MainActor
@Observable
final class NearbySyncService {
    static let serviceType = "oioi-cohortsync"     // ≤ 15 chars; Info.plist NSBonjourServices _oioi-cohortsync._tcp/_udp
    /// Seconds between exchanges with a peer that stays in range (2 min; the CI two-simulator self-test uses 8 s).
    nonisolated(unsafe) static var resyncInterval: TimeInterval = 120

    private(set) var running = false
    private(set) var peers: [String: NearbyPeerStatus] = [:]
    private(set) var lastError: String?

    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private let myPeer: MCPeerID
    @ObservationIgnored private var advertiser: MCNearbyServiceAdvertiser?
    @ObservationIgnored private var browser: MCNearbyServiceBrowser?
    @ObservationIgnored private let bridge = MultipeerBridge()
    /// tag → space id (spaces with auto-sync on).
    @ObservationIgnored private var tags: [String: String] = [:]
    @ObservationIgnored private var found: [MCPeerID: Set<String>] = [:]
    @ObservationIgnored private var sessions: [MCPeerID: MCSession] = [:]
    @ObservationIgnored private var channels: [MCPeerID: MultipeerChannel] = [:]
    @ObservationIgnored private var lastRun: [MCPeerID: Date] = [:]
    @ObservationIgnored private var busy: Set<MCPeerID> = []
    @ObservationIgnored private var started: [MCPeerID: Date] = [:]
    @ObservationIgnored private var timer: Timer?

    init(model: AppModel) {
        self.model = model
        // A random, stable-per-launch peer name: no device or person name is broadcast.
        myPeer = MCPeerID(displayName: "ca-" + String(NewID.make().prefix(8)))
        bridge.service = self
    }

    /// Start (or refresh) advertising / browsing for the spaces with auto-sync on. Stops when there are none.
    func refresh() {
        guard let model, let repo = model.repository else { return }
        let t = (try? repo.nearbyTags(me: model.device)) ?? [:]
        if t.isEmpty { stop(); return }
        if t == tags && running { return }
        stop()
        tags = t
        let adv = MCNearbyServiceAdvertiser(peer: myPeer, discoveryInfo: ["t": t.keys.sorted().joined(separator: ",")], serviceType: Self.serviceType)
        adv.delegate = bridge
        adv.startAdvertisingPeer()
        advertiser = adv
        let br = MCNearbyServiceBrowser(peer: myPeer, serviceType: Self.serviceType)
        br.delegate = bridge
        br.startBrowsingForPeers()
        browser = br
        running = true
        timer = Timer.scheduledTimer(withTimeInterval: min(30, Self.resyncInterval / 2), repeats: true) { _ in Task { @MainActor [weak self] in self?.tick() } }
    }

    func stop() {
        advertiser?.stopAdvertisingPeer(); advertiser = nil
        browser?.stopBrowsingForPeers(); browser = nil
        for s in sessions.values { s.disconnect() }
        sessions = [:]; channels = [:]; found = [:]; busy = []
        timer?.invalidate(); timer = nil
        running = false
        tags = [:]
    }

    /// Sync again with peers still in range every 2 minutes.
    private func tick() {
        // An exchange that stalls (peer locked its screen mid-transfer) is abandoned after 5 minutes.
        for (peer, t) in started where Date().timeIntervalSince(t) > 300 { channels[peer]?.fail(NearbySyncError.timeout); started[peer] = nil }
        for (peer, common) in found where !common.isEmpty && !busy.contains(peer) {
            if Date().timeIntervalSince(lastRun[peer] ?? .distantPast) > Self.resyncInterval { connect(peer, common: common) }
        }
        for (k, var p) in peers where p.phase != "done" && p.phase != "error" {
            if let ch = channels.first(where: { $0.key.displayName == k })?.value { p.fraction = ch.progressFraction; peers[k] = p }
        }
    }

    // MARK: discovery

    fileprivate func foundPeer(_ peer: MCPeerID, info: [String: String]?) {
        let theirs = Set((info?["t"] ?? "").split(separator: ",").map(String.init))
        let common = theirs.intersection(tags.keys)
        guard !common.isEmpty else { return }
        found[peer] = common
        if peers[peer.displayName] == nil {
            peers[peer.displayName] = NearbyPeerStatus(id: peer.displayName, name: L("nearby.peer.unknown"), phase: "found", fraction: nil,
                                                       lastResult: "", lastSyncAt: nil)
        }
        connect(peer, common: common)
    }

    fileprivate func lostPeer(_ peer: MCPeerID) {
        found[peer] = nil
        if var p = peers[peer.displayName], p.phase != "done" { p.phase = "lost"; peers[peer.displayName] = p }
    }

    private func connect(_ peer: MCPeerID, common: Set<String>) {
        guard !busy.contains(peer), sessions[peer] == nil, let browser else { return }
        // One side invites (the smaller peer name), so two sessions are never opened for one pair.
        guard myPeer.displayName < peer.displayName else { return }
        let session = makeSession()
        sessions[peer] = session
        browser.invitePeer(peer, to: session, withContext: Data(common.sorted().joined(separator: ",").utf8), timeout: 20)
    }

    fileprivate func invitation(from peer: MCPeerID, context: Data?, handler: @escaping (Bool, MCSession?) -> Void) {
        let theirs = Set(String(decoding: context ?? Data(), as: UTF8.self).split(separator: ",").map(String.init))
        let common = theirs.intersection(tags.keys)
        guard !common.isEmpty, !busy.contains(peer) else { handler(false, nil); return }
        found[peer] = common
        let session = makeSession()
        sessions[peer] = session
        handler(true, session)
    }

    private func makeSession() -> MCSession {
        let s = MCSession(peer: myPeer, securityIdentity: nil, encryptionPreference: .required)
        s.delegate = bridge
        return s
    }

    // MARK: session

    fileprivate func stateChanged(_ peer: MCPeerID, session: MCSession, state: MCSessionState) {
        switch state {
        case .connected:
            guard !busy.contains(peer), let common = found[peer] else { return }
            busy.insert(peer)
            started[peer] = Date()
            let channel = MultipeerChannel(session: session, peer: peer)
            channels[peer] = channel
            run(peer: peer, channel: channel, spaceIds: Array(Set(common.compactMap { tags[$0] })).sorted())
        case .notConnected:
            channels[peer]?.fail(NearbySyncError.timeout)
            channels[peer] = nil
            sessions[peer] = nil
            busy.remove(peer)
        default: break
        }
    }

    fileprivate func received(_ data: Data, from peer: MCPeerID) { channels[peer]?.deliverFramed(data) }

    private func run(peer: MCPeerID, channel: MultipeerChannel, spaceIds: [String]) {
        guard let model, let repo = model.repository else { return }
        let endpoint = RepositorySyncEndpoint(repository: repo, me: model.device, files: model.files)
        let key = peer.displayName
        setPhase(key, "handshake")
        let report: @MainActor @Sendable (String) -> Void = { [weak self] phase in self?.setPhase(key, phase) }
        nonisolated(unsafe) let peerRef = peer
        // The exchange itself is nonisolated async (database work off the main thread).
        Task { [weak self] in
            var results: [NearbyExchangeResult] = []
            var failure: String?
            for sid in spaceIds {
                do {
                    let r = try await NearbyExchange.run(channel: channel, endpoint: endpoint, spaceId: sid) { phase in
                        Task { @MainActor in report(phase) }
                    }
                    results.append(r)
                } catch {
                    failure = "\(error)"
                    break
                }
            }
            self?.finish(peer: peerRef, results: results, failure: failure)
        }
    }

    private func setPhase(_ key: String, _ phase: String) {
        var p = peers[key] ?? NearbyPeerStatus(id: key, name: L("nearby.peer.unknown"), phase: phase, fraction: nil, lastResult: "", lastSyncAt: nil)
        p.phase = phase
        if let ch = channels.first(where: { $0.key.displayName == key })?.value { p.fraction = ch.progressFraction }
        peers[key] = p
    }

    private func finish(peer: MCPeerID, results: [NearbyExchangeResult], failure: String?) {
        lastRun[peer] = Date()
        started[peer] = nil
        sessions[peer]?.disconnect()
        sessions[peer] = nil; channels[peer] = nil
        busy.remove(peer)
        var p = peers[peer.displayName] ?? NearbyPeerStatus(id: peer.displayName, name: "", phase: "", fraction: nil, lastResult: "", lastSyncAt: nil)
        if let r = results.first { p.name = r.peerName }
        let got = results.reduce(0) { $0 + ($1.received?.changed ?? 0) }
        let files = results.reduce(0) { $0 + ($1.received?.files ?? 0) }
        let sent = results.reduce(0) { $0 + $1.peerChanged }
        let conflicts = results.reduce(0) { $0 + ($1.received?.conflicts ?? 0) }
        if let failure, results.isEmpty {
            p.phase = "error"; p.lastResult = failure; lastError = failure
        } else {
            p.phase = "done"; p.lastSyncAt = Date(); p.fraction = nil
            p.lastResult = LF("nearby.result", got, files, sent, conflicts)
        }
        peers[peer.displayName] = p
        guard let model else { return }
        for r in results { if let pid = r.received?.projectId, (r.received?.changed ?? 0) > 0 { _ = try? model.repository?.runDerivations(projectId: pid, actor: "rule") } }
        model.reloadProjects()
        model.reload()
        model.syncRevision += 1
        // b12: an identity-admin device links the records that just arrived (the links go back on the next exchange).
        if got > 0, model.isIdentityAdmin { LinkageService.resolveInbox(model: model) }
    }
}

/// Multipeer delegates (called on Multipeer's queues) → the service on the main actor.
final class MultipeerBridge: NSObject, MCSessionDelegate, MCNearbyServiceAdvertiserDelegate, MCNearbyServiceBrowserDelegate, @unchecked Sendable {
    weak var service: NearbySyncService?

    func browser(_ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID, withDiscoveryInfo info: [String: String]?) {
        Task { @MainActor in self.service?.foundPeer(peerID, info: info) }
    }
    func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {
        Task { @MainActor in self.service?.lostPeer(peerID) }
    }
    func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didReceiveInvitationFromPeer peerID: MCPeerID, withContext context: Data?,
                    invitationHandler: @escaping (Bool, MCSession?) -> Void) {
        nonisolated(unsafe) let handler = invitationHandler
        Task { @MainActor in
            guard let s = self.service else { handler(false, nil); return }
            s.invitation(from: peerID, context: context, handler: handler)
        }
    }
    func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        nonisolated(unsafe) let s = session
        Task { @MainActor in self.service?.stateChanged(peerID, session: s, state: state) }
    }
    func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        Task { @MainActor in self.service?.received(data, from: peerID) }
    }
    func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {}
    func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, with progress: Progress) {}
    func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {
        guard let localURL, let data = try? Data(contentsOf: localURL) else { return }
        Task { @MainActor in self.service?.received(data, from: peerID) }
    }
}

/// One Multipeer session as an ordered SyncPeerChannel. Each message carries an 8-byte sequence number (small
/// messages go as data, large packages as a resource file), and the receiver hands them out in order.
final class MultipeerChannel: SyncPeerChannel, @unchecked Sendable {
    let session: MCSession
    let peer: MCPeerID
    var peerLabel: String { peer.displayName }
    private let lock = NSLock()
    private var sendSeq: UInt64 = 0
    private var nextRecv: UInt64 = 0
    private var pending: [UInt64: Data] = [:]
    private var ready: [Data] = []
    private var waiters: [CheckedContinuation<Data, Error>] = []
    private var failure: Error?
    private var progress: Progress?
    static let resourceThreshold = 64 * 1024

    init(session: MCSession, peer: MCPeerID) { self.session = session; self.peer = peer }

    var progressFraction: Double? { lock.withLock { progress?.fractionCompleted } }

    private func nextSendSeq() -> UInt64 { lock.withLock { defer { sendSeq += 1 }; return sendSeq } }

    func send(_ data: Data) async throws {
        var seq = nextSendSeq().bigEndian
        var framed = Data(bytes: &seq, count: 8)
        framed.append(data)
        if framed.count < Self.resourceThreshold {
            try session.send(framed, toPeers: [peer], with: .reliable)
            return
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ca-sync-\(NewID.make()).bin")
        try framed.write(to: url, options: [.atomic, .completeFileProtection])
        defer { try? FileManager.default.removeItem(at: url) }
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            let p = session.sendResource(at: url, withName: url.lastPathComponent, toPeer: peer) { error in
                if let error { c.resume(throwing: error) } else { c.resume() }
            }
            lock.withLock { progress = p }
        }
    }

    func deliverFramed(_ framed: Data) {
        guard framed.count >= 8 else { return }
        let seq = framed.prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        let body = framed.dropFirst(8)
        var resume: [(CheckedContinuation<Data, Error>, Data)] = []
        lock.withLock {
            pending[seq] = Data(body)
            while let d = pending.removeValue(forKey: nextRecv) {
                nextRecv += 1
                if !waiters.isEmpty { resume.append((waiters.removeFirst(), d)) } else { ready.append(d) }
            }
        }
        for (w, d) in resume { w.resume(returning: d) }
    }

    func fail(_ error: Error) {
        let ws: [CheckedContinuation<Data, Error>] = lock.withLock { failure = error; let w = waiters; waiters = []; return w }
        for w in ws { w.resume(throwing: error) }
    }

    func receive() async throws -> Data {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Data, Error>) in
            let action: (Data?, Error?) = lock.withLock {
                if !ready.isEmpty { return (ready.removeFirst(), nil) }
                if let failure { return (nil, failure) }
                waiters.append(c)
                return (nil, nil)
            }
            if let d = action.0 { c.resume(returning: d) } else if let e = action.1 { c.resume(throwing: e) }
        }
    }
}
