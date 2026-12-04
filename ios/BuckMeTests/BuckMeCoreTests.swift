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

    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 0, in calendar: Calendar? = nil) -> Date {
        (calendar ?? utc).date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    private func rule(_ cadence: RecurringCadence, from start: Date) -> RecurringRule {
        RecurringRule(id: "rent0001", title: "房租", typeRaw: "expense", amountCents: 5400,
                      categoryId: "daily", cadence: cadence, startDate: start)
    }

    func testNaturalBillingCycleMatchesCalendarMonth() {
        let anchor = date(2026, 12, 15, hour: 16)
        let cycle = BillingCycle.interval(containing: anchor, startDay: 1, calendar: utc)
        XCTAssertEqual(cycle, utc.dateInterval(of: .month, for: anchor))
        XCTAssertEqual(BillingCycle.title(for: cycle, startDay: 1, calendar: utc), "2026年12月")
        XCTAssertEqual(BillingCycle.days(in: cycle, calendar: utc).count, 31)
        XCTAssertEqual(BillingCycle.clampedStartDay(-1), 1)
        XCTAssertEqual(BillingCycle.clampedStartDay(31), 28)
    }

    func testCustomBillingCycleBoundariesAndYearShift() {
        let before = BillingCycle.interval(containing: date(2026, 12, 14, hour: 23), startDay: 15, calendar: utc)
        XCTAssertEqual(before.start, date(2026, 11, 15))
        XCTAssertEqual(before.end, date(2026, 12, 15))
        XCTAssertEqual(BillingCycle.title(for: before, startDay: 15, calendar: utc), "11/15 – 12/14")
        XCTAssertTrue(BillingCycle.contains(before.start, in: before))
        XCTAssertFalse(BillingCycle.contains(before.end, in: before))
        let after = BillingCycle.interval(containing: before.end, startDay: 15, calendar: utc)
        XCTAssertEqual(after.end, date(2027, 1, 15))
        XCTAssertEqual(BillingCycle.interval(containing: date(2027, 1, 1), startDay: 15, calendar: utc), after)
        XCTAssertEqual(BillingCycle.shift(before.end, byCycles: 1, startDay: 15, calendar: utc), after.end)
        XCTAssertEqual(BillingCycle.shift(after.end, byCycles: -1, startDay: 15, calendar: utc), after.start)
    }

    func testCycleDaysIncludeLeapDayAndStayAtLocalMidnightAcrossDST() {
        var local = utc
        local.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        for (year, count) in [(2023, 28), (2024, 29)] {
            let cycle = BillingCycle.interval(containing: date(year, 3, 1, in: local), startDay: 15, calendar: local)
            let days = BillingCycle.days(in: cycle, calendar: local)
            XCTAssertEqual(days.count, count)
            XCTAssertEqual(days.first, date(year, 2, 15, in: local))
            XCTAssertEqual(days.last, date(year, 3, 14, in: local))
            XCTAssertEqual(days, days.sorted())
            XCTAssertTrue(days.allSatisfy { $0 == local.startOfDay(for: $0) })
            if year == 2024 { XCTAssertTrue(days.contains(date(2024, 2, 29, in: local))) }
        }
    }

    func testMonthlyRecurrenceClampsAtShortMonthEnd() {
        for (year, februaryEnd) in [(2023, 28), (2024, 29)] {
            let rent = rule(.monthly(day: 31), from: date(year, 2, 1))
            let due = RecurringEngine.dueOccurrences(for: rent, upTo: date(year, 4, 30), calendar: utc)
            XCTAssertEqual(due.map(\.key), ["\(year)-02-\(februaryEnd)", "\(year)-03-31", "\(year)-04-30"])
            XCTAssertEqual(due.map(\.date), [date(year, 2, februaryEnd), date(year, 3, 31), date(year, 4, 30)])
        }
        XCTAssertEqual(RecurringCadence.monthly(day: 40).clamped, .monthly(day: 31))
        XCTAssertEqual(RecurringCadence.monthly(day: 0).clamped, .monthly(day: 1))
    }

    func testWeeklyRecurrenceUsesLocalWeekdayAndInclusiveStart() {
        var local = utc
        local.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        var weekly = rule(.weekly(weekday: 2), from: date(2026, 11, 30, hour: 18, in: local))
        let now = date(2026, 12, 14, in: local)
        func keys() -> [String] {
            RecurringEngine.dueOccurrences(for: weekly, upTo: now, calendar: local).map(\.key)
        }
        XCTAssertEqual(keys(), ["2026-11-30", "2026-12-07", "2026-12-14"])
        weekly.lastAppliedKey = "2026-12-07"
        XCTAssertEqual(keys(), ["2026-12-14"])
        weekly.isEnabled = false
        XCTAssertTrue(keys().isEmpty)
        XCTAssertEqual(RecurringCadence.weekly(weekday: 0).clamped, .weekly(weekday: 1))
        XCTAssertEqual(RecurringCadence.weekly(weekday: 8).clamped, .weekly(weekday: 7))
    }

    func testRecurrenceOnlyLooksBackNinetyCalendarDaysIncludingToday() {
        let now = date(2026, 12, 31, hour: 12)
        let first = utc.date(byAdding: .day, value: -89, to: utc.startOfDay(for: now))!
        let old = date(2020, 1, 1)
        var dates: [Date] = []
        for weekday in 1...7 {
            let weekly = rule(.weekly(weekday: weekday), from: old)
            dates += RecurringEngine.dueOccurrences(for: weekly, upTo: now, calendar: utc).map(\.date)
        }
        XCTAssertEqual(dates.count, 90)
        XCTAssertEqual(Set(dates).count, 90)
        XCTAssertEqual(dates.min(), first)
        XCTAssertEqual(dates.max(), utc.startOfDay(for: now))
        let future = rule(.monthly(day: 1), from: date(2027, 1, 1))
        XCTAssertTrue(RecurringEngine.dueOccurrences(for: future, upTo: now, calendar: utc).isEmpty)
    }

    @MainActor
    func testRecurringBatchUsesManualSourceAndNeverRevivesTombstones() throws {
        let store = try ModelContainer(for: BuckMeCategory.self, BuckMeTransaction.self,
                                       configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = ModelContext(store)
        let start = date(2026, 12, 1)
        let rent = rule(.weekly(weekday: 3), from: start)
        var rules = [rent]
        let firstID = RecurringEngine.transactionID(ruleID: rent.id, dateKey: "2026-12-01")
        XCTAssertEqual(firstID, "rec-rent0001-2026-12-01")
        XCTAssertEqual(RecurringEngine.applyDueRules(rules: &rules, in: context, now: start, calendar: utc), 1)
        let first = try XCTUnwrap(context.fetch(FetchDescriptor<BuckMeTransaction>()).first)
        XCTAssertEqual(first.id, firstID)
        XCTAssertEqual(first.sourceRaw, "manual")
        XCTAssertEqual(first.note, rent.title)
        XCTAssertEqual(first.amountCents, rent.amountCents)
        XCTAssertTrue(first.needsSync)
        first.deletedAt = date(2026, 12, 2)
        first.updatedAt = first.deletedAt!
        try context.save()

        let reopened = ModelContext(store)
        rules = [rent] // Simulate a stale rules checkpoint after the ledger was saved.
        let next = date(2026, 12, 8)
        XCTAssertEqual(RecurringEngine.applyDueRules(rules: &rules, in: reopened, now: next, calendar: utc), 1)
        XCTAssertEqual(rules[0].lastAppliedKey, "2026-12-08")
        XCTAssertEqual(RecurringEngine.applyDueRules(rules: &rules, in: reopened, now: next, calendar: utc), 0)
        let rows = try reopened.fetch(FetchDescriptor<BuckMeTransaction>())
        XCTAssertEqual(rows.count, 2)
        XCTAssertNotNil(rows.first { $0.id == firstID }?.deletedAt)
        let live = try XCTUnwrap(rows.first { $0.deletedAt == nil })
        XCTAssertEqual(live.id, "rec-rent0001-2026-12-08")
        XCTAssertEqual(TransactionDTO(live).source, "manual")
    }

    @MainActor
    func testRecurringStorePersistsEditsTogglesAndDeletion() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = RecurringStore(defaults: defaults)
        var rent = rule(.monthly(day: 31), from: date(2026, 1, 1))
        rent.lastAppliedKey = "2026-04-30"
        store.add(rent)
        rent.title = "新房租"
        rent.lastAppliedKey = nil
        store.update(rent)
        store.toggle(rent.id)
        let reopened = RecurringStore(defaults: defaults)
        let saved = try XCTUnwrap(reopened.rules.first)
        XCTAssertFalse(saved.isEnabled)
        XCTAssertEqual(saved.title, "新房租")
        XCTAssertEqual(saved.lastAppliedKey, "2026-04-30")
        reopened.delete(rent.id)
        XCTAssertTrue(RecurringStore(defaults: defaults).rules.isEmpty)
    }

    @MainActor
    func testAmountMaskAndLaunchPreferenceAreIndependent() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let privacy = PrivacyManager(defaults: defaults)
        XCTAssertEqual(privacy.mask("-¥1,234.56"), "-¥1,234.56")
        privacy.hideOnLaunch = true
        XCTAssertFalse(privacy.hideAmounts)
        let relaunched = PrivacyManager(defaults: defaults)
        XCTAssertEqual(relaunched.mask("-¥1,234.56"), "¥****")
        relaunched.hideAmounts = false
        XCTAssertEqual(relaunched.mask("¥0.00"), "¥0.00")
        XCTAssertTrue(relaunched.hideOnLaunch)
    }

    @MainActor
    func testCycleFlowsThroughConfigStatsWidgetAndReport() throws {
        XCTAssertEqual(try JSONDecoder().decode(SyncConfig.self, from: Data("{}".utf8)).cycleStartDay, 1)
        let config = SyncConfig(cycleStartDay: 15)
        XCTAssertEqual(try JSONDecoder().decode(SyncConfig.self, from: JSONEncoder().encode(config)).cycleStartDay, 15)
        let now = date(2026, 12, 3, in: .current)
        let start = date(2026, 11, 15, in: .current)
        let end = date(2026, 12, 15, in: .current)
        let rows = [row(.expense, 1900), row(.expense, 1900), row(.expense, 9000), row(.expense, 9000)]
        rows[0].occurredAt = start
        rows[1].occurredAt = now
        rows[2].occurredAt = end
        rows[3].occurredAt = now
        rows[3].deletedAt = now
        let stats = BuckMeStoreStats(transactions: rows, remoteBaseCents: nil, now: now, cycleStartDay: 15)
        XCTAssertEqual(stats.todayExpenseCents, 1900)
        XCTAssertEqual(stats.monthExpenseCents, 3800)
        let report = MonthlyReportData.build(month: now, monthRows: rows, allTransactions: rows,
                                             categories: [], config: config, now: now)
        XCTAssertEqual(report.monthTitle, "11/15 – 12/14")
        XCTAssertEqual(report.txCount, 2)
        XCTAssertEqual(report.expenseCents, 3800)
        XCTAssertEqual(report.dailyAverageCents, 200)
        XCTAssertEqual(report.topSlices.first?.cents, 3800)
        let snapshot = BuckMeWidgetSnapshot(todayExpenseCents: 1900, monthExpenseCents: 3800, budgetCents: 10_000,
                                           macFundCents: 0, cycleStartDay: 15, moodRaw: "hopeful", updatedAt: start)
        XCTAssertEqual(snapshot.monthExpense(on: now), 3800)
        XCTAssertEqual(snapshot.monthExpense(on: end), 0)
    }

    @MainActor
    private func row(_ type: BuckMeTxType, _ cents: Int64, synced: Bool = false) -> BuckMeTransaction {
        BuckMeTransaction(typeRaw: type.rawValue, amountCents: cents,
                          categoryId: type == .expense ? "food" : type == .income ? "other_income" : "vault_transfer",
                          needsSync: !synced)
    }
}
