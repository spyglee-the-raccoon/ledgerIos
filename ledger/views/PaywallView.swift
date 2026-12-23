//
//  PaywallView.swift
//  ledger
//

import StoreKit
import SwiftUI

/// The Ledger Pro paywall. Prices, the trial and the saving all come from StoreKit.
struct PaywallView: View {
    @Environment(SubscriptionManager.self) private var subscriptionManager
    @Environment(ReviewPrompter.self) private var reviewPrompter
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        PaywallContent(
            offer: subscriptionManager.offer,
            productsState: subscriptionManager.productsState,
            access: subscriptionManager.access,
            purchase: { plan in
                reviewPrompter.block(.purchase)
                return await subscriptionManager.purchase(plan)
            },
            restore: { await subscriptionManager.restore() },
            reload: { await subscriptionManager.loadProducts() }
        )
        // Closes as soon as Pro is unlocked, including through a restore or an approved purchase.
        .onChange(of: subscriptionManager.isSubscribed) { _, isSubscribed in
            if isSubscribed { dismiss() }
        }
        // No rating request in a session that showed a paywall.
        .onAppear { reviewPrompter.block(.paywall) }
        .task {
            // Eligibility is checked every time the paywall opens, never reused from launch.
            if subscriptionManager.productsState == .loaded {
                await subscriptionManager.refreshOffer()
            } else {
                await subscriptionManager.loadProducts()
            }
        }
    }
}

/// The paywall layout, independent of StoreKit so previews and tests can use fixed offers.
struct PaywallContent: View {
    let offer: PaywallOffer?
    let productsState: SubscriptionManager.ProductsState
    let access: ProAccess
    let purchase: (PaywallOffer.Plan) async -> SubscriptionManager.PurchaseOutcome
    let restore: () async -> SubscriptionManager.RestoreOutcome
    let reload: () async -> Void

    /// Must match App Store Connect, which uses Apple's standard EULA (no custom licence set),
    /// and the Terms of Use link in the App Store description.
    static let termsOfUseURL = URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!
    /// Must match the privacy policy URL in App Store Connect.
    static let privacyPolicyURL = URL(string: "https://spyglee.work/ledger/privacy/")!

    @Environment(\.dismiss) private var dismiss
    @State private var selectedPlanID: String?
    @State private var isWorking = false
    @State private var isPending = false
    @State private var message: LocalizedStringResource?

    private var selectedPlan: PaywallOffer.Plan? {
        offer?.plans.first { $0.id == selectedPlanID } ?? offer?.defaultPlan
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 28) {
                    header
                    benefits
                    plansSection
                    links
                }
                .padding(.horizontal, 24)
                .padding(.vertical)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
            .toolbar {
                // Visible straight away, whatever state the paywall is in.
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { dismiss() }
                }
            }
            .alert(
                Text("paywall_error_title"),
                isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })
            ) {
                Button("OK") {}
            } message: {
                if let message { Text(message) }
            }
        }
    }

    // MARK: - Sections

    private var header: some View {
        VStack(spacing: 12) {
            Image(systemName: "chart.line.uptrend.xyaxis")
                .font(.largeTitle)
                .foregroundStyle(.blue)
                .accessibilityHidden(true)
            Text(access.reading.supportsItemPrices ? "paywall_headline" : "paywall_headline_basic")
                .font(.title.bold())
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            Text(access.reading.supportsItemPrices ? "paywall_text" : "paywall_text_basic")
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.top, 8)
    }

    private var benefits: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(access.paywallBenefits, id: \.self) { benefit in
                Label {
                    Text(benefit.title)
                } icon: {
                    Image(systemName: benefit.systemImage)
                        .foregroundStyle(.blue)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var plansSection: some View {
        switch productsState {
        case .loading:
            ProgressView()
                .frame(maxWidth: .infinity, minHeight: 120)
        case .failed(let offline):
            VStack(spacing: 12) {
                Text(offline ? "paywall_products_offline" : "paywall_products_unavailable")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                Button("paywall_retry") {
                    Task { await reload() }
                }
                .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity)
        case .loaded:
            if let offer, let selectedPlan {
                VStack(spacing: 12) {
                    ForEach(offer.plans) { plan in
                        PlanOptionView(
                            plan: plan,
                            savingPercent: plan.period == .yearly ? offer.yearlySavingPercent : nil,
                            isSelected: plan.id == selectedPlan.id
                        ) {
                            selectedPlanID = plan.id
                        }
                    }
                }
                purchaseButton(for: selectedPlan)
            }
        }
    }

    private func purchaseButton(for plan: PaywallOffer.Plan) -> some View {
        VStack(spacing: 12) {
            Button {
                buy(plan)
            } label: {
                ZStack {
                    Text(PaywallCopy.button(for: plan))
                        .opacity(isWorking ? 0 : 1)
                    if isWorking {
                        ProgressView()
                    }
                }
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 32)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(isWorking)

            if isPending {
                Text("paywall_pending")
                    .font(.footnote)
                    .multilineTextAlignment(.center)
            }

            Text(PaywallCopy.terms(for: plan))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }

    private var links: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 20) { linkButtons }
            VStack(spacing: 12) { linkButtons }
        }
        .font(.footnote)
        .padding(.bottom)
    }

    @ViewBuilder
    private var linkButtons: some View {
        Button("paywall_restore") { restorePurchases() }
            .disabled(isWorking)
        Link("paywall_terms_of_use", destination: Self.termsOfUseURL)
        Link("paywall_privacy_policy", destination: Self.privacyPolicyURL)
    }

    // MARK: - Actions

    private func buy(_ plan: PaywallOffer.Plan) {
        isWorking = true
        isPending = false
        Task {
            let outcome = await purchase(plan)
            isWorking = false
            switch outcome {
            case .purchased, .cancelled: break
            case .pending: isPending = true
            case .unverified: message = "paywall_error_unverified"
            case .offline: message = "paywall_error_offline"
            case .failed: message = "paywall_error_failed"
            }
        }
    }

    private func restorePurchases() {
        isWorking = true
        Task {
            let outcome = await restore()
            isWorking = false
            switch outcome {
            case .restored, .cancelled: break
            case .nothingToRestore: message = "paywall_restore_nothing"
            case .offline: message = "paywall_error_offline"
            case .failed: message = "paywall_restore_failed"
            }
        }
    }
}

