import Foundation
import SwiftData
import XCTest
@testable import BuckMeApp

final class BuckMeCoreTests: XCTestCase {
    private func calculator(_ keys: String) -> CalculatorEngine {
        var engine = CalculatorEngine()
        for key in keys {
            switch key {
            case ".": engine.inputDot()
            case "+", "-": engine.inputOperator(key)
            default: engine.inputDigit(String(key))
            }
        }
        return engine
    }

    func testCalculatorEvaluatesAdditionAndSubtractionInCents() {
        for (keys, cents) in [("18.5+6", Int64(2_450)), ("100-23.5", 7_650), ("0.1+0.2", 30), ("1-2", -100)] {
            var engine = calculator(keys)
            XCTAssertEqual(engine.expression, keys)
            XCTAssertEqual(engine.currentCents, cents)
            XCTAssertEqual(engine.evaluateInPlace(), cents)
            XCTAssertEqual(engine.currentCents, cents)
            XCTAssertFalse(engine.expression.dropFirst().contains { $0 == "+" || $0 == "-" })
        }
    }

    func testCalculatorReplacesRepeatedOperatorsAndChainsTerms() {
        var engine = calculator("18+-6++2")
        XCTAssertEqual(engine.expression, "18-6+2")
        XCTAssertEqual(engine.evaluateInPlace(), 1_400)
        engine.inputOperator("-")
        engine.inputDigit("3")
        XCTAssertEqual(engine.currentCents, 1_100)
    }

    func testCalculatorDecimalBackspaceAndClear() {
        var engine = calculator("..099")
        XCTAssertEqual(engine.currentCents, 9)
        engine.backspace()
        XCTAssertEqual(engine.currentCents, 0)
        engine.inputDigit("5")
        XCTAssertEqual(engine.currentCents, 5)
        engine.clear()
        engine.backspace()
        XCTAssertEqual(engine.currentCents, 0)
        XCTAssertEqual(engine.displayText, "0")
    }

    func testCalculatorCapsOversizedOperandsAndResults() {
        XCTAssertEqual(calculator(String(repeating: "9", count: 40)).currentCents, 99_999_999)
        XCTAssertEqual(calculator("999999.99+0.01").currentCents, 99_999_999)
        XCTAssertEqual(calculator("0-999999.99-1").currentCents, -99_999_999)
    }

    func testWeChatReceiptRecognizesCoffeeAndIgnoresOrderNumber() {
        let receipt = "微信支付\n支付成功\n￥9.90\n收款方：瑞幸咖啡\n交易单号：4200000000000012"
        let result = BuckMeLedgerService.parseQuickLogText(receipt)
        XCTAssertEqual(result.amountCents, 990)
        XCTAssertEqual(result.categoryId, "coffee")
        XCTAssertEqual(result.merchant, "瑞幸咖啡")
    }

    func testAlipayReceiptPrefersAmountPaidOverDiscount() {
        let receipt = "支付宝\n交易成功\n优惠 ¥2.00\n实付金额：¥18.50\n商家名称：麦当劳"
        let result = BuckMeLedgerService.parseQuickLogText(receipt)
        XCTAssertEqual(result.amountCents, 1_850)
        XCTAssertEqual(result.categoryId, "food")
        XCTAssertEqual(result.merchant, "麦当劳")
    }

    func testApplePayReceiptDistinguishesMerchantFromCardDigits() {
        let receipt = "Apple Pay\n卡号末四位 1234\n交易金额：CNY 12.50\n商户名称：城市地铁"
        let result = BuckMeLedgerService.parseQuickLogText(receipt)
        XCTAssertEqual(result.amountCents, 1_250)
        XCTAssertEqual(result.categoryId, "transport")
        XCTAssertEqual(result.merchant, "城市地铁")
    }

    func testReceiptWithoutPriceDoesNotTurnDateOrOrderIDIntoAnExpense() {
        let result = BuckMeLedgerService.parseQuickLogText("微信支付\n交易时间：2026-12-03 09:41\n订单号：4200000000000012")
        XCTAssertNil(result.amountCents)
        XCTAssertEqual(result.categoryId, "other_expense")
    }

    func testStructuredShortcutRoundsToCentsAndRejectsInvalidAmounts() {
        XCTAssertEqual(QuickLogExpenseIntent.cents(from: 9.9), 990)
        XCTAssertEqual(QuickLogExpenseIntent.cents(from: 1.005), 101)
        for invalid in [0, -1, 0.001, .nan, .infinity, Double.greatestFiniteMagnitude] {
            XCTAssertNil(QuickLogExpenseIntent.cents(from: invalid))
        }
    }

