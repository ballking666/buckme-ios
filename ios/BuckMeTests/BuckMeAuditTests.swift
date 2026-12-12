import Foundation
import SwiftData
import XCTest
@testable import BuckMeApp

final class BuckMeAuditTests: XCTestCase {
    @MainActor
    func testPeriodQueryKeepsExceptionsAndVaultQueryKeepsPriorCycles() throws {
        let container = try ModelContainer(for: BuckMeTransaction.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = container.mainContext
        let now = Date()
        let past = now.addingTimeInterval(-365 * 86400)
        for (id, kind, date) in [("past", "expense", past), ("cash", "vault_in", past),
                                 ("today", "expense", now), ("future", "expense", now.addingTimeInterval(86400)),
                                 ("invalid", "income", past)] {
            context.insert(BuckMeTransaction(id: id, typeRaw: kind, amountCents: id == "invalid" ? .max : 50,
                                             categoryId: kind == "vault_in" ? "vault_transfer" : "food", occurredAt: date))
        }
        try context.save()
        let interval = BillingCycle.interval(containing: now, startDay: 1)
        XCTAssertEqual(Set(try context.fetch(LedgerBook.periodQuery(interval, now: now)).map(\.id)), ["today", "invalid", "future"])
        XCTAssertEqual(try context.fetch(LedgerBook.vaultQuery()).map(\.id), ["cash"])
    }

    @MainActor
    func testReviewAmountsAndAllowedCorrections() {
        let now = Date()
        let invalid = BuckMeTransaction(typeRaw: "expense", amountCents: .max, categoryId: "food", occurredAt: now)
        let invalidVault = BuckMeTransaction(typeRaw: "vault_out", amountCents: .min, categoryId: "vault_transfer", occurredAt: now)
        let valid = BuckMeTransaction(typeRaw: "expense", amountCents: 150, categoryId: "food", occurredAt: now)
        let rows = [invalid, invalidVault, valid]
        XCTAssertEqual(LedgerBook.monthRows(rows, containing: now, startDay: 1, now: now).map(\.id), [valid.id])
        XCTAssertEqual(LedgerBook.total(.expense, in: rows), 150)
        let stats = BuckMeStoreStats(transactions: rows, remoteBaseCents: nil, now: now)
        XCTAssertEqual(stats.monthExpenseCents, 150)
        XCTAssertEqual(stats.macFundCents, 0)
        XCTAssertFalse(TransactionDTO(invalidVault).allowsDirectionChange)
        XCTAssertTrue(TransactionDTO(valid).allowsDirectionChange)
        valid.sourceRaw = "shortcut_ocr"
        XCTAssertTrue(TransactionDTO(valid).allowsDirectionChange)
        valid.sourceRaw = "vessel_tutoring"
        valid.typeRaw = "income"
        XCTAssertFalse(TransactionDTO(valid).allowsDirectionChange)
        valid.sourceRaw = "manual"
        valid.deletedAt = now
        XCTAssertFalse(TransactionDTO(valid).allowsDirectionChange)
    }

    @MainActor
    func testPrivatePosterPNGIsIndependentOfAmountsNotesAndGoals() throws {
        let now = try XCTUnwrap(SyncWire.date("2026-12-28T12:00:00Z"))
        let row = BuckMeTransaction(typeRaw: "expense", amountCents: 125, categoryId: "food", note: "示例甲", occurredAt: now)
        func report(_ cents: Int64, _ note: String) -> MonthlyReportData {
            row.amountCents = cents
            row.note = note
            let config = SyncConfig(monthlyBudgetCents: cents, vaultGoalName: note, cycleStartDay: 15)
            return MonthlyReportData.build(month: now, monthRows: [row], allTransactions: [row], categories: [], config: config, now: now)
        }
        let first = report(125, "示例甲")
        let second = report(999999, "示例乙")
        func png(_ report: MonthlyReportData, details: Bool) throws -> Data {
            try XCTUnwrap(MonthlyReportSheet.image(data: report, dark: true, includeDetails: details)?.pngData())
        }
        XCTAssertEqual(try png(first, details: false), try png(second, details: false))
        XCTAssertNotEqual(try png(first, details: true), try png(second, details: true))
        let later = try XCTUnwrap(SyncWire.date("2027-02-01T12:00:00Z"))
        let archived = MonthlyReportData.build(month: now, monthRows: [row], allTransactions: [row],
                                              categories: [], config: SyncConfig(cycleStartDay: 15), now: later)
        XCTAssertTrue(archived.periodLabel.contains("2026"))
        XCTAssertFalse(archived.isCurrent)
        XCTAssertEqual(archived.budgetCents, 0)
        XCTAssertEqual(archived.vaultGoalName, "")
        XCTAssertEqual(archived.statusLabel, "历史账单")
    }

    @MainActor
    func testScanRetryFailureMemoryAndBatchUndo() throws {
        let store = try ModelContainer(for: BuckMeTransaction.self, BuckMeCategory.self,
                                       configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = store.mainContext
        let food = BuckMeCategory(id: "food", name: "餐饮", icon: "fork.knife", kindRaw: "expense")
        let previous = BuckMeTransaction(typeRaw: "expense", amountCents: 123, categoryId: "food", note: "店甲")
        context.insert(previous)
        context.insert(food)
        try context.save()
        let date = ReceiptDraft.dateFormatter().string(from: .now)
        func draft(_ note: String, day: String?) -> ReceiptDraft {
            ReceiptDraft(item: .init(type: .expense, amountCents: 123, categoryId: "food", merchant: note, occurredDate: day))
        }
        let old = draft("店甲", day: date)
        let new = draft("店乙", day: date)
        let repeated = draft("店乙", day: date)
        XCTAssertEqual(ReceiptDraft.possibleDuplicates([old, new, repeated], rows: [previous]), [old.id, repeated.id])
        XCTAssertNil(ReceiptDraft.confirmedDate(nil))
        XCTAssertNil(ReceiptDraft.confirmedDate("2026-02-30"))
        XCTAssertNil(ReceiptDraft.confirmedDate("2099-01-01"))
        XCTAssertNotNil(ReceiptDraft.confirmedDate("2024-02-29"))
        MerchantCategoryMemory.clear()
        defer { MerchantCategoryMemory.clear() }
        XCTAssertThrowsError(try ReceiptImport.save([new], categories: [food], in: context, remember: true,
                                                     persist: { _ in throw LedgerError.invalidAmount }))
        XCTAssertNil(MerchantCategoryMemory.lookup(merchant: "店乙", rawText: ""))
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<BuckMeTransaction>()), 1)
        let batch = try ReceiptImport.save([new, repeated], categories: [food], in: context, remember: true,
                                           persist: { try $0.save() })
        XCTAssertEqual(MerchantCategoryMemory.lookup(merchant: "店乙", rawText: ""), "food")
        XCTAssertThrowsError(try ReceiptImport.save([new], categories: [food], in: context, remember: true))
        try ReceiptImport.undo(batch, in: context, sync: false)
        XCTAssertEqual(try context.fetch(FetchDescriptor<BuckMeTransaction>()).filter { $0.deletedAt == nil }.map(\.id), [previous.id])
        XCTAssertTrue(try QuickLogExpenseIntent.isRecentDuplicate(type: .expense, cents: 123, note: "店甲", in: context))
        XCTAssertFalse(try QuickLogExpenseIntent.isRecentDuplicate(type: .income, cents: 123, note: "店甲", in: context))
        XCTAssertEqual(QuickLogExpenseIntent.recordID("order-1"), QuickLogExpenseIntent.recordID(" order-1 "))
        XCTAssertNotEqual(QuickLogExpenseIntent.recordID("order-2"), QuickLogExpenseIntent.recordID("order-1"))
        let id = try XCTUnwrap(QuickLogExpenseIntent.recordID("vault-1"))
        try LedgerBook.record(.vaultIn, cents: 150, categoryID: "vault_transfer", note: "目标", in: context, sync: false, id: id)
        XCTAssertTrue(try LedgerBook.contains(id: id, in: context))
        XCTAssertTrue(try QuickLogExpenseIntent.isRecentDuplicate(type: .vaultIn, cents: 150, note: "目标", in: context))
        XCTAssertFalse(try QuickLogExpenseIntent.isRecentDuplicate(type: .vaultOut, cents: 150, note: "目标", in: context))
    }

