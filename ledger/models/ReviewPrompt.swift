//
//  ReviewPrompt.swift
//  Ledger
//

import Foundation
import Observation

/// Every rule for the automatic App Store rating request, in one place.
enum ReviewPromptRules {
    /// Transactions the person saved themselves before Ledger asks.
    static let minimumSavedTransactions = 10
    /// …on at least this many different days.
    static let minimumSaveDays = 3
    /// Days between two requests, and never more than one per app version.
    static let daysBetweenRequests = 120
    /// The pause after a save before asking, so the request never interrupts.
    static let delayAfterSave = Duration.seconds(2)
    /// A save older than this no longer counts as "just saved".
    static let justSavedWindow: TimeInterval = 10
}

/// Where a saved transaction came from. Only the person's own saves count towards a request.
enum TransactionOrigin: Sendable {
    case user
    case csvImport
    case plannedPayment

    var countsTowardsReview: Bool { self == .user }
}

/// Something in this session that makes a rating request inappropriate.
enum ReviewBlocker: Sendable {
    case paywall
    case purchase
    case error
    case failedScan
    case doubtfulScan
}

/// Decides whether to ask for an App Store rating. Apple decides whether the prompt actually
/// appears and doesn't tell the app, so only the fact that we asked is recorded. All counters
/// stay on this device.
@MainActor
@Observable
final class ReviewPrompter {
    private enum Key {
        static let savedCount = "review.savedTransactionCount"
        static let saveDays = "review.saveDays"
        static let lastRequestDate = "review.lastRequestDate"
        static let lastRequestVersion = "review.lastRequestVersion"
    }

    private let defaults: UserDefaults
    private let appVersion: String
    private(set) var blocker: ReviewBlocker?
    private(set) var lastSaveDate: Date?

    init(defaults: UserDefaults = .standard, appVersion: String = Bundle.main.shortVersion) {
        self.defaults = defaults
        self.appVersion = appVersion
    }

    var savedCount: Int { defaults.integer(forKey: Key.savedCount) }

    /// Only the first few distinct days are kept; that's all the rule needs.
    var saveDayCount: Int { (defaults.stringArray(forKey: Key.saveDays) ?? []).count }

    /// Call after a transaction was saved successfully.
    func transactionSaved(origin: TransactionOrigin, now: Date = .now, calendar: Calendar = .current) {
        guard origin.countsTowardsReview else { return }
        defaults.set(savedCount + 1, forKey: Key.savedCount)
        var days = defaults.stringArray(forKey: Key.saveDays) ?? []
        let day = Self.dayKey(for: now, calendar: calendar)
        if !days.contains(day), days.count < ReviewPromptRules.minimumSaveDays {
            days.append(day)
            defaults.set(days, forKey: Key.saveDays)
        }
        lastSaveDate = now
    }

    /// A paywall, purchase, error or questionable scan rules out asking for the rest of the session.
    func block(_ reason: ReviewBlocker) {
        if blocker == nil { blocker = reason }
    }

    func shouldRequest(now: Date = .now) -> Bool {
        guard blocker == nil,
              let lastSaveDate, now.timeIntervalSince(lastSaveDate) <= ReviewPromptRules.justSavedWindow,
              savedCount >= ReviewPromptRules.minimumSavedTransactions,
              saveDayCount >= ReviewPromptRules.minimumSaveDays,
              defaults.string(forKey: Key.lastRequestVersion) != appVersion else { return false }
        if let last = defaults.object(forKey: Key.lastRequestDate) as? Date {
            let days = now.timeIntervalSince(last) / 86_400
            guard days >= Double(ReviewPromptRules.daysBetweenRequests) else { return false }
        }
        return true
    }

    /// Records that we asked; it says nothing about whether the prompt was shown or used.
    func recordRequest(now: Date = .now) {
        defaults.set(now, forKey: Key.lastRequestDate)
        defaults.set(appVersion, forKey: Key.lastRequestVersion)
        lastSaveDate = nil
    }

    private static func dayKey(for date: Date, calendar: Calendar) -> String {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        return "\(components.year ?? 0)-\(components.month ?? 0)-\(components.day ?? 0)"
    }
}

extension Bundle {
    var shortVersion: String {
        object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    var buildNumber: String {
        object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
    }
}
