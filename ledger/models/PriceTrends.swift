//
//  PriceTrends.swift
//  Ledger
//

import Foundation

/// Every threshold for price history and personal inflation, in one place. They're set so
/// a new subscriber sees a first result within a one-month trial.
enum PriceTrendRules {
    /// An item's price change appears once it has verified purchases on this many different days.
    static let minimumPurchaseDays = 2
    /// Personal inflation needs this many items…
    static let minimumItemsForInflation = 3
    /// …each with its first and last verified purchase at least this many days apart.
    static let minimumDaysBetweenPurchases = 14
    /// A figure covering a shorter period than this is labelled an early estimate.
    static let earlyEstimateMonths = 3
    /// Up to this many purchases are averaged at each end, to smooth out one-off prices.
    static let maximumSampleSize = 3
    /// Shown only next to the "Example" label, never as the person's own figure.
    static let exampleInflation = 0.034
}

/// Weighed goods are compared by price per kg, everything else by price per piece,
/// so the same product sold both ways is never mixed.
enum PriceUnit: String, Sendable {
    case piece
    case kilogram

    init(quantity: Decimal) {
        var value = quantity
        var whole = Decimal()
        NSDecimalRound(&whole, &value, 0, .down)
        self = whole == quantity ? .piece : .kilogram
    }
}

/// One purchase of a product, independent of SwiftData so the rules can be tested.
struct PriceSample: Sendable {
    let name: String
    let normalizedName: String
    let unit: PriceUnit
    let unitPrice: Decimal
    let date: Date
    let store: String
    /// Prices still waiting for review stay out of price history and inflation.
    let isVerified: Bool

    /// The same product in the same pack size, sold the same way. A name without a printed
    /// size, e.g. one saved before sizes were kept, gets its own group rather than joining a sized one.
    var key: String {
        let (base, size) = PackSize.split(name)
        return "\(base)|\(size?.key ?? "-")|\(unit.rawValue)"
    }
}

/// A pack size printed in a product name, such as "250 g", "1kg" or "0,5 L", in grams or
/// millilitres, so "1 kg", "1kg" and "1000 g" compare as the same size.
struct PackSize: Equatable, Sendable {
    let amount: Decimal
    let unit: String

    var key: String { "\(amount)\(unit)" }

    private static let pattern = /(?:^|\s)(\d+(?:[.,]\d+)?)\s*(kg|gr|g|ml|cl|dl|l)(?=$|[\s.,)])/.ignoresCase()

    /// The normalized name without its size, and the last size printed in it.
    static func split(_ name: String) -> (base: String, size: PackSize?) {
        guard let match = name.matches(of: pattern).last,
              let number = Decimal(string: String(match.output.1).replacingOccurrences(of: ",", with: "."), locale: Locale(identifier: "en_US_POSIX")) else {
            return (ReceiptItem.normalize(name), nil)
        }
        let (factor, unit): (Decimal, String) = switch match.output.2.lowercased() {
        case "kg": (1000, "g")
        case "g", "gr": (1, "g")
        case "l": (1000, "ml")
        case "dl": (100, "ml")
        case "cl": (10, "ml")
        default: (1, "ml")
        }
        var base = name
        base.removeSubrange(match.range)
        return (ReceiptItem.normalize(base), PackSize(amount: number * factor, unit: unit))
    }
}

extension PriceSample {
    init?(_ item: ReceiptItem) {
        guard let date = item.transaction?.date else { return nil }
        self.init(
            name: item.name,
            normalizedName: item.normalizedName,
            unit: PriceUnit(quantity: item.quantity),
            unitPrice: item.unitPrice,
            date: date,
            store: item.transaction?.note ?? "",
            isVerified: !item.needsReview
        )
    }

    /// Only these count: verified, with a real price.
    var isUsable: Bool { isVerified && unitPrice > 0 }
}

struct PricePoint: Identifiable, Sendable {
    let id = UUID()
    let date: Date
    let unitPrice: Decimal
    let store: String
}

