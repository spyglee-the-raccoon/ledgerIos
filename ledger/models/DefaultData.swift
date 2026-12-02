//
//  DefaultData.swift
//  ledger
//
//  Created by Maksym Bahrov on 06.10.2026..
//

import CoreData
import Foundation
import SwiftData

enum DefaultData {
    static let storageKey = "didSeedDefaultData"
    static let seedRecordKey = "seededDefaultData"

    struct SeedRecord: Codable {
        var date: Date
        var ids: Set<PersistentIdentifier>
    }

    static func seedIfNeeded(in container: ModelContainer) {
        let defaults = UserDefaults.standard
        let cloudDefaults = NSUbiquitousKeyValueStore.default
        cloudDefaults.synchronize()
        if cloudDefaults.bool(forKey: storageKey) {
            defaults.set(true, forKey: storageKey)
        }
        guard !defaults.bool(forKey: storageKey) else {
            cloudDefaults.set(true, forKey: storageKey)
            return
        }

        let context = ModelContext(container)
        let categoryCount = (try? context.fetchCount(FetchDescriptor<Category>())) ?? 0
        let sourceCount = (try? context.fetchCount(FetchDescriptor<Source>())) ?? 0
        let seedDate = Date.now
        let seededCategories = categoryCount == 0 ? categories : []
        let seededSources = sourceCount == 0 ? sources : []
        seededCategories.forEach { context.insert($0) }
        seededSources.forEach { context.insert($0) }

        do {
            try context.save()
            defaults.set(true, forKey: storageKey)
            cloudDefaults.set(true, forKey: storageKey)

            let ids = seededCategories.map(\.persistentModelID) + seededSources.map(\.persistentModelID)
            saveSeedRecord(SeedRecord(date: seedDate, ids: Set(ids)))
        } catch {
            print("Failed to seed default data: \(error)")
        }
    }

    static func mergeSeededDuplicates(in container: ModelContainer) async {
        let remoteChanges = NotificationCenter.default.notifications(named: .NSPersistentStoreRemoteChange)
        guard mergePendingSeed(in: container.mainContext) else { return }
        for await _ in remoteChanges {
            guard mergePendingSeed(in: container.mainContext) else { return }
        }
    }

    private static func mergePendingSeed(in context: ModelContext) -> Bool {
        guard let record = loadSeedRecord(), !record.ids.isEmpty else { return false }
        do {
            let remaining = try mergeSeededDuplicates(in: context, seededIDs: record.ids, seededAt: record.date)
            guard remaining != record.ids else { return true }
            try context.save()
            saveSeedRecord(SeedRecord(date: record.date, ids: remaining))
            return !remaining.isEmpty
        } catch {
            print("Failed to merge default data: \(error)")
            return true
        }
    }

    static func mergeSeededDuplicates(
        in context: ModelContext,
        seededIDs: Set<PersistentIdentifier>,
        seededAt seedDate: Date
    ) throws -> Set<PersistentIdentifier> {
        let allSources = try context.fetch(FetchDescriptor<Source>())
        let allCategories = try context.fetch(FetchDescriptor<Category>())
        let ownSources = allSources.filter { seededIDs.contains($0.persistentModelID) }
        let otherSources = allSources.filter { !seededIDs.contains($0.persistentModelID) }
        let ownCategories = allCategories.filter { seededIDs.contains($0.persistentModelID) }
        let otherCategories = allCategories.filter { !seededIDs.contains($0.persistentModelID) }
        let remaining = Set(ownSources.map(\.persistentModelID) + ownCategories.map(\.persistentModelID))

        guard otherSources.contains(where: { $0.createdAt < seedDate }) else { return remaining }

        var merged: Set<PersistentIdentifier> = []
        for own in ownCategories {
            guard let target = otherCategories.first(where: { $0.name == own.name && $0.categoryKind == own.categoryKind }) else { continue }
            (own.transactions ?? []).forEach { $0.category = target }
            (own.merchantMappings ?? []).forEach { $0.category = target }
            (own.budgets ?? []).forEach { $0.category = target }
            (own.plannedTransactions ?? []).forEach { $0.category = target }
            merged.insert(own.persistentModelID)
            context.delete(own)
        }
        for own in ownSources {
            guard let target = otherSources.first(where: { $0.name == own.name }) else { continue }
            (own.outgoingTransactions ?? []).forEach { $0.source = target }
            (own.incomingTransactions ?? []).forEach { $0.destination = target }
            (own.merchantMappings ?? []).forEach { $0.source = target }
            (own.outgoingPlannedTransactions ?? []).forEach { $0.source = target }
            (own.incomingPlannedTransactions ?? []).forEach { $0.destination = target }
            if target.initValue == 0 {
                target.initValue = own.initValue
            }
            merged.insert(own.persistentModelID)
            context.delete(own)
        }
        return remaining.subtracting(merged)
    }

    private static func loadSeedRecord() -> SeedRecord? {
        guard let data = UserDefaults.standard.data(forKey: seedRecordKey) else { return nil }
        return try? JSONDecoder().decode(SeedRecord.self, from: data)
    }

    private static func saveSeedRecord(_ record: SeedRecord) {
        guard let data = try? JSONEncoder().encode(record) else { return }
        UserDefaults.standard.set(data, forKey: seedRecordKey)
    }

    private static var categories: [Category] {
        [
            Category(name: String(localized: "Groceries"), systemImage: "cart", color: .green, categoryKind: .expense),
            Category(name: String(localized: "Restaurants"), systemImage: "fork.knife", color: .orange, categoryKind: .expense),
            Category(name: String(localized: "Transport"), systemImage: "car", color: .blue, categoryKind: .expense),
            Category(name: String(localized: "Housing"), systemImage: "house", color: .brown, categoryKind: .expense),
            Category(name: String(localized: "Utilities"), systemImage: "lightbulb", color: .yellow, categoryKind: .expense),
            Category(name: String(localized: "Health"), systemImage: "cross.case", color: .red, categoryKind: .expense),
            Category(name: String(localized: "Entertainment"), systemImage: "film", color: .purple, categoryKind: .expense),
            Category(name: String(localized: "Shopping"), systemImage: "bag", color: .pink, categoryKind: .expense),
            Category(name: String(localized: "Subscriptions"), systemImage: "tv", color: .indigo, categoryKind: .expense),
            Category(name: String(localized: "Other"), systemImage: "questionmark.circle", color: .gray, categoryKind: .expense),
            // Income
            Category(name: String(localized: "Salary"), systemImage: "briefcase", color: .green, categoryKind: .income),
            Category(name: String(localized: "Freelance"), systemImage: "laptopcomputer", color: .teal, categoryKind: .income),
            Category(name: String(localized: "Gifts"), systemImage: "gift", color: .pink, categoryKind: .income),
            Category(name: String(localized: "Investments"), systemImage: "chart.line.uptrend.xyaxis", color: .mint, categoryKind: .income)
        ]
    }

    private static var sources: [Source] {
        [
            Source(name: String(localized: "Cash"), systemImage: "banknote", color: .green),
            Source(name: String(localized: "Bank Card"), systemImage: "creditcard", color: .blue),
            Source(name: String(localized: "Savings"), systemImage: "building.columns", color: .indigo)
        ]
    }
}
