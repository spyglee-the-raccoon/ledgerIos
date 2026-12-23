//
//  ReceiptCheck.swift
//  Ledger
//

import Foundation

/// The outcome of checking recognized items against the receipt text and total.
struct ReceiptItemCheck: Sendable {
    var items: [ParsedReceiptItem]
    /// The total the items were checked against; nil when it couldn't be read.
    var receiptTotal: Decimal?
    /// True when every line adds up and all lines add up to the receipt total.
    var isVerified: Bool

    var itemsTotal: Decimal { items.reduce(0) { $0 + $1.totalPrice } }
}

/// Checks recognized items with plain arithmetic, independent of the language model:
/// quantity × unit price must equal each line total, and the line totals (discounts,
/// deposits and refunds included) must equal the receipt total, both within 0.01.
enum ReceiptCheck {
    static let tolerance = Decimal(string: "0.01")!

    static func check(_ extracted: [ParsedReceiptItem], text: String, total: Decimal?) -> ReceiptItemCheck {
        let printed = ReceiptLineReader.items(in: text)
        let (named, corrected, disagreeing) = correct(extracted, using: printed)

        // A correction is only accepted when the printed text supports it and the
        // checks pass afterwards. Re-reading every line from the text comes last.
        if let total, let verified = [corrected, named, printed].first(where: { passes($0, total: total) }) {
            return ReceiptItemCheck(items: verified, receiptTotal: total, isVerified: true)
        }

        // Keep the scan as recognized. On a receipt that doesn't check out no price can be
        // trusted, so every item stays out of price history until confirmed; the warning
        // goes on the lines most likely to be wrong.
        var flagged = named.isEmpty ? printed : named
        for index in flagged.indices {
            let item = flagged[index]
            flagged[index].isSuspicious = item.needsReview || disagreeing.contains(item.id) || !addsUp(item)
        }
        // Without a single suspect line, every line is equally doubtful.
        let markAll = !flagged.contains(where: \.isSuspicious)
        for index in flagged.indices {
            flagged[index].needsReview = true
            if markAll { flagged[index].isSuspicious = true }
        }
        return ReceiptItemCheck(items: flagged, receiptTotal: total, isVerified: false)
    }

    static func addsUp(_ item: ParsedReceiptItem) -> Bool {
        abs(item.quantity * item.unitPrice - item.totalPrice) <= tolerance
    }

    private static func passes(_ items: [ParsedReceiptItem], total: Decimal) -> Bool {
        guard !items.isEmpty, items.allSatisfy({ !$0.needsReview && addsUp($0) }) else { return false }
        let sum = items.reduce(Decimal(0)) { $0 + $1.totalPrice }
        return abs(sum - total) <= tolerance
    }

    /// Pairs each item with the line printed under the same name, in receipt order so repeated
    /// products pair up one by one. `named` keeps the recognized amounts but takes the full printed
    /// name, because the model can drop a pack size such as "1 kg"; `corrected` also takes the
    /// printed amounts.
    private static func correct(
        _ items: [ParsedReceiptItem],
        using printed: [ParsedReceiptItem]
    ) -> (named: [ParsedReceiptItem], corrected: [ParsedReceiptItem], disagreeing: Set<UUID>) {
        var named = items
        var corrected = items
        var disagreeing: Set<UUID> = []
        var used: Set<Int> = []
        var next = 0
        for index in corrected.indices {
            let name = ReceiptItem.normalize(corrected[index].name)
            let order = Array(next..<printed.count) + Array(0..<min(next, printed.count))
            guard let match = order.first(where: {
                !used.contains($0) && namesMatch(name, ReceiptItem.normalize(printed[$0].name))
            }) else { continue }
            used.insert(match)
            next = match + 1

            let line = printed[match]
            // A longer printed name carries what the model left out; a shorter one was cut off by OCR.
            if ReceiptItem.normalize(line.name).count > name.count {
                named[index].name = line.name
                corrected[index].name = line.name
            }
            let item = corrected[index]
            guard item.needsReview || item.quantity != line.quantity
                || item.unitPrice != line.unitPrice || item.totalPrice != line.totalPrice else { continue }
            disagreeing.insert(item.id)
            corrected[index].quantity = line.quantity
            corrected[index].unitPrice = line.unitPrice
            corrected[index].totalPrice = line.totalPrice
            corrected[index].needsReview = false
        }
        return (named, corrected, disagreeing)
    }

