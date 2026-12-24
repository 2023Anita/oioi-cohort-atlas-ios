// b31 inside the app process: the real StoreKit 2 path (AppStoreLicenceStore) against the local StoreKit test
// configuration StoreKit/Products.storekit (SKTestSession, no App Store account, nothing charged). The products match
// the plan, the 7-day Trial runs from the App Store transaction date, a purchase unlocks, a refund locks again,
// Ask to Buy is pending. The decisions themselves are CohortCore LicencePolicy (B31LicenceTests on Linux).

import XCTest
import StoreKit
import StoreKitTest
import CohortCore
@testable import CohortAtlas

@MainActor
final class B31StoreKitTests: XCTestCase {
    private var session: SKTestSession!

    override func setUp() async throws {
        let url = try XCTUnwrap(Bundle(for: B31StoreKitTests.self).url(forResource: "Products", withExtension: "storekit"),
                                "Products.storekit in the test bundle")
        session = try SKTestSession(contentsOf: url)
        session.resetToDefaultState()
        session.disableDialogs = true
        session.askToBuyEnabled = false
        session.clearTransactions()
    }

    override func tearDown() async throws {
        session?.clearTransactions()
        session = nil
    }

    private func decide(_ tx: [LicenceTransaction], now: Date = Date()) -> LicenceStatus {
        LicencePolicy.decide(.init(paywallEnabled: true, storedEra: .paid, hasExistingData: false, hasSeenIntro: false,
                                   transactions: tx, now: now)).status
    }

    /// Products can take a moment to appear in a fresh simulator session.
    private func loadProducts() async throws -> [Product] {
        var last: [Product] = []
        for _ in 0..<5 {
            last = try await Product.products(for: LicenceProduct.all)
            if last.count == LicenceProduct.all.count { return last }
            try await Task.sleep(for: .seconds(2))
        }
        if last.isEmpty {
            // The simulator's StoreKit test daemon refused the session (seen on unsigned CI builds: SKInternalErrorDomain 3,
            // "Error saving configuration file"). Reported as a skip, never as a pass; the flows are covered by B31UITests.
            print("B31SK SKIPPED: no products from SKTestSession on this simulator")
            throw XCTSkip("StoreKit test session unavailable on this simulator (no products)")
        }
        return last
    }

    func testProductsMatchThePlan() async throws {
        let ps = try await loadProducts()
        XCTAssertEqual(Set(ps.map(\.id)), Set(LicenceProduct.all))
        let full = try XCTUnwrap(ps.first { $0.id == LicenceProduct.full })
        XCTAssertEqual(full.type, .nonConsumable)
        XCTAssertEqual(full.price, Decimal(799))
        XCTAssertTrue(full.isFamilyShareable, "Family Sharing on the full version")
        let trial = try XCTUnwrap(ps.first { $0.id == LicenceProduct.trial })
        XCTAssertEqual(trial.type, .nonConsumable, "guideline 3.1.1: a $0 non-consumable")
        XCTAssertEqual(trial.price, Decimal(0))
        XCTAssertFalse(trial.isFamilyShareable)
        print("B31SK products full=\(full.displayName) \(full.displayPrice) trial=\(trial.displayName) \(trial.displayPrice)")
    }

    func testTrialRunsSevenDaysFromTheAppStoreDate() async throws {
        let store = AppStoreLicenceStore()
        _ = try await loadProducts()
        _ = try await store.products()
        let outcome = try await store.purchase(LicenceProduct.trial)
        XCTAssertEqual(outcome, .success)
        let tx = await store.entitlements()
        let t = try XCTUnwrap(tx.first { $0.productId == LicenceProduct.trial }, "trial transaction")
        XCTAssertLessThan(abs(t.purchaseDate.timeIntervalSinceNow), 600)
        XCTAssertFalse(LicencePolicy.trialAvailable(tx), "taken once per Apple ID")
        guard case .full(.trial(let ends)) = decide(tx) else { return XCTFail("trial active: \(decide(tx))") }
        XCTAssertEqual(ends.timeIntervalSince(t.purchaseDate), 7 * 86_400, accuracy: 1)
        XCTAssertEqual(decide(tx, now: t.purchaseDate.addingTimeInterval(8 * 86_400)),
                       .locked(.trialEnded(t.purchaseDate.addingTimeInterval(7 * 86_400))))
        print("B31SK trial ok start=\(t.purchaseDate)")
    }

    func testFullPurchaseUnlocksAndARefundLocksAgain() async throws {
        let store = AppStoreLicenceStore()
        _ = try await loadProducts()
        let outcome = try await store.purchase(LicenceProduct.full)
        XCTAssertEqual(outcome, .success)
        var tx = await store.entitlements()
        XCTAssertEqual(decide(tx), .full(.purchased))

        let sk = try XCTUnwrap(session.allTransactions().first { $0.productIdentifier == LicenceProduct.full })
        try session.refundTransaction(identifier: sk.identifier)
        var status = decide(tx)
        for _ in 0..<10 {
            tx = await store.entitlements()
            status = decide(tx)
            if status != .full(.purchased) { break }
            try await Task.sleep(for: .seconds(1))
        }
        XCTAssertEqual(status, .locked(.refunded))
        print("B31SK refund ok status=\(status.probe)")
    }

    func testAskToBuyIsPending() async throws {
        session.askToBuyEnabled = true
        let store = AppStoreLicenceStore()
        _ = try await loadProducts()
        let outcome = try await store.purchase(LicenceProduct.full)
        XCTAssertEqual(outcome, .pending)
        let tx = await store.entitlements()
        XCTAssertEqual(decide(tx), .locked(.neverStarted), "nothing unlocks before approval")
    }
}
