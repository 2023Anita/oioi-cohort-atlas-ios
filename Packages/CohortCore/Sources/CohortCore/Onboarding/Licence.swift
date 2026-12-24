// OiOi Cohort Atlas · b31 licence (paid model). Pure logic, tested on Linux (B31LicenceTests).
//
// Who gets the full app, in this order:
//   • paywall off in this build                      → .disabled (as before b31; existing users are still remembered)
//   • existing user (used the app before the paid build) → .full(.legacy), remembered forever
//   • full version bought (non-consumable IAP)       → .full(.purchased)
//   • … shared by a family organiser (Family Sharing) → .full(.familyShared)
//   • department seat code, credential verified offline, not past its end date → .full(.department(until:))
//   • 7-day Trial ($0 non-consumable) started less than 7 days ago (App Store purchase date) → .full(.trial(ends:))
//   • otherwise → .locked(reason): existing data stays viewable / exportable; adding records, extraction and new
//     projects ask for the unlock screen.
// "Now" never goes backwards: max(device clock, the highest time seen before, App Store signed dates).

import Foundation

public enum LicenceProduct {
    public static let full = "com.oioiacademy.cohortatlas.full"
    public static let trial = "com.oioiacademy.cohortatlas.trial7"
    public static let all = [full, trial]
    public static let trialDays = 7
    /// Shown only when StoreKit gives no product (offline before the first load): the US price.
    public static let fallbackFullPrice = "US$799"
}

/// Whether this install belongs to the time before the paid build (free forever) or after it.
public enum LicenceEra: String, Codable, Sendable { case legacy, paid }

public enum LicenceSource: Equatable, Sendable {
    case legacy
    case purchased
    case familyShared
    case department(until: Date?)
    case trial(ends: Date)
}

public enum LockReason: Equatable, Sendable {
    case neverStarted
    case trialEnded(Date)
    case departmentExpired(Date)
    case refunded
}

public enum LicenceStatus: Equatable, Sendable {
    case disabled
    case full(LicenceSource)
    case locked(LockReason)

    /// Adding records, extraction and new projects are allowed.
    public var canCreate: Bool { if case .locked = self { return false }; return true }
    public var isLocked: Bool { !canCreate }
    /// Bought, shared, legacy or department — nothing to sell any more (trial is still "not full").
    public var isPermanentOrLicensed: Bool {
        switch self {
        case .disabled: true
        case .full(.trial): false
        case .full: true
        case .locked: false
        }
    }
    /// Days left in the trial, rounded up (nil when not in a trial).
    public func trialDaysLeft(now: Date) -> Int? {
        guard case .full(.trial(let ends)) = self else { return nil }
        return max(0, Int((ends.timeIntervalSince(now) / 86_400).rounded(.up)))
    }
    /// UI test / log probe.
    public var probe: String {
        switch self {
        case .disabled: "disabled"
        case .full(.legacy): "legacy"
        case .full(.purchased): "purchased"
        case .full(.familyShared): "family"
        case .full(.department): "department"
        case .full(.trial): "trial"
        case .locked(.neverStarted): "locked-new"
        case .locked(.trialEnded): "locked-trialEnded"
        case .locked(.departmentExpired): "locked-deptExpired"
        case .locked(.refunded): "locked-refunded"
        }
    }
}

/// One verified App Store transaction for one of our products (StoreKit 2, `.verified` only).
public struct LicenceTransaction: Equatable, Sendable {
    public enum Ownership: String, Sendable { case purchased, familyShared }
    public var productId: String
    public var purchaseDate: Date
    public var ownership: Ownership
    public var revoked: Bool
    public var signedDate: Date?
    public init(productId: String, purchaseDate: Date, ownership: Ownership = .purchased, revoked: Bool = false, signedDate: Date? = nil) {
        self.productId = productId; self.purchaseDate = purchaseDate; self.ownership = ownership
        self.revoked = revoked; self.signedDate = signedDate
    }
}

public enum LicenceClock {
    /// The time used for trial and department ends: never earlier than any time seen before or any App Store signature.
    public static func effectiveNow(device: Date, highWater: Date?, signed: [Date]) -> Date {
        ([device] + [highWater].compactMap { $0 } + signed).max() ?? device
    }
}

