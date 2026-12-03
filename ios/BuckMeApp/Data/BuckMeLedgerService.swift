import Foundation
import SwiftData
import WidgetKit

struct BuckMeStoreStats {
    var todayExpenseCents: Int64 = 0
    var monthExpenseCents: Int64 = 0
    var macFundCents: Int64 = 0

    init(transactions: [BuckMeTransaction], remoteBaseCents: Int64?, now: Date = .now) {
        let calendar = Calendar.current
        for row in transactions where row.typeRaw == "expense" && row.deletedAt == nil {
            if calendar.isDate(row.occurredAt, equalTo: now, toGranularity: .month) {
                monthExpenseCents += row.amountCents
                if calendar.isDate(row.occurredAt, inSameDayAs: now) { todayExpenseCents += row.amountCents }
            }
        }
        macFundCents = BuckMeLedgerService.macFundBalanceCents(from: transactions, remoteBaseCents: remoteBaseCents)
    }
}

enum BuckMeLedgerService {
    static func seedDefaultCategoriesIfNeeded(in context: ModelContext) {
        guard let categories = try? context.fetch(FetchDescriptor<BuckMeCategory>()) else { return }
        let existing = Set(categories.map(\.id))
        let missing = BuckMeCategory.defaultSeeds.filter { !existing.contains($0.id) }
        guard !missing.isEmpty else { return }
        for seed in missing {
            // Defaults predate every user edit, including an older edit on another device.
            context.insert(BuckMeCategory(id: seed.id, name: seed.name, icon: seed.icon, kindRaw: seed.kind,
                                          colorHex: seed.colorHex, sortOrder: seed.sortOrder,
                                          updatedAt: Date(timeIntervalSince1970: 0)))
        }
        try? context.save()
    }

    static func riskProfile(monthExpenseCents: Int64, budgetCents: Int64)
        -> (title: String, mood: BuckMeMood, isOverBudget: Bool) {
        let budget = max(0, budgetCents)
        if monthExpenseCents > budget { return ("全福银行劝退 · 建议冷静", .shocked, true) }
        // ceil(4 * budget / 5), including budgets that don't divide into five whole cents.
        if budget > 0 && monthExpenseCents >= budget - budget / 5 {
            return ("余额告急 · 悠着点花", .glum, false)
        }
        return ("全福银行观察：居然没透支", .hopeful, false)
    }

    static func macFundBalanceCents(from txs: [BuckMeTransaction], remoteBaseCents: Int64?) -> Int64 {
        guard let base = remoteBaseCents else { return txs.reduce(0) { $0 + $1.vaultContributionCents } }
        return txs.filter(\.needsSync).reduce(base) { $0 + ($1.vaultContributionCents - $1.syncedVaultContributionCents) }
    }

    static func milestones() -> [(label: String, cents: Int64)] {
        [100_000, 500_000, 1_500_000, 2_500_000].map { (CurrencyFormat.compactMilestone($0), $0) }
    }

    private static let categoryWords: [(String, [String])] = [
        ("coffee", ["瑞幸", "星巴克", "喜茶", "霸王茶姬", "奈雪", "库迪", "蜜雪", "咖啡", "奶茶", "拿铁", "coffee", "luckin", "starbucks"]),
        ("food", ["美团", "饿了么", "麦当劳", "肯德基", "餐", "饭", "小吃", "汉堡", "食堂", "面馆", "kfc"]),
        ("transport", ["滴滴", "地铁", "公交", "高德", "打车", "铁路", "12306", "加油", "停车", "出租车"]),
        ("shopping", ["淘宝", "京东", "拼多多", "山姆", "超市", "盒马", "商场", "便利店", "便利蜂"]),
        ("medical", ["医院", "药房", "药店", "药局", "诊所", "医疗"]),
        ("study", ["书店", "书城", "文具", "学习", "办公", "打印", "书局"]),
        ("fun", ["电影", "影院", "游戏", "电玩", "剧场", "演出", "ktv"]),
        ("daily", ["水费", "电费", "燃气", "话费", "物业", "日用", "洗衣", "理发"])
    ]

