// OiOi Cohort Atlas · b31 licence (paid model): StoreKit 2, the 7-day Trial, department seat codes (b30 invite
// credentials with an end date), the locked state and the paywall flag the views read.
// The decision itself is CohortCore LicencePolicy (Licence.swift, tested on Linux).
//
// Build settings (Config/App.xcconfig → Info.plist):
//   PAYWALL_ENABLED   YES = paid model on (default NO: the app behaves as before b31; existing users are remembered)
//   PAID_FROM_BUILD   first paid build number; AppTransaction.originalAppVersion below it = existing user (empty = off)
// Products (App Store Connect, not created yet; local tests use Products.storekit):
//   com.oioiacademy.cohortatlas.full    non-consumable, US$799, Family Sharing on
//   com.oioiacademy.cohortatlas.trial7  non-consumable, $0, "7-day Trial" (guideline 3.1.1)
// UI tests: -CA_STORE <scenario> turns the paid model on against an in-process store (MockLicenceStore), no network.

import Foundation
import Observation
import StoreKit
import SwiftUI
import CohortCore

enum LicenceConfig {
    /// UI test scenario (-CA_STORE …); nil = not testing the paid model.
    static var uiTestScenario: String? { AppModel.isUITest ? AppModel.launchValue("-CA_STORE") : nil }

    static var paywallEnabled: Bool {
        if uiTestScenario != nil { return true }
        if AppModel.isUITest { return false }
        let v = InviteConfig.plist("OIOIPaywallEnabled").uppercased()
        return v == "YES" || v == "TRUE" || v == "1"
    }

    static var paidFromBuild: Int? { Int(InviteConfig.plist("OIOIPaidFromBuild")) }
}

/// What a locked install tried to do (the unlock screen says why it opened).
enum LicenceAction: String, Sendable {
    case welcome, addRecords, extract, newProject, settings, banner
}

struct StoreItem: Equatable, Sendable {
    var id: String
    var displayPrice: String
}

enum StorePurchaseOutcome: Equatable, Sendable { case success, cancelled, pending }

@MainActor
protocol LicenceStore: AnyObject {
    func products() async throws -> [StoreItem]
    func purchase(_ id: String) async throws -> StorePurchaseOutcome
    func entitlements() async -> [LicenceTransaction]
    func restore() async throws
    /// AppTransaction.originalAppVersion and its signed date (nil when not readable).
    func originalApp() async -> (version: String?, signed: Date?)
    func startListening(_ onChange: @escaping @Sendable @MainActor () -> Void)
}

// MARK: - App Store (StoreKit 2)

@MainActor
final class AppStoreLicenceStore: LicenceStore {
    private var cache: [String: Product] = [:]
    private var listener: Task<Void, Never>?

    func products() async throws -> [StoreItem] {
        let ps = try await Product.products(for: LicenceProduct.all)
        for p in ps { cache[p.id] = p }
        return ps.map { StoreItem(id: $0.id, displayPrice: $0.displayPrice) }
    }

    func purchase(_ id: String) async throws -> StorePurchaseOutcome {
        var product = cache[id]
        if product == nil { _ = try await products(); product = cache[id] }
        guard let product else { throw StoreKitError.notAvailableInStorefront }
        switch try await product.purchase() {
        case .success(let v):
            // Only an Apple-signed transaction counts; an unverified one unlocks nothing.
            guard case .verified(let t) = v else { throw StoreKitError.unknown }
            await t.finish()
            return .success
        case .pending: return .pending          // Ask to Buy / approval needed
        case .userCancelled: return .cancelled
        @unknown default: return .cancelled
        }
    }

    /// Verified transactions for our products, read on the device (works offline). Refunds: currentEntitlements drops a
    /// refunded product, so the latest transaction is read too to tell "refunded" from "never bought".
    func entitlements() async -> [LicenceTransaction] {
        var out: [LicenceTransaction] = []
        for await r in StoreKit.Transaction.currentEntitlements {
            if case .verified(let t) = r, LicenceProduct.all.contains(t.productID) { out.append(Self.map(t)) }
        }
        for id in LicenceProduct.all where !out.contains(where: { $0.productId == id }) {
            if let r = await StoreKit.Transaction.latest(for: id), case .verified(let t) = r { out.append(Self.map(t)) }
        }
        return out
    }