public enum LicencePolicy {
    public struct Inputs: Sendable {
        public var paywallEnabled: Bool
        /// Remembered era (Keychain); nil = first launch of a build that decides it.
        public var storedEra: LicenceEra?
        /// Projects (hence patients / records) in the library at this launch.
        public var hasExistingData: Bool
        /// The welcome (使用须知) was completed before this launch.
        public var hasSeenIntro: Bool
        /// b30 remembered this install as an existing user.
        public var inviteLegacy: Bool
        /// AppTransaction.originalAppVersion (CFBundleVersion of the first download); nil / non-numeric = unknown.
        public var originalAppVersion: String?
        /// First paid build number (Info.plist); nil = rule off.
        public var paidFromBuild: Int?
        public var transactions: [LicenceTransaction]
        /// Department credential payload (already verified offline for this install), if any.
        public var department: InviteCredential.Payload?
        public var now: Date
        public init(paywallEnabled: Bool, storedEra: LicenceEra?, hasExistingData: Bool, hasSeenIntro: Bool,
                    inviteLegacy: Bool = false, originalAppVersion: String? = nil, paidFromBuild: Int? = nil,
                    transactions: [LicenceTransaction] = [], department: InviteCredential.Payload? = nil, now: Date) {
            self.paywallEnabled = paywallEnabled; self.storedEra = storedEra; self.hasExistingData = hasExistingData
            self.hasSeenIntro = hasSeenIntro; self.inviteLegacy = inviteLegacy; self.originalAppVersion = originalAppVersion
            self.paidFromBuild = paidFromBuild; self.transactions = transactions; self.department = department; self.now = now
        }
    }

    /// The first download was a build before the first paid one (App Store signed; survives delete + reinstall).
    public static func downloadedBeforePaid(_ original: String?, paidFromBuild: Int?) -> Bool {
        guard let p = paidFromBuild, let o = original?.trimmingCharacters(in: .whitespaces), !o.contains("."),
              let b = Int(o) else { return false }
        return b < p
    }

    /// The status, and an era to remember now (nil = nothing new to store).
    public static func decide(_ i: Inputs) -> (status: LicenceStatus, remember: LicenceEra?) {
        let usedBefore = i.hasExistingData || i.hasSeenIntro || i.inviteLegacy
        let storeBefore = downloadedBeforePaid(i.originalAppVersion, paidFromBuild: i.paidFromBuild)
        var remember: LicenceEra?
        var era = i.storedEra
        if era == nil {
            if !i.paywallEnabled {
                // Free build: only someone who has really used the app is remembered (legacy); a fresh install stays
                // undecided so the first paid build decides it.
                if usedBefore || storeBefore { era = .legacy; remember = .legacy }
            } else {
                era = (usedBefore || storeBefore) ? .legacy : .paid
                remember = era
            }
        } else if era == .paid && storeBefore {
            // A paid-era mark but the App Store says the first download predates the paid build (e.g. the app was
            // deleted and the paid build installed fresh before AppTransaction could be read): legacy wins.
            era = .legacy; remember = .legacy
        }
        guard i.paywallEnabled else { return (.disabled, remember) }
        if era == .legacy { return (.full(.legacy), remember) }

        let ours = i.transactions.filter { LicenceProduct.all.contains($0.productId) }
        let full = ours.filter { $0.productId == LicenceProduct.full }
        if full.contains(where: { !$0.revoked && $0.ownership == .purchased }) { return (.full(.purchased), remember) }
        if full.contains(where: { !$0.revoked && $0.ownership == .familyShared }) { return (.full(.familyShared), remember) }

        var deptExpired: Date?
        if let d = i.department {
            if let exp = d.exp {
                let end = Date(timeIntervalSince1970: TimeInterval(exp))
                if i.now < end { return (.full(.department(until: end)), remember) }
                deptExpired = end
            } else {
                return (.full(.department(until: nil)), remember)
            }
        }

        var trialEnded: Date?
        if let t = ours.filter({ $0.productId == LicenceProduct.trial && !$0.revoked }).map(\.purchaseDate).min() {
            let ends = t.addingTimeInterval(TimeInterval(LicenceProduct.trialDays * 86_400))
            if i.now < ends { return (.full(.trial(ends: ends)), remember) }
            trialEnded = ends
        }
        if let d = deptExpired { return (.locked(.departmentExpired(d)), remember) }
        if let t = trialEnded { return (.locked(.trialEnded(t)), remember) }
        if full.contains(where: \.revoked) { return (.locked(.refunded), remember) }
        return (.locked(.neverStarted), remember)
    }

    /// Show the trial card: a trial product exists and this Apple ID never took it.
    public static func trialAvailable(_ transactions: [LicenceTransaction]) -> Bool {
        !transactions.contains { $0.productId == LicenceProduct.trial }
    }
}
