//
//  SubscriptionManager.swift
//  ledger
//

import Foundation
import Observation
import StoreKit

@MainActor
@Observable
final class SubscriptionManager {
    static let monthlyID = "work.spyglee.ledger.pro.monthly"
    static let yearlyID = "work.spyglee.ledger.pro.yearly"
    static let productIDs = [monthlyID, yearlyID]

    private static let subscribedCacheKey = "proWasSubscribed"
    /// Only results verified in the production App Store are kept. A new key, so a value saved
    /// by an earlier TestFlight build is never trusted.
    private static let originalPurchaseKey = "originalPurchase.production"

    enum ProductsState: Equatable {
        case loading
        case loaded
        case failed(offline: Bool)
    }

    enum PurchaseOutcome: Equatable {
        case purchased
        case cancelled
        /// Waiting for approval, e.g. Ask to Buy; Pro unlocks when the transaction arrives.
        case pending
        /// StoreKit couldn't verify the transaction, so Pro isn't unlocked.
        case unverified
        case offline
        case failed
    }

    enum RestoreOutcome: Equatable {
        case restored
        case nothingToRestore
        case cancelled
        case offline
        case failed
    }

    /// Pro from verified, unrevoked transactions only (including a billing grace period).
    private(set) var hasVerifiedSubscription: Bool

    #if DEBUG
    /// Debug builds only: treats the app as subscribed without a purchase, for testing.
    var debugActsAsSubscriber: Bool {
        didSet { defaults.set(debugActsAsSubscriber, forKey: DebugAccess.actsAsSubscriberKey) }
    }
    #endif

    /// Whether Pro features are unlocked.
    var isSubscribed: Bool {
        #if DEBUG
        if debugActsAsSubscriber { return true }
        #endif
        return hasVerifiedSubscription
    }
    private(set) var activeProductID: String?
    private(set) var productsState: ProductsState = .loading
    private(set) var offer: PaywallOffer?
    private(set) var originalPurchase: OriginalPurchase

    let scanCounter: ScanCounter
    private let defaults: UserDefaults
    private var products: [Product] = []

    init(scanCounter: ScanCounter? = nil, defaults: UserDefaults = .standard) {
        self.scanCounter = scanCounter ?? ScanCounter()
        self.defaults = defaults
        // Until StoreKit answers, keep what was last known, so Pro doesn't flicker off at launch.
        hasVerifiedSubscription = defaults.bool(forKey: Self.subscribedCacheKey)
        #if DEBUG
        debugActsAsSubscriber = defaults.bool(forKey: DebugAccess.actsAsSubscriberKey)
        #endif
        originalPurchase = defaults.string(forKey: Self.originalPurchaseKey).flatMap(OriginalPurchase.init) ?? .unknown
    }

    var access: ProAccess {
        ProAccess(isSubscribed: isSubscribed, originalPurchase: effectiveOriginalPurchase, reading: .current)
    }

    private var effectiveOriginalPurchase: OriginalPurchase {
        #if DEBUG
        if DebugAccess.actsAsLegacyUser { return .legacy }
        #endif
        return originalPurchase
    }

    // MARK: - Launch

    /// Listens for transactions for as long as the app runs; start it at launch.
    func observeTransactionUpdates() async {
        await refreshEntitlements()
        for await result in StoreKit.Transaction.updates {
            // Grant access first and finish only afterwards, so a crash can't lose a purchase.
            await refreshEntitlements()
            if case .verified(let transaction) = result {
                await transaction.finish()
            }
            // A purchase, refund or expiry can change whether the trial is still on offer.
            await refreshOffer()
        }
    }

    /// Picks up renewals, expiry, grace periods and plan changes made outside the app.
    func observeSubscriptionStatus() async {
        for await _ in Product.SubscriptionInfo.Status.updates {
            await refreshEntitlements()
            await refreshOffer()
        }
    }

    func loadProducts() async {
        productsState = .loading
        do {
            products = try await Product.products(for: Self.productIDs)
            guard !products.isEmpty else {
                productsState = .failed(offline: false)
                return
            }
            offer = await PaywallOffer.make(from: products)
            productsState = .loaded
        } catch {
            productsState = .failed(offline: Self.isOffline(error))
        }
    }

