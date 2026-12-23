//
//  ProAccess.swift
//  Ledger
//

import Foundation
import FoundationModels
import Observation
import StoreKit

/// Free and Pro limits for Ledger 1.1. Prices, currency and the trial always come from StoreKit.
enum ProLimits {
    static let freeScansPerMonth = 10
    static let freePriceHistoryDays = 30
    /// The last build (CFBundleVersion) of Ledger 1.0. Anyone who first installed this
    /// build or an earlier one keeps unlimited scanning, as they had in 1.0.
    static let lastLegacyBuild = 1
}

/// Whether the person first installed Ledger 1.0, from the verified app transaction.
enum OriginalPurchase: String, Sendable {
    /// Not verified yet. Scanning stays unlimited until it is, so nobody loses it by mistake.
    case unknown
    case legacy
    case new

    /// On iOS `originalAppVersion` is the original CFBundleVersion. Sandbox and TestFlight
    /// always report "1.0", so only production values are trusted; testers count as new.
    static func from(originalAppVersion: String, environment: AppStore.Environment) -> OriginalPurchase {
        guard environment == .production else { return .new }
        // Every 1.x build number is an integer; an unexpected value shouldn't take scanning away.
        guard let build = Int(originalAppVersion.trimmingCharacters(in: .whitespaces)) else { return .legacy }
        return build <= ProLimits.lastLegacyBuild ? .legacy : .new
    }
}

/// How well this device can read receipts. Basic reading (total, date, shop) works everywhere;
/// item prices, and with them price history and inflation, need Apple Intelligence.
enum ReceiptReading: Sendable, Equatable {
    case available
    case notEnabled
    case notReady
    case unsupported

    static var current: ReceiptReading {
        switch SystemLanguageModel.default.availability {
        case .available: .available
        case .unavailable(.appleIntelligenceNotEnabled): .notEnabled
        case .unavailable(.modelNotReady): .notReady
        case .unavailable(.deviceNotEligible): .unsupported
        @unknown default: .notReady
        }
    }

    /// Item prices can be read on this device, now or once Apple Intelligence is ready.
    var supportsItemPrices: Bool { self != .unsupported }
}

/// What the current person may use, as plain values so every rule can be tested.
struct ProAccess: Sendable, Equatable {
    var isSubscribed: Bool
    var originalPurchase: OriginalPurchase
    var reading: ReceiptReading = .available

    var hasUnlimitedScans: Bool { isSubscribed || originalPurchase != .new }

    /// Scans are counted for anyone who might be limited, including while verification is pending.
    var countsScans: Bool { !isSubscribed && originalPurchase != .legacy }

    /// Only new scans are blocked at the limit; manual entry always works.
    func canStartScan(scansUsed: Int) -> Bool {
        hasUnlimitedScans || scansUsed < ProLimits.freeScansPerMonth
    }

    /// Older purchases are only hidden for free users, never deleted.
    func priceHistoryStart(now: Date = .now, calendar: Calendar = .current) -> Date? {
        guard !isSubscribed else { return nil }
        return calendar.date(byAdding: .day, value: -ProLimits.freePriceHistoryDays, to: now)
    }

    /// Free users see their statistics for the current month only.
    func statisticsStart(now: Date = .now, calendar: Calendar = .current) -> Date? {
        guard !isSubscribed else { return nil }
        return calendar.dateInterval(of: .month, for: now)?.start
    }

    var showsPersonalInflation: Bool { isSubscribed }

    /// Up to three Pro benefits that actually work on this device and aren't already free.
    var paywallBenefits: [PaywallBenefit] {
        var benefits: [PaywallBenefit] = []
        if reading.supportsItemPrices {
            if !hasUnlimitedScans { benefits.append(.unlimitedScans) }
            benefits += [.fullPriceHistory, .personalInflation, .allStatistics]
        } else {
            if !hasUnlimitedScans { benefits.append(.unlimitedBasicScans) }
            benefits.append(.allStatistics)
        }
        return Array(benefits.prefix(3))
    }
}

enum PaywallBenefit: Sendable, Hashable {
    case unlimitedScans
    case unlimitedBasicScans
    case fullPriceHistory
    case personalInflation
    case allStatistics
}

