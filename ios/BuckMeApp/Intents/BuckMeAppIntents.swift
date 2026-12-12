import AppIntents
import Foundation
import SwiftData

struct QuickLogExpenseIntent: AppIntent {
    static var title: LocalizedStringResource = "记一笔（自动识别收支）"
    static var description = IntentDescription("自动识别付款或收款截图里的金额、收支方向与分类。没网也能记。")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "金额（元）") var amountYuan: Double?
    @Parameter(title: "商户或备注") var note: String?
    @Parameter(title: "分类") var categoryName: String?
    @Parameter(title: "原始识别文本") var rawText: String?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let raw = rawText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let memo = note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let source = raw.isEmpty && amountYuan != nil ? "apple_pay" : "shortcut_ocr"
        let parsed = BuckMeLedgerService.parseQuickLogText(raw.isEmpty ? memo : raw)
        guard raw.isEmpty || !parsed.unsupported else {
            return .result(dialog: "未记账。请核对交易状态和币种，确认到账后再手动记入人民币金额。")
        }
        let requested = categoryName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let container: ModelContainer
        let categories: [BuckMeCategory]
        do {
            container = try LedgerBook.appContainer ?? ModelContainer(for: BuckMeTransaction.self, BuckMeCategory.self)
            BuckMeLedgerService.seedDefaultCategoriesIfNeeded(in: container.mainContext)
            categories = try container.mainContext.fetch(FetchDescriptor<BuckMeCategory>(sortBy: [SortDescriptor(\.sortOrder)]))
                .filter { !$0.isArchived && ($0.kindRaw == "expense" || $0.kindRaw == "income") }
        } catch { throw QuickLogError.store }

        var ai: GeminiReceiptResult?
        if !raw.isEmpty && requested.isEmpty && parsed.needsAI && GeminiSettings.shared.isActive,
           let knownCents = amountYuan.flatMap(Self.cents(from:)) ?? parsed.amountCents,
           let suggestion = await GeminiClassifier.classify(rawText: raw, categories: categories, timeout: 3.0),
           parsed.accepts(suggestion, cents: knownCents) {
            ai = suggestion
        }
        let txType: BuckMeTxType
        let category: BuckMeCategory
        if !requested.isEmpty {
            guard let match = categories.first(where: { $0.id == requested })
                    ?? categories.first(where: { $0.name == requested && $0.kindRaw == parsed.type.rawValue })
                    ?? categories.first(where: { $0.name == requested }) else {
                throw $categoryName.needsValueError("没有这个分类，换个名字试试")
            }
            category = match
            txType = match.kindRaw == "income" ? .income : .expense
        } else {
            txType = parsed.type
            let fallback = txType == .income ? "other_income" : "other_expense"
            var inferred = ai?.categoryId ?? parsed.categoryId
            if ai == nil && inferred == fallback && !raw.isEmpty && !memo.isEmpty {
                inferred = BuckMeLedgerService.parseQuickLogText(raw + "\n" + memo).categoryId
            }
            let active = categories.filter { !$0.isArchived && $0.kindRaw == txType.rawValue }
            guard let match = active.first(where: { $0.id == inferred })
                    ?? active.first(where: { $0.id == fallback }) ?? active.first else { throw QuickLogError.noCategories }
            category = match
        }

        let cents: Int64
        if let amountYuan {
            guard let amount = Self.cents(from: amountYuan) else {
                throw $amountYuan.needsValueError("金额得大于零，按元再填一次")
            }
            cents = amount
        } else if let amount = parsed.amountCents {
            cents = amount
        } else {
            let prompt: IntentDialog = txType == .income ? "这笔收了多少元？" : "这笔花了多少元？"
            let entered: Double? = try await $amountYuan.requestValue(prompt)
            guard let entered, let amount = Self.cents(from: entered) else {
                throw $amountYuan.needsValueError("金额得大于零，按元再填一次")
            }
            cents = amount
        }
        let merchant = ai.flatMap { $0.merchant.isEmpty ? nil : $0.merchant } ?? parsed.merchant
        do {
            try LedgerBook.record(txType, cents: cents, categoryID: category.id,
                                  note: memo.isEmpty ? merchant : memo, source: source,
                                  in: container.mainContext, sync: false)
        } catch { throw QuickLogError.store }
        HapticChoreographer.shared.play(txType == .income ? .incomeConfirm : .expenseConfirm)
        let amount = CurrencyFormat.yuan(txType == .income ? cents : -cents, signed: true)
        return .result(dialog: "buckme · 已记 \(amount)（\(category.name)）")
    }

    static func cents(from yuan: Double) -> Int64? {
        guard yuan.isFinite, yuan > 0, yuan <= Double(Int64.max) / 100,
              let decimal = Decimal(string: String(yuan), locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        var scaled = decimal * 100
        var rounded = Decimal()
        NSDecimalRound(&rounded, &scaled, 0, .plain)
        guard rounded >= 1, rounded <= Decimal(LedgerAmount.maximum) else { return nil }
        return NSDecimalNumber(decimal: rounded).int64Value
    }
}