    nonisolated static func map(_ t: StoreKit.Transaction) -> LicenceTransaction {
        LicenceTransaction(productId: t.productID, purchaseDate: t.purchaseDate,
                           ownership: t.ownershipType == .familyShared ? .familyShared : .purchased,
                           revoked: t.revocationDate != nil, signedDate: t.signedDate)
    }

    func restore() async throws { try await AppStore.sync() }

    func originalApp() async -> (version: String?, signed: Date?) {
        guard let r = try? await AppTransaction.shared, case .verified(let a) = r else { return (nil, nil) }
        return (a.originalAppVersion, a.signedDate)
    }

    func startListening(_ onChange: @escaping @Sendable @MainActor () -> Void) {
        guard listener == nil else { return }
        // Family Sharing added / removed, refunds, a purchase on another device, Ask to Buy approved.
        listener = Task.detached {
            for await r in StoreKit.Transaction.updates {
                if case .verified(let t) = r { await t.finish() }
                await onChange()
            }
        }
    }
}

// MARK: - UI tests (in-process store)

/// -CA_STORE scenarios: new · trialActive · trialEnded · purchased · family · restore · pending · deptExpired ·
/// department · legacy · refunded. Dates are relative to now; prices as the US storefront shows them.
@MainActor
final class MockLicenceStore: LicenceStore {
    let scenario: String
    var owned: [LicenceTransaction] = []
    /// "restore": the purchase exists at the App Store but is only on this device after 恢复购买.
    private var atAppStore: [LicenceTransaction] = []

    init(scenario: String) {
        self.scenario = scenario
        let now = Date()
        switch scenario {
        case "trialActive": owned = [.init(productId: LicenceProduct.trial, purchaseDate: now.addingTimeInterval(-2 * 86_400))]
        case "trialEnded": owned = [.init(productId: LicenceProduct.trial, purchaseDate: now.addingTimeInterval(-8 * 86_400))]
        case "purchased": owned = [.init(productId: LicenceProduct.full, purchaseDate: now.addingTimeInterval(-3 * 86_400))]
        case "family": owned = [.init(productId: LicenceProduct.full, purchaseDate: now.addingTimeInterval(-3 * 86_400), ownership: .familyShared)]
        case "refunded": owned = [.init(productId: LicenceProduct.full, purchaseDate: now.addingTimeInterval(-3 * 86_400), revoked: true)]
        case "restore": atAppStore = [.init(productId: LicenceProduct.full, purchaseDate: now.addingTimeInterval(-40 * 86_400))]
        default: break
        }
    }

    func products() async throws -> [StoreItem] {
        [StoreItem(id: LicenceProduct.full, displayPrice: "US$799.00"), StoreItem(id: LicenceProduct.trial, displayPrice: "US$0.00")]
    }

    func purchase(_ id: String) async throws -> StorePurchaseOutcome {
        try? await Task.sleep(for: .milliseconds(400))
        if scenario == "pending" && id == LicenceProduct.full { return .pending }
        owned.append(.init(productId: id, purchaseDate: Date()))
        return .success
    }

    func entitlements() async -> [LicenceTransaction] { owned }

    func restore() async throws {
        try? await Task.sleep(for: .milliseconds(400))
        owned += atAppStore; atAppStore = []
    }

    func originalApp() async -> (version: String?, signed: Date?) { ("1.0", nil) }
    func startListening(_ onChange: @escaping @Sendable @MainActor () -> Void) {}
}

// MARK: - State

@MainActor
@Observable
final class LicenceManager {
    static let shared = LicenceManager()