    func testVisionCountsSkippedAndCappedRows() throws {
        let row = #"{"type":"expense","amount_cents":12,"category_id":"food","merchant":"小店"}"#
        for count in [1, 20, 22] {
            let source = "[" + (Array(repeating: row, count: count) + ["null"]).joined(separator: ",") + "]"
            let data = try JSONSerialization.data(withJSONObject: ["candidates": [["content": ["parts": [["text": source]]]]]])
            let bill = try XCTUnwrap(GeminiClassifier.parseVisionResult(data: data, allowedCategories: [("food", "expense")]))
            XCTAssertEqual(bill.items.count, min(count, 20))
            XCTAssertEqual(bill.skipped, count + 1 - min(count, 20))
            XCTAssertEqual(bill.mayBeTruncated, count >= 20)
        }
    }

    func testCSVProtectsTextOnlyAndSkipsTombstones() {
        for note in ["=1+1", "+1", "-10", "@example", "  =1+1", "\t@x"] {
            let row = BuckMeTransaction(typeRaw: "expense", amountCents: 125, categoryId: "food", note: note)
            let csv = LedgerCSVExporter.export(transactions: [row], categories: [])
            XCTAssertTrue(csv.contains(",-1.25,'" + note + ","))
            row.deletedAt = .now
            XCTAssertFalse(LedgerCSVExporter.export(transactions: [row], categories: []).contains(",-1.25,"))
        }
    }

