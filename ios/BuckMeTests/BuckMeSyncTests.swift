import Foundation
import SwiftData
import XCTest
@testable import BuckMeApp

final class BuckMeSyncTests: XCTestCase {
    private let stamp = "2026-12-01T00:00:00.000Z"

    private func snapshot(ledger: String?, revision: Int = 10, cents: Int = 12_300,
                          budget: Int = 1000, rows: [[String: Any]] = [], next: String? = nil) -> [String: Any] {
        var result: [String: Any] = [
            "ok": true, "server_time": stamp, "transactions": rows, "categories": [],
            "vault": ["mac_fund_cents": cents, "monthly_budget_cents": budget, "updated_at": stamp,
                      "tutoring_earned_cents": 0, "tutoring_allocated_cents": 0] as [String: Any]
        ]
        if let ledger {
            result["ledger_id"] = ledger
            result["last_transaction_ms"] = revision
            result["has_transactions"] = revision > 0
            result["budget_updated_at"] = stamp
        }
        result["next_page"] = next
        return result
    }

    @MainActor
    private func fixture(_ response: @escaping (URLRequest) -> [String: Any]) throws -> (SyncManager, ModelContainer) {
        let container = try ModelContainer(for: BuckMeTransaction.self, BuckMeCategory.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "buckme.audit." + UUID().uuidString))
        let manager = SyncManager(defaults: defaults, readToken: { _ in "fixture" }, writeToken: { _, _ in }, transport: { request in
            let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (try JSONSerialization.data(withJSONObject: response(request)), http)
        })
        manager.config = SyncConfig(baseURLString: "https://fixture.example", monthlyBudgetCents: 1000,
                                    lastSyncAt: stamp, remoteMacFundCents: 12_300)
        manager.config.ledgerId = "aaaa"
        manager.config.lastTransactionMs = 10
        manager.config.budgetUpdatedAt = stamp
        return (manager, container)
    }

    @MainActor
    func testOrdinaryDeltaVersusReplacementRollbackAndLegacyEmptyStore() async throws {
        var remote = snapshot(ledger: "aaaa")
        var writes = 0
        let (manager, container) = try fixture { request in
            if request.httpMethod == "POST" { writes += 1 }
            return remote
        }
        let context = container.mainContext
        context.insert(BuckMeTransaction(id: "history", typeRaw: "vault_in", amountCents: 12_300,
                                         categoryId: "vault_transfer", needsSync: false))
        try context.save()
        let delta = await manager.syncNow(context: context)
        XCTAssertTrue(delta, manager.lastStatusMessage)
        XCTAssertNil(manager.ledgerReview)
        context.insert(BuckMeTransaction(id: "pending", typeRaw: "expense", amountCents: 1, categoryId: "food"))
        for invalid in [snapshot(ledger: "bbbb", revision: 0, cents: 0), snapshot(ledger: "aaaa", revision: 9),
                        snapshot(ledger: nil, cents: 0)] {
            remote = invalid
            let success = await manager.syncNow(context: context)
            XCTAssertFalse(success)
            XCTAssertNotNil(manager.ledgerReview)
            XCTAssertEqual(writes, 0)
            XCTAssertEqual(manager.config.remoteMacFundCents, 12_300)
            XCTAssertEqual(manager.config.lastSyncAt, stamp)
        }
        manager.config.ledgerId = nil
        manager.config.lastTransactionMs = nil
        let legacy = await manager.syncNow(context: context)
        XCTAssertFalse(legacy)
        XCTAssertEqual(writes, 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<BuckMeTransaction>()), 2)
    }

    @MainActor
    func testRangeConflictKeepsLocalRowsAndPreviousCursor() async throws {
        let container = try ModelContainer(for: BuckMeTransaction.self, BuckMeCategory.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "buckme.range." + UUID().uuidString))
        let manager = SyncManager(defaults: defaults, readToken: { _ in "fixture" }, transport: { request in
            let posting = request.httpMethod == "POST"
            let response = HTTPURLResponse(url: request.url!, statusCode: posting ? 409 : 200,
                                           httpVersion: nil, headerFields: nil)!
            let body = posting ? ["code": "vault_range"] as [String: Any] : self.snapshot(ledger: "aaaa")
            return (try JSONSerialization.data(withJSONObject: body), response)
        })
        let cursor = "2026-09-01T00:00:00.000Z"
        manager.config = SyncConfig(baseURLString: "https://fixture.example", lastSyncAt: cursor, remoteMacFundCents: 123)
        manager.config.ledgerId = "aaaa"
        let row = BuckMeTransaction(typeRaw: "vault_in", amountCents: LedgerAmount.maximum, categoryId: "vault_transfer")
        container.mainContext.insert(row)
        let result = await manager.syncNow(context: container.mainContext)
        XCTAssertFalse(result)
        XCTAssertTrue(row.needsSync)
        XCTAssertEqual(manager.config.remoteMacFundCents, 123)
        XCTAssertEqual(manager.config.lastSyncAt, cursor)
        XCTAssertTrue(manager.lastStatusMessage.contains("金库合计超出"))
    }

    @MainActor
    func testEmptyServerIsNotTrustedWhenBothRevisionsAreZeroButThePhoneHasAcknowledgedHistory() async throws {
        let (manager, container) = try fixture { request in
            XCTAssertEqual(request.httpMethod, "GET")
            return self.snapshot(ledger: "aaaa", revision: 0, cents: 0)
        }
        manager.config.lastTransactionMs = 0
        let context = container.mainContext
        context.insert(BuckMeTransaction(typeRaw: "expense", amountCents: 123, categoryId: "food", needsSync: false))
        let result = await manager.syncNow(context: context)
        XCTAssertFalse(result)
        XCTAssertEqual(manager.ledgerReview, "aaaa")
        XCTAssertEqual(manager.config.remoteMacFundCents, 12_300)
    }

    @MainActor
    func testConflictingBudgetRequiresAChoiceBeforeUpload() async throws {
        let remote = snapshot(ledger: "aaaa", budget: 1500)
        let (manager, container) = try fixture { request in
            XCTAssertEqual(request.httpMethod, "GET")
            return remote
        }
        manager.config.monthlyBudgetCents = 2200
        manager.config.pendingBudgetCents = 2200
        manager.config.budgetUpdatedAt = "2026-10-01T00:00:00.000Z"
        let result = await manager.syncNow(context: container.mainContext)
        XCTAssertFalse(result)
        XCTAssertEqual(manager.budgetConflict?.cents, 1500)
        XCTAssertEqual(manager.config.pendingBudgetCents, 2200)
        manager.resolveBudget(useCloud: true)
        XCTAssertEqual(manager.config.monthlyBudgetCents, 1500)
        XCTAssertNil(manager.config.pendingBudgetCents)
    }

    @MainActor
    func testDirtyPushSurvivesAnEditDuringUpload() async throws {
        let remote = snapshot(ledger: "aaaa")
        let row = BuckMeTransaction(id: "dirty", typeRaw: "expense", amountCents: 100, categoryId: "food")
        var writes = 0
        let (manager, container) = try fixture { request in
            if request.httpMethod == "POST" {
                writes += 1
                let body = try? JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any]
                XCTAssertEqual((body?["transactions"] as? [[String: Any]])?.count, 1)
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-BuckMe-Ledger"), "aaaa")
                row.note = "edited"
                row.updatedAt = row.updatedAt.addingTimeInterval(1)
                return ["ok": true, "accepted_tx_ids": ["dirty"], "accepted_category_ids": []]
            }
            return remote
        }
        let context = container.mainContext
        context.insert(row)
        context.insert(BuckMeTransaction(typeRaw: "income", amountCents: 10, categoryId: "salary", needsSync: false))
        let result = await manager.syncNow(context: context)
        XCTAssertTrue(result, manager.lastStatusMessage)
        XCTAssertEqual(writes, 1)
        XCTAssertTrue(row.needsSync)
        XCTAssertEqual(row.note, "edited")
    }

    @MainActor
    func testOneOversizedRecordDoesNotHoldUpOtherPagesOrAdvanceItsAcknowledgement() async throws {
        let remote = snapshot(ledger: "aaaa")
        var counts: [Int] = []
        let (manager, container) = try fixture { request in
            guard request.httpMethod == "POST" else { return remote }
            let data = try? JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any]
            let rows = data?["transactions"] as? [[String: Any]] ?? []
            let ids = rows.compactMap { $0["id"] as? String }
            if counts.count < 2 { XCTAssertFalse(ids.contains("oversized")) }
            counts.append(ids.count)
            return ["ok": true, "accepted_tx_ids": ids, "accepted_category_ids": []]
        }
        let context = container.mainContext
        for index in 0..<501 {
            context.insert(BuckMeTransaction(id: "tx-\(index)", typeRaw: "expense", amountCents: 1, categoryId: "food"))
        }
        let invalid = BuckMeTransaction(id: "oversized", typeRaw: "expense", amountCents: LedgerAmount.maximum + 1, categoryId: "food")
        context.insert(invalid)
        let result = await manager.syncNow(context: context)
        XCTAssertFalse(result)
        XCTAssertTrue(manager.lastStatusMessage.contains(invalid.id))
        XCTAssertEqual(counts, [500, 1])
        let dirty = try context.fetch(FetchDescriptor<BuckMeTransaction>(predicate: #Predicate { $0.needsSync }))
        XCTAssertEqual(dirty.map(\.id), [invalid.id])
        invalid.amountCents = 50
        let retried = await manager.syncNow(context: context)
        XCTAssertTrue(retried, manager.lastStatusMessage)
        XCTAssertFalse(invalid.needsSync)
        XCTAssertEqual(counts, [500, 1, 1])
    }

    @MainActor
    func testPartialUploadAndUnrelatedAcknowledgementDoNotClearPendingRows() async throws {
        let remote = snapshot(ledger: "aaaa")
        var writes = 0
        let (manager, container) = try fixture { request in
            guard request.httpMethod == "POST" else { return remote }
            writes += 1
            let data = try? JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any]
            let ids = (data?["transactions"] as? [[String: Any]])?.compactMap { $0["id"] as? String } ?? []
            return ["ok": true, "accepted_tx_ids": writes == 2 ? ["other"] : ids, "accepted_category_ids": []]
        }
        let context = container.mainContext
        for index in 0..<502 {
            context.insert(BuckMeTransaction(id: "retry-\(index)", typeRaw: "expense", amountCents: 2, categoryId: "food"))
        }
        let start = "2026-10-01T00:00:00.000Z"
        manager.config.lastSyncAt = start
        let dirty = FetchDescriptor<BuckMeTransaction>(predicate: #Predicate { $0.needsSync })
        let failed = await manager.syncNow(context: context)
        XCTAssertFalse(failed)
        XCTAssertEqual(manager.config.lastSyncAt, start)
        XCTAssertEqual(try context.fetchCount(dirty), 502)
        let success = await manager.syncNow(context: context)
        XCTAssertTrue(success, manager.lastStatusMessage)
        XCTAssertEqual(try context.fetchCount(dirty), 0)
        XCTAssertEqual(manager.config.lastSyncAt, stamp)
        XCTAssertEqual(writes, 4)
    }

    @MainActor
    func testConcurrentBudgetWriteAfterUploadStillNeedsAChoice() async throws {
        var uploaded = false
        let (manager, container) = try fixture { request in
            if request.httpMethod == "POST" {
                uploaded = true
                return ["ok": true, "accepted_tx_ids": [], "accepted_category_ids": []]
            }
            return self.snapshot(ledger: "aaaa", budget: uploaded ? 3500 : 1000)
        }
        manager.saveMonthlyBudget(2000)
        let success = await manager.syncNow(context: container.mainContext)
        XCTAssertFalse(success)
        XCTAssertTrue(uploaded)
        XCTAssertEqual(manager.budgetConflict?.cents, 3500)
        XCTAssertEqual(manager.config.pendingBudgetCents, 2000)
        XCTAssertEqual(manager.config.monthlyBudgetCents, 2000)
    }

    @MainActor
    func testDisconnectAndReconnectKeepTheLastVisibleTotalsUntilAValidSync() throws {
        let (manager, container) = try fixture { _ in XCTFail("No network needed"); return [:] }
        let context = container.mainContext
        manager.config.remoteTutoringEarnedCents = 50_000
        let row = BuckMeTransaction(typeRaw: "vault_in", amountCents: 200, categoryId: "vault_transfer", needsSync: false)
        context.insert(row)
        row.amountCents = 300
        row.needsSync = true
        try context.save()
        for address in ["", "https://another.example"] {
            try manager.saveConnection(SyncConnection(address: address), context: context)
            XCTAssertNil(manager.config.lastSyncAt)
            XCTAssertNil(manager.config.ledgerId)
            XCTAssertEqual(manager.config.offlineVaultAdjustmentCents, 12_100)
            XCTAssertEqual(manager.config.remoteTutoringEarnedCents, 50_000)
        }
    }

    @MainActor
    func testPaginatedSyncCommitsOnlyAfterFinalPageAndFlagsNegativeVault() async throws {
        var failing = true
        let (manager, container) = try fixture { request in
            let first = !(request.url?.query?.contains("page=next") ?? false)
            if failing && !first { return [:] }
            let tx: [String: Any] = ["id": first ? "a" : "b", "type": "vault_out", "amount_cents": 8000,
                "category_id": "vault_transfer", "note": "", "source": "manual", "occurred_at": self.stamp,
                "updated_at": self.stamp, "deleted_at": NSNull()]
            return self.snapshot(ledger: "aaaa", cents: -6000, rows: [tx], next: first ? "next" : nil)
        }
        let context = container.mainContext
        let interrupted = await manager.syncNow(context: context)
        XCTAssertFalse(interrupted)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<BuckMeTransaction>()), 0)
        XCTAssertEqual(manager.config.remoteMacFundCents, 12_300)
        failing = false
        for _ in 0..<2 {
            let result = await manager.syncNow(context: context)
            XCTAssertFalse(result)
            XCTAssertTrue(manager.lastStatusMessage.contains("负余额"))
            XCTAssertEqual(try context.fetchCount(FetchDescriptor<BuckMeTransaction>()), 2)
            XCTAssertEqual(manager.config.remoteMacFundCents, -6000)
        }
    }
}
