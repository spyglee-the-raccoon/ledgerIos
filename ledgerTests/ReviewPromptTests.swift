//
//  ReviewPromptTests.swift
//  LedgerTests
//

import Foundation
import Testing
@testable import Ledger

@MainActor
struct ReviewPromptTests {
    private let defaults: UserDefaults

    init() {
        let suiteName = "ReviewPromptTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
    }

    private func prompter(version: String = "1.1") -> ReviewPrompter {
        ReviewPrompter(defaults: defaults, appVersion: version)
    }

    private func day(_ day: Int, hour: Int = 12) -> Date {
        date(2026, 12, day, hour: hour, calendar: utcCalendar)
    }

    /// Ten saves over three days; the last one at `lastSave`.
    private func saveEnough(_ prompter: ReviewPrompter, lastSave: Date) {
        for index in 0..<4 { prompter.transactionSaved(origin: .user, now: day(1, hour: 9 + index), calendar: utcCalendar) }
        for index in 0..<4 { prompter.transactionSaved(origin: .user, now: day(2, hour: 9 + index), calendar: utcCalendar) }
        prompter.transactionSaved(origin: .user, now: day(3, hour: 9), calendar: utcCalendar)
        prompter.transactionSaved(origin: .user, now: lastSave, calendar: utcCalendar)
    }

    @Test func asksWhenEveryRuleIsMet() {
        let prompter = prompter()
        saveEnough(prompter, lastSave: day(3, hour: 12))
        #expect(prompter.savedCount == 10)
        #expect(prompter.shouldRequest(now: day(3, hour: 12).addingTimeInterval(2)))
    }

    @Test func nineSavesAreNotEnough() {
        let prompter = prompter()
        for index in 0..<4 { prompter.transactionSaved(origin: .user, now: day(1, hour: 9 + index), calendar: utcCalendar) }
        for index in 0..<4 { prompter.transactionSaved(origin: .user, now: day(2, hour: 9 + index), calendar: utcCalendar) }
        prompter.transactionSaved(origin: .user, now: day(3), calendar: utcCalendar)
        #expect(prompter.savedCount == 9)
        #expect(!prompter.shouldRequest(now: day(3).addingTimeInterval(2)))
    }

    @Test func tenSavesOnTwoDaysAreNotEnough() {
        let prompter = prompter()
        for index in 0..<5 { prompter.transactionSaved(origin: .user, now: day(1, hour: 9 + index), calendar: utcCalendar) }
        for index in 0..<5 { prompter.transactionSaved(origin: .user, now: day(2, hour: 9 + index), calendar: utcCalendar) }
        #expect(prompter.saveDayCount == 2)
        #expect(!prompter.shouldRequest(now: day(2, hour: 13).addingTimeInterval(2)))
    }

    @Test func onlyRightAfterASave() {
        let prompter = prompter()
        saveEnough(prompter, lastSave: day(3, hour: 12))
        #expect(!prompter.shouldRequest(now: day(3, hour: 12).addingTimeInterval(ReviewPromptRules.justSavedWindow + 1)))
    }

    @Test(arguments: [TransactionOrigin.csvImport, .plannedPayment])
    func importsAndAutomaticPaymentsDontCount(origin: TransactionOrigin) {
        let prompter = prompter()
        for dayIndex in 1...5 {
            for hour in 9..<13 {
                prompter.transactionSaved(origin: origin, now: day(dayIndex, hour: hour), calendar: utcCalendar)
            }
        }
        #expect(prompter.savedCount == 0)
        #expect(prompter.saveDayCount == 0)
        #expect(!prompter.shouldRequest(now: day(5, hour: 12)))
    }

    @Test(arguments: [ReviewBlocker.paywall, .purchase, .error, .failedScan, .doubtfulScan])
    func blockedSessionNeverAsks(blocker: ReviewBlocker) {
        let prompter = prompter()
        prompter.block(blocker)
        saveEnough(prompter, lastSave: day(3, hour: 12))
        #expect(!prompter.shouldRequest(now: day(3, hour: 12).addingTimeInterval(2)))
    }

