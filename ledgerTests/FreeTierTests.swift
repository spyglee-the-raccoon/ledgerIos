//
//  FreeTierTests.swift
//  LedgerTests
//

import Foundation
import StoreKit
import SwiftData
import Testing
@testable import Ledger

/// An empty defaults suite, standing in for local or iCloud storage.
private func makeDefaults() -> UserDefaults {
    let suiteName = "FreeTierTests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)
    return defaults
}

private let newUser = ProAccess(isSubscribed: false, originalPurchase: .new)
private let legacyUser = ProAccess(isSubscribed: false, originalPurchase: .legacy)
private let subscriber = ProAccess(isSubscribed: true, originalPurchase: .new)

@MainActor
struct ScanLimitTests {
    @Test func tenthScanSavesAndEleventhIsBlocked() {
        let counter = ScanCounter(stores: [makeDefaults()])
        let now = date(2026, 12, 10, calendar: utcCalendar)
        for _ in 0..<9 {
            counter.recordSavedScan(now: now, calendar: utcCalendar)
        }
        #expect(newUser.canStartScan(scansUsed: counter.used(now: now, calendar: utcCalendar)))
        counter.recordSavedScan(now: now, calendar: utcCalendar)
        #expect(counter.used(now: now, calendar: utcCalendar) == 10)
        #expect(!newUser.canStartScan(scansUsed: counter.used(now: now, calendar: utcCalendar)))
    }

    @Test func countResetsInNewCalendarMonth() {
        let counter = ScanCounter(stores: [makeDefaults()])
        for _ in 0..<ProLimits.freeScansPerMonth {
            counter.recordSavedScan(now: date(2026, 12, 31, calendar: utcCalendar), calendar: utcCalendar)
        }
        let january = date(2027, 1, 1, calendar: utcCalendar)
        #expect(counter.remaining(now: january, calendar: utcCalendar) == ProLimits.freeScansPerMonth)
        #expect(newUser.canStartScan(scansUsed: counter.used(now: january, calendar: utcCalendar)))
    }

    @Test func failedCancelledAndRetriedScansDontCount() {
        var cancelled = ScanSession()
        #expect(!cancelled.countsOnSave(newUser))

        var failed = ScanSession()
        failed.recognized(text: "")
        #expect(!failed.countsOnSave(newUser))

        var retried = ScanSession()
        retried.recognized(text: "UKUPNO 2,29")
        retried.recognized(text: "UKUPNO 2,29")
        #expect(retried.countsOnSave(newUser))

        // Saving is what records it, and only once per form.
        let counter = ScanCounter(stores: [makeDefaults()])
        if retried.countsOnSave(newUser) { counter.recordSavedScan() }
        #expect(counter.used() == 1)
    }

    @Test func deletingATransactionDoesntReturnAScan() throws {
        let container = try makeTestContainer()
        let context = container.mainContext
        let counter = ScanCounter(stores: [makeDefaults()])
        let transaction = Transaction(amount: 2.29, kind: .expense, note: "Interspar", date: .now)
        context.insert(transaction)
        counter.recordSavedScan()
        context.delete(transaction)
        try context.save()
        #expect(counter.used() == 1)
    }

    @Test func iCloudCountSurvivesReinstall() {
        let cloud = makeDefaults()
        let now = date(2026, 12, 10, calendar: utcCalendar)
        let counter = ScanCounter(stores: [makeDefaults(), cloud])
        for _ in 0..<4 {
            counter.recordSavedScan(now: now, calendar: utcCalendar)
        }
        let reinstalled = ScanCounter(stores: [makeDefaults(), cloud])
        #expect(reinstalled.used(now: now, calendar: utcCalendar) == 4)
    }

    @Test func atTheLimitOnlyNewScansAreBlocked() {
        // The limit is only checked when a scan starts; saving and manual entry never check it.
        #expect(!newUser.canStartScan(scansUsed: ProLimits.freeScansPerMonth))
        #expect(newUser.countsScans)
    }
}