/// One selectable plan. The price is always the most prominent line, above any trial note.
private struct PlanOptionView: View {
    let plan: PaywallOffer.Plan
    let savingPercent: Int?
    let isSelected: Bool
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? Color.blue : Color.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(plan.period == .yearly ? "paywall_plan_yearly" : "paywall_plan_monthly")
                            .font(.headline)
                        if let savingPercent {
                            // The percentage is formatted for the person's locale, e.g. "44 %" in Croatian.
                            Text("paywall_saving \((Double(savingPercent) / 100).formatted(.percent.precision(.fractionLength(0))))")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2)
                                .background(Color.blue.opacity(0.15), in: Capsule())
                                .foregroundStyle(.blue)
                        }
                    }
                    Text(PaywallCopy.price(for: plan))
                        .font(.body.weight(.semibold))
                    if let note = PaywallCopy.trialNote(for: plan) {
                        Text(note)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 16))
            .overlay {
                RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(isSelected ? Color.blue : Color.secondary.opacity(0.3), lineWidth: isSelected ? 2 : 1)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

private extension PaywallBenefit {
    var title: LocalizedStringResource {
        switch self {
        case .unlimitedScans: "paywall_benefit_scans"
        case .unlimitedBasicScans: "paywall_benefit_basic_scans"
        case .fullPriceHistory: "paywall_benefit_price_history"
        case .personalInflation: "paywall_benefit_inflation"
        case .allStatistics: "paywall_benefit_statistics"
        }
    }

    var systemImage: String {
        switch self {
        case .unlimitedScans, .unlimitedBasicScans: "doc.text.viewfinder"
        case .fullPriceHistory: "cart"
        case .personalInflation: "chart.line.uptrend.xyaxis"
        case .allStatistics: "chart.bar"
        }
    }
}

// MARK: - Previews

extension PaywallOffer {
    /// Preview and test data in the shape StoreKit returns; not used in the app.
    static func fixture(trial: Trial? = .oneMonth) -> PaywallOffer {
        PaywallOffer(
            yearly: Plan(id: SubscriptionManager.yearlyID, period: .yearly, displayPrice: "19,99 €", price: Decimal(string: "19.99")!, currencyCode: "EUR", trial: trial),
            monthly: Plan(id: SubscriptionManager.monthlyID, period: .monthly, displayPrice: "2,99 €", price: Decimal(string: "2.99")!, currencyCode: "EUR", trial: nil)
        )
    }
}

private struct PaywallPreview: View {
    var offer: PaywallOffer? = .fixture()
    var state: SubscriptionManager.ProductsState = .loaded
    var access = ProAccess(isSubscribed: false, originalPurchase: .new, reading: .available)

    var body: some View {
        PaywallContent(
            offer: offer,
            productsState: state,
            access: access,
            purchase: { _ in .cancelled },
            restore: { .nothingToRestore },
            reload: {}
        )
    }
}

#Preview("Trial eligible") {
    PaywallPreview()
}

#Preview("Trial used") {
    PaywallPreview(offer: .fixture(trial: nil))
}

#Preview("Other trial length") {
    PaywallPreview(offer: .fixture(trial: .other))
}

#Preview("No Apple Intelligence") {
    PaywallPreview(access: ProAccess(isSubscribed: false, originalPurchase: .new, reading: .unsupported))
}

#Preview("1.0 user") {
    PaywallPreview(access: ProAccess(isSubscribed: false, originalPurchase: .legacy, reading: .available))
}

#Preview("Offline") {
    PaywallPreview(offer: nil, state: .failed(offline: true))
}

#Preview("Loading") {
    PaywallPreview(offer: nil, state: .loading)
}