    static func parseQuickLogText(_ raw: String) -> (amountCents: Int64?, categoryId: String, merchant: String) {
        let text = raw.precomposedStringWithCompatibilityMapping.replacingOccurrences(of: "−", with: "-")
        let number = #"((?:[0-9]{1,3}(?:,[0-9]{3})+|[0-9]+)(?:\.[0-9]{1,2})?)(?![0-9.,/:-])"#
        let paid = #"(?i:实付(?:款|合计|金额)?|实际(?:支付|付款)(?:金额)?|amount paid)"#
        let priceLabel = #"(?i:支付金额|付款金额|扣款金额|交易金额|合计|总计|total)"#
        let currency = #"(?i:CN¥|¥|CNY|RMB|人民币)"#
        let prefix = #"\s*[:：]?\s*[-+]?\s*(?:"# + currency + #"\s*)?[-+]?\s*"#
        let nonPayment = #"(?i:余额|优惠(?:金额)?|立减|折扣|原价|手续费|红包抵扣|卡号末四位|卡号尾号|订单号|订单编号|交易单号|流水号)\s*[:：]?\s*[-+]?\s*(?:"# + currency + #"\s*)?[-+]?\s*[0-9][0-9.,-]*\s*元?"#
        let paymentText = text.replacingOccurrences(of: nonPayment, with: "\n", options: .regularExpression)
        let patterns = [
            paid + prefix + number, priceLabel + prefix + number,
            #"(?i:支付成功|付款成功)"# + prefix + number,
            currency + #"\s*[-+]?\s*"# + number,
            #"(?<![0-9.,])"# + number + #"\s*元"#,
            #"(?<![0-9./:-])-\s*"# + number + #"(?![-/:])"#,
            #"(?<![0-9.,/:-])([0-9]+\.[0-9]{1,2})(?![0-9.,/:-])"#
        ]
        func captures(_ pattern: String, in input: String) -> [String] {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
            return regex.matches(in: input, range: NSRange(input.startIndex..., in: input)).compactMap {
                Range($0.range(at: 1), in: input).map { String(input[$0]) }
            }
        }
        func amount() -> Int64? {
            for pattern in patterns {
                let matches = captures(pattern, in: paymentText)
                guard !matches.isEmpty else { continue }
                var values = Set<Int64>()
                for match in matches {
                    let digits = match.replacingOccurrences(of: ",", with: "")
                    guard let cents = CalculatorEngine.cents(from: digits[...]), cents > 0 else { return nil }
                    values.insert(cents)
                }
                return values.count == 1 ? values.first : nil
            }
            return nil
        }

        let merchantLabel = #"(?i:收款商户|商户(?:全称|名称|简称)?|商家(?:名称)?|收款[方人]|交易对方|对方名称|merchant)"#
        let explicit = captures(merchantLabel + #"\s*[:：]?\s*([^\r\n]+)"#, in: text).first
        func candidates(in input: String) -> [String] {
            let separators = [
                #"(?i:微信支付|微信收款|支付宝(?:支付)?|apple\s*pay|wechat\s*pay|alipay|财付通|支付成功|付款成功|交易成功|交易详情|账单详情|交易完成)"#,
                #"(?:支付方式|付款方式|付款账户|交易时间|支付时间|商户单号|订单号|交易单号|订单编号|流水号|银行卡|付款卡号|卡号末四位|当前状态|余额|优惠)[^\r\n]*"#,
                paid, priceLabel, merchantLabel, #"商品(?:说明)?|交易说明"#,
                #"(?<![0-9])(?:[0-9]{4}[-/.年][0-9]{1,2}[-/.月][0-9]{1,2}日?|[0-9]{1,2}:[0-9]{2}(?::[0-9]{2})?)(?![0-9])"#,
                #"(?i:[-+]?\s*(?:CN¥|¥|CNY|RMB|人民币)\s*[-+]?\s*[0-9][0-9.,]*|[-+]\s*[0-9][0-9.,]*|[0-9][0-9.,]*\s*元|[0-9]+\.[0-9]{1,2})"#
            ]
            let split = input.replacingOccurrences(of: separators.joined(separator: "|"), with: "\n",
                                                  options: .regularExpression)
            let edges = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ":：|·,，-"))
            return split.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: edges) }
                .filter { !$0.isEmpty && $0.rangeOfCharacter(from: .letters) != nil }
        }
        func category(for candidate: String) -> String? {
            let lower = candidate.lowercased()
            return categoryWords.first { $0.1.contains(where: lower.contains) }?.0
        }
        let choices = candidates(in: text)
        let merchant = explicit.flatMap { candidates(in: $0).first }
            ?? choices.first(where: { category(for: $0) != nil }) ?? choices.first ?? ""
        return (amount(), category(for: merchant) ?? category(for: text) ?? "other_expense", merchant)
    }

    static func exportCSV(transactions: [BuckMeTransaction], categories: [BuckMeCategory]) -> String {
        let names = Dictionary(categories.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        var lines = ["id,type,amount_cents,category_id,category_name,note,source,occurred_at,updated_at,deleted_at"]
        for row in transactions {
            let fields = [row.id, row.typeRaw, String(row.amountCents), row.categoryId, names[row.categoryId] ?? "",
                          row.note, row.sourceRaw, SyncWire.timestamp(row.occurredAt), SyncWire.timestamp(row.updatedAt),
                          row.deletedAt.map(SyncWire.timestamp) ?? ""]
            lines.append(fields.map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
                .joined(separator: ","))
        }
        return lines.joined(separator: "\r\n") + "\r\n"
    }

    static func exportJSON(transactions: [BuckMeTransaction], categories: [BuckMeCategory],
                           budgetCents: Int64) throws -> Data {
        try SyncWire.encode(SyncPush(transactions: transactions.map(TransactionDTO.init),
                                     categories: categories.map(CategoryDTO.init), monthlyBudgetCents: budgetCents),
                            pretty: true)
    }

    static func writeWidgetSnapshot(todayExpenseCents: Int64, monthExpenseCents: Int64, budgetCents: Int64,
                                    macFundCents: Int64, mood: BuckMeMood) {
        BuckMeWidgetSnapshot(todayExpenseCents: todayExpenseCents, monthExpenseCents: monthExpenseCents,
                             budgetCents: budgetCents, macFundCents: macFundCents, moodRaw: mood.rawValue,
                             updatedAt: .now).saveShared()
        WidgetCenter.shared.reloadAllTimelines()
    }
}