struct ExistingUserTests {
    @Test func productionBuildOneIsA10User() {
        #expect(OriginalPurchase.from(originalAppVersion: "1", environment: .production) == .legacy)
    }

    @Test func laterProductionBuildIsNew() {
        #expect(OriginalPurchase.from(originalAppVersion: "2", environment: .production) == .new)
        #expect(OriginalPurchase.from(originalAppVersion: "17", environment: .production) == .new)
    }

    @Test(arguments: [AppStore.Environment.sandbox, .xcode])
    func sandboxAndTestFlightCountAsNew(environment: AppStore.Environment) {
        // Sandbox always reports "1.0", which must not unlock anything.
        #expect(OriginalPurchase.from(originalAppVersion: "1.0", environment: environment) == .new)
        #expect(OriginalPurchase.from(originalAppVersion: "1", environment: environment) == .new)
    }

    @Test func legacyUserKeepsUnlimitedScansWithoutCounting() {
        #expect(legacyUser.hasUnlimitedScans)
        #expect(!legacyUser.countsScans)
        #expect(legacyUser.canStartScan(scansUsed: 500))
        // Everything else matches a free user, as in 1.0.
        #expect(legacyUser.priceHistoryStart() != nil)
        #expect(!legacyUser.showsPersonalInflation)
    }

    @Test func unverifiedUserKeepsScanningMeanwhile() {
        let pending = ProAccess(isSubscribed: false, originalPurchase: .unknown)
        #expect(pending.canStartScan(scansUsed: 500))
        #expect(pending.countsScans)
    }

    @Test func subscriberHasEverything() {
        #expect(subscriber.hasUnlimitedScans)
        #expect(!subscriber.countsScans)
        #expect(subscriber.priceHistoryStart() == nil)
        #expect(subscriber.statisticsStart() == nil)
        #expect(subscriber.showsPersonalInflation)
    }

    @MainActor
    @Test func verificationResultIsCached() {
        let defaults = makeDefaults()
        let manager = SubscriptionManager(scanCounter: ScanCounter(stores: [makeDefaults()]), defaults: defaults)
        #expect(manager.originalPurchase == .unknown)
        manager.record(originalAppVersion: "1", environment: .production)
        let relaunched = SubscriptionManager(scanCounter: ScanCounter(stores: [makeDefaults()]), defaults: defaults)
        #expect(relaunched.originalPurchase == .legacy)
    }

    @MainActor
    @Test func testFlightFirstThenAppStoreBuildOneIsA10User() {
        let defaults = makeDefaults()
        let testFlight = SubscriptionManager(scanCounter: ScanCounter(stores: [makeDefaults()]), defaults: defaults)
        // TestFlight (sandbox) always reports "1.0": new for this launch only.
        testFlight.record(originalAppVersion: "1.0", environment: .sandbox)
        #expect(testFlight.originalPurchase == .new)

        // Next launch is the App Store build; nothing from TestFlight was kept.
        let appStore = SubscriptionManager(scanCounter: ScanCounter(stores: [makeDefaults()]), defaults: defaults)
        #expect(appStore.originalPurchase == .unknown)
        #expect(appStore.access.hasUnlimitedScans)
        appStore.record(originalAppVersion: "1", environment: .production)
        #expect(appStore.originalPurchase == .legacy)

        let later = SubscriptionManager(scanCounter: ScanCounter(stores: [makeDefaults()]), defaults: defaults)
        #expect(later.originalPurchase == .legacy)
    }

    @MainActor
    @Test func valueSavedByAnOlderTestFlightBuildIsIgnored() {
        let defaults = makeDefaults()
        defaults.set("new", forKey: "originalPurchase")
        let manager = SubscriptionManager(scanCounter: ScanCounter(stores: [makeDefaults()]), defaults: defaults)
        #expect(manager.originalPurchase == .unknown)
    }
}

struct HistoryWindowTests {
    private let now = date(2026, 12, 22, calendar: utcCalendar)