    func testEditableAmountsRejectFractionsOfACentAndKeepZeroBudget() {
        XCTAssertEqual(LedgerAmount.cents(".09"), 9)
        XCTAssertEqual(LedgerAmount.cents(" 3000.50 "), 300_050)
        XCTAssertEqual(LedgerAmount.cents("0", allowZero: true), 0)
        for invalid in ["0", ".", "-1", "1.234", "1.2.3", "999999999999999999999"] {
            XCTAssertNil(LedgerAmount.cents(invalid))
        }
        XCTAssertEqual(LedgerAmount.cents(LedgerAmount.editableYuan(.max)), Int64.max)
    }

    func testBudgetWarningStartsAtEightyPercentAndCrossesOnTheNextCent() {
        let budget: Int64 = 300_000
        let safe = BuckMeLedgerService.riskProfile(monthExpenseCents: 239_999, budgetCents: budget)
        XCTAssertEqual(safe.title, "手头还宽裕")
        XCTAssertEqual(safe.mood, .hopeful)
        XCTAssertFalse(safe.isOverBudget)
        for spent in [Int64(240_000), budget] {
            let near = BuckMeLedgerService.riskProfile(monthExpenseCents: spent, budgetCents: budget)
            XCTAssertEqual(near.title, "快见底了")
            XCTAssertEqual(near.mood, .glum)
            XCTAssertFalse(near.isOverBudget)
        }
        let over = BuckMeLedgerService.riskProfile(monthExpenseCents: budget + 1, budgetCents: budget)
        XCTAssertEqual(over.title, "本月已爆仓")
        XCTAssertEqual(over.mood, .shocked)
        XCTAssertTrue(over.isOverBudget)
    }

    @MainActor
    func testVaultBalanceCountsOnlyLiveTransfers() {
        let deposit = row(.vaultIn, 50_000)
        let withdrawal = row(.vaultOut, 12_500)
        let deleted = row(.vaultIn, 30_000)
        deleted.deletedAt = .now
        let rows = [deposit, withdrawal, deleted, row(.expense, 1_500), row(.income, 80_000)]
        XCTAssertEqual(BuckMeLedgerService.macFundBalanceCents(from: rows, remoteBaseCents: nil), 37_500)
        XCTAssertEqual(BuckMeLedgerService.milestones().map(\.cents), [100_000, 500_000, 1_500_000, 2_500_000])
    }

    @MainActor
    func testCheckingExcludesAllocatedTutoringAndCountsMirroredIncomeOnce() {
        var rows = [row(.expense, 1_000), row(.income, 5_000), row(.vaultIn, 2_000), row(.vaultOut, 500)]
        func balance() -> Int64 { LedgerBook.checkingBalance(in: rows, tutoringEarned: 20_000, tutoringAllocated: 8_000) }
        XCTAssertEqual(balance(), 14_500)
        let session = row(.income, 20_000, synced: true)
        session.sourceRaw = "vessel_tutoring"
        rows.append(session)
        XCTAssertEqual(balance(), 14_500)
        rows[0].deletedAt = .now
        XCTAssertEqual(balance(), 15_500)
    }

    @MainActor
    func testRemoteVaultAddsOnlyPendingChangesIncludingEditsAndTombstones() {
        let acknowledged = row(.vaultIn, 10_000, synced: true)
        let rows = [acknowledged, row(.vaultIn, 30_000), row(.vaultOut, 2_500)]
        func balance() -> Int64 { BuckMeLedgerService.macFundBalanceCents(from: rows, remoteBaseCents: 100_000) }
        XCTAssertEqual(balance(), 127_500)
        acknowledged.amountCents = 7_000
        acknowledged.needsSync = true
        XCTAssertEqual(balance(), 124_500)
        acknowledged.deletedAt = .now
        XCTAssertEqual(balance(), 117_500)
    }

