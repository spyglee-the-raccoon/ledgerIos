//
//  ContentView.swift
//  ledger
//
//  Created by Maksym Bahrov on 09.09.2026..
//

import AppIntents
import SwiftUI
import SwiftData

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.modelContext) private var modelContext
    @Environment(SubscriptionManager.self) private var subscriptionManager
    @State private var blurRadius: CGFloat = 0
    @AppStorage(AppLock.storageKey) private var isBiometricsRequired: Bool = false
    @State private var isLocked: Bool = UserDefaults.standard.bool(forKey: AppLock.storageKey)
    @State private var isAuthenticating: Bool = false
    @State private var shouldPromptOnActive: Bool = false

    var body: some View {
        MainView(isLocked: isLocked)
            .blur(radius: blurRadius)
            .overlay {
                if isLocked {
                    LockView(onUnlock: unlock)
                }
            }
            .onChange(of: scenePhase) { oldPhase, newPhase in
                if newPhase == .inactive {
                    withAnimation { blurRadius = 20 }
                } else {
                    withAnimation { blurRadius = 0 }
                }
                if newPhase == .background && isBiometricsRequired {
                    isLocked = true
                    shouldPromptOnActive = true
                } else if newPhase == .active && isLocked && shouldPromptOnActive {
                    shouldPromptOnActive = false
                    unlock()
                }
            }
            .task {
                if isLocked { unlock() }
            }
            .onChange(of: scenePhase, initial: true) { _, phase in
                if phase == .active {
                    try? RecurrenceEngine.generateDue(in: modelContext)
                    // Catches a subscription that expired while the app was in the background.
                    Task { await subscriptionManager.refreshEntitlements() }
                }
                // Widgets are only visible outside the app, so refresh them when leaving it.
                if phase == .active || phase == .background {
                    WidgetSnapshotWriter.update(in: modelContext)
                    // Siri phrases mention category and account names, which may have changed.
                    LedgerShortcuts.updateAppShortcutParameters()
                }
            }
    }

    private func unlock() {
        guard !isAuthenticating else { return }
        isAuthenticating = true
        Task {
            if await AppLock.authenticate() {
                withAnimation { isLocked = false }
            }
            isAuthenticating = false
        }
    }
}

#Preview {
    ContentView()
        .environment(SubscriptionManager())
        .environment(FirstScanPaywall())
        .environment(ReviewPrompter())
}
