import Foundation
import SwiftData
import XCTest
@testable import BuckMeApp

final class BuckMeBackupTests: XCTestCase {
    @MainActor
    func testRestoreWithArchivedCategoryTombstoneCycleAndCheckpoint() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let recurring = RecurringStore(defaults: defaults)
        let manager = SyncManager(defaults: defaults, readToken: { _ in XCTFail(); return "" },
                                  writeToken: { _, _ in XCTFail() })
        let container = try ModelContainer(for: BuckMeTransaction.self, BuckMeCategory.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = container.mainContext
        BuckMeLedgerService.seedDefaultCategoriesIfNeeded(in: context)
        let archived = BuckMeCategory(id: "old", name: "旧分类", icon: "cup", kindRaw: "expense", isArchived: true)
        let food = BuckMeCategory(id: "food", name: "早餐", icon: "cup", kindRaw: "expense")
        let vault = BuckMeCategory(id: "vault_transfer", name: "金库", icon: "lock", kindRaw: "vault")
        let start = try XCTUnwrap(SyncWire.date("2026-11-30T10:00:00Z"))
        let now = try XCTUnwrap(SyncWire.date("2026-12-31T10:00:00Z"))
        let plan = RecurringRule(id: "meal", title: "伙食", typeRaw: "expense", amountCents: 125,
                                 categoryId: "food", cadence: .monthly(day: 31), startDate: start, lastAppliedKey: "2026-12-31")
        let rows = [
            BuckMeTransaction(id: "old", typeRaw: "expense", amountCents: 150, categoryId: "old", occurredAt: start, deletedAt: now),
            BuckMeTransaction(id: "rec-meal-2026-12-31", typeRaw: "expense", amountCents: 125, categoryId: "food", occurredAt: now),
            BuckMeTransaction(id: "deposit", typeRaw: "vault_in", amountCents: 7000, categoryId: "vault_transfer", needsSync: false)
        ]
        let config = SyncConfig(baseURLString: "https://private.example", monthlyBudgetCents: 150000,
                                lastSyncAt: "2026-12-01T00:00:00Z", remoteMacFundCents: 8000,
                                remoteTutoringEarnedCents: 12500, remoteTutoringAllocatedCents: 4000,
                                vaultGoalCents: 1000000, vaultGoalName: "旅行", cycleStartDay: 15)
        let snapshot = try PortableLedger(transactions: rows, categories: [archived, food, vault], config: config, rules: [plan])
        let data = try SyncWire.encode(snapshot)
        let json = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(json.contains("private.example"))
        XCTAssertFalse(json.contains("last_sync_at"))
        XCTAssertFalse(json.contains("token"))
        for invalid in [json.replacingOccurrences(of: "\"version\":2", with: "\"version\":9"),
                        json.replacingOccurrences(of: "\"amount_cents\":150", with: "\"amount_cents\":-1"),
                        json.replacingOccurrences(of: "\"cycle_start_day\":15", with: "\"cycle_start_day\":50"),
                        json.replacingOccurrences(of: "\"id\":\"deposit\"", with: "\"id\":\"old\"")] {
            XCTAssertThrowsError(try PortableLedger.read(Data(invalid.utf8)))
        }
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<BuckMeTransaction>()), 0)
        let validated = try PortableLedger.read(data)
        try validated.restore(in: context, sync: manager, recurring: recurring)
        let reopened = ModelContext(container)
        let saved = try reopened.fetch(FetchDescriptor<BuckMeTransaction>())
        XCTAssertEqual(saved.count, 3)
        XCTAssertNotNil(saved.first(where: { $0.id == "old" })?.deletedAt)
        XCTAssertEqual(try reopened.fetch(FetchDescriptor<BuckMeCategory>()).first { $0.id == "old" }?.isArchived, true)
        XCTAssertEqual(manager.config.monthlyBudgetCents, 150000)
        XCTAssertEqual(manager.config.cycleStartDay, 15)
        XCTAssertEqual(manager.config.vaultGoalName, "旅行")
        XCTAssertEqual(manager.config.offlineVaultAdjustmentCents, 1000)
        XCTAssertEqual(manager.config.remoteTutoringEarnedCents, 12500)
        XCTAssertTrue(manager.config.baseURLString.isEmpty)
        XCTAssertNil(manager.config.lastSyncAt)
        var rules = RecurringStore(defaults: defaults).rules
        XCTAssertEqual(rules.first?.lastAppliedKey, plan.lastAppliedKey)
        XCTAssertEqual(RecurringEngine.applyDueRules(rules: &rules, in: reopened, now: now), 0)
        XCTAssertThrowsError(try validated.restore(in: reopened, sync: manager, recurring: recurring))
        XCTAssertEqual(try reopened.fetchCount(FetchDescriptor<BuckMeTransaction>()), 3)
        let v1 = try BuckMeLedgerService.exportJSON(transactions: rows, categories: [archived, food, vault], budgetCents: 0)
        XCTAssertNil(try PortableLedger.read(v1).settings)
    }

    @MainActor
    func testResumeCanSkipOrIncludeMissedDatesAndPriceEditsDoNotBackdate() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = RecurringStore(defaults: defaults)
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let start = try XCTUnwrap(SyncWire.date("2026-12-01T00:00:00Z"))
        let today = try XCTUnwrap(SyncWire.date("2026-12-15T10:00:00Z"))
        for id in ["skip", "include", "edited"] {
            store.add(RecurringRule(id: id, title: "餐费", typeRaw: "expense", amountCents: 100,
                                    categoryId: "food", cadence: .weekly(weekday: 3), startDate: start, isEnabled: false))
            store.toggle(id, includeMissed: id != "skip", now: today, calendar: utc)
        }
        var edited = store.rules[2]
        edited.amountCents = 1299
        store.update(edited, now: today, calendar: utc)
        let dates = store.rules.map { RecurringEngine.dueOccurrences(for: $0, upTo: today, calendar: utc).map(\.key) }
        XCTAssertEqual(dates[0], ["2026-12-15"])
        XCTAssertEqual(dates[1], ["2026-12-01", "2026-12-08", "2026-12-15"])
        XCTAssertEqual(dates[2], ["2026-12-15"])
    }
}