    func testWidgetSkipsIdenticalRefreshButNeverSkipsANewDay() {
        let original = BuckMeWidgetSnapshot(todayExpenseCents: 10, monthExpenseCents: 20, budgetCents: 0,
                                           macFundCents: 30, moodRaw: "hopeful", updatedAt: .now)
        var copy = original
        XCTAssertTrue(copy.hasSameContent(as: original))
        copy.updatedAt = Calendar.current.date(byAdding: .day, value: 1, to: original.updatedAt)!
        XCTAssertFalse(copy.hasSameContent(as: original))
        copy = original
        copy.todayExpenseCents = 11
        XCTAssertFalse(copy.hasSameContent(as: original))
    }

    @MainActor
    func testPartialTutoringAndDeletionDoNotToggleTheWholeAggregate() {
        let lesson = BuckMeTransaction(typeRaw: "income", amountCents: 2000, categoryId: "tutoring_income", sourceRaw: "vessel_tutoring")
        let other = BuckMeTransaction(typeRaw: "income", amountCents: 8000, categoryId: "tutoring_income", sourceRaw: "vessel_tutoring")
        func balance(_ rows: [BuckMeTransaction]) -> Int64 {
            LedgerBook.checkingBalance(in: rows, tutoringEarned: 10000, tutoringAllocated: 1000)
        }
        XCTAssertEqual(balance([]), 9000)
        XCTAssertEqual(balance([lesson]), 9000)
        XCTAssertEqual(balance([other, lesson]), 9000)
        lesson.deletedAt = .now
        XCTAssertEqual(balance([lesson]), 7000)
        XCTAssertEqual(balance([lesson, other]), 7000)
        XCTAssertTrue(LedgerBook.tutoringCoverage(in: [lesson, other], earned: 10000).review)
        lesson.deletedAt = nil
        XCTAssertEqual(balance([lesson, other]), 9000)
    }

