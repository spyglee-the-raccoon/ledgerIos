//
//  SettingsView.swift
//  ledger
//
//  Created by Maksym Bahrov on 14.09.2026..
//

import StoreKit
import SwiftUI
import SwiftData
import UniformTypeIdentifiers

private enum ActiveSheet: Identifiable {
    case categories, sources
    var id: Self { self }
}


struct SettingsView: View {
    @AppStorage(DailyReminder.storageKey) private var isReminderOn: Bool = false
    @AppStorage(AppLock.storageKey) private var isBiometricsRequired: Bool = false
    @Environment(\.modelContext) private var modelContext
    @State private var isImporterPresented = false
    @State private var importResult: CSVImportResult?
    @State private var importError: String?
    @State private var isExporterPresented = false
    @State private var exportFiles: [CSVFile] = []
    @State private var exportTransactionCount = 0
    @State private var exportedCount: Int?
    @State private var exportError: String?
    @State private var isPaywallPresented = false
    @State private var isManagingSubscription = false
    @Environment(SubscriptionManager.self) private var subscriptionManager
    @Environment(ReviewPrompter.self) private var reviewPrompter
    @Environment(\.openURL) private var openURL
    @State private var isMailUnavailable = false
    #if DEBUG
    @AppStorage(DebugAccess.actsAsLegacyUserKey) private var actsAsLegacyUser = false
    #endif

    var body: some View {
        List {
            proSection
            Section {
                NavigationLink(destination: CategoriesView()) {
                    Image(systemName: "square.grid.2x2")
                        .foregroundStyle(.blue)
                    Text("categories")
                }
                NavigationLink(destination: SourcesView()) {
                    Image(systemName: "creditcard")
                        .foregroundStyle(.green)
                    Text("sources")
                }
                NavigationLink(destination: CollectionsView()) {
                    Image(systemName: "rectangle.3.group")
                        .foregroundStyle(.cyan)
                    Text("collections")
                }
                NavigationLink(destination: PlannedTransactionsView()) {
                    Image(systemName: "clock.arrow.trianglehead.clockwise.rotate.90.path.dotted")
                        .foregroundStyle(.yellow)
                    Text("planned_transactions")
                }
                NavigationLink(destination: BudgetingView()) {
                    Image(systemName: "bookmark")
                        .foregroundStyle(.purple)
                    Text("budgeting")
                }
                Toggle(isOn: reminderBinding) {
                    HStack {
                        Image(systemName: "bell.badge")
                            .foregroundStyle(.red)
                        Text("remind_me")
                    }
                }
                Toggle(isOn: biometricsBinding) {
                    HStack {
                        Image(systemName: "faceid")
                            .foregroundStyle(.indigo)
                        Text("lock_the_app")
                    }
                }
                Button {
                    isImporterPresented = true
                } label: {
                    HStack {
                        Image(systemName: "square.and.arrow.down")
                            .foregroundStyle(.orange)
                        Text("import_csv")
                            .foregroundStyle(.primary)
                    }
                }
                Button(action: prepareExport) {
                    HStack {
                        Image(systemName: "square.and.arrow.up")
                            .foregroundStyle(.teal)
                        Text("export_csv")
                            .foregroundStyle(.primary)
                    }
                }
            }
            Section("statistics") {
                statisticLink("income_expense", systemImage: "arrow.up.arrow.down", color: .green) {
                    IncomeExpenseStatisticView()
                }
                statisticLink("savings", systemImage: "tray.and.arrow.down", color: .orange) {
                    SavingStatisticView()
                }
                statisticLink("top categories", systemImage: "chart.line.uptrend.xyaxis", color: .purple) {
                    TopCategoriesStatisticView()
                }
                statisticLink("price_comparison", systemImage: "cart", color: .teal) {
                    PriceComparisonView()
                }
            }
            feedbackSection
            #if DEBUG
            Section {
                Toggle(isOn: Bindable(subscriptionManager).debugActsAsSubscriber) {
                    Text(verbatim: "Act as a Pro subscriber")
                }
                Toggle(isOn: $actsAsLegacyUser) {
                    Text(verbatim: "Act as a 1.0 user")
                }
            } header: {
                Text(verbatim: "Debug")
            } footer: {
                Text(verbatim: "Debug builds only. Pro unlocks every Pro feature without a purchase; StoreKit and Restore Purchases still use real transactions. 1.0 user grants unlimited scanning as if this Apple Account first installed Ledger 1.0.")
            }
            #endif
        }
        .navigationTitle("settings")
        .manageSubscriptionsSheet(isPresented: $isManagingSubscription)
        // An error in this session rules out a rating request.
        .onChange(of: importError) { _, error in
            if error != nil { reviewPrompter.block(.error) }
        }
        .onChange(of: exportError) { _, error in
            if error != nil { reviewPrompter.block(.error) }
        }
        .alert("feedback_no_mail_title", isPresented: $isMailUnavailable) {
            Button("OK") {}
        } message: {
            Text("feedback_no_mail_message \(FeedbackLinks.feedbackAddress)")
        }
        .sheet(isPresented: $isPaywallPresented) {
            PaywallView()
        }
        .fileImporter(
            isPresented: $isImporterPresented,
            allowedContentTypes: [.commaSeparatedText, .plainText],
            allowsMultipleSelection: true
        ) { result in
            do {
                importResult = try CSVImporter.importFiles(result.get(), into: modelContext)
            } catch {
                modelContext.rollback()
                importError = error.localizedDescription
            }
        }
        .alert("import_finished", isPresented: Binding(
            get: { importResult != nil },
            set: { if !$0 { importResult = nil } }
        ), presenting: importResult) { _ in
            Button("OK") {}
        } message: { result in
            Text("import_summary \(result.importedCount) \(result.createdSources) \(result.createdCategories) \(result.skippedCount)")
        }
        .alert("import_failed", isPresented: Binding(
            get: { importError != nil },
            set: { if !$0 { importError = nil } }
        ), presenting: importError) { _ in
            Button("OK") {}
        } message: { message in
            Text(message)
        }
        .fileExporter(
            isPresented: $isExporterPresented,
            documents: exportFiles,
            contentType: .commaSeparatedText
        ) { result in
            switch result {
            case .success(let urls) where !urls.isEmpty:
                exportedCount = exportTransactionCount
            case .success:
                break
            case .failure(let error):
                exportError = error.localizedDescription
            }
        }
        .alert("export_finished", isPresented: Binding(
            get: { exportedCount != nil },
            set: { if !$0 { exportedCount = nil } }
        ), presenting: exportedCount) { _ in
            Button("OK") {}
        } message: { count in
            Text("export_summary \(count)")
        }
        .alert("export_failed", isPresented: Binding(
            get: { exportError != nil },
            set: { if !$0 { exportError = nil } }
        ), presenting: exportError) { _ in
            Button("OK") {}
        } message: { message in
            Text(message)
        }
    }

