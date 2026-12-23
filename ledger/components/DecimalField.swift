//
//  DecimalField.swift
//  Ledger
//

import SwiftUI

/// A number field that keeps exactly what the person types, so "0", "0," and "0,5" all work,
/// and starts empty instead of showing a 0 that has to be deleted first. The value only
/// changes when the text reads as a number; clearing the field sets it to 0.
struct DecimalField: View {
    private let title: LocalizedStringKey
    @Binding private var value: Decimal
    @State private var text = ""

    init(_ title: LocalizedStringKey, value: Binding<Decimal>) {
        self.title = title
        _value = value
    }

    var body: some View {
        TextField(title, text: $text)
            .onAppear { text = Self.text(for: value) }
            .onChange(of: text) { _, newText in
                if newText.isEmpty {
                    value = 0
                } else if let parsed = Self.number(from: newText), parsed != value {
                    value = parsed
                }
            }
            // Picks up changes made elsewhere, such as a scanned total or quantity × unit price,
            // without touching text that already means the same number.
            .onChange(of: value) { _, newValue in
                let current = text.isEmpty ? 0 : Self.number(from: text)
                if current != newValue {
                    text = Self.text(for: newValue)
                }
            }
    }

    static func text(for value: Decimal) -> String {
        value == 0 ? "" : value.formatted(.number.grouping(.never))
    }

    /// Reads the number in the person's locale, e.g. "0,5" in Croatian; nil while it's unfinished.
    static func number(from text: String) -> Decimal? {
        try? Decimal(text, format: .number)
    }
}