/// One add-transaction form. A scan counts once, however often it's retried, and only when
/// the transaction is saved; a cancelled or failed scan that read no text never counts.
struct ScanSession: Sendable, Equatable {
    private(set) var hasReadReceipt = false

    mutating func recognized(text: String) {
        if !text.isEmpty { hasReadReceipt = true }
    }

    func countsOnSave(_ access: ProAccess) -> Bool {
        hasReadReceipt && access.countsScans
    }
}

/// Key-value storage shared by local defaults and iCloud.
protocol KeyValueStoring: AnyObject {
    func object(forKey key: String) -> Any?
    func set(_ value: Any?, forKey key: String)
}

extension UserDefaults: KeyValueStoring {}
extension NSUbiquitousKeyValueStore: KeyValueStoring {}

/// Counts saved scans per calendar month. Kept apart from transactions, so deleting one
/// doesn't give a scan back, and synced through iCloud key-value storage like the seed flag.
@MainActor
@Observable
final class ScanCounter {
    private static let countKey = "savedScanCount"
    private static let monthKey = "savedScanMonth"

    private let stores: [any KeyValueStoring]
    private var count = 0
    private var month: Date?

    init(stores: [any KeyValueStoring] = [UserDefaults.standard, NSUbiquitousKeyValueStore.default]) {
        self.stores = stores
        stores.forEach { ($0 as? NSUbiquitousKeyValueStore)?.synchronize() }
        reload()
    }

    func used(now: Date = .now, calendar: Calendar = .current) -> Int {
        guard let month, calendar.isDate(month, equalTo: now, toGranularity: .month) else { return 0 }
        return count
    }

    func remaining(now: Date = .now, calendar: Calendar = .current) -> Int {
        max(0, ProLimits.freeScansPerMonth - used(now: now, calendar: calendar))
    }

    /// Call once when a transaction that came from a scan is saved.
    func recordSavedScan(now: Date = .now, calendar: Calendar = .current) {
        count = used(now: now, calendar: calendar) + 1
        month = now
        for store in stores {
            store.set(count, forKey: Self.countKey)
            store.set(now, forKey: Self.monthKey)
        }
    }

    /// Takes the newest month in any store and its highest count, so a device that
    /// missed a sync can't hand out extra scans.
    func reload(calendar: Calendar = .current) {
        let records = stores.compactMap { store -> (month: Date, count: Int)? in
            guard let month = store.object(forKey: Self.monthKey) as? Date else { return nil }
            return (month, store.object(forKey: Self.countKey) as? Int ?? 0)
        }
        guard let latest = records.max(by: { $0.month < $1.month }) else { return }
        month = latest.month
        count = records
            .filter { calendar.isDate($0.month, equalTo: latest.month, toGranularity: .month) }
            .map(\.count)
            .max() ?? 0
    }

    func observeCloudChanges() async {
        for await _ in NotificationCenter.default.notifications(named: NSUbiquitousKeyValueStore.didChangeExternallyNotification) {
            reload()
        }
    }
}

/// Remembers that the paywall should appear once, after the first saved scan, and shows
/// it only when the sheet that saved the scan is gone, so a scan is never interrupted.
@MainActor
@Observable
final class FirstScanPaywall {
    private static let shownKey = "didShowFirstScanPaywall"
    private let defaults: UserDefaults

    private(set) var isPending = false
    var isPresented = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var wasShown: Bool { defaults.bool(forKey: Self.shownKey) }

    func scanSaved(isSubscribed: Bool) {
        guard !isSubscribed, !wasShown else { return }
        isPending = true
    }

    /// Call after the sheet that saved the scan has been dismissed.
    func presentIfPending() {
        guard isPending else { return }
        isPending = false
        defaults.set(true, forKey: Self.shownKey)
        isPresented = true
    }
}

#if DEBUG
/// Debug-only switch to act as someone who first installed 1.0; compiled out of release builds.
enum DebugAccess {
    static let actsAsLegacyUserKey = "debugActsAsLegacyUser"
    static let actsAsSubscriberKey = "debugActsAsSubscriber"

    static var actsAsLegacyUser: Bool {
        UserDefaults.standard.bool(forKey: actsAsLegacyUserKey)
    }
}
#endif
