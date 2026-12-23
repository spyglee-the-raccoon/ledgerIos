//
//  ProLockedRow.swift
//  Ledger
//

import SwiftUI

/// A quiet row for content that's part of Ledger Pro; tapping it opens the paywall.
struct ProLockedRow: View {
    let title: LocalizedStringResource
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                Label {
                    Text(title)
                        .foregroundStyle(.primary)
                } icon: {
                    Image(systemName: "lock.fill")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text("ledger_pro")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.blue)
            }
        }
        .accessibilityHint(Text("pro_locked_hint"))
    }
}

#Preview {
    List {
        ProLockedRow(title: "statistics_earlier_months") {}
    }
}