    @Test func blockLastsOnlyForTheSession() {
        let first = prompter()
        first.block(.paywall)
        saveEnough(first, lastSave: day(3, hour: 12))
        #expect(!first.shouldRequest(now: day(3, hour: 12)))

        // A new launch starts a clean session; the saved counters carry over.
        let relaunched = prompter()
        relaunched.transactionSaved(origin: .user, now: day(3, hour: 13), calendar: utcCalendar)
        #expect(relaunched.shouldRequest(now: day(3, hour: 13)))
    }

    @Test func asksOncePerVersion() {
        let prompter = prompter(version: "1.1")
        saveEnough(prompter, lastSave: day(3, hour: 12))
        prompter.recordRequest(now: day(3, hour: 12))

        // Even long after, the same version doesn't ask again.
        let later = date(2027, 6, 1, calendar: utcCalendar)
        prompter.transactionSaved(origin: .user, now: later, calendar: utcCalendar)
        #expect(!prompter.shouldRequest(now: later))
    }

    @Test func newVersionStillWaits120Days() {
        let old = prompter(version: "1.1")
        saveEnough(old, lastSave: day(3, hour: 12))
        old.recordRequest(now: day(3, hour: 12))

        let updated = prompter(version: "1.2")
        let tooSoon = utcCalendar.date(byAdding: .day, value: 119, to: day(3, hour: 12))!
        updated.transactionSaved(origin: .user, now: tooSoon, calendar: utcCalendar)
        #expect(!updated.shouldRequest(now: tooSoon))

        let longEnough = utcCalendar.date(byAdding: .day, value: 120, to: day(3, hour: 12))!
        updated.transactionSaved(origin: .user, now: longEnough, calendar: utcCalendar)
        #expect(updated.shouldRequest(now: longEnough))
    }

    @Test func recordingDoesntAssumeTheRatingHappened() {
        let prompter = prompter()
        saveEnough(prompter, lastSave: day(3, hour: 12))
        prompter.recordRequest(now: day(3, hour: 12))
        // Only the request is stored: when and in which version.
        #expect(defaults.object(forKey: "review.lastRequestDate") as? Date == day(3, hour: 12))
        #expect(defaults.string(forKey: "review.lastRequestVersion") == "1.1")
        #expect(defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix("review.") }.sorted() == [
            "review.lastRequestDate", "review.lastRequestVersion", "review.saveDays", "review.savedTransactionCount"
        ])
    }

    @Test func thresholdsMatchTheAgreedRules() {
        #expect(ReviewPromptRules.minimumSavedTransactions == 10)
        #expect(ReviewPromptRules.minimumSaveDays == 3)
        #expect(ReviewPromptRules.daysBetweenRequests == 120)
        #expect(ReviewPromptRules.delayAfterSave == .seconds(2))
    }
}

struct FeedbackLinkTests {
    @Test func rateLinkOpensTheWriteReviewPage() {
        #expect(FeedbackLinks.writeReviewURL.absoluteString == "https://apps.apple.com/app/id6841939056?action=write-review")
    }

    @Test func feedbackEmailShowsOnlyDeviceDetails() throws {
        let url = try #require(FeedbackLinks.feedbackEmail(appVersion: "1.1", build: "2", systemVersion: "26.5", deviceModel: "iPhone17,3"))
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(components.scheme == "mailto")
        #expect(components.path == "hello@spyglee.work")

        let body = try #require(components.queryItems?.first { $0.name == "body" }?.value)
        #expect(body.contains("1.1"))
        #expect(body.contains("26.5"))
        #expect(body.contains("iPhone17,3"))
        // Nothing that looks like money or transactions.
        #expect(!body.contains("€"))
        #expect(components.queryItems?.map(\.name).sorted() == ["body", "subject"])
    }

    @Test func deviceModelIsAHardwareIdentifier() {
        #expect(!FeedbackLinks.deviceModel.isEmpty)
    }
}