    private func sample(_ name: String, daysAgo: Int, price: String, verified: Bool = true, quantity: String = "1") -> PriceSample {
        PriceSample(
            name: name,
            normalizedName: ReceiptItem.normalize(name),
            unit: PriceUnit(quantity: decimal(quantity)),
            unitPrice: decimal(price),
            date: utcCalendar.date(byAdding: .day, value: -daysAgo, to: now)!,
            store: "Konzum",
            isVerified: verified
        )
    }

    @Test func freeUsersSeeOnlyTheLast30DaysAndNothingIsDeleted() {
        let samples = [
            sample("MLIJEKO", daysAgo: 90, price: "1.19"),
            sample("MLIJEKO", daysAgo: 60, price: "1.25"),
            sample("MLIJEKO", daysAgo: 20, price: "1.29"),
            sample("MLIJEKO", daysAgo: 5, price: "1.35"),
        ]
        let start = newUser.priceHistoryStart(now: now, calendar: utcCalendar)!
        let free = PriceHistory.histories(from: samples, since: start, calendar: utcCalendar)
        #expect(free.first?.points.count == 2)
        #expect(PriceHistory.olderPurchaseCounts(from: samples, before: start).values.reduce(0, +) == 2)

        // Subscribing again brings everything back; the samples were never touched.
        let pro = PriceHistory.histories(from: samples, since: subscriber.priceHistoryStart(now: now), calendar: utcCalendar)
        #expect(pro.first?.points.count == 4)
    }

    @Test func freeStatisticsStartAtTheCurrentMonth() {
        let start = newUser.statisticsStart(now: now, calendar: utcCalendar)
        #expect(start.map { dayComponents($0, calendar: utcCalendar) } == DateComponents(year: 2026, month: 12, day: 1))
    }
}

struct PriceTrendTests {
    private let now = date(2026, 12, 22, calendar: utcCalendar)

    private func sample(_ name: String, daysAgo: Int, price: String, verified: Bool = true, quantity: String = "1") -> PriceSample {
        PriceSample(
            name: name,
            normalizedName: ReceiptItem.normalize(name),
            unit: PriceUnit(quantity: decimal(quantity)),
            unitPrice: decimal(price),
            date: utcCalendar.date(byAdding: .day, value: -daysAgo, to: now)!,
            store: "",
            isVerified: verified
        )
    }

    private func histories(_ samples: [PriceSample]) -> [PriceHistory] {
        PriceHistory.histories(from: samples, calendar: utcCalendar)
    }