    private(set) var status: LicenceStatus = .disabled
    /// The first decision with the App Store's transactions has been made (banners / the welcome paywall wait for it).
    private(set) var resolved = false
    private(set) var items: [String: StoreItem] = [:]
    private(set) var productsFailed = false
    private(set) var trialTaken = false
    /// "full" / "trial" / "restore" while that runs.
    var busy: String?
    /// One line under the buttons (pending approval, restore found nothing, store error).
    var message: String?
    var showPaywall = false
    var reason: LicenceAction = .settings
    var showDepartmentCode = false
    /// "Now" of the last decision (never earlier than any time seen before).
    private(set) var now = Date()

    @ObservationIgnored private var store: LicenceStore?
    @ObservationIgnored private var hasExistingData = false
    @ObservationIgnored private var hasSeenIntro = false

    var enabled: Bool { LicenceConfig.paywallEnabled }
    var fullPrice: String { items[LicenceProduct.full]?.displayPrice ?? LicenceProduct.fallbackFullPrice }
    var trialOffered: Bool { !trialTaken && status == .locked(.neverStarted) }
    var canPurchase: Bool { items[LicenceProduct.full] != nil }

    /// Decided at launch with the library open (same places as the b30 invite gate).
    func launch(hasExistingData: Bool, hasSeenIntro: Bool) {
        self.hasExistingData = hasExistingData
        self.hasSeenIntro = hasSeenIntro
        guard enabled else {
            // Free build: decide (and remember) only the era, synchronously.
            let d = LicencePolicy.decide(inputs(transactions: [], original: nil, signed: []))
            if let e = d.remember { InviteKeychain.set("licenceEra", e.rawValue) }
            status = .disabled; resolved = true
            return
        }
        if store == nil {
            if let s = LicenceConfig.uiTestScenario {
                store = MockLicenceStore(scenario: s)
                prepareUITest(s)
            } else {
                store = AppStoreLicenceStore()
            }
            store?.startListening { [weak self] in Task { await self?.refresh() } }
        }
        // Legacy is known at once (no flash of the locked banner for existing users).
        let d = LicencePolicy.decide(inputs(transactions: [], original: nil, signed: []))
        if d.status == .full(.legacy) { status = d.status; if let e = d.remember { InviteKeychain.set("licenceEra", e.rawValue) } }
        Task { await refresh(); await loadProducts() }
    }

    func refresh() async {
        guard enabled, let store else { return }
        let tx = await store.entitlements()
        var original = InviteKeychain.get("originalAppVersion")
        var signed: [Date] = tx.compactMap(\.signedDate)
        if original == nil, InviteKeychain.get("licenceEra") != LicenceEra.legacy.rawValue {
            let o = await store.originalApp()
            if let v = o.version { original = v; InviteKeychain.set("originalAppVersion", v) }
            if let s = o.signed { signed.append(s) }
        }
        let d = LicencePolicy.decide(inputs(transactions: tx, original: original, signed: signed))
        if let e = d.remember { InviteKeychain.set("licenceEra", e.rawValue) }
        trialTaken = !LicencePolicy.trialAvailable(tx)
        status = d.status
        resolved = true
    }

    func loadProducts() async {
        guard enabled, let store else { return }
        do {
            let ps = try await store.products()
            items = Dictionary(uniqueKeysWithValues: ps.map { ($0.id, $0) })
            productsFailed = ps.isEmpty
        } catch {
            productsFailed = true
        }
    }

    private func inputs(transactions: [LicenceTransaction], original: String?, signed: [Date]) -> LicencePolicy.Inputs {
        let high = InviteKeychain.get("licenceHighWater").flatMap(Double.init).map { Date(timeIntervalSince1970: $0) }
        let t = LicenceClock.effectiveNow(device: Date(), highWater: high, signed: signed)
        InviteKeychain.set("licenceHighWater", String(t.timeIntervalSince1970))
        now = t
        return .init(paywallEnabled: enabled,
                     storedEra: InviteKeychain.get("licenceEra").flatMap(LicenceEra.init(rawValue:)),
                     hasExistingData: hasExistingData, hasSeenIntro: hasSeenIntro,
                     inviteLegacy: InviteKeychain.get("exemption") == InviteExemption.legacy.rawValue,
                     originalAppVersion: original, paidFromBuild: LicenceConfig.paidFromBuild,
                     transactions: transactions, department: departmentPayload(), now: t)
    }

