import AppIntents
import Foundation
import SwiftData

struct QuickLogExpenseIntent: AppIntent {
    static var title: LocalizedStringResource = "记一笔支出"
    static var description = IntentDescription("把钱包交易的金额、商户或付款截图的识别文字记进账本。没网也能记。")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "金额（元）") var amountYuan: Double?
    @Parameter(title: "商户或备注") var note: String?
    @Parameter(title: "分类") var categoryName: String?
    @Parameter(title: "原始识别文本") var rawText: String?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let raw = rawText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let memo = note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let parsed = BuckMeLedgerService.parseQuickLogText(raw.isEmpty ? memo : raw)
        let structuredPayment = raw.isEmpty && amountYuan != nil
        let cents: Int64
        if let amountYuan {
            guard let amount = Self.cents(from: amountYuan) else {
                throw $amountYuan.needsValueError("金额得大于零，按元再填一次")
            }
            cents = amount
        } else if !raw.isEmpty, let amount = parsed.amountCents, amount > 0 {
            cents = amount
        } else {
            let entered: Double? = try await $amountYuan.requestValue("这笔花了多少元？")
            guard let entered, let amount = Self.cents(from: entered) else {
                throw $amountYuan.needsValueError("金额得大于零，按元再填一次")
            }
            cents = amount
        }

        let container: ModelContainer
        let categories: [BuckMeCategory]
        do {
            container = try LedgerBook.appContainer ?? ModelContainer(for: BuckMeTransaction.self, BuckMeCategory.self)
            BuckMeLedgerService.seedDefaultCategoriesIfNeeded(in: container.mainContext)
            categories = try container.mainContext.fetch(FetchDescriptor<BuckMeCategory>(sortBy: [SortDescriptor(\.sortOrder)]))
                .filter { !$0.isArchived && $0.kindRaw == "expense" }
        } catch { throw QuickLogError.store }

        let requested = categoryName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let category: BuckMeCategory
        if !requested.isEmpty {
            guard let match = categories.first(where: { $0.name == requested || $0.id == requested }) else {
                throw $categoryName.needsValueError("没有这个支出分类，换个名字试试")
            }
            category = match
        } else {
            let inferred = parsed.categoryId == "other_expense" && !memo.isEmpty
                ? BuckMeLedgerService.parseQuickLogText(memo).categoryId : parsed.categoryId
            guard let match = categories.first(where: { $0.id == inferred })
                    ?? categories.first(where: { $0.id == "other_expense" }) ?? categories.first else {
                throw QuickLogError.noCategories
            }
            category = match
        }
        // 钱包自动化传结构化金额和商户，操作按钮传付款截图的识别文本。
        let source = structuredPayment ? "apple_pay" : "shortcut_ocr"
        do {
            try LedgerBook.record(.expense, cents: cents, categoryID: category.id,
                                  note: memo.isEmpty ? parsed.merchant : memo, source: source,
                                  in: container.mainContext, sync: false)
        } catch { throw QuickLogError.store }
        HapticChoreographer.shared.play(.expenseConfirm)
        return .result(dialog: "buckme · 已记 \(CurrencyFormat.yuan(-cents))（\(category.name)）")
    }

    static func cents(from yuan: Double) -> Int64? {
        guard yuan.isFinite, yuan > 0, yuan <= Double(Int64.max) / 100,
              let decimal = Decimal(string: String(yuan), locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        var scaled = decimal * 100
        var rounded = Decimal()
        NSDecimalRound(&rounded, &scaled, 0, .plain)
        guard rounded >= 1, rounded <= Decimal(Int64.max) else { return nil }
        return NSDecimalNumber(decimal: rounded).int64Value
    }
}

private enum QuickLogError: LocalizedError {
    case store, noCategories

    var errorDescription: String? {
        switch self {
        case .store: return "这笔没存上，请打开 buckme 看看账本"
        case .noCategories: return "先在 buckme 的设置里启用一个支出分类"
        }
    }
}

struct BuckMeShortcutsProvider: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: QuickLogExpenseIntent(), phrases: ["用 \(.applicationName) 记一笔"],
                    shortTitle: "记一笔", systemImageName: "plus.circle.fill")
    }
}