    @Test func twoPurchasesOnDifferentDaysShowAChange() throws {
        let history = try #require(histories([
            sample("KRUH", daysAgo: 10, price: "1.49"),
            sample("KRUH", daysAgo: 1, price: "1.59"),
        ]).first)
        #expect(history.startPrice == decimal("1.49"))
        #expect(history.currentPrice == decimal("1.59"))
        #expect(history.change > 0)
    }

    @Test func twoPurchasesOnTheSameDayDontCount() {
        #expect(histories([
            sample("KRUH", daysAgo: 3, price: "1.49"),
            sample("KRUH", daysAgo: 3, price: "1.59"),
        ]).isEmpty)
    }

    @Test func unverifiedPricesAreLeftOut() {
        #expect(histories([
            sample("KRUH", daysAgo: 10, price: "1.49"),
            sample("KRUH", daysAgo: 1, price: "9.99", verified: false),
        ]).isEmpty)
    }

    @Test func piecesAndWeighedGoodsAreNotMixed() {
        let result = histories([
            sample("BANANE", daysAgo: 20, price: "1.99"),
            sample("BANANE", daysAgo: 2, price: "2.09"),
            sample("BANANE", daysAgo: 20, price: "1.79", quantity: "0.950"),
            sample("BANANE", daysAgo: 2, price: "1.89", quantity: "1.120"),
        ])
        #expect(result.count == 2)
        #expect(Set(result.map(\.unit)) == [.piece, .kilogram])
    }

    @Test func inflationNeedsThreeItemsFourteenDaysApart() {
        let two = histories([
            sample("A", daysAgo: 20, price: "1.00"), sample("A", daysAgo: 1, price: "1.10"),
            sample("B", daysAgo: 20, price: "2.00"), sample("B", daysAgo: 1, price: "2.10"),
            // C spans only 10 days, so it isn't ready yet.
            sample("C", daysAgo: 11, price: "3.00"), sample("C", daysAgo: 1, price: "3.30"),
        ])
        #expect(PersonalInflation.make(from: two, calendar: utcCalendar) == nil)
        #expect(PersonalInflation.readyItemCount(in: two) == 2)

        let three = histories([
            sample("A", daysAgo: 20, price: "1.00"), sample("A", daysAgo: 1, price: "1.10"),
            sample("B", daysAgo: 20, price: "2.00"), sample("B", daysAgo: 1, price: "2.10"),
            sample("C", daysAgo: 15, price: "3.00"), sample("C", daysAgo: 1, price: "3.30"),
        ])
        let inflation = PersonalInflation.make(from: three, calendar: utcCalendar)
        #expect(inflation?.itemCount == 3)
        #expect(inflation?.isEarlyEstimate == true)
        // (10% + 5% + 10%) / 3, not annualised.
        #expect(abs((inflation?.change ?? 0) - 0.25 / 3) < 0.0001)
    }

    @Test func threeMonthsOrMoreIsNoLongerEarly() {
        let result = histories([
            sample("A", daysAgo: 120, price: "1.00"), sample("A", daysAgo: 1, price: "1.10"),
            sample("B", daysAgo: 120, price: "2.00"), sample("B", daysAgo: 1, price: "2.10"),
            sample("C", daysAgo: 120, price: "3.00"), sample("C", daysAgo: 1, price: "3.30"),
        ])
        #expect(PersonalInflation.make(from: result, calendar: utcCalendar)?.isEarlyEstimate == false)
    }

    @Test func thresholdsMatchTheAgreedRules() {
        #expect(PriceTrendRules.minimumPurchaseDays == 2)
        #expect(PriceTrendRules.minimumItemsForInflation == 3)
        #expect(PriceTrendRules.minimumDaysBetweenPurchases == 14)
        #expect(PriceTrendRules.earlyEstimateMonths == 3)
    }
}

struct ReceiptReadingTests {
    @Test func unsupportedDeviceOnlyAdvertisesWhatWorks() {
        let unsupported = ProAccess(isSubscribed: false, originalPurchase: .new, reading: .unsupported)
        #expect(unsupported.paywallBenefits == [.unlimitedBasicScans, .allStatistics])
        #expect(!unsupported.paywallBenefits.contains(.fullPriceHistory))
        #expect(!unsupported.paywallBenefits.contains(.personalInflation))
    }

    @Test func unsupportedLegacyUserIsNotSoldScansTheyHave() {
        let unsupported = ProAccess(isSubscribed: false, originalPurchase: .legacy, reading: .unsupported)
        #expect(unsupported.paywallBenefits == [.allStatistics])
    }

    @Test(arguments: [ReceiptReading.available, .notEnabled, .notReady])
    func supportedDevicesAdvertiseItemPrices(reading: ReceiptReading) {
        let access = ProAccess(isSubscribed: false, originalPurchase: .new, reading: reading)
        #expect(reading.supportsItemPrices)
        #expect(access.paywallBenefits == [.unlimitedScans, .fullPriceHistory, .personalInflation])
    }

    @Test func legacyUserSeesOtherBenefitsInsteadOfScans() {
        #expect(legacyUser.paywallBenefits == [.fullPriceHistory, .personalInflation, .allStatistics])
    }
}

struct PaywallCopyTests {
    private func plan(_ period: PaywallOffer.Period, trial: PaywallOffer.Trial?) -> PaywallOffer.Plan {
        PaywallOffer.Plan(
            id: period == .yearly ? SubscriptionManager.yearlyID : SubscriptionManager.monthlyID,
            period: period,
            displayPrice: period == .yearly ? "19,99 €" : "2,99 €",
            price: decimal(period == .yearly ? "19.99" : "2.99"),
            currencyCode: "EUR",
            trial: trial
        )
    }