struct PriceHistory: Identifiable, Sendable {
    let id: String
    let name: String
    let unit: PriceUnit
    let points: [PricePoint]

    /// With few purchases, each end is a single purchase, so two purchases already show a change.
    private var sampleSize: Int {
        max(1, min(PriceTrendRules.maximumSampleSize, points.count / 2))
    }

    var startPrice: Decimal { average(points.prefix(sampleSize)) }
    var currentPrice: Decimal { average(points.suffix(sampleSize)) }

    /// Change of the unit price between the first and latest purchases; not annualised.
    var change: Double {
        guard startPrice > 0 else { return 0 }
        return NSDecimalNumber(decimal: (currentPrice - startPrice) / startPrice).doubleValue
    }

    var period: DateInterval {
        DateInterval(start: points.first?.date ?? .now, end: points.last?.date ?? .now)
    }

    func daysBetweenFirstAndLast(calendar: Calendar = .current) -> Int {
        let start = calendar.startOfDay(for: period.start)
        let end = calendar.startOfDay(for: period.end)
        return calendar.dateComponents([.day], from: start, to: end).day ?? 0
    }

    var countsTowardsInflation: Bool {
        daysBetweenFirstAndLast() >= PriceTrendRules.minimumDaysBetweenPurchases
    }

    private func average(_ slice: ArraySlice<PricePoint>) -> Decimal {
        guard !slice.isEmpty else { return 0 }
        return slice.reduce(0) { $0 + $1.unitPrice } / Decimal(slice.count)
    }

    /// Products with verified purchases on enough different days, biggest change first.
    /// Purchases before `start` are only left out, never deleted.
    static func histories(from samples: [PriceSample], since start: Date? = nil, calendar: Calendar = .current) -> [PriceHistory] {
        let visible = samples.filter { sample in
            sample.isUsable && (start.map { sample.date >= $0 } ?? true)
        }
        return Dictionary(grouping: visible, by: \.key)
            .compactMap { key, samples -> PriceHistory? in
                let sorted = samples.sorted { $0.date < $1.date }
                let days = Set(sorted.map { calendar.startOfDay(for: $0.date) })
                guard days.count >= PriceTrendRules.minimumPurchaseDays, let latest = sorted.last else { return nil }
                return PriceHistory(
                    id: key,
                    name: latest.name,
                    unit: latest.unit,
                    points: sorted.map { PricePoint(date: $0.date, unitPrice: $0.unitPrice, store: $0.store) }
                )
            }
            .sorted { abs($0.change) > abs($1.change) }
    }

    /// How many usable purchases of each product are hidden before `start`.
    static func olderPurchaseCounts(from samples: [PriceSample], before start: Date) -> [String: Int] {
        samples
            .filter { $0.isUsable && $0.date < start }
            .reduce(into: [:]) { counts, sample in counts[sample.key, default: 0] += 1 }
    }
}

/// The average unit-price change across the products the person buys repeatedly.
struct PersonalInflation: Sendable, Equatable {
    let change: Double
    let itemCount: Int
    let period: DateInterval
    let isEarlyEstimate: Bool

    static func readyItemCount(in histories: [PriceHistory]) -> Int {
        histories.filter(\.countsTowardsInflation).count
    }

    static func make(from histories: [PriceHistory], calendar: Calendar = .current) -> PersonalInflation? {
        let ready = histories.filter(\.countsTowardsInflation)
        guard ready.count >= PriceTrendRules.minimumItemsForInflation,
              let start = ready.map(\.period.start).min(),
              let end = ready.map(\.period.end).max() else { return nil }
        let earlyLimit = calendar.date(byAdding: .month, value: PriceTrendRules.earlyEstimateMonths, to: start) ?? end
        return PersonalInflation(
            change: ready.map(\.change).reduce(0, +) / Double(ready.count),
            itemCount: ready.count,
            period: DateInterval(start: start, end: end),
            isEarlyEstimate: end < earlyLimit
        )
    }
}
