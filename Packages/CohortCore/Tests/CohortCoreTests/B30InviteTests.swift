// b30: invite-code gate — credential verification (cross-checked against the Worker's own output), the launch
// decision (who sees 输入邀请码), the Worker answers → errors, and the in-app mock server. Synthetic data only.

import Foundation
import XCTest
@testable import CohortCore

final class B30InviteTests: XCTestCase {
    // TEST-ONLY key pair, the same as server/invite/test/test-key.js (never deployed; Release builds refuse it).
    static let testPublic = Data(base64Encoded: "1qQTCWTFh4Tl8S7AJGZYSMUqfFPqhmPThrh7uNLEtpw=")!
    static let iid = "11111111-2222-4333-8444-555555555555"
    /// Made by the Worker code (server/invite/test/activate.test.js "fixture token"): install iid, code OIOI-XK7M-9PQR,
    /// iat 1800000000, kid k1. Ed25519 is deterministic, so the Node test prints exactly this.
    static let fixtureToken = "eyJ2IjoxLCJraWQiOiJrMSIsImlpZCI6IjExMTExMTExLTIyMjItNDMzMy04NDQ0LTU1NTU1NTU1NTU1NSIsImNoIjoiNGIxNzdhOGNiNDRkMTkwZjkzY2JmNmNlYWNlMmE3OGRiZmQ1Nzg1YmE4ZmZjMzExZDJhMDZkMzQ2NDVjMzA0MyIsImlhdCI6MTgwMDAwMDAwMH0.oLqN_iQYOesmRV29jBaO1QUYxjJBYGipDXSYBhVjsUyAIznc73OCPKZI8VkDdjch5h65Es_twPVCgtXXwfXJCg"
    var keys: [String: Data] { ["k1": Self.testPublic] }

    func testWorkerCredentialVerifiesOffline() throws {
        let c = try XCTUnwrap(InviteCredential.verify(Self.fixtureToken, installId: Self.iid, publicKeys: keys))
        XCTAssertEqual(c.payload.iid, Self.iid)
        XCTAssertEqual(c.payload.kid, "k1")
        XCTAssertEqual(c.payload.iat, 1_800_000_000)
        XCTAssertEqual(c.payload.ch, SyncCrypto.sha256Hex(Data("oioi-invite/v1:OIOI-XK7M-9PQR".utf8)))
    }

    func testCredentialRejectedWhenTamperedOtherInstallOrOtherKey() {
        XCTAssertNil(InviteCredential.verify(Self.fixtureToken, installId: "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee", publicKeys: keys))
        XCTAssertNil(InviteCredential.verify(Self.fixtureToken, installId: Self.iid, publicKeys: ["k2": Self.testPublic]))
        XCTAssertNil(InviteCredential.verify(Self.fixtureToken, installId: Self.iid,
                                             publicKeys: ["k1": InviteMockServer(codes: [:]).publicKey]))
        // payload edited (iat changed) with the old signature
        let parts = Self.fixtureToken.split(separator: ".").map(String.init)
        var body = String(decoding: Data(base64URL: parts[0])!, as: UTF8.self)
        body = body.replacingOccurrences(of: "1800000000", with: "1800000001")
        XCTAssertNil(InviteCredential.verify("\(Data(body.utf8).base64URL).\(parts[1])", installId: Self.iid, publicKeys: keys))
        // signature bit flipped
        var sig = Data(base64URL: parts[1])!; sig[0] ^= 1
        XCTAssertNil(InviteCredential.verify("\(parts[0]).\(sig.base64URL)", installId: Self.iid, publicKeys: keys))
        for junk in ["", ".", "abc", "a.b.c", "\(parts[0])."] {
            XCTAssertNil(InviteCredential.verify(junk, installId: Self.iid, publicKeys: keys), junk)
        }
    }

    func testNormalizeMatchesWorker() {
        XCTAssertEqual(InviteCode.normalize("OIOI-XK7M-9PQR"), "OIOI-XK7M-9PQR")
        XCTAssertEqual(InviteCode.normalize(" oioi xk7m 9pqr "), "OIOI-XK7M-9PQR")
        XCTAssertEqual(InviteCode.normalize("xk7m9pqr"), "OIOI-XK7M-9PQR")
        for bad in ["OIOI-XK0M-9PQR", "OIOI-XKOM-9PQR", "OIOI-XK1M-9PQR", "OIOI-XKIM-9PQR", "OIOI-XKLM-9PQR", "OIOI-XK7M-9PQ", "", "邀请码"] {
            XCTAssertNil(InviteCode.normalize(bad), bad)
        }
    }

    // MARK: launch decision

    func inputs(configured: Bool = true, token: String? = nil, exemption: InviteExemption? = nil,
                data: Bool = false, intro: Bool = false) -> InviteGatePolicy.Inputs {
        .init(configured: configured, installId: Self.iid, publicKeys: keys, storedToken: token, storedExemption: exemption,
              hasExistingData: data, hasSeenIntro: intro)
    }