    @Test func eligibleYearlyShowsOneMonthTrial() {
        let yearly = plan(.yearly, trial: .oneMonth)
        #expect(PaywallCopy.button(for: yearly).key == "paywall_button_trial_month")
        #expect(PaywallCopy.terms(for: yearly).key == "paywall_terms_trial_month %@")
        #expect(PaywallCopy.trialNote(for: yearly)?.key == "paywall_trial_note_month")
    }

    @Test func ineligibleYearlyShowsSubscribe() {
        let yearly = plan(.yearly, trial: nil)
        #expect(PaywallCopy.button(for: yearly).key == "paywall_button_subscribe")
        #expect(PaywallCopy.terms(for: yearly).key == "paywall_terms_yearly %@")
        #expect(PaywallCopy.trialNote(for: yearly) == nil)
    }

    @Test(arguments: [PaywallOffer.Trial.oneMonth, .other, nil])
    func monthlyNeverShowsTrialWording(trial: PaywallOffer.Trial?) {
        let monthly = plan(.monthly, trial: trial)
        #expect(PaywallCopy.button(for: monthly).key == "paywall_button_subscribe")
        #expect(PaywallCopy.terms(for: monthly).key == "paywall_terms_monthly %@")
        #expect(PaywallCopy.trialNote(for: monthly) == nil)
    }

    @Test func otherTrialLengthNeverSaysOneMonth() {
        let yearly = plan(.yearly, trial: .other)
        #expect(PaywallCopy.button(for: yearly).key == "paywall_button_trial")
        #expect(PaywallCopy.terms(for: yearly).key == "paywall_terms_trial %@")
    }

    @Test func trialLengthComesFromStoreKitPeriod() {
        #expect(PaywallOffer.trial(unit: .month, value: 1, periodCount: 1) == .oneMonth)
        #expect(PaywallOffer.trial(unit: .week, value: 1, periodCount: 1) == .other)
        #expect(PaywallOffer.trial(unit: .week, value: 4, periodCount: 1) == .other)
        #expect(PaywallOffer.trial(unit: .month, value: 1, periodCount: 2) == .other)
    }

    @Test func savingComesFromLivePrices() {
        // 12 × 2.99 = 35.88; 19.99 is 44.3% less, rounded down.
        #expect(PaywallOffer(yearly: plan(.yearly, trial: nil), monthly: plan(.monthly, trial: nil)).yearlySavingPercent == 44)
    }

    @Test func savingIsHiddenUnlessPositive() {
        let expensive = PaywallOffer.Plan(id: SubscriptionManager.yearlyID, period: .yearly, displayPrice: "40 €", price: 40, currencyCode: "EUR", trial: nil)
        #expect(PaywallOffer(yearly: expensive, monthly: plan(.monthly, trial: nil)).yearlySavingPercent == nil)
        #expect(PaywallOffer(yearly: plan(.yearly, trial: nil), monthly: nil).yearlySavingPercent == nil)

        let otherCurrency = PaywallOffer.Plan(id: SubscriptionManager.monthlyID, period: .monthly, displayPrice: "$2.99", price: decimal("2.99"), currencyCode: "USD", trial: nil)
        #expect(PaywallOffer(yearly: plan(.yearly, trial: nil), monthly: otherCurrency).yearlySavingPercent == nil)
    }

    @Test func noTrialWordingWhileEligibilityIsChecked() throws {
        let checking = PaywallOffer.fixture(trial: .oneMonth).withoutTrial
        let yearly = try #require(checking.yearly)
        #expect(yearly.trial == nil)
        #expect(PaywallCopy.button(for: yearly).key == "paywall_button_subscribe")
        #expect(PaywallCopy.trialNote(for: yearly) == nil)
        // Prices stay as they were.
        #expect(yearly.displayPrice == "19,99 €")
    }

    @Test func yearlyIsPreselected() {
        #expect(PaywallOffer.fixture().defaultPlan?.period == .yearly)
    }
}

