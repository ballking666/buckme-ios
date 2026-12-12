import AppIntents
import CryptoKit
import Foundation
import SwiftData

struct QuickLogExpenseIntent: AppIntent {
    static var title: LocalizedStringResource = "记一笔（自动识别收支）"
    static var description = IntentDescription("自动识别付款或收款截图里的金额、收支方向与分类。没网也能记。")
    static var openAppWhenRun: Bool = false
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }

    @Parameter(title: "金额（元）") var amountYuan: Double?
    @Parameter(title: "商户或备注") var note: String?
    @Parameter(title: "分类") var categoryName: String?
    @Parameter(title: "原始识别文本") var rawText: String?
    @Parameter(title: "提交编号（同一笔重试请沿用）") var submissionID: String?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard await AppLockManager.shared.authorizeShortcut() else { throw QuickLogError.locked }
        PrivacyManager.updateWidgetPrivacy()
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

        let requestID = Self.recordID(submissionID)
        if let requestID, try LedgerBook.contains(id: requestID, in: container.mainContext) {
            return .result(dialog: "这笔提交已处理，没有重复记账。")
        }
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
        let savedNote = memo.isEmpty ? merchant : memo
        if requestID == nil, try Self.isRecentDuplicate(type: txType, cents: cents, note: savedNote,
                                                        in: container.mainContext) {
            try await confirmRepeatedEntry("刚刚有一笔相同收支。确认是另一笔交易，仍要记入吗？")
        }
        do {
            if let requestID, try LedgerBook.contains(id: requestID, in: container.mainContext) {
                return .result(dialog: "这笔提交已处理，没有重复记账。")
            }
            try LedgerBook.record(txType, cents: cents, categoryID: category.id,
                                  note: savedNote, source: source, in: container.mainContext,
                                  sync: false, id: requestID ?? UUID().uuidString)
        } catch { throw QuickLogError.store }
        HapticChoreographer.shared.play(txType == .income ? .incomeConfirm : .expenseConfirm)
        if PrivacyManager.shared.hideAmounts { return .result(dialog: "buckme · 已记一笔。") }
        let amount = CurrencyFormat.yuan(txType == .income ? cents : -cents, signed: true)
        return .result(dialog: "buckme · 已记 \(amount)（\(category.name)）")
    }

    static func recordID(_ value: String?) -> String? {
        guard let key = value?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else { return nil }
        return "quick-" + SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    @MainActor
    static func isRecentDuplicate(type: BuckMeTxType, cents: Int64, note: String, in context: ModelContext,
                                  now: Date = .now) throws -> Bool {
        let start = now.addingTimeInterval(-90)
        let kind = type.rawValue
        var query = FetchDescriptor<BuckMeTransaction>(predicate: #Predicate {
            $0.deletedAt == nil && $0.occurredAt >= start && $0.occurredAt <= now
                && $0.typeRaw == kind && $0.amountCents == cents && $0.note == note
        })
        query.fetchLimit = 1
        return try !context.fetch(query).isEmpty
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

private extension AppIntent {
    func confirmRepeatedEntry(_ prompt: IntentDialog) async throws {
        if #available(iOS 18, *) {
            try await requestConfirmation(dialog: prompt)
        } else {
            try await confirmOnIOS17(prompt)
        }
    }

    @available(iOS, introduced: 17, deprecated: 18)
    func confirmOnIOS17(_ prompt: IntentDialog) async throws {
        try await requestConfirmation(result: .result(dialog: prompt))
    }
}

private enum QuickLogError: LocalizedError {
    case store, read, noCategories, locked

    var errorDescription: String? {
        switch self {
        case .locked: return "未通过验证。请解锁 buckme 后再试。"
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
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard await AppLockManager.shared.authorizeShortcut() else { throw QuickLogError.locked }
        PrivacyManager.updateWidgetPrivacy()
        guard !PrivacyManager.shared.hideAmounts else { return .result(dialog: "金额已隐藏，请打开 buckme 查看。") }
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
            spent = LedgerBook.total(.expense, in: try container.mainContext.fetch(descriptor))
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
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }

    @Parameter(title: "存入金额（元）") var amountYuan: Double
    @Parameter(title: "备注") var note: String?
    @Parameter(title: "提交编号（同一笔重试请沿用）") var submissionID: String?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard await AppLockManager.shared.authorizeShortcut() else { throw QuickLogError.locked }
        PrivacyManager.updateWidgetPrivacy()
        guard let cents = QuickLogExpenseIntent.cents(from: amountYuan) else {
            throw $amountYuan.needsValueError("金额得大于零，按元再填一次")
        }
        let container = try shortcutContainer()
        let context = container.mainContext
        let requestID = QuickLogExpenseIntent.recordID(submissionID)
        let savedNote = note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "快捷存入金库"
        if requestID == nil, try QuickLogExpenseIntent.isRecentDuplicate(type: .vaultIn, cents: cents,
                                                                         note: savedNote, in: context) {
            try await confirmRepeatedEntry("刚刚已有相同的金库存入。确认是另一笔存款吗？")
        }
        if let requestID, try LedgerBook.contains(id: requestID, in: context) {
            return .result(dialog: "这笔提交已处理，没有重复存入。")
        }
        let balance = LedgerBook.vaultBalance(in: try context.fetch(LedgerBook.vaultQuery()))
        let (newBalance, overflow) = balance.addingReportingOverflow(cents)
        guard !overflow, newBalance <= LedgerAmount.maximum else { throw $amountYuan.needsValueError("金额超出金库可存范围，请重新填写") }
        do {
            try LedgerBook.record(.vaultIn, cents: cents, categoryID: "vault_transfer", note: savedNote,
                                  source: "manual", in: context, sync: false, id: requestID ?? UUID().uuidString)
        } catch { throw QuickLogError.store }
        HapticChoreographer.shared.play(.vaultLockSnap)
        let amount = CurrencyFormat.groupedYuan(cents)
        if PrivacyManager.shared.hideAmounts { return .result(dialog: "buckme · 已存入金库。") }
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