    func testDecisionMatrix() {
        // new install, gate on → 输入邀请码
        XCTAssertEqual(InviteGatePolicy.decide(inputs()).state, .required)
        XCTAssertTrue(InviteGatePolicy.decide(inputs()).state.blocks)
        // build without server/key → no gate, nothing remembered for a new user
        XCTAssertEqual(InviteGatePolicy.decide(inputs(configured: false)).state, .disabled)
        XCTAssertNil(InviteGatePolicy.decide(inputs(configured: false)).remember)
        // existing users: data, or the welcome completed → exempt and remembered (also in an unconfigured build)
        XCTAssertEqual(InviteGatePolicy.decide(inputs(data: true)).state, .exempt(.legacy))
        XCTAssertEqual(InviteGatePolicy.decide(inputs(data: true)).remember, .legacy)
        XCTAssertEqual(InviteGatePolicy.decide(inputs(intro: true)).state, .exempt(.legacy))
        XCTAssertEqual(InviteGatePolicy.decide(inputs(configured: false, data: true)).remember, .legacy)
        // remembered exemption holds after every project was deleted
        for e in InviteExemption.allCases {
            XCTAssertEqual(InviteGatePolicy.decide(inputs(exemption: e)).state, .exempt(e))
            XCTAssertNil(InviteGatePolicy.decide(inputs(exemption: e)).remember)
        }
        // stored credential: valid → activated (offline), wrong install / junk → asked again
        XCTAssertEqual(InviteGatePolicy.decide(inputs(token: Self.fixtureToken)).state, .activated)
        var other = inputs(token: Self.fixtureToken); other.installId = "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"
        XCTAssertEqual(InviteGatePolicy.decide(other).state, .required)
        XCTAssertEqual(InviteGatePolicy.decide(inputs(token: "junk")).state, .required)
    }

    // MARK: Worker answers → errors

    func testParseWorkerAnswers() {
        func p(_ s: Int, _ body: String, _ ra: String? = nil) -> Result<InviteCredential, InviteActivationError> {
            InviteCode.parse(status: s, body: Data(body.utf8), retryAfter: ra, installId: Self.iid, publicKeys: keys)
        }
        if case .success(let c) = p(200, "{\"ok\":true,\"credential\":\"\(Self.fixtureToken)\"}") {
            XCTAssertEqual(c.token, Self.fixtureToken)
        } else { XCTFail("valid credential") }
        XCTAssertEqual(p(200, "{\"ok\":true,\"credential\":\"x.y\"}"), .failure(.server))
        XCTAssertEqual(p(404, "{\"ok\":false,\"error\":\"code_invalid\"}"), .failure(.invalid))
        XCTAssertEqual(p(409, "{\"ok\":false,\"error\":\"code_used\"}"), .failure(.used))
        XCTAssertEqual(p(410, "{\"ok\":false,\"error\":\"code_expired\"}"), .failure(.expired))
        XCTAssertEqual(p(410, "{\"ok\":false,\"error\":\"code_revoked\"}"), .failure(.revoked))
        XCTAssertEqual(p(429, "{\"ok\":false,\"error\":\"rate_limited\"}", "120"), .failure(.rateLimited(retryAfter: 120)))
        XCTAssertEqual(p(500, "{\"ok\":false,\"error\":\"server_error\"}"), .failure(.server))
        XCTAssertEqual(p(502, "<html>bad gateway</html>"), .failure(.server))
        XCTAssertEqual(InviteActivationError.network.key, "invite.error.network")
    }

    func testRequestBodyCarriesOnlyCodeAndInstallId() throws {
        let o = try XCTUnwrap(JSONSerialization.jsonObject(with: InviteCode.requestBody(code: "OIOI-XK7M-9PQR", installId: Self.iid)) as? [String: String])
        XCTAssertEqual(o, ["code": "OIOI-XK7M-9PQR", "install_id": Self.iid])
    }

    // MARK: mock server (what the UI tests talk to) behaves like the Worker

    func testMockServerFlow() {
        let s = InviteMockServer.uiTestServer()
        let k = ["k1": s.publicKey]
        func act(_ code: String, _ iid: String = B30InviteTests.iid) -> Result<InviteCredential, InviteActivationError> {
            let r = s.handle(body: InviteCode.requestBody(code: code, installId: iid))
            return InviteCode.parse(status: r.status, body: r.body, retryAfter: nil, installId: iid, publicKeys: k)
        }
        guard case .success(let first) = act("oioi test gd26") else { return XCTFail("fresh code activates") }
        guard case .success(let again) = act("OIOI-TEST-GD26") else { return XCTFail("same install again") }
        XCTAssertEqual(first.payload.iat, again.payload.iat)
        XCTAssertEqual(act("OIOI-TEST-GD26", "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"), .failure(.used))
        XCTAssertEqual(act("OIOI-USED-2K26"), .failure(.used))
        XCTAssertEqual(act("OIOI-EXPD-2K26"), .failure(.expired))
        XCTAssertEqual(act("OIOI-RVKD-2K26"), .failure(.revoked))
        XCTAssertEqual(act("OIOI-ZZZZ-ZZZZ"), .failure(.invalid))
        for n in 0..<4 {
            if case .failure = act("OIOI-REVW-2K26", "review-install-00000000\(n)") { XCTFail("review code is unlimited") }
        }
        // the credential the mock issued unlocks the gate offline with the mock's key
        var i = inputs(token: first.token); i.publicKeys = k
        XCTAssertEqual(InviteGatePolicy.decide(i).state, .activated)
    }
}