    /// The department seat credential (b30 activation), verified offline for this install.
    private func departmentPayload() -> InviteCredential.Payload? {
        guard let token = InviteKeychain.get("credential"), let keys = InviteConfig.resolve()?.keys else { return nil }
        return InviteCredential.verify(token, installId: InviteKeychain.installId(), publicKeys: keys)?.payload
    }

    /// Adding records, extraction, a new project: true = go ahead; false = the unlock screen opens instead.
    @discardableResult
    func requireFull(_ action: LicenceAction) -> Bool {
        if status.canCreate { return true }
        open(action)
        return false
    }

    func open(_ action: LicenceAction) {
        reason = action
        message = nil
        showPaywall = true
    }

    /// New install of the paid build: the unlock screen once, right after the welcome.
    func welcomeIfNeeded() {
        guard enabled, resolved, status == .locked(.neverStarted), !welcomedThisRun else { return }
        // UI tests reuse one simulator: only this run counts there.
        if !AppModel.isUITest, UserDefaults.standard.bool(forKey: "ca.paywall.welcomed") { return }
        welcomedThisRun = true
        UserDefaults.standard.set(true, forKey: "ca.paywall.welcomed")
        open(.welcome)
    }
    @ObservationIgnored private var welcomedThisRun = false

    func buy(_ id: String) async {
        guard let store, busy == nil else { return }
        busy = id == LicenceProduct.trial ? "trial" : "full"
        message = nil
        defer { busy = nil }
        do {
            switch try await store.purchase(id) {
            case .success:
                await refresh()
                if status.canCreate { showPaywall = false }
            case .pending: message = L("paywall.pending")
            case .cancelled: break
            }
        } catch {
            message = L("paywall.error.store")
        }
    }

    func restore() async {
        guard let store, busy == nil else { return }
        busy = "restore"
        message = nil
        defer { busy = nil }
        do {
            try await store.restore()
            await refresh()
            message = status.isPermanentOrLicensed ? L("paywall.restored") : L("paywall.restore.none")
        } catch {
            message = L("paywall.error.store")
        }
    }

    /// After a department code was activated (b30 flow in DepartmentCodeSheet).
    func departmentActivated() async {
        await refresh()
        if status.canCreate { showPaywall = false }
    }

    /// UI tests: install state that real use would have created earlier.
    private func prepareUITest(_ s: String) {
        // The demo library these scenarios start with was made in the paid build (not an existing user), except "legacy".
        if s != "legacy" { InviteKeychain.set("licenceEra", LicenceEra.paid.rawValue) }
        if s == "deptExpired" {
            let iid = InviteKeychain.installId()
            let now = Int(Date().timeIntervalSince1970)
            InviteKeychain.set("credential", MockInviteURLProtocol.server.issue(installId: iid, iat: now - 400 * 86_400, exp: now - 86_400))
        }
    }

    // MARK: text

    /// One line for Settings / the unlock screen.
    var statusText: String {
        switch status {
        case .disabled: L("licence.status.free")
        case .full(.legacy): L("licence.status.legacy")
        case .full(.purchased): L("licence.status.purchased")
        case .full(.familyShared): L("licence.status.family")
        case .full(.department(let until)):
            until.map { LFA("licence.status.departmentUntil", [Self.day($0)]) } ?? L("licence.status.department")
        case .full(.trial):
            LF("licence.status.trial", Int64(status.trialDaysLeft(now: now) ?? 0))
        case .locked(.neverStarted): L("licence.status.locked")
        case .locked(.trialEnded): L("licence.status.trialEnded")
        case .locked(.departmentExpired(let d)): LFA("licence.status.departmentExpired", [Self.day(d)])
        case .locked(.refunded): L("licence.status.refunded")
        }
    }

    static func day(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = AppLanguage.shared.locale
        f.timeZone = TimeZone(identifier: "Asia/Shanghai")
        f.dateStyle = .medium; f.timeStyle = .none
        return f.string(from: d)
    }
}
