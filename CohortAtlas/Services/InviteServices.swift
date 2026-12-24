// OiOi Cohort Atlas · b30 invite gate (方案 A): config, Keychain, the one network call, and the state the root view reads.
// Logic and the credential check live in CohortCore (InviteGate.swift, tested on Linux); the Worker is server/invite.
//
// Build settings (Config/App.xcconfig → Info.plist):
//   INVITE_SERVER_URL   e.g. https:/$()/invite.oioi-academy.com   (empty = gate off; the app behaves as before b30)
//   INVITE_PUBLIC_KEY   base64 of the Worker's 32-byte Ed25519 public key (tools/invite_codes.py keygen)
//   INVITE_KEY_ID       k1
//   INVITE_MEMBER_EXEMPT YES = joining a department space by its invite QR needs no code
// UI tests: -CA_INVITE <new|legacy|activated> turns the gate on against an in-process mock server (no network).

import Foundation
import Observation
import Security
import SwiftUI
import CohortCore

enum InviteConfig {
    /// TEST-ONLY public key (server/invite/test/test-key.js); never accepted in a Release build.
    static let testOnlyPublicKey = "1qQTCWTFh4Tl8S7AJGZYSMUqfFPqhmPThrh7uNLEtpw="
    static let mockURL = URL(string: "https://invite.mock.invalid/activate")!

    /// UI test scenario (-CA_INVITE …); nil = not testing the gate.
    /// b31: -CA_STORE (paid model) also points department codes at the mock ("paid": never blocks).
    static var uiTestScenario: String? {
        guard AppModel.isUITest else { return nil }
        return AppModel.launchValue("-CA_INVITE") ?? (AppModel.launchValue("-CA_STORE") != nil ? "paid" : nil)
    }