private enum QuickLogError: LocalizedError {
    case store, read, noCategories

    var errorDescription: String? {
        switch self {
        case .store: return "这笔没存上，请打开 buckme 看看账本"
        case .read: return "暂时读不到账本，请打开 buckme 再试一次"
        case .noCategories: return "先在 buckme 的分类管理里启用对应的分类"
        }
    }
}

private extension SyncConfig {
    @MainActor static func load() -> SyncConfig { SyncManager.shared.config }
}

@MainActor
private func shortcutContainer() throws -> ModelContainer {
    try LedgerBook.appContainer ?? ModelContainer(for: BuckMeTransaction.self, BuckMeCategory.self)
}

struct CheckBudgetPaceIntent: AppIntent {
    static var title: LocalizedStringResource = "查今天还能花多少"
    static var openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let config = SyncConfig.load()
        let now = Date.now
        let cycle = BillingCycle.interval(containing: now, startDay: config.cycleStartDay)
        let start = cycle.start, end = cycle.end
        let descriptor = FetchDescriptor<BuckMeTransaction>(predicate: #Predicate {
            $0.deletedAt == nil && $0.typeRaw == "expense" && $0.occurredAt >= start && $0.occurredAt < end && $0.occurredAt <= now
        })
        let spent: Int64
        do {
            let container = try shortcutContainer()
            spent = try container.mainContext.fetch(descriptor).reduce(0) { $0 + $1.amountCents }
        } catch { throw QuickLogError.read }
        let pace = BuckMeLedgerService.safeToSpend(monthExpenseCents: spent, budgetCents: config.monthlyBudgetCents,
                                                  now: now, cycleStartDay: config.cycleStartDay)
        let expense = CurrencyFormat.groupedYuan(spent)
        guard config.monthlyBudgetCents > 0 else { return .result(dialog: "buckme · 未设预算，本周期已花 \(expense)。") }
        let daily = CurrencyFormat.groupedYuan(pace.dailySafeCents)
        return .result(dialog: "buckme · 本周期已花 \(expense)，剩 \(pace.daysRemaining) 天，今天安心可花 \(daily)（\(pace.pacingLabel)）。")
    }
}

struct DepositToVaultIntent: AppIntent {
    static var title: LocalizedStringResource = "往金库存一笔"
    static var openAppWhenRun: Bool = false

    @Parameter(title: "存入金额（元）") var amountYuan: Double
    @Parameter(title: "备注") var note: String?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let cents = QuickLogExpenseIntent.cents(from: amountYuan) else {
            throw $amountYuan.needsValueError("金额得大于零，按元再填一次")
        }
        let container: ModelContainer
        let balance: Int64
        do {
            container = try shortcutContainer()
            let rows = try container.mainContext.fetch(FetchDescriptor<BuckMeTransaction>())
            balance = LedgerBook.vaultBalance(in: rows)
        } catch { throw QuickLogError.read }
        let (newBalance, overflow) = balance.addingReportingOverflow(cents)
        guard !overflow else { throw $amountYuan.needsValueError("金额超出金库可存范围，请重新填写") }
        do {
            try LedgerBook.record(.vaultIn, cents: cents, categoryID: "vault_transfer", note: note ?? "快捷存入金库",
                                  source: "manual", in: container.mainContext, sync: false)
        } catch { throw QuickLogError.store }
        HapticChoreographer.shared.play(.vaultLockSnap)
        let amount = CurrencyFormat.groupedYuan(cents)
        let total = CurrencyFormat.groupedYuan(newBalance)
        return .result(dialog: "buckme · 已向金库锁入 \(amount)，当前金库余额 \(total)。")
    }
}

struct BuckMeShortcutsProvider: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: QuickLogExpenseIntent(), phrases: ["用 \(.applicationName) 记一笔"],
                    shortTitle: "记一笔", systemImageName: "plus.circle.fill")
        AppShortcut(intent: CheckBudgetPaceIntent(), phrases: ["用 \(.applicationName) 查今天还能花多少"],
                    shortTitle: "查今天还能花多少", systemImageName: "calendar")
        AppShortcut(intent: DepositToVaultIntent(), phrases: ["用 \(.applicationName) 往金库存一笔"],
                    shortTitle: "往金库存一笔", systemImageName: "lock.fill")
    }
}