    /// OCR and the model can cut a long name short, so a prefix of four or more
    /// characters counts as the same product.
    private static func namesMatch(_ lhs: String, _ rhs: String) -> Bool {
        if lhs == rhs { return true }
        guard lhs.count >= 4, rhs.count >= 4 else { return false }
        return lhs.hasPrefix(rhs) || rhs.hasPrefix(lhs)
    }
}

/// Reads product lines straight from the recognized text, without the language model.
/// Understands a name followed by "quantity x unit price  total" on the same or the next
/// row (weighed goods included), and single "name  amount" rows such as discounts and
/// deposits. Reading stops at the receipt total.
enum ReceiptLineReader {
    private static let quantityLine = /^(?<name>.*?)\s*(?<quantity>\d+(?:[.,]\d+)?)\s*(?:kg|kom|g|l|szt|шт)?\.?\s*(?:\([a-z]\))?\s*[x×*]\s*(?<unit>\d+[.,]\d{2,3})\s*(?:eur|€|kn|pln|zł|zl|uah|грн)?\s*(?:\/\s*(?:kg|kom|l|szt|кг))?\s*(?<total>-?\d+[.,]\d{2}-?)?\s*(?:[a-z]|\*)?\s*$/
        .ignoresCase()
    private static let amountLine = /^(?<name>.*\p{L}.*?)\s+(?<amount>-?\d{1,3}(?:[.\s]\d{3})*[.,]\d{2}-?)\s*(?:[a-z]|\*)?\s*$/
        .ignoresCase()
    private static let stopKeywords = ReceiptParser.totalKeywords + ["subtotal", "međuzbroj", "medjuzbroj"]

    static func items(in text: String) -> [ParsedReceiptItem] {
        var items: [ParsedReceiptItem] = []
        var pendingName: String?
        // A "name  amount" row directly above a quantity row was really the product name.
        var previousAmountRow: String?

        for row in text.components(separatedBy: .newlines) {
            let line = row.trimmingCharacters(in: .whitespaces)
            let lowered = line.lowercased()
            if stopKeywords.contains(where: { lowered.containsWord($0) }) { break }
            if ReceiptParser.excludedKeywords.contains(where: { lowered.containsWord($0, matchingPrefix: true) }) {
                pendingName = nil
                previousAmountRow = nil
                continue
            }

            if let match = line.wholeMatch(of: quantityLine),
               let quantity = ReceiptParser.signedDecimal(from: String(match.quantity)), quantity > 0,
               let unitPrice = ReceiptParser.signedDecimal(from: String(match.unit)) {
                var name = cleanName(String(match.name))
                if name == nil, let previousAmountRow {
                    items.removeLast()
                    name = previousAmountRow
                }
                previousAmountRow = nil
                guard let name = name ?? pendingName else { continue }
                pendingName = nil
                let total = match.total.flatMap { ReceiptParser.signedDecimal(from: String($0)) }
                    ?? rounded(quantity * unitPrice)
                items.append(ParsedReceiptItem(name: name, quantity: quantity, unitPrice: unitPrice, totalPrice: total))
            } else if let match = line.wholeMatch(of: amountLine),
                      let name = cleanName(String(match.name)),
                      let amount = ReceiptParser.signedDecimal(from: String(match.amount)) {
                items.append(ParsedReceiptItem(name: name, quantity: 1, unitPrice: amount, totalPrice: amount))
                pendingName = nil
                previousAmountRow = line
            } else {
                if line.contains(where: \.isLetter) {
                    pendingName = line
                }
                previousAmountRow = nil
            }
        }
        return items
    }

    private static func cleanName(_ name: String) -> String? {
        let name = name.trimmingCharacters(in: .whitespaces)
        return name.contains(where: \.isLetter) ? name : nil
    }

    private static func rounded(_ value: Decimal) -> Decimal {
        var value = value
        var result = Decimal()
        NSDecimalRound(&result, &value, 2, .plain)
        return result
    }
}