    static func plist(_ key: String) -> String {
        (Bundle.main.object(forInfoDictionaryKey: key) as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    static var memberExempt: Bool {
        let v = plist("OIOIInviteMemberExempt").uppercased()
        return v.isEmpty || v == "YES" || v == "TRUE" || v == "1"
    }

    /// The activation endpoint and the keys that verify credentials; nil = the gate is off in this build.
    static func resolve() -> (url: URL, keys: [String: Data])? {
        if uiTestScenario != nil { return (mockURL, ["k1": MockInviteURLProtocol.server.publicKey]) }
        if AppModel.isUITest { return nil }
        let base = plist("OIOIInviteServerURL"), keyB64 = plist("OIOIInvitePublicKey")
        let kid = plist("OIOIInviteKeyID").isEmpty ? "k1" : plist("OIOIInviteKeyID")
        guard base.hasPrefix("https://"), var url = URL(string: base), url.host() != nil,
              let key = Data(base64Encoded: keyB64), key.count == 32 else { return nil }
        #if !DEBUG
        if keyB64 == testOnlyPublicKey { return nil }
        #endif
        if url.lastPathComponent != "activate" { url.append(path: "activate") }
        return (url, [kid: key])
    }
}

/// Install id, credential and exemption. Keychain (kept across a reinstall, travels with an encrypted device
/// backup, never iCloud Keychain); UI tests use memory only.
enum InviteKeychain {
    static let service = "com.oioiacademy.cohortatlas.invite"
    @MainActor static var memory: [String: String] = [:]

    @MainActor static func get(_ account: String) -> String? {
        if AppModel.isUITest { return memory[account] }
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    @MainActor static func set(_ account: String, _ value: String) {
        if AppModel.isUITest { memory[account] = value; return }
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account]
        SecItemDelete(q as CFDictionary)
        var add = q
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        add[kSecAttrSynchronizable as String] = false
        SecItemAdd(add as CFDictionary, nil)
    }

    /// A random UUID made on first use. Identifies nothing but this install.
    @MainActor static func installId() -> String {
        if let id = get("installId"), id.count >= 16 { return id }
        let id = UUID().uuidString.lowercased()
        set("installId", id)
        return id
    }
}

/// UI tests: POST /activate answered in-process by the same rules as the Worker (InviteMockServer).
/// Code OIOI-NETW-RKDN stands for "no connection".
final class MockInviteURLProtocol: URLProtocol {
    static let server = InviteMockServer.uiTestServer()
    static let offlineCode = "OIOI-NETW-RKDN"

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host() == InviteConfig.mockURL.host() }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let body = request.httpBody ?? Self.read(request.httpBodyStream)
        let code = ((try? JSONSerialization.jsonObject(with: body)) as? [String: Any])?["code"] as? String
        if code.flatMap(InviteCode.normalize) == Self.offlineCode {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let r = Self.server.handle(body: body)
        let resp = HTTPURLResponse(url: request.url ?? InviteConfig.mockURL, statusCode: r.status, httpVersion: "HTTP/1.1",
                                   headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: r.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func read(_ s: InputStream?) -> Data {
        guard let s else { return Data() }
        s.open(); defer { s.close() }
        var out = Data(); var buf = [UInt8](repeating: 0, count: 4096)
        while s.hasBytesAvailable { let n = s.read(&buf, maxLength: buf.count); if n <= 0 { break }; out.append(buf, count: n) }
        return out
    }
}

@MainActor
@Observable
final class InviteGate {
    static let shared = InviteGate()

    private(set) var state: InviteGateState = .disabled
    var busy = false
    var error: InviteActivationError?
    /// Activated on this screen: the page shows 已激活 until 开始使用.
    var justActivated = false
    @ObservationIgnored private var config: (url: URL, keys: [String: Data])?
    /// b31: department seat codes can be entered (an invite server is configured in this build).
    var available: Bool { config != nil }

    /// Decided once at launch (and again after a restore / retry), before the root view is drawn.
    func launch(hasExistingData: Bool, hasSeenIntro: Bool) {
        config = InviteConfig.resolve()
        let iid = InviteKeychain.installId()
        if InviteConfig.uiTestScenario == "activated", InviteKeychain.get("credential") == nil {
            // UI test: a credential the mock issued earlier for this install (activation then an app restart).
            let r = MockInviteURLProtocol.server.handle(body: InviteCode.requestBody(code: "OIOI-REVW-2K26", installId: iid))
            if case .success(let c) = InviteCode.parse(status: r.status, body: r.body, retryAfter: nil, installId: iid,
                                                       publicKeys: config?.keys ?? [:]) { InviteKeychain.set("credential", c.token) }
        }
        let d = InviteGatePolicy.decide(.init(
            configured: config != nil, installId: iid, publicKeys: config?.keys ?? [:],
            storedToken: InviteKeychain.get("credential"),
            storedExemption: InviteKeychain.get("exemption").flatMap(InviteExemption.init(rawValue:)),
            hasExistingData: hasExistingData, hasSeenIntro: hasSeenIntro))
        if let e = d.remember { InviteKeychain.set("exemption", e.rawValue) }
        if !justActivated { state = d.state }
    }

    /// 激活: one POST, then the credential is checked offline and kept.
    func activate(_ raw: String) async {
        guard !busy, let config else { return }
        error = nil
        guard let code = InviteCode.normalize(raw) else { error = .invalidFormat; return }
        busy = true
        defer { busy = false }
        let iid = InviteKeychain.installId()
        var req = URLRequest(url: config.url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 20)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = InviteCode.requestBody(code: code, installId: iid)
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 20
        cfg.waitsForConnectivity = false
        if InviteConfig.uiTestScenario != nil { cfg.protocolClasses = [MockInviteURLProtocol.self] }
        let session = URLSession(configuration: cfg)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (data, resp) = try await session.data(for: req)
            let http = resp as? HTTPURLResponse
            switch InviteCode.parse(status: http?.statusCode ?? 0, body: data, retryAfter: http?.value(forHTTPHeaderField: "Retry-After"),
                                    installId: iid, publicKeys: config.keys) {
            case .success(let c):
                InviteKeychain.set("credential", c.token)
                justActivated = true
            case .failure(let e):
                error = e
            }
        } catch {
            self.error = .network
        }
    }

    /// 开始使用 after 已激活.
    func finishActivation() {
        justActivated = false
        state = .activated
    }

    /// Joined a department space from the invite page (its owner passed the gate already).
    func noteJoinedSpace() {
        guard state == .required, InviteConfig.memberExempt else { return }
        InviteKeychain.set("exemption", InviteExemption.member.rawValue)
        state = .exempt(.member)
    }

    /// Restored an in-app library backup from the invite page (换机).
    func noteRestored(hasData: Bool) {
        guard state == .required, hasData else { return }
        InviteKeychain.set("exemption", InviteExemption.restored.rawValue)
        state = .exempt(.restored)
    }

    /// The text the page shows for the current error.
    var errorText: String? {
        guard let error else { return nil }
        if case .rateLimited(let s) = error { return LF("invite.error.rateLimited", Int64(max(1, (s + 59) / 60))) }
        return L(error.key)
    }

    /// UI tests: state probe.
    var probe: String {
        switch state {
        case .disabled: "disabled"
        case .exempt(let e): "exempt-\(e.rawValue)"
        case .activated: "activated"
        case .required: justActivated ? "justActivated" : "required"
        }
    }
}