@MainActor
struct FirstScanPaywallTests {
    @Test func showsOnceAfterTheFirstSavedScan() {
        let prompt = FirstScanPaywall(defaults: makeDefaults())
        prompt.scanSaved(isSubscribed: false)
        #expect(prompt.isPending)
        #expect(!prompt.isPresented)

        prompt.presentIfPending()
        #expect(prompt.isPresented)

        prompt.isPresented = false
        prompt.scanSaved(isSubscribed: false)
        #expect(!prompt.isPending)
    }

    @Test func subscribersNeverSeeIt() {
        let prompt = FirstScanPaywall(defaults: makeDefaults())
        prompt.scanSaved(isSubscribed: true)
        prompt.presentIfPending()
        #expect(!prompt.isPresented)
    }
}

struct PackSizeTests {
    private let now = date(2026, 12, 22, calendar: utcCalendar)

    private func purchase(_ name: String, daysAgo: Int, price: String) -> PriceSample {
        PriceSample(
            name: name,
            normalizedName: ReceiptItem.normalize(name),
            unit: .piece,
            unitPrice: decimal(price),
            date: utcCalendar.date(byAdding: .day, value: -daysAgo, to: now)!,
            store: "",
            isVerified: true
        )
    }

    @Test func differentPackSizesStaySeparate() {
        let histories = PriceHistory.histories(from: [
            purchase("KAVA LAVAZZA CREMA 250 g", daysAgo: 20, price: "4.99"),
            purchase("KAVA LAVAZZA CREMA 250 g", daysAgo: 2, price: "5.19"),
            purchase("KAVA LAVAZZA CREMA 1 kg", daysAgo: 20, price: "15.99"),
            purchase("KAVA LAVAZZA CREMA 1 kg", daysAgo: 2, price: "16.49"),
        ], calendar: utcCalendar)
        #expect(histories.count == 2)
        // Each pack compares only with itself, so no false jump from 4,99 to 16,49.
        #expect(histories.allSatisfy { $0.change < 0.05 })
    }

    @Test func sameSizeWrittenDifferentlyIsOneProduct() {
        let histories = PriceHistory.histories(from: [
            purchase("KAVA LAVAZZA CREMA 1kg", daysAgo: 20, price: "15.99"),
            purchase("KAVA LAVAZZA CREMA 1000 g", daysAgo: 10, price: "16.29"),
            purchase("Kava Lavazza Crema 1 KG", daysAgo: 2, price: "16.49"),
        ], calendar: utcCalendar)
        #expect(histories.count == 1)
        #expect(histories.first?.points.count == 3)
    }

    @Test func savedItemsWithoutSizeAreNotMergedWithSizedOnes() {
        let histories = PriceHistory.histories(from: [
            purchase("KAVA LAVAZZA CREMA", daysAgo: 40, price: "4.99"),
            purchase("KAVA LAVAZZA CREMA", daysAgo: 30, price: "5.09"),
            purchase("KAVA LAVAZZA CREMA 1 kg", daysAgo: 20, price: "15.99"),
            purchase("KAVA LAVAZZA CREMA 1 kg", daysAgo: 2, price: "16.49"),
        ], calendar: utcCalendar)
        #expect(histories.count == 2)
    }

    @Test(arguments: [
        ("MLIJEKO 2,8% 1L", "1000ml"),
        ("SOK 0,5 l", "500ml"),
        ("SPAR RUKOLA 200 g", "200g"),
        ("KRUH POLUBIJELI", nil),
    ] as [(String, String?)])
    func packSizeIsReadFromTheName(name: String, key: String?) {
        #expect(PackSize.split(name).size?.key == key)
    }
}

struct PaywallLegalLinkTests {
    @Test func termsOfUseMatchAppStoreConnect() {
        // App Store Connect has no custom licence, so Apple's standard EULA applies.
        #expect(PaywallContent.termsOfUseURL.absoluteString == "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")
    }

    @Test func privacyPolicyMatchesAppStoreConnect() {
        #expect(PaywallContent.privacyPolicyURL.absoluteString == "https://spyglee.work/ledger/privacy/")
    }
}
