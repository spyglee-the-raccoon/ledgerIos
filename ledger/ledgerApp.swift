//
//  ledgerApp.swift
//  ledger
//
//  Created by Maksym Bahrov on 09.09.2026..
//

import SwiftData
import SwiftUI
import UserNotifications

@main
struct budget_trackerApp: App {
    // The notification center holds its delegate weakly, so keep it alive here.
    private let notificationDelegate = ForegroundNotificationDelegate()
    @State private var subscriptionManager = SubscriptionManager()
    @State private var firstScanPaywall = FirstScanPaywall()
    @State private var reviewPrompter = ReviewPrompter()
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        UNUserNotificationCenter.current().delegate = notificationDelegate
    }

    let modelContainer = LedgerStore.container

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(subscriptionManager)
                .environment(firstScanPaywall)
                .environment(reviewPrompter)
                .task { await subscriptionManager.observeTransactionUpdates() }
                .task { await subscriptionManager.observeSubscriptionStatus() }
                .task { await subscriptionManager.verifyOriginalPurchase() }
                .task { await subscriptionManager.loadProducts() }
                .task { await subscriptionManager.scanCounter.observeCloudChanges() }
                .task { await DefaultData.mergeSeededDuplicates(in: modelContainer) }
        }
        .modelContainer(modelContainer)
    }
}
