//
//  ReceiptCheckTests.swift
//  LedgerTests
//

import CoreGraphics
import Foundation
import Testing
@testable import Ledger

/// Stands in for the on-device model, returning a fixed answer.
private struct StubExtractor: ReceiptItemExtracting {
    let items: [ParsedReceiptItem]

    func items(from text: String) async -> [ParsedReceiptItem] { items }
}

private func item(_ name: String, _ quantity: String, _ unitPrice: String, _ total: String) -> ParsedReceiptItem {
    ParsedReceiptItem(name: name, quantity: decimal(quantity), unitPrice: decimal(unitPrice), totalPrice: decimal(total))
}

/// The Interspar receipt from the bug report, as rows rebuilt from text positions.
/// Rows other than the five quoted in the report are filled in to match the printed line totals.
private let intersparText = """
    INTERSPAR
    SPAR Hrvatska d.o.o.
    OIB: 12345678901
    Datum: 22.12.2026. 14:35
    KRUH POLUBIJELI 600 g
    1 x 3,29   3,29 D
    MASLINOVO ULJE 1 L
    1 x 19,99   19,99 D
    JOGURT 180 g
    2 x 0,67   1,34 D
    KLEMENTINA 800 g
    2 x 1,99   3,98 D
    SPAR RUKOLA 200 g
    1 x 2,29   2,29 D
    CELER 500 g
    1 x 2,69   2,69 D
    BH ZAČIN.BILJE BOSILJAK
    1 x 1,89   1,89 D
    Svinjski vrat bez kosti
    0,470 kg(N) x 5,29 EUR/kg   2,49 D
    PILEĆA PRSA
    0,642 kg(N) x 13,75 EUR/kg   8,83 D
    BANANE
    0,390 kg(N) x 8,99 EUR/kg   3,51 D
    MLIJEKO 2,8% 1 L
    1 x 1,29   1,29 D
    SOL MORSKA 1 kg
    2 x 0,55   1,10 D
    ŠPAGETI 500 g
    1 x 1,72   1,72 D
    RAJČICA PASIRANA
    1 x 1,43   1,43 D
    LUK CRVENI 1 kg
    2 x 1,99   3,98 D
    UKUPNO EUR   59,82
    PDV 13%   6,88
    """

private let intersparItems = [
    item("KRUH POLUBIJELI 600 g", "1", "3.29", "3.29"),
    item("MASLINOVO ULJE 1 L", "1", "19.99", "19.99"),
    item("JOGURT 180 g", "2", "0.67", "1.34"),
    item("KLEMENTINA 800 g", "2", "1.99", "3.98"),
    item("SPAR RUKOLA 200 g", "1", "2.29", "2.29"),
    item("CELER 500 g", "1", "2.69", "2.69"),
    item("BH ZAČIN.BILJE BOSILJAK", "1", "1.89", "1.89"),
    item("Svinjski vrat bez kosti", "0.470", "5.29", "2.49"),
    item("PILEĆA PRSA", "0.642", "13.75", "8.83"),
    item("BANANE", "0.390", "8.99", "3.51"),
    item("MLIJEKO 2,8% 1 L", "1", "1.29", "1.29"),
    item("SOL MORSKA 1 kg", "2", "0.55", "1.10"),
    item("ŠPAGETI 500 g", "1", "1.72", "1.72"),
    item("RAJČICA PASIRANA", "1", "1.43", "1.43"),
    item("LUK CRVENI 1 kg", "2", "1.99", "3.98"),
]

/// The model's answer from the bug report: rukola got celer's price.
private var shiftedItems: [ParsedReceiptItem] {
    var items = intersparItems
    items[4] = item("SPAR RUKOLA 200 g", "1", "2.69", "2.69")
    return items
}

private func named(_ name: String, in check: ReceiptItemCheck) -> ParsedReceiptItem? {
    check.items.first { $0.name == name }
}

struct ReceiptCheckTests {
    @Test func fullReceiptIsVerified() async throws {
        let total = try #require(ReceiptParser.parseWithRules(intersparText).total)
        #expect(total == decimal("59.82"))

        let check = await ReceiptParser.readItems(intersparText, total: total, extractor: StubExtractor(items: intersparItems))
        #expect(check.isVerified)
        #expect(named("SPAR RUKOLA 200 g", in: check)?.totalPrice == decimal("2.29"))
        #expect(named("CELER 500 g", in: check)?.totalPrice == decimal("2.69"))
        #expect(check.itemsTotal == decimal("59.82"))
        #expect(!check.items.contains { $0.needsReview })
    }

