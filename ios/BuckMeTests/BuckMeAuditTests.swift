import Foundation
import SwiftData
import XCTest
@testable import BuckMeApp

final class BuckMeAuditTests: XCTestCase {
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
        XCTAssertThrowsError(try manager.saveConnection(draft))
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
