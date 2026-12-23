//
//  PriceComparisonView.swift
//  Ledger
//
//  Created by Maksym Bahrov on 28.10.2026..
//

import SwiftUI
import SwiftData
import Charts

struct PriceComparisonView: View {
    @Query private var items: [ReceiptItem]
    @Environment(SubscriptionManager.self) private var subscriptionManager
    @State private var isPaywallPresented = false

    var body: some View {
        let access = subscriptionManager.access
        let samples = items.compactMap(PriceSample.init)
        let start = access.priceHistoryStart()
        let histories = PriceHistory.histories(from: samples, since: start)
        // Free users only see the last 30 days; older purchases are hidden, never deleted.
        let olderCounts = start.map { PriceHistory.olderPurchaseCounts(from: samples, before: $0) } ?? [:]
        let hiddenCount = olderCounts.values.reduce(0, +)

        List {
            if !histories.isEmpty || hiddenCount > 0 {
                Section {
                    PersonalInflationSection(
                        histories: histories,
                        isUnlocked: access.showsPersonalInflation,
                        onUnlock: { isPaywallPresented = true }
                    )
                }
            }
            if !histories.isEmpty {
                Section("tracked_items") {
                    ForEach(histories) { history in
                        NavigationLink(destination: PriceHistoryView(history: history, olderPurchaseCount: olderCounts[history.id] ?? 0)) {
                            PriceHistoryRowView(history: history)
                        }
                    }
                }
            }
            if hiddenCount > 0 {
                Section {
                    ProLockedRow(title: "price_history_older_hidden \(hiddenCount)") {
                        isPaywallPresented = true
                    }
                } footer: {
                    Text("price_history_free_window \(ProLimits.freePriceHistoryDays)")
                }
            }
        }
        .overlay {
            if histories.isEmpty && hiddenCount == 0 {
                ContentUnavailableView(
                    "no_price_history",
                    systemImage: "cart",
                    description: Text("no_price_history_description")
                )
            }
        }
        .navigationTitle("price_comparison")
        .sheet(isPresented: $isPaywallPresented) {
            PaywallView()
        }
    }
}

/// The person's own inflation rate once there's enough verified data, otherwise a clearly
/// labelled example next to their real progress. Free users see the preview with a way to unlock.
private struct PersonalInflationSection: View {
    let histories: [PriceHistory]
    let isUnlocked: Bool
    let onUnlock: () -> Void

    var body: some View {
        if isUnlocked, let inflation = PersonalInflation.make(from: histories) {
            PersonalInflationCard(inflation: inflation)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                ExampleInflationCard()
                Text("inflation_progress \(min(PersonalInflation.readyItemCount(in: histories), PriceTrendRules.minimumItemsForInflation)) \(PriceTrendRules.minimumItemsForInflation)")
                    .font(.subheadline.weight(.semibold))
                if !isUnlocked {
                    Button("inflation_unlock", action: onUnlock)
                        .buttonStyle(.borderless)
                }
            }
            .padding(.vertical, 4)
        }
    }
}

private struct PersonalInflationCard: View {
    let inflation: PersonalInflation

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("personal_inflation")
                .font(.headline)
            Text(inflation.change, format: .percent.precision(.fractionLength(1)).sign(strategy: .always()))
                .font(.largeTitle.bold())
                .foregroundStyle(changeColor(inflation.change))
            Text("inflation_based_on \(inflation.itemCount) \((inflation.period.start..<inflation.period.end).formatted(.interval.day().month(.abbreviated).year()))")
                .font(.footnote)
                .foregroundStyle(.secondary)
            if inflation.isEarlyEstimate {
                Text("inflation_early_estimate \(PriceTrendRules.earlyEstimateMonths)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

/// Always marked "Example"; the figure isn't the person's and is shown in a neutral colour.
private struct ExampleInflationCard: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("personal_inflation")
                    .font(.headline)
                Spacer()
                Text("example_badge")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(.secondary.opacity(0.15), in: Capsule())
            }
            Text(PriceTrendRules.exampleInflation, format: .percent.precision(.fractionLength(1)).sign(strategy: .always()))
                .font(.largeTitle.bold())
                .foregroundStyle(.secondary)
            Text("inflation_example_caption \(PriceTrendRules.minimumItemsForInflation) \(PriceTrendRules.minimumDaysBetweenPurchases)")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct PriceHistoryRowView: View {
    let history: PriceHistory

    var body: some View {
        HStack {
            VStack(alignment: .leading) {
                Text(history.name)
                Text("purchases_since \(history.points.count) \(history.period.start.formatted(.dateTime.month().year()))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing) {
                Text(history.change, format: .percent.precision(.fractionLength(1)).sign(strategy: .always()))
                    .font(.default.bold())
                    .foregroundStyle(changeColor(history.change))
                Text(verbatim: "\(unitPrice(history.startPrice, history.unit)) → \(unitPrice(history.currentPrice, history.unit))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct PriceHistoryView: View {
    let history: PriceHistory
    let olderPurchaseCount: Int

    @State private var isPaywallPresented = false

    var body: some View {
        List {
            Section {
                Chart(history.points) { point in
                    LineMark(
                        x: .value("date", point.date),
                        y: .value("price", point.unitPrice)
                    )
                    .interpolationMethod(.monotone)
                    PointMark(
                        x: .value("date", point.date),
                        y: .value("price", point.unitPrice)
                    )
                }
                .chartYScale(domain: .automatic(includesZero: false))
                .frame(height: 220)
                .padding(.vertical)
            } footer: {
                Text("price_history_description")
            }

            Section("purchases") {
                ForEach(history.points.reversed()) { point in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(point.date, format: .dateTime.day().month().year())
                            if !point.store.isEmpty {
                                Text(point.store)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Text(verbatim: unitPrice(point.unitPrice, history.unit))
                    }
                }
                if olderPurchaseCount > 0 {
                    ProLockedRow(title: "price_history_item_older_hidden \(olderPurchaseCount)") {
                        isPaywallPresented = true
                    }
                }
            }
        }
        .navigationTitle(history.name)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $isPaywallPresented) {
            PaywallView()
        }
    }
}

/// Weighed goods show their price per kg, so it's clear which prices are compared.
private func unitPrice(_ price: Decimal, _ unit: PriceUnit) -> String {
    let formatted = price.formatted(.currency(code: currency))
    return unit == .kilogram ? String(localized: "price_per_kg \(formatted)") : formatted
}

/// Rising prices are bad for the user, so they're red; falling prices are green.
private func changeColor(_ change: Double) -> Color {
    if change > 0.005 { return .red }
    if change < -0.005 { return .green }
    return .secondary
}

#Preview {
    NavigationStack {
        PriceComparisonView()
    }
    .modelContainer(makeMainViewPreviewContainer())
    .environment(SubscriptionManager())
}