    @MainActor
    func testOfflineStorePreservesCategoryEditsAndVaultTombstonesAfterRefetch() throws {
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let store = try ModelContainer(for: BuckMeCategory.self, BuckMeTransaction.self, configurations: config)
        let context = ModelContext(store)
        BuckMeLedgerService.seedDefaultCategoriesIfNeeded(in: context)
        let seeded = try context.fetch(FetchDescriptor<BuckMeCategory>())
        let coffee = try XCTUnwrap(seeded.first { $0.id == "coffee" })
        coffee.name = "早上的咖啡"
        coffee.isArchived = true
        coffee.updatedAt = .now
        let deposit = row(.vaultIn, 30_000)
        let withdrawal = row(.vaultOut, 10_000)
        withdrawal.deletedAt = .now
        context.insert(deposit)
        context.insert(withdrawal)
        try context.save()

        let reopened = ModelContext(store)
        BuckMeLedgerService.seedDefaultCategoriesIfNeeded(in: reopened)
        let categories = try reopened.fetch(FetchDescriptor<BuckMeCategory>())
        XCTAssertEqual(categories.count, seeded.count)
        let archived = try XCTUnwrap(categories.first { $0.id == "coffee" })
        XCTAssertTrue(archived.isArchived)
        XCTAssertEqual(archived.name, "早上的咖啡")
        let rows = try reopened.fetch(FetchDescriptor<BuckMeTransaction>())
        XCTAssertEqual(rows.count, 2)
        XCTAssertTrue(rows.allSatisfy(\.needsSync))
        XCTAssertEqual(BuckMeLedgerService.macFundBalanceCents(from: rows, remoteBaseCents: nil), 30_000)
    }

    @MainActor
    func testCSVEscapesQuotesCommasAndNewlinesAndKeepsIntegerCents() {
        let meal = row(.expense, 1_850)
        meal.note = "晚饭,两份\"小辣\"\n打包"
        let category = BuckMeCategory(id: "food", name: "餐饮", icon: "fork.knife", kindRaw: "expense")
        let csv = BuckMeLedgerService.exportCSV(transactions: [meal], categories: [category])
        XCTAssertTrue(csv.hasPrefix("id,type,amount_cents,category_id,category_name,note,"))
        XCTAssertTrue(csv.contains("\"\(meal.id)\",\"expense\",\"1850\",\"food\",\"餐饮\""))
        XCTAssertTrue(csv.contains("\"晚饭,两份\"\"小辣\"\"\n打包\""))
    }

    @MainActor
    func testJSONBackupRetainsCategoryBudgetAndDeletionTimestamp() throws {
        let deleted = row(.expense, 990)
        deleted.deletedAt = Date(timeIntervalSince1970: 1_000)
        deleted.note = "晚饭后打包"
        let category = BuckMeCategory(id: "food", name: "餐饮", icon: "fork.knife", kindRaw: "expense", isArchived: true)
        let data = try BuckMeLedgerService.exportJSON(transactions: [deleted], categories: [category], budgetCents: 300_000)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(root["monthly_budget_cents"] as? Int, 300_000)
        let tx = try XCTUnwrap((root["transactions"] as? [[String: Any]])?.first)
        XCTAssertEqual(tx["id"] as? String, deleted.id)
        XCTAssertEqual(tx["amount_cents"] as? Int, 990)
        XCTAssertEqual(tx["category_id"] as? String, "food")
        XCTAssertEqual(tx["note"] as? String, deleted.note)
        XCTAssertNotNil(tx["deleted_at"] as? String)
        let cat = try XCTUnwrap((root["categories"] as? [[String: Any]])?.first)
        XCTAssertEqual(cat["id"] as? String, "food")
        XCTAssertEqual(cat["is_archived"] as? Bool, true)
    }

    func testYuanFormattingRetainsSignAndBothFractionDigits() {
        XCTAssertEqual(CurrencyFormat.yuan(1_850), "¥18.50")
        XCTAssertEqual(CurrencyFormat.yuan(-990, signed: true), "-¥9.90")
        XCTAssertEqual(CurrencyFormat.yuan(30_000, signed: true), "+¥300.00")
        XCTAssertEqual(CurrencyFormat.yuan(0, signed: true), "¥0.00")
        XCTAssertEqual(CurrencyFormat.yuan(1), "¥0.01")
        XCTAssertEqual(CurrencyFormat.yuan(.min), "-¥92233720368547758.08")
    }