    @Test func shiftedPriceIsCorrectedFromText() async {
        let check = await ReceiptParser.readItems(intersparText, total: decimal("59.82"), extractor: StubExtractor(items: shiftedItems))
        #expect(check.isVerified)
        #expect(named("SPAR RUKOLA 200 g", in: check)?.unitPrice == decimal("2.29"))
        #expect(named("SPAR RUKOLA 200 g", in: check)?.totalPrice == decimal("2.29"))
        #expect(named("CELER 500 g", in: check)?.totalPrice == decimal("2.69"))
        #expect(check.itemsTotal == decimal("59.82"))
    }

    @Test func shiftedPriceWithoutPrintedEvidenceIsFlagged() async {
        // Rukola's price row couldn't be read, so nothing supports a correction.
        let text = intersparText.replacingOccurrences(of: "SPAR RUKOLA 200 g\n1 x 2,29   2,29 D\n", with: "")
        let check = await ReceiptParser.readItems(text, total: decimal("59.82"), extractor: StubExtractor(items: shiftedItems))
        #expect(!check.isVerified)
        let rukola = named("SPAR RUKOLA 200 g", in: check)
        #expect(rukola?.needsReview == true)
        // The price is left as recognized for the user to fix, not adjusted to fit the total.
        #expect(rukola?.totalPrice == decimal("2.69"))
        #expect(check.itemsTotal == decimal("60.22"))
    }

    @Test func neighboursWithTheSamePriceStayVerified() async {
        let text = """
            BOSILJAK
            1 x 1,89   1,89 D
            PERŠIN
            1 x 1,89   1,89 D
            UKUPNO   3,78
            """
        let items = [item("BOSILJAK", "1", "1.89", "1.89"), item("PERŠIN", "1", "1.89", "1.89")]
        let check = await ReceiptParser.readItems(text, total: decimal("3.78"), extractor: StubExtractor(items: items))
        #expect(check.isVerified)
        #expect(check.items.map(\.totalPrice) == [decimal("1.89"), decimal("1.89")])
        #expect(check.items.map(\.name) == ["BOSILJAK", "PERŠIN"])
    }

    @Test func weighedItemIsReadFromText() {
        let items = ReceiptLineReader.items(in: """
            Svinjski vrat bez kosti
            0,470 kg(N) x 5,29 EUR/kg   2,49 D
            """)
        #expect(items.count == 1)
        #expect(items.first?.name == "Svinjski vrat bez kosti")
        #expect(items.first?.quantity == decimal("0.470"))
        #expect(items.first?.unitPrice == decimal("5.29"))
        #expect(items.first?.totalPrice == decimal("2.49"))
        #expect(items.first.map(ReceiptCheck.addsUp) == true)
    }

    @Test func multipleQuantityIsReadFromText() {
        let items = ReceiptLineReader.items(in: """
            KLEMENTINA 800 g
            2 x 1,99   3,98 D
            """)
        #expect(items.first?.name == "KLEMENTINA 800 g")
        #expect(items.first?.quantity == 2)
        #expect(items.first?.unitPrice == decimal("1.99"))
        #expect(items.first?.totalPrice == decimal("3.98"))
    }

    private let discountText = """
        COCA COLA 0,5 L
        2 x 1,49   2,98 A
        POVRATNA NAKNADA
        2 x 0,07   0,14 A
        POPUST   -0,30
        UKUPNO   2,82
        """

    @Test func discountAndDepositCountTowardsTotal() async {
        let items = [
            item("COCA COLA 0,5 L", "2", "1.49", "2.98"),
            item("POVRATNA NAKNADA", "2", "0.07", "0.14"),
            item("POPUST", "1", "-0.30", "-0.30"),
        ]
        let check = await ReceiptParser.readItems(discountText, total: decimal("2.82"), extractor: StubExtractor(items: items))
        #expect(check.isVerified)
        #expect(check.itemsTotal == decimal("2.82"))
    }

    @Test func discountMergedIntoItemIsReReadFromText() async {
        // The model subtracted the discount from the product and dropped the discount row.
        let items = [
            item("COCA COLA 0,5 L", "2", "1.49", "2.68"),
            item("POVRATNA NAKNADA", "2", "0.07", "0.14"),
        ]
        let check = await ReceiptParser.readItems(discountText, total: decimal("2.82"), extractor: StubExtractor(items: items))
        #expect(check.isVerified)
        #expect(check.items.map(\.totalPrice) == [decimal("2.98"), decimal("0.14"), decimal("-0.30")])
    }

