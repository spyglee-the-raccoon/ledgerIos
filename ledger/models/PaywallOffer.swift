//
//  PaywallOffer.swift
//  Ledger
//

import Foundation
import StoreKit

/// The two Ledger Pro plans as shown on the paywall, built from live StoreKit products.
/// Nothing here is hardcoded: prices, currency and the trial all come from the App Store.
struct PaywallOffer: Sendable, Equatable {
    enum Period: Sendable, Equatable {
        case yearly, monthly
    }

    /// A free trial the person is eligible for. Only a trial of exactly one month may use
    /// the "one month" copy; any other length falls back to generic trial wording.
    enum Trial: Sendable, Equatable {
        case oneMonth
        case other
    }

    struct Plan: Sendable, Equatable, Identifiable {
        let id: String
        let period: Period
        /// StoreKit's localized price, e.g. "19,99 €".
        let displayPrice: String
        let price: Decimal
        let currencyCode: String
        /// Set only when the person is eligible for the introductory free trial.
        let trial: Trial?
    }

    let yearly: Plan?
    let monthly: Plan?

    var plans: [Plan] { [yearly, monthly].compactMap { $0 } }

    /// The same plans while trial eligibility is being checked: no trial wording until it's confirmed.
    var withoutTrial: PaywallOffer {
        func strip(_ plan: Plan?) -> Plan? {
            plan.map { Plan(id: $0.id, period: $0.period, displayPrice: $0.displayPrice, price: $0.price, currencyCode: $0.currencyCode, trial: nil) }
        }
        return PaywallOffer(yearly: strip(yearly), monthly: strip(monthly))
    }

    /// Yearly is preselected when it exists.
    var defaultPlan: Plan? { yearly ?? monthly }

    /// Whole-percent saving of yearly over twelve monthly payments, rounded down so it's never
    /// overstated. Nil unless it's positive and both plans are priced in the same currency.
    var yearlySavingPercent: Int? {
        guard let yearly, let monthly, yearly.currencyCode == monthly.currencyCode, monthly.price > 0 else { return nil }
        let twelveMonths = monthly.price * 12
        var saving = (twelveMonths - yearly.price) / twelveMonths * 100
        var rounded = Decimal()
        NSDecimalRound(&rounded, &saving, 0, .down)
        let percent = NSDecimalNumber(decimal: rounded).intValue
        return percent > 0 ? percent : nil
    }

    /// Builds the offer from StoreKit, asking whether the person can still get the trial.
    static func make(from products: [Product]) async -> PaywallOffer {
        func plan(_ id: String, _ period: Period) async -> Plan? {
            guard let product = products.first(where: { $0.id == id }) else { return nil }
            var trial: Trial?
            // Trial wording is only ever offered for the yearly plan.
            if period == .yearly,
               let subscription = product.subscription,
               let offer = subscription.introductoryOffer,
               offer.paymentMode == .freeTrial,
               // Asked per group each time; a loaded product's own answer can be out of date.
               await Product.SubscriptionInfo.isEligibleForIntroOffer(for: subscription.subscriptionGroupID) {
                trial = Self.trial(unit: offer.period.unit, value: offer.period.value, periodCount: offer.periodCount)
            }
            return Plan(
                id: product.id,
                period: period,
                displayPrice: product.displayPrice,
                price: product.price,
                currencyCode: product.priceFormatStyle.currencyCode,
                trial: trial
            )
        }
        return PaywallOffer(
            yearly: await plan(SubscriptionManager.yearlyID, .yearly),
            monthly: await plan(SubscriptionManager.monthlyID, .monthly)
        )
    }

    static func trial(unit: Product.SubscriptionPeriod.Unit, value: Int, periodCount: Int) -> Trial {
        unit == .month && value == 1 && periodCount == 1 ? .oneMonth : .other
    }
}

/// Paywall wording for the selected plan. Trial wording appears only for the yearly plan
/// when the person is eligible, and "one month" only when the trial really is one month.
enum PaywallCopy {
    static func button(for plan: PaywallOffer.Plan) -> LocalizedStringResource {
        switch (plan.period, plan.trial) {
        case (.yearly, .oneMonth): "paywall_button_trial_month"
        case (.yearly, .other): "paywall_button_trial"
        default: "paywall_button_subscribe"
        }
    }

    static func terms(for plan: PaywallOffer.Plan) -> LocalizedStringResource {
        let price = plan.displayPrice
        switch (plan.period, plan.trial) {
        case (.yearly, .oneMonth): return "paywall_terms_trial_month \(price)"
        case (.yearly, .other): return "paywall_terms_trial \(price)"
        case (.yearly, nil): return "paywall_terms_yearly \(price)"
        case (.monthly, _): return "paywall_terms_monthly \(price)"
        }
    }

    /// The price line on a plan card; it's always shown above any free-trial note.
    static func price(for plan: PaywallOffer.Plan) -> LocalizedStringResource {
        let price = plan.displayPrice
        return plan.period == .yearly ? "paywall_price_yearly \(price)" : "paywall_price_monthly \(price)"
    }

    static func trialNote(for plan: PaywallOffer.Plan) -> LocalizedStringResource? {
        guard plan.period == .yearly else { return nil }
        switch plan.trial {
        case .oneMonth: return "paywall_trial_note_month"
        case .other: return "paywall_trial_note"
        case nil: return nil
        }
    }
}