    func testGroupedYuanKeepsExactCentsAndGroupsWholeYuan() {
        XCTAssertEqual(CurrencyFormat.groupedYuan(1), "¥0.01")
        XCTAssertEqual(CurrencyFormat.groupedYuan(99_999), "¥999.99")
        XCTAssertEqual(CurrencyFormat.groupedYuan(100_000), "¥1,000.00")
        XCTAssertEqual(CurrencyFormat.groupedYuan(1_180_000), "¥11,800.00")
        XCTAssertEqual(CurrencyFormat.groupedYuan(-168_290), "-¥1,682.90")
        XCTAssertEqual(CurrencyFormat.groupedYuan(30_000, signed: true), "+¥300.00")
        XCTAssertEqual(CurrencyFormat.groupedYuan(-1, signed: true), "-¥0.01")
        XCTAssertEqual(CurrencyFormat.groupedYuan(0, signed: true), "¥0.00")
        XCTAssertEqual(CurrencyFormat.groupedYuan(.min), "-¥92,233,720,368,547,758.08")
        XCTAssertEqual(CurrencyFormat.groupedYuan(.max), "¥92,233,720,368,547,758.07")
    }

    func testSoundPadsHaveDistinctSymbolsAndMatchingMascotMoods() {
        let symbols = BuckMeCue.allCases.map(\.symbolName)
        XCTAssertTrue(symbols.allSatisfy { !$0.isEmpty })
        XCTAssertEqual(Set(symbols).count, BuckMeCue.allCases.count)
        let expected: [BuckMeCue: BuckMeMood] = [
            .keypadTick: .hopeful, .keypadBack: .hopeful, .categoryDetent: .hopeful,
            .expenseConfirm: .hopeful, .incomeConfirm: .proud, .vaultPourStart: .hopeful,
            .vaultLockSnap: .proud, .budgetWall: .shocked, .lockWarnTick: .crying,
            .undoSnap: .glum, .milestoneBurst: .celebrating
        ]
        XCTAssertEqual(expected.count, BuckMeCue.allCases.count)
        for cue in BuckMeCue.allCases { XCTAssertEqual(cue.mascotMood, expected[cue]) }
        XCTAssertEqual(Set(BuckMeCue.allCases.map(\.mascotMood)), Set(BuckMeMood.allCases))
    }

    func testVendingMachinePayLaterAndNewCategoriesClassifyProperly() {
        MerchantCategoryMemory.clear()
        let vending = "微信支付分\n自选式自动售货柜（先购后付）\n扣费金额：¥6.50\n商品名称：东方树叶"
        let r1 = BuckMeLedgerService.parseQuickLogText(vending)
        XCTAssertEqual(r1.amountCents, 650)
        XCTAssertEqual(r1.categoryId, "snacks")

        let sub = "Apple.com/bill\n实付金额：¥21.00\n商品说明：iCloud+ 200GB 订阅"
        let r2 = BuckMeLedgerService.parseQuickLogText(sub)
        XCTAssertEqual(r2.amountCents, 2_100)
        XCTAssertEqual(r2.categoryId, "digital")

        let gift = "微信支付\n收款方：花店鲜花\n实付金额：¥128.00"
        let r3 = BuckMeLedgerService.parseQuickLogText(gift)
        XCTAssertEqual(r3.amountCents, 12_800)
        XCTAssertEqual(r3.categoryId, "social")
    }

    func testMerchantCategoryMemoryOverridesDefaultClassifier() {
        MerchantCategoryMemory.clear()
        defer { MerchantCategoryMemory.clear() }
        MerchantCategoryMemory.learn(merchantOrNote: "写字楼丰e足食货柜", categoryId: "food")
        let receipt = "微信支付\n扣费商户：写字楼丰e足食货柜\n扣费金额：¥12.00"
        let parsed = BuckMeLedgerService.parseQuickLogText(receipt)
        XCTAssertEqual(parsed.amountCents, 1_200)
        XCTAssertEqual(parsed.categoryId, "food")
    }

    func testCustomVaultGoalGeneratesOrderedMilestonesEndingAtTarget() {
        let def = BuckMeLedgerService.milestones(goalCents: 2_500_000)
        XCTAssertEqual(def.map(\.cents), [100_000, 500_000, 1_500_000, 2_500_000])

        let custom = BuckMeLedgerService.milestones(goalCents: 1_000_000)
        XCTAssertEqual(custom.last?.cents, 1_000_000)
        XCTAssertTrue(custom.count >= 2 && custom.count <= 4)
        for i in 1..<custom.count { XCTAssertGreaterThan(custom[i].cents, custom[i - 1].cents) }
    }

    @MainActor
    private func row(_ type: BuckMeTxType, _ cents: Int64, synced: Bool = false) -> BuckMeTransaction {
        BuckMeTransaction(typeRaw: type.rawValue, amountCents: cents,
                          categoryId: type == .expense ? "food" : type == .income ? "other_income" : "vault_transfer",
                          needsSync: !synced)
    }
}