    @Test func missingTotalLeavesScanUnverified() async {
        let text = intersparText.replacingOccurrences(of: "UKUPNO EUR   59,82\n", with: "")
        let total = ReceiptParser.parseWithRules(text).total
        #expect(total == nil)

        let check = await ReceiptParser.readItems(text, total: total, extractor: StubExtractor(items: intersparItems))
        #expect(!check.isVerified)
        #expect(check.receiptTotal == nil)
        #expect(check.items.allSatisfy { $0.needsReview })
    }

    @Test func missingUnitPriceIsNotVerifiedWithoutText() async {
        var rukola = item("SPAR RUKOLA 200 g", "1", "2.29", "2.29")
        rukola.needsReview = true
        let check = await ReceiptParser.readItems("UKUPNO 2,29", total: decimal("2.29"), extractor: StubExtractor(items: [rukola]))
        #expect(!check.isVerified)
        #expect(check.items.first?.needsReview == true)
    }
}

struct ReceiptTextLayoutTests {
    private func fragment(_ text: String, x: CGFloat, y: CGFloat) -> ReceiptTextFragment {
        ReceiptTextFragment(text: text, frame: CGRect(x: x, y: y, width: 0.3, height: 0.02))
    }

    @Test func priceColumnJoinsItsOwnRow() {
        // The right-hand column arrives as a separate block, slightly off the baseline.
        let rows = ReceiptTextLayout.rows(from: [
            fragment("SPAR RUKOLA 200 g", x: 0.05, y: 0.80),
            fragment("1 x 2,29", x: 0.08, y: 0.77),
            fragment("CELER 500 g", x: 0.05, y: 0.74),
            fragment("1 x 2,69", x: 0.08, y: 0.71),
            fragment("2,29 D", x: 0.70, y: 0.768),
            fragment("2,69 D", x: 0.70, y: 0.712),
        ])
        #expect(rows == [
            "SPAR RUKOLA 200 g",
            "1 x 2,29   2,29 D",
            "CELER 500 g",
            "1 x 2,69   2,69 D",
        ])
    }
}

/// An unverified receipt keeps every price out of history; only the likely culprits are marked.
struct UnverifiedReceiptTests {
    /// Rukola's line doesn't add up: 1 × 2,29 can't be 2,69.
    private var itemsWithBadRow: [ParsedReceiptItem] {
        var items = intersparItems
        items[4] = item("SPAR RUKOLA 200 g", "1", "2.29", "2.69")
        return items
    }

    private func expectAllHeldBackWithOneWarning(_ check: ReceiptItemCheck) {
        #expect(!check.isVerified)
        #expect(check.items.allSatisfy { $0.needsReview })
        #expect(check.items.filter(\.isSuspicious).map(\.name) == ["SPAR RUKOLA 200 g"])
    }

    @Test func unreadTotalPlusOneBadRow() async {
        let text = intersparText.replacingOccurrences(of: "UKUPNO EUR   59,82\n", with: "")
        let check = await ReceiptParser.readItems(text, total: nil, extractor: StubExtractor(items: itemsWithBadRow))
        expectAllHeldBackWithOneWarning(check)
    }

    @Test func wrongSumPlusOneBadRow() async {
        // The total that was read doesn't match the lines, even after correcting rukola.
        let check = await ReceiptParser.readItems(intersparText, total: decimal("61.00"), extractor: StubExtractor(items: itemsWithBadRow))
        expectAllHeldBackWithOneWarning(check)
    }

    @Test func receiptWithoutAnySuspectLineMarksEverything() async {
        let check = await ReceiptParser.readItems(intersparText, total: decimal("61.00"), extractor: StubExtractor(items: intersparItems))
        #expect(check.items.allSatisfy { $0.needsReview && $0.isSuspicious })
    }
}

struct PrintedNameTests {
    @Test func fullPrintedNameKeepsThePackSize() async {
        let text = """
            KAVA LAVAZZA CREMA 1 kg
            1 x 15,99   15,99 D
            UKUPNO   15,99
            """
        // The model dropped "1 kg" from the name.
        let check = await ReceiptParser.readItems(text, total: decimal("15.99"), extractor: StubExtractor(items: [
            item("KAVA LAVAZZA CREMA", "1", "15.99", "15.99")
        ]))
        #expect(check.isVerified)
        #expect(check.items.first?.name == "KAVA LAVAZZA CREMA 1 kg")
    }
}
