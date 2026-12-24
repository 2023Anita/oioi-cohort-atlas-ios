// b31 licence (paid model): LicencePolicy.decide, the clock that never goes backwards, department credentials with
// an end date (exp), and the b30 credential format still verifying with the new optional field.

import Foundation
import XCTest
@testable import CohortCore
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

final class B31LicenceTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_798_000_000)
    func days(_ n: Double) -> TimeInterval { n * 86_400 }

    func inputs(paywall: Bool = true, era: LicenceEra? = .paid, data: Bool = false, intro: Bool = false,
                original: String? = nil, paidFrom: Int? = nil, tx: [LicenceTransaction] = [],
                dept: InviteCredential.Payload? = nil, now: Date? = nil) -> LicencePolicy.Inputs {
        .init(paywallEnabled: paywall, storedEra: era, hasExistingData: data, hasSeenIntro: intro,
              originalAppVersion: original, paidFromBuild: paidFrom, transactions: tx, department: dept, now: now ?? t0)
    }

    func testEraIsDecidedOnceAndExistingUsersStayFree() {
        // First launch of the paid build with a library → legacy, remembered.
        var d = LicencePolicy.decide(inputs(era: nil, data: true))
        XCTAssertEqual(d.status, .full(.legacy)); XCTAssertEqual(d.remember, .legacy)
        d = LicencePolicy.decide(inputs(era: nil, intro: true))
        XCTAssertEqual(d.status, .full(.legacy)); XCTAssertEqual(d.remember, .legacy)
        // Remembered legacy, library deleted later → still free.
        d = LicencePolicy.decide(inputs(era: .legacy))
        XCTAssertEqual(d.status, .full(.legacy)); XCTAssertNil(d.remember)
        // Fresh install of the paid build → paid era, remembered; after the welcome it is NOT legacy (b30 would have said so).
        d = LicencePolicy.decide(inputs(era: nil))
        XCTAssertEqual(d.status, .locked(.neverStarted)); XCTAssertEqual(d.remember, .paid)
        d = LicencePolicy.decide(inputs(era: .paid, data: true, intro: true))
        XCTAssertEqual(d.status, .locked(.neverStarted)); XCTAssertNil(d.remember)
        // b30 legacy exemption counts at the first decision.
        d = LicencePolicy.decide(.init(paywallEnabled: true, storedEra: nil, hasExistingData: false, hasSeenIntro: false,
                                       inviteLegacy: true, now: t0))
        XCTAssertEqual(d.status, .full(.legacy))
    }

    func testFreeBuildRemembersOnlyRealUse() {
        var d = LicencePolicy.decide(inputs(paywall: false, era: nil))
        XCTAssertEqual(d.status, .disabled); XCTAssertNil(d.remember, "a fresh install stays undecided")
        d = LicencePolicy.decide(inputs(paywall: false, era: nil, data: true))
        XCTAssertEqual(d.status, .disabled); XCTAssertEqual(d.remember, .legacy)
        XCTAssertTrue(LicenceStatus.disabled.canCreate)
    }

    func testOriginalAppVersionFromTheAppStore() {
        XCTAssertTrue(LicencePolicy.downloadedBeforePaid("26", paidFromBuild: 31))
        XCTAssertFalse(LicencePolicy.downloadedBeforePaid("31", paidFromBuild: 31))
        XCTAssertFalse(LicencePolicy.downloadedBeforePaid("1.0", paidFromBuild: 31), "sandbox / TestFlight: unknown")
        XCTAssertFalse(LicencePolicy.downloadedBeforePaid("26", paidFromBuild: nil), "rule off")
        XCTAssertFalse(LicencePolicy.downloadedBeforePaid(nil, paidFromBuild: 31))
        // Reinstalled after deleting an old download: legacy, even over a paid-era mark.
        var d = LicencePolicy.decide(inputs(era: nil, original: "12", paidFrom: 31))
        XCTAssertEqual(d.status, .full(.legacy))
        d = LicencePolicy.decide(inputs(era: .paid, original: "12", paidFrom: 31))
        XCTAssertEqual(d.status, .full(.legacy)); XCTAssertEqual(d.remember, .legacy)
        d = LicencePolicy.decide(inputs(era: nil, original: "40", paidFrom: 31))
        XCTAssertEqual(d.status, .locked(.neverStarted))
    }

    func testPurchaseFamilyRefund() {
        let bought = LicenceTransaction(productId: LicenceProduct.full, purchaseDate: t0 - days(30))
        XCTAssertEqual(LicencePolicy.decide(inputs(tx: [bought])).status, .full(.purchased))
        let shared = LicenceTransaction(productId: LicenceProduct.full, purchaseDate: t0 - days(30), ownership: .familyShared)
        XCTAssertEqual(LicencePolicy.decide(inputs(tx: [shared])).status, .full(.familyShared))
        XCTAssertEqual(LicencePolicy.decide(inputs(tx: [shared, bought])).status, .full(.purchased), "own purchase first")
        var refunded = bought; refunded.revoked = true
        XCTAssertEqual(LicencePolicy.decide(inputs(tx: [refunded])).status, .locked(.refunded))
        // Someone else's product id is ignored.
        let other = LicenceTransaction(productId: "com.example.other", purchaseDate: t0)
        XCTAssertEqual(LicencePolicy.decide(inputs(tx: [other])).status, .locked(.neverStarted))
        XCTAssertTrue(LicenceStatus.full(.purchased).isPermanentOrLicensed)
        XCTAssertFalse(LicenceStatus.full(.trial(ends: t0)).isPermanentOrLicensed)
    }

    func testTrialSevenDaysFromTheAppStoreDate() {
        let start = t0 - days(2)
        let trial = LicenceTransaction(productId: LicenceProduct.trial, purchaseDate: start)
        let s = LicencePolicy.decide(inputs(tx: [trial])).status
        XCTAssertEqual(s, .full(.trial(ends: start + days(7))))
        XCTAssertEqual(s.trialDaysLeft(now: t0), 5)
        XCTAssertEqual(s.trialDaysLeft(now: t0 + days(4.5)), 1)
        XCTAssertTrue(s.canCreate)
        // Day 7 exactly → ended.
        let ended = LicencePolicy.decide(inputs(tx: [trial], now: start + days(7))).status
        XCTAssertEqual(ended, .locked(.trialEnded(start + days(7))))
        XCTAssertFalse(ended.canCreate)
        // A purchase after the trial wins.
        let bought = LicenceTransaction(productId: LicenceProduct.full, purchaseDate: t0)
        XCTAssertEqual(LicencePolicy.decide(inputs(tx: [trial, bought], now: t0 + days(30))).status, .full(.purchased))
        XCTAssertFalse(LicencePolicy.trialAvailable([trial]))
        XCTAssertTrue(LicencePolicy.trialAvailable([bought]))
        XCTAssertTrue(LicencePolicy.trialAvailable([]))
    }

    func testClockNeverGoesBackwards() {
        let start = t0 - days(6)
        let trial = LicenceTransaction(productId: LicenceProduct.trial, purchaseDate: start)
        // Device clock set back 10 days; the highest time seen before was t0 + 2 days → trial over anyway.
        let now = LicenceClock.effectiveNow(device: t0 - days(10), highWater: t0 + days(2), signed: [])
        XCTAssertEqual(now, t0 + days(2))
        XCTAssertEqual(LicencePolicy.decide(inputs(tx: [trial], now: now)).status, .locked(.trialEnded(start + days(7))))
        // A newer App Store signature also counts.
        XCTAssertEqual(LicenceClock.effectiveNow(device: t0, highWater: nil, signed: [t0 + 100, t0 - 100]), t0 + 100)
        XCTAssertEqual(LicenceClock.effectiveNow(device: t0, highWater: nil, signed: []), t0)
    }

    func testDepartmentCodeWithAndWithoutEnd() {
        let end = t0 + days(300)
        let p = InviteCredential.Payload(v: 1, kid: "k1", iid: "iid-0000000000000001", ch: "x", iat: Int(t0.timeIntervalSince1970), exp: Int(end.timeIntervalSince1970))
        XCTAssertEqual(LicencePolicy.decide(inputs(dept: p)).status, .full(.department(until: end)))
        XCTAssertEqual(LicencePolicy.decide(inputs(dept: p, now: end)).status, .locked(.departmentExpired(end)))
        // Expired department, but a running trial still opens the app.
        let trial = LicenceTransaction(productId: LicenceProduct.trial, purchaseDate: end - days(1))
        XCTAssertEqual(LicencePolicy.decide(inputs(tx: [trial], dept: p, now: end)).status, .full(.trial(ends: end + days(6))))
        // Ended trial + expired department → the department reason is shown.
        let oldTrial = LicenceTransaction(productId: LicenceProduct.trial, purchaseDate: t0 - days(30))
        XCTAssertEqual(LicencePolicy.decide(inputs(tx: [oldTrial], dept: p, now: end + 10)).status, .locked(.departmentExpired(end)))
        // App Review code: no end.
        var r = p; r.exp = nil
        XCTAssertEqual(LicencePolicy.decide(inputs(dept: r, now: t0 + days(9999))).status, .full(.department(until: nil)))
        // Purchase outranks the department code.
        let bought = LicenceTransaction(productId: LicenceProduct.full, purchaseDate: t0)
        XCTAssertEqual(LicencePolicy.decide(inputs(tx: [bought], dept: p)).status, .full(.purchased))
    }

    func testCredentialWithExpVerifiesAndOldFormatStillDoes() throws {
        let key = Curve25519.Signing.PrivateKey()
        let keys = ["k1": key.publicKey.rawRepresentation]
        let iid = "iid-0000000000000001"
        func token(_ json: String) throws -> String {
            let body = Data(json.utf8)
            return "\(body.base64URL).\(try key.signature(for: body).base64URL)"
        }
        let withExp = try token("{\"v\":1,\"kid\":\"k1\",\"iid\":\"\(iid)\",\"ch\":\"ab\",\"iat\":1798000000,\"exp\":1830000000}")
        XCTAssertEqual(InviteCredential.verify(withExp, installId: iid, publicKeys: keys)?.payload.exp, 1_830_000_000)
        let old = try token("{\"v\":1,\"kid\":\"k1\",\"iid\":\"\(iid)\",\"ch\":\"ab\",\"iat\":1798000000}")
        let c = InviteCredential.verify(old, installId: iid, publicKeys: keys)
        XCTAssertNotNil(c); XCTAssertNil(c?.payload.exp)
        // The mock server (UI tests) issues exp for a code with an end date.
        let server = InviteMockServer(codes: ["OIOI-TEST-GD26": .init(expiresAt: 1_830_000_000)], key: key)
        let r = server.handle(body: InviteCode.requestBody(code: "OIOI-TEST-GD26", installId: iid))
        guard case .success(let cred) = InviteCode.parse(status: r.status, body: r.body, retryAfter: nil, installId: iid, publicKeys: keys)
        else { return XCTFail("mock activation") }
        XCTAssertEqual(cred.payload.exp, 1_830_000_000)
    }

    func testProbes() {
        XCTAssertEqual(LicenceStatus.locked(.trialEnded(t0)).probe, "locked-trialEnded")
        XCTAssertEqual(LicenceStatus.full(.department(until: nil)).probe, "department")
        XCTAssertEqual(LicenceProduct.trialDays, 7)
        XCTAssertEqual(LicenceProduct.all.count, 2)
    }
}