    /// Checks trial eligibility again; call whenever the paywall opens. Trial wording is hidden
    /// while the check runs, so a used trial is never offered.
    func refreshOffer() async {
        guard productsState == .loaded, let current = offer else { return }
        offer = current.withoutTrial
        // Freshly loaded products; if that fails, e.g. offline, eligibility stays unknown
        // and the paywall keeps showing plain subscription wording.
        guard let fresh = try? await Product.products(for: Self.productIDs), !fresh.isEmpty else { return }
        products = fresh
        offer = await PaywallOffer.make(from: fresh)
    }

    /// Reads entitlements from StoreKit's on-device cache, so it also works offline.
    func refreshEntitlements() async {
        var active: StoreKit.Transaction?
        for await result in StoreKit.Transaction.currentEntitlements {
            guard case .verified(let transaction) = result,
                  Self.productIDs.contains(transaction.productID),
                  transaction.revocationDate == nil else { continue }
            if let expiration = transaction.expirationDate, expiration < .now { continue }
            active = transaction
        }
        var subscribed = active != nil
        if !subscribed {
            subscribed = await isInBillingGracePeriod()
        }
        hasVerifiedSubscription = subscribed
        activeProductID = active?.productID
        defaults.set(subscribed, forKey: Self.subscribedCacheKey)
    }

    /// Subscribers keep full access while Apple retries billing in a grace period.
    private func isInBillingGracePeriod() async -> Bool {
        for id in Self.productIDs {
            guard case .verified(let transaction)? = await StoreKit.Transaction.latest(for: id),
                  transaction.revocationDate == nil,
                  let status = await transaction.subscriptionStatus else { continue }
            if status.state == .inGracePeriod { return true }
        }
        return false
    }

    // MARK: - Purchases

    func purchase(_ plan: PaywallOffer.Plan) async -> PurchaseOutcome {
        guard let product = products.first(where: { $0.id == plan.id }) else { return .failed }
        do {
            switch try await product.purchase() {
            case .success(.verified(let transaction)):
                await refreshEntitlements()
                await transaction.finish()
                return .purchased
            case .success(.unverified):
                return .unverified
            case .userCancelled:
                return .cancelled
            case .pending:
                return .pending
            @unknown default:
                return .failed
            }
        } catch StoreKitError.userCancelled {
            return .cancelled
        } catch {
            return Self.isOffline(error) ? .offline : .failed
        }
    }

    func restore() async -> RestoreOutcome {
        do {
            try await AppStore.sync()
        } catch StoreKitError.userCancelled {
            return .cancelled
        } catch {
            // Entitlements already on the device still count, even when the sync failed.
            await refreshEntitlements()
            if hasVerifiedSubscription { return .restored }
            return Self.isOffline(error) ? .offline : .failed
        }
        await refreshEntitlements()
        return hasVerifiedSubscription ? .restored : .nothingToRestore
    }

    static func isOffline(_ error: Error) -> Bool {
        if case StoreKitError.networkError = error { return true }
        return error is URLError
    }

    // MARK: - Existing 1.0 users

    /// Verifies who first installed 1.0, once per launch until a production result is saved.
    /// Failures are retried with growing pauses, and scanning stays unlimited in the meantime.
    func verifyOriginalPurchase() async {
        guard defaults.string(forKey: Self.originalPurchaseKey) == nil else { return }
        var pause = Duration.seconds(30)
        while !Task.isCancelled {
            if let transaction = await Self.fetchAppTransaction() {
                record(originalAppVersion: transaction.originalAppVersion, environment: transaction.environment)
                return
            }
            try? await Task.sleep(for: pause)
            pause = min(pause * 2, .seconds(3600))
        }
    }

    private static func fetchAppTransaction() async -> AppTransaction? {
        guard case .verified(let transaction)? = try? await AppTransaction.shared else { return nil }
        return transaction
    }

    /// Sandbox and TestFlight results apply to this launch only; they're verified again next
    /// time, so a tester who also had 1.0 gets unlimited scanning once the App Store build runs.
    func record(originalAppVersion: String, environment: AppStore.Environment) {
        let result = OriginalPurchase.from(originalAppVersion: originalAppVersion, environment: environment)
        originalPurchase = result
        if environment == .production {
            defaults.set(result.rawValue, forKey: Self.originalPurchaseKey)
        }
    }
}