    /// Every statistic opens for everyone; free users see a preview inside.
    private func statisticLink<Destination: View>(
        _ title: LocalizedStringKey,
        systemImage: String,
        color: Color,
        @ViewBuilder destination: () -> Destination
    ) -> some View {
        NavigationLink(destination: destination()) {
            Image(systemName: systemImage)
                .foregroundStyle(color)
            Text(title)
        }
    }

    /// Shown to everyone; nobody is steered away from the App Store towards feedback.
    private var feedbackSection: some View {
        Section {
            Link(destination: FeedbackLinks.writeReviewURL) {
                HStack {
                    Image(systemName: "star")
                        .foregroundStyle(.yellow)
                    Text("rate_ledger")
                        .foregroundStyle(.primary)
                }
            }
            Button(action: sendFeedback) {
                HStack {
                    Image(systemName: "envelope")
                        .foregroundStyle(.blue)
                    Text("send_feedback")
                        .foregroundStyle(.primary)
                }
            }
        }
    }

    private func sendFeedback() {
        guard let url = FeedbackLinks.currentFeedbackEmail else {
            isMailUnavailable = true
            return
        }
        openURL(url) { accepted in
            if !accepted { isMailUnavailable = true }
        }
    }

    @ViewBuilder
    private var proSection: some View {
        Section {
            if subscriptionManager.isSubscribed {
                Button {
                    isManagingSubscription = true
                } label: {
                    LabeledContent {
                        Text("ledger_pro_active")
                    } label: {
                        Label("ledger_pro", systemImage: "star.circle.fill")
                    }
                }
                .tint(.primary)
            } else {
                Button {
                    isPaywallPresented = true
                } label: {
                    LabeledContent {
                        Image(systemName: "chevron.right")
                            .foregroundStyle(.tertiary)
                    } label: {
                        Label {
                            Text("ledger_pro")
                        } icon: {
                            Image(systemName: "star.circle.fill")
                                .foregroundStyle(.blue)
                        }
                    }
                }
                .tint(.primary)
            }
        } footer: {
            if subscriptionManager.isSubscribed {
                Text("ledger_pro_manage_footer")
            }
        }
    }

    private func prepareExport() {
        do {
            let export = try CSVExporter.makeFiles(from: modelContext)
            guard !export.files.isEmpty else {
                exportError = String(localized: "export_nothing")
                return
            }
            exportFiles = export.files
            exportTransactionCount = export.count
            isExporterPresented = true
        } catch {
            exportError = error.localizedDescription
        }
    }

    private var reminderBinding: Binding<Bool> {
        Binding(
            get: { isReminderOn },
            set: { newValue in
                Task {
                    if newValue {
                        isReminderOn = await DailyReminder.enable(in: modelContext)
                    } else {
                        DailyReminder.disable()
                        isReminderOn = false
                    }
                }
            }
        )
    }

    private var biometricsBinding: Binding<Bool> {
        Binding(
            get: { isBiometricsRequired },
            set: { newValue in
                Task {
                    if await AppLock.authenticate() {
                        isBiometricsRequired = newValue
                    }
                }
            }
        )
    }
}


#Preview {
    SettingsView()
        .modelContainer(makeMainViewPreviewContainer())
        .environment(SubscriptionManager())
        .environment(ReviewPrompter())
}