    @MainActor
    func testVaultEditDeleteAndUndoCannotMakeAnOverdraftWorse() {
        for delta: Int64 in [-3000, -10000, -8000] {
            XCTAssertFalse(LedgerBook.permitsVaultChange(balance: 2000, delta: delta))
        }
        XCTAssertTrue(LedgerBook.permitsVaultChange(balance: 2000, delta: -2000))
        XCTAssertFalse(LedgerBook.permitsVaultChange(balance: -6000, delta: -1))
        XCTAssertTrue(LedgerBook.permitsVaultChange(balance: -6000, delta: 1))
        XCTAssertFalse(LedgerBook.permitsVaultChange(balance: .max, delta: 1))
        XCTAssertTrue(LedgerBook.permitsVaultChange(balance: LedgerAmount.maximum - 1, delta: 1))
        XCTAssertFalse(LedgerBook.permitsVaultChange(balance: LedgerAmount.maximum, delta: 1))
        XCTAssertTrue(LedgerBook.permitsVaultChange(balance: LedgerAmount.maximum + 1, delta: -1))
    }

    @MainActor
    func testUnsetBudgetFutureTransactionsAndSmallGoals() throws {
        let unset = BuckMeLedgerService.riskProfile(monthExpenseCents: 1, budgetCents: 0)
        XCTAssertFalse(unset.isOverBudget)
        XCTAssertEqual(unset.title, "未设预算")
        let now = try XCTUnwrap(Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 10)))
        let rows = [0, 1, 21, 22].map { offset in
            BuckMeTransaction(typeRaw: "expense", amountCents: 125, categoryId: "food",
                              occurredAt: Calendar.current.date(byAdding: .day, value: offset, to: now)!)
        }
        XCTAssertEqual(BuckMeStoreStats(transactions: rows, remoteBaseCents: nil, now: now).monthExpenseCents, 125)
        XCTAssertEqual(LedgerBook.monthRows(rows, containing: now, startDay: 1, now: now).count, 1)
        XCTAssertEqual(MonthlyReportData.build(month: now, monthRows: rows, allTransactions: rows, categories: [],
                                               config: SyncConfig(), now: now).expenseCents, 125)
        for goal: Int64 in [10000, 50000, 2500000] {
            let steps = BuckMeLedgerService.milestones(goalCents: goal).map(\.cents)
            XCTAssertEqual(Set(steps).count, 4)
            XCTAssertEqual(steps.last, goal)
        }
    }

    @MainActor
    func testDraftProbeDoesNotChangeCredentialsLedgerOrCursor() async throws {
        let suite = "buckme.audit." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var probes = [URLRequest]()
        var writes = 0
        var status = 401
        let manager = SyncManager(defaults: defaults, readToken: { account in
            XCTAssertEqual(account, "https://a.example")
            return "saved-A"
        }, writeToken: { _, _ in
            writes += 1
            throw KeychainStore.KeychainFailure()
        }, transport: { request in
            probes.append(request)
            if status == 0 { throw CancellationError() }
            let reply = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            return (Data(#"{"ok":true,"gemini_configured":true}"#.utf8), reply)
        })
        let cursor = "2026-12-01T00:00:00.000Z"
        manager.config = SyncConfig(baseURLString: "https://a.example", lastSyncAt: cursor, remoteMacFundCents: 1234)
        let draft = SyncConnection(address: " https://b.example/ ", token: "draft-B")
        for code in [401, 0, 200] {
            status = code
            do {
                let result = try await manager.testConnection(draft)
                XCTAssertEqual(code, 200)
                XCTAssertTrue(result.contains("已配置"))
            } catch { XCTAssertNotEqual(code, 200) }
            XCTAssertEqual(manager.config.baseURLString, "https://a.example")
            XCTAssertEqual(manager.loadToken(), "saved-A")
            XCTAssertEqual(manager.config.lastSyncAt, cursor)
            XCTAssertEqual(manager.config.remoteMacFundCents, 1234)
            XCTAssertEqual(writes, 0)
        }
        XCTAssertEqual(probes.count, 3)
        for request in probes {
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertNil(request.httpBody)
            XCTAssertEqual(request.url?.absoluteString, "https://b.example/api/buckme/health")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer draft-B")
        }
        let container = try ModelContainer(for: BuckMeTransaction.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        XCTAssertThrowsError(try manager.saveConnection(draft, context: container.mainContext))
        XCTAssertEqual(writes, 1)
        XCTAssertEqual(manager.config.baseURLString, "https://a.example")
        XCTAssertEqual(manager.config.lastSyncAt, cursor)
        XCTAssertEqual(manager.loadToken(), "saved-A")
    }

    func testConnectionRejectsPublicHTTPAndEmbeddedCredentials() {
        XCTAssertNotNil(SyncConnection(address: "http://192.168.1.2:3000").url)
        XCTAssertNotNil(SyncConnection(address: "https://ledger.example/base/").url)
        for url in ["http://ledger.example", "http://10.0.1.2.example", "https://me@example.org",
                    "https://ledger.example?token=bad", "ftp://ledger.example"] {
            XCTAssertNil(SyncConnection(address: url).url, url)
        }
    }

    private struct Receipt: Decodable {
        let id: String
        let scenario: String
        let raw: String
        let type: String
        let cents: Int64?
        let category: String?
    }

    func testReceiptContract() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Receipts", withExtension: "json"))
        let samples = try JSONDecoder().decode([Receipt].self, from: Data(contentsOf: url))
        XCTAssertGreaterThanOrEqual(samples.count, 40)
        for sample in samples {
            let result = BuckMeLedgerService.parseQuickLogText(sample.raw)
            let label = sample.id + " " + sample.scenario
            XCTAssertEqual(result.amountCents, sample.cents, label)
            guard sample.type != "review" else { continue }
            XCTAssertEqual(result.type.rawValue, sample.type, label)
            if let category = sample.category { XCTAssertEqual(result.categoryId, category, label) }
        }
    }

    func testUntrustedSuggestionsCannotMixFieldsOrTrainMemory() throws {
        let local = BuckMeLedgerService.parseQuickLogText("支付成功 ¥4.00")
        XCTAssertFalse(local.accepts(.init(type: .income, amountCents: 400, categoryId: "salary", merchant: ""), cents: 400))
        XCTAssertFalse(local.accepts(.init(type: .expense, amountCents: 999, categoryId: "food", merchant: ""), cents: 400))
        XCTAssertTrue(local.accepts(.init(type: .expense, amountCents: nil, categoryId: "food", merchant: ""), cents: 400))
        let answer = #"{"type":"expense","amount_cents":400,"category_id":"food","merchant":"shop"}"#
        let candidate: [String: Any] = ["finishReason": "MAX_TOKENS", "content": ["parts": [["text": answer]]]]
        let data = try JSONSerialization.data(withJSONObject: ["candidates": [candidate]])
        XCTAssertNil(GeminiClassifier.parseResponse(data: data, allowedCategories: [("food", "expense")]))
        XCTAssertTrue(GeminiClassifier.parseVisionResponse(data: data, allowedCategories: [("food", "expense")]).isEmpty)
    }

    func testMerchantMemoryKeepsNewestCorrection() {
        MerchantCategoryMemory.clear()
        defer { MerchantCategoryMemory.clear() }
        for i in 0..<300 { MerchantCategoryMemory.learn(merchantOrNote: "z-store-\(i)", categoryId: "coffee") }
        MerchantCategoryMemory.learn(merchantOrNote: "a-latest", categoryId: "study")
        XCTAssertEqual(MerchantCategoryMemory.count, 300)
        XCTAssertEqual(MerchantCategoryMemory.lookup(merchant: "a-latest", rawText: ""), "study")
        XCTAssertNil(MerchantCategoryMemory.lookup(merchant: "a-latest", rawText: "", type: .income))
        XCTAssertEqual(BuckMeLedgerService.parseQuickLogText("商户名称：Steam\n¥39").categoryId, "fun")
    }
}
