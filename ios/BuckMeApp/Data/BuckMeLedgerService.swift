import Foundation
import SwiftData
import WidgetKit

struct QuickLogParseResult {
    let amountCents: Int64?
    let categoryId: String
    let merchant: String
    let type: BuckMeTxType
    let needsAI: Bool
    let unsupported: Bool

    func accepts(_ suggestion: GeminiReceiptResult, cents: Int64) -> Bool {
        !unsupported && type == suggestion.type && (suggestion.amountCents == nil || suggestion.amountCents == cents)
    }
}

struct QuickLogTemplate: Identifiable, Equatable {
    let id: String
    let type: BuckMeTxType
    let categoryId: String
    let categoryName: String
    let icon: String
    let colorHex: String
    let note: String
    let typicalCents: Int64
    let count: Int
}

struct BuckMeStoreStats {
    var todayExpenseCents: Int64 = 0
    var monthExpenseCents: Int64 = 0
    var macFundCents: Int64 = 0

    init(transactions: [BuckMeTransaction], remoteBaseCents: Int64?, now: Date = .now, cycleStartDay: Int = 1) {
        let calendar = Calendar.current
        let cycle = BillingCycle.interval(containing: now, startDay: cycleStartDay, calendar: calendar)
        for row in transactions where row.typeRaw == "expense" && row.deletedAt == nil && row.hasValidAmount && row.occurredAt <= now {
            if BillingCycle.contains(row.occurredAt, in: cycle) {
                monthExpenseCents += row.amountCents
                if calendar.isDate(row.occurredAt, inSameDayAs: now) { todayExpenseCents += row.amountCents }
            }
        }
        macFundCents = BuckMeLedgerService.macFundBalanceCents(from: transactions, remoteBaseCents: remoteBaseCents)
    }
}

/// On-device personal merchant -> category memory shared via App Group so both the main app
/// and Action Button / Apple Pay AppIntents learn instantly when the user corrects a category.
enum MerchantCategoryMemory {
    private static let suite = "group.com.ballking666.buckme"
    private static let storageKey = "buckme.merchant.category.memory.v1"
    private static let maxEntries = 300
    private static let ignoredKeys: Set<String> = [
        "微信支付", "支付宝", "apple pay", "付款", "消费", "支出", "转账", "免密支付", "先享后付", "先购后付"
    ]

    private static var defaults: UserDefaults {
        guard FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: suite) != nil,
              let shared = UserDefaults(suiteName: suite) else { return .standard }
        return shared
    }

    static func normalizedKey(from raw: String) -> String {
        var text = raw.precomposedStringWithCompatibilityMapping
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let noise = [
            "（先享后付）", "(先享后付)", "（先购后付）", "(先购后付)",
            "微信支付分", "微信支付", "支付宝", "免密支付", "免密扣款", "自动扣费"
        ]
        for token in noise {
            text = text.replacingOccurrences(of: token, with: " ")
        }
        let cleaned = text.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: "·-_|：:()（）"))
        guard cleaned.count >= 2, cleaned.count <= 40, !ignoredKeys.contains(cleaned) else { return "" }
        return cleaned
    }

    private static func key(for type: BuckMeTxType) -> String {
        type == .income ? storageKey + ".income" : storageKey
    }

    private static func allMappings(for type: BuckMeTxType) -> [String: String] {
        defaults.dictionary(forKey: key(for: type)) as? [String: String] ?? [:]
    }

    static var count: Int { Set(allMappings(for: .expense).keys).union(allMappings(for: .income).keys).count }

    static func learn(merchantOrNote: String, categoryId: String, type: BuckMeTxType? = nil) {
        let key = normalizedKey(from: merchantOrNote)
        guard !key.isEmpty, !categoryId.isEmpty, categoryId != "vault_transfer" else { return }
        let direction = type ?? (BuckMeCategory.defaultSeeds.contains { $0.id == categoryId && $0.kind == "income" }
                                 ? .income : .expense)
        var map = allMappings(for: direction)
        let orderKey = Self.key(for: direction) + ".order"
        var order = defaults.stringArray(forKey: orderKey) ?? map.keys.sorted()
        order.removeAll { $0 == key }
        order.append(key)
        map[key] = categoryId
        while order.count > maxEntries { map.removeValue(forKey: order.removeFirst()) }
        defaults.set(order, forKey: orderKey)
        defaults.set(map, forKey: Self.key(for: direction))
    }

    static func lookup(merchant: String, rawText: String, type: BuckMeTxType = .expense) -> String? {
        let map = allMappings(for: type)
        guard !map.isEmpty else { return nil }
        let mKey = normalizedKey(from: merchant)
        if !mKey.isEmpty, let exact = map[mKey] { return exact }
        let haystack = (merchant + "\n" + rawText).precomposedStringWithCompatibilityMapping.lowercased()
        let sortedKeys = map.keys.sorted { $0.count > $1.count }
        for key in sortedKeys where haystack.contains(key) {
            return map[key]
        }
        return nil
    }

    static func clear() {
        for name in [storageKey, key(for: .income)] {
            defaults.removeObject(forKey: name)
            defaults.removeObject(forKey: name + ".order")
        }
    }
}

extension BuckMeLedgerService {
    static func frequentTemplates(from transactions: [BuckMeTransaction], categories: [BuckMeCategory],
                                  type: BuckMeTxType, now: Date = .now, limit: Int = 4) -> [QuickLogTemplate] {
        guard limit > 0 else { return [] }
        let active = Dictionary(categories.filter { !$0.isArchived && $0.kindRaw == type.rawValue }
            .map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let eligible = transactions.filter {
            $0.deletedAt == nil && $0.hasValidAmount && $0.typeRaw == type.rawValue && $0.occurredAt <= now && active[$0.categoryId] != nil
        }
        let cutoff = Calendar.current.date(byAdding: .day, value: -45, to: now) ?? .distantPast
        let recent = eligible.filter { $0.occurredAt >= cutoff }
        let groups = Dictionary(grouping: recent.count >= 2 ? recent : eligible) { row in
            let note = row.note.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            // The length prefix keeps custom IDs and notes containing separators distinct.
            return "\(row.categoryId.utf8.count):\(row.categoryId)\(note)"
        }
        let ranked = groups.compactMap { id, rows -> (template: QuickLogTemplate, latest: Date)? in
            guard let latest = rows.max(by: { ($0.occurredAt, $0.id) < ($1.occurredAt, $1.id) }),
                  let category = active[latest.categoryId] else { return nil }
            let template = QuickLogTemplate(id: id, type: type, categoryId: category.id, categoryName: category.name,
                                            icon: category.icon, colorHex: category.colorHex,
                                            note: latest.note.trimmingCharacters(in: .whitespacesAndNewlines),
                                            typicalCents: latest.amountCents, count: rows.count)
            return (template, latest.occurredAt)
        }.sorted { lhs, rhs in
            if lhs.template.count != rhs.template.count { return lhs.template.count > rhs.template.count }
            if lhs.latest != rhs.latest { return lhs.latest > rhs.latest }
            return lhs.template.id < rhs.template.id
        }
        return ranked.prefix(limit).map { $0.template }
    }

    static func seedDefaultCategoriesIfNeeded(in context: ModelContext) {
        guard let categories = try? context.fetch(FetchDescriptor<BuckMeCategory>()) else { return }
        let epoch = Date(timeIntervalSince1970: 0)
        let existing = Set(categories.map(\.id))
        var changed = false
        for category in categories {
            if category.migrateLegacyDefault() { changed = true }
        }
        for seed in BuckMeCategory.defaultSeeds where !existing.contains(seed.id) {
            context.insert(BuckMeCategory(id: seed.id, name: seed.name, icon: seed.icon, kindRaw: seed.kind,
                                          colorHex: seed.colorHex, sortOrder: seed.sortOrder, updatedAt: epoch))
            changed = true
        }
        if changed { try? context.save() }
    }

    static func riskProfile(monthExpenseCents: Int64, budgetCents: Int64)
        -> (title: String, mood: BuckMeMood, isOverBudget: Bool) {
        guard budgetCents > 0 else { return ("未设预算", .hopeful, false) }
        let budget = budgetCents
        if monthExpenseCents > budget { return ("本月已爆仓", .shocked, true) }
        // ceil(4 * budget / 5), including budgets that don't divide into five whole cents.
        if budget > 0 && monthExpenseCents >= budget - budget / 5 {
            return ("快见底了", .glum, false)
        }
        return ("手头还宽裕", .hopeful, false)
    }

    static func macFundBalanceCents(from txs: [BuckMeTransaction], remoteBaseCents: Int64?) -> Int64 {
        guard let base = remoteBaseCents else { return txs.reduce(0) { $0 + $1.vaultContributionCents } }
        return txs.filter(\.needsSync).reduce(base) { $0 + ($1.vaultContributionCents - $1.syncedVaultContributionCents) }
    }

    static func milestones(goalCents: Int64 = 2_500_000) -> [(label: String, cents: Int64)] {
        let target = max(10_000, goalCents)
        if target == 2_500_000 {
            return [100_000, 500_000, 1_500_000, 2_500_000].map { (CurrencyFormat.compactMilestone($0), $0) }
        }
        let stepUnit: Int64
        switch target {
        case ..<40_000: stepUnit = 1_000
        case ..<100_000: stepUnit = 10_000      // ¥100 increments
        case ..<500_000: stepUnit = 50_000      // ¥500 increments
        case ..<2_000_000: stepUnit = 100_000   // ¥1K increments
        case ..<10_000_000: stepUnit = 500_000  // ¥5K increments
        default: stepUnit = 1_000_000           // ¥10K increments
        }
        func nice(_ ratio: Double) -> Int64 {
            let raw = Int64((Double(target) * ratio).rounded())
            let snapped = max(stepUnit, ((raw + stepUnit / 2) / stepUnit) * stepUnit)
            return min(snapped, target)
        }
        var rawSteps = [nice(0.10), nice(0.30), nice(0.60), target]
        for i in 1..<rawSteps.count {
            if rawSteps[i] <= rawSteps[i - 1] {
                rawSteps[i] = min(target, rawSteps[i - 1] + stepUnit)
            }
        }
        rawSteps[rawSteps.count - 1] = target
        var seen = Set<Int64>()
        var unique = rawSteps.filter { seen.insert($0).inserted }
        if unique.count != 4 { unique = [target / 10, target / 10 * 3, target / 10 * 6, target] }
        return unique.map { (compactLabel($0), $0) }
    }

    private static func compactLabel(_ cents: Int64) -> String {
        if cents >= 1_000_000 && cents.isMultiple(of: 1_000_000) {
            return "¥\(cents / 1_000_000)万"
        }
        if cents >= 100_000 && cents.isMultiple(of: 100_000) {
            return "¥\(cents / 100_000)K"
        }
        if cents >= 100_000 && cents.isMultiple(of: 50_000) {
            let k = Double(cents) / 100_000.0
            return String(format: "¥%.1fK", k)
        }
        return CurrencyFormat.shortYuan(cents)
    }

    // Prioritized 150+ real Chinese consumer brands, vending/unmanned retail, subscriptions & daily patterns.
    private static let categoryWords: [(String, [String])] = [
        ("snacks", [
            "自动售货", "售货柜", "售货机", "智能货柜", "无人货柜", "无人零售", "自选货柜", "自选柜",
            "先购后付", "先享后付", "先用后付", "微信支付分", "芝麻信用免密",
            "友宝", "丰e足食", "哈哈零兽", "小卖柜", "魔盒", "元气森林", "美智", "海尔货柜", "映美",
            "全家", "familymart", "罗森", "lawson", "7-11", "711", "7-eleven", "便利蜂", "美宜佳",
            "天福", "喜士多", "今日便利", "可的", "好德", "快客", "十足", "见福", "便利店", "小卖部",
            "零食很忙", "赵一鸣", "好想来", "良品铺子", "三只松鼠", "百果园", "鲜丰水果", "零食", "饮料", "汽水", "矿泉水", "雪糕", "冰淇淋"
        ]),
        ("coffee", [
            "瑞幸", "星巴克", "喜茶", "霸王茶姬", "奈雪", "库迪", "蜜雪冰城", "蜜雪", "古茗", "茶百道",
            "沪上阿姨", "一点点", "coco", "都可", "manner", "m stand", "seesaw", "挪瓦", "茶颜悦色",
            "益禾堂", "书亦烧仙草", "书亦", "甜啦啦", "茉酸奶", "林里", "丘大叔", "咖啡", "奶茶", "果茶",
            "柠檬茶", "拿铁", "美式", "coffee", "luckin", "starbucks", "tea"
        ]),
        ("food", [
            "美团外卖", "美团", "饿了么", "京东秒送", "大众点评", "麦当劳", "肯德基", "汉堡王", "塔斯汀",
            "华莱士", "必胜客", "达美乐", "萨莉亚", "海底捞", "巴奴", "杨国福", "张亮", "米村拌饭",
            "老乡鸡", "真功夫", "乡村基", "大米先生", "吉野家", "食其家", "和府捞面", "遇见小面",
            "沙县", "兰州拉面", "猪脚饭", "黄焖鸡", "麻辣烫", "烧烤", "烤肉", "火锅", "串串", "冒菜",
            "面馆", "粉店", "米线", "饺子", "包子", "早餐", "快餐", "餐厅", "饭店", "食堂", "餐饮",
            "烘焙", "面包", "蛋糕", "好利来", "鲍师傅", "泸溪河", "桃李", "饭", "餐", "汉堡", "kfc", "mcdonald"
        ]),
        ("transport", [
            "滴滴", "高德打车", "花小猪", "t3出行", "曹操出行", "享道", "嘀嗒", "如祺", "阳光出行",
            "哈啰", "美团单车", "青桔", "共享单车", "地铁", "公交", "乘车码", "交通卡", "一卡通",
            "羊城通", "深圳通", "上海交通", "12306", "铁路", "高铁", "火车", "携程", "去哪儿", "飞猪",
            "航旅", "机票", "航空", "打车", "出租车", "网约车", "加油", "中石化", "中石油", "壳牌",
            "充电桩", "特来电", "星星充电", "停车", "etc", "高速", "过路费"
        ]),
        ("digital", [
            "apple.com", "app store", "apple store", "icloud", "apple music", "apple one",
            "chatgpt", "openai", "claude", "anthropic", "cursor", "github", "cloudflare", "notion",
            "wps", "百度网盘", "夸克网盘", "阿里云盘", "剪映", "88vip", "京东plus", "美团会员",
            "b站大会员", "哔哩哔哩", "爱奇艺", "腾讯视频", "优酷", "芒果tv", "网易云音乐", "qq音乐",
            "spotify", "youtube", "netflix", "会员", "续费", "订阅", "云服务", "话费", "流量", "宽带",
            "中国移动", "中国联通", "中国电信", "小米之家", "华为商城", "数码"
        ]),
        ("fun", [
            "steam", "playstation", "psn", "xbox", "nintendo", "switch", "epic games", "米哈游",
            "原神", "崩坏", "腾讯游戏", "网易游戏", "点券", "充值", "猫眼", "淘票票", "万达影城",
            "cgv", "电影", "影院", "演出", "大麦", "演唱会", "livehouse", "剧本杀", "密室", "ktv",
            "网吧", "网咖", "台球", "电玩", "游乐场", "迪士尼", "环球影城", "桌游", "酒吧", "清吧", "游戏", "娱乐"
        ]),
        ("social", [
            "红包", "群收款", "aa收款", "礼物", "鲜花", "花店", "蛋糕预订", "请客", "聚餐", "份子钱", "转账", "送礼"
        ]),
        ("shopping", [
            "淘宝", "天猫", "京东", "拼多多", "抖音商城", "小红书", "得物", "唯品会", "闲鱼", "亚马逊",
            "山姆", "盒马", "永辉", "大润发", "沃尔玛", "开市客", "costco", "奥乐齐", "胖东来",
            "屈臣氏", "名创优品", "无印良品", "muji", "优衣库", "uniqlo", "zara", "迪卡侬", "宜家", "ikea",
            "耐克", "阿迪", "丝芙兰", "超市", "百货", "商场", "购物"
        ]),
        ("medical", [
            "医院", "药房", "药店", "大药房", "老百姓大药房", "益丰", "海王星辰", "一心堂", "大参林",
            "诊所", "门诊", "口腔", "牙科", "眼科", "体检", "美年", "爱康", "医保", "挂号", "叮当快药",
            "美团买药", "阿里健康", "京东健康", "健身", "keep", "乐刻", "游泳", "医疗"
        ]),
        ("study", [
            "书店", "书城", "书局", "当当", "微信读书", "得到", "多邻国", "文具", "晨光", "得力",
            "打印", "复印", "图文", "课程", "学费", "教辅", "考试", "报名费", "学习", "办公", "教材"
        ]),
        ("daily", [
            "水费", "电费", "燃气", "煤气", "物业", "房租", "丰巢", "菜鸟", "顺丰", "中通", "圆通",
            "韵达", "申通", "京东快递", "闪送", "跑腿", "理发", "美发", "造型", "洗衣", "干洗",
            "保洁", "家政", "维修", "开锁", "日用"
        ])
    ]

    private static let incomeWords: [(String, [String])] = [
        ("salary", ["工资", "薪资", "代发工资", "薪酬", "月薪", "实习工资", "劳务报酬"]),
        ("tutoring_income", ["家教", "课时", "课费", "辅导", "兼职", "副业", "外包", "稿费", "设计费", "接单", "私活", "助教"]),
        ("bonus", ["奖金", "补贴", "津贴", "奖学金", "助学金", "年终奖", "绩效", "提成", "返现", "奖励"]),
        ("refund", ["退款", "报销", "退费", "退货", "差价", "原路退回", "赔付", "理赔", "售后"]),
        ("invest", ["理财", "收益", "利息", "分红", "基金", "股票", "余额宝", "零钱通", "朝朝宝", "国债", "定期"]),
        ("secondhand", ["闲鱼", "转转", "爱回收", "拍拍", "回收", "闲置", "二手", "出闲置"]),
        // A receipt can mention both the transfer channel and what the money was for.
        ("redpacket", ["红包", "收到转账", "微信转账", "支付宝转账", "转账", "压岁钱", "零钱收款", "群收款"])
    ]

    private static let paid = #"(?i:实付(?:款|合计)?(?:金额)?|实际(?:支付|付款|扣款|扣费)(?:金额)?|扣费金额|扣款金额|消费金额|支出金额|收款金额|入账金额|到账金额|退款金额|转入金额|收入金额|amount paid)"#
    private static let priceLabel = #"(?i:支付金额|付款金额|交易金额|订单金额|应付金额|账单金额|合计|总计|total)"#
    private static let debit = #"支付成功|付款成功|扣费成功|扣款成功|已扣费|已扣款|通过.{0,12}扣款"#
    private static let credit = #"收款成功|已收款|已存入零钱|转入零钱|退款到账|退款成功|到账成功|收到转账"#
    private static let action = "(?:\(debit)|\(credit))"
    private static let currency = #"(?i:CN¥|¥|￥|CNY|RMB|人民币)"#
    private static let excludedFields: NSRegularExpression = {
        let prices = #"余额(?!宝|\h*(?:扣款|支付|付款))|优惠(?:金额)?|立减|折扣|原价|手续费|红包抵扣|(?:会员)?积分(?:抵扣|奖励)?"#
        let details = #"卡号末四位|卡号尾号|订单号|订单编号|交易单号|流水号|商户单号|乘车路线|路线|车次|班次|座位号|取餐号|排队号|桌号|版本(?:号)?|(?i:\bversion\b)"#
        let separator = #"\h*[:：]?\h*(?:\R\h*)?"#
        let value = "[-+]?\\h*(?:\(currency)\\s*)?[-+]?\\h*[0-9][0-9.,]*(?:\\h*[元折%])?"
        let fieldText = "(?:(?!\(paid)|\(priceLabel)|\(action))[^\\r\\n])*"
        // A numeric discount can share its line with the actual charge. Routes and IDs can contain several numbers.
        return try! NSRegularExpression(pattern: "(?:\(prices))\(separator)(?:\(value)|\(fieldText))|(?:\(details))\(separator)\(fieldText)")
    }()

    private static let amountPatterns: [NSRegularExpression] = {
        let whole = #"(?:[0-9]{1,3}(?:,[0-9]{3})+|[0-9]+)"#
        let end = #"(?![0-9.,/:-]|\h*(?:号|线|站|路|楼|层|栋|室|座|期|次|天|周|月|年|时|分|秒|人|件|份|杯|个|折|%|％|公里|米|(?i:km)|元\h*[/每]))"#
        let number = "(\(whole)" + #"(?:\.[0-9]{1,2})?)"# + end
        let decimal = "(\(whole)" + #"\.[0-9]{2})"# + end
        let labelPrefix = #"\s*[:：]?\s*[-+]?\s*"#
        let optionalCurrency = "(?:\(currency)\\s*)?[-+]?\\h*"
        let ocrY = #"Y(?=\h*[-+]?\h*"# + whole + #"\.[0-9]{2})"#
        let signed = #"(?<![^\s:：])[-+]\h*"#
        let start = #"(?<![a-zA-Z0-9.,/-])(?<![0-9]:)"#
        return [
            "(?:退款金额|到账金额|退回金额)" + labelPrefix + optionalCurrency + number,
            paid + labelPrefix + optionalCurrency + number,
            priceLabel + labelPrefix + optionalCurrency + number,
            action + #"\h*[:：]?\h*[-+]?\h*"# + "(?:(?:\(currency)|\(ocrY))\\s*)?[-+]?\\h*" + number,
            #"[-+]?\h*"# + currency + #"\s*[-+]?\h*"# + number,
            start + #"[-+]?\h*"# + number + #"\h*元(?!\h*[/每])"#,
            #"(?m)^[ \t]*(?:[¥￥Y][ \t]*)?[-+]?[ \t]*"# + decimal + #"[ \t]*$"#,
            signed + "(\(whole)" + #"\.[0-9]{1,2})"# + end,
            start + decimal,
            signed + "(\(whole))" + end
        ].map { try! NSRegularExpression(pattern: $0) }
    }()

    private static func primaryAmount(in text: String, refund: Bool) -> (cents: Int64?, hasPlus: Bool) {
        var payment = excludedFields.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text),
                                                              withTemplate: "\n")
        let formal = #"[零壹贰叁肆伍陆柒捌玖拾佰仟万]+[元圆][整正]"#
        if let match = payment.range(of: formal, options: .regularExpression) {
            let prefix = String(payment[..<match.lowerBound])
            let value = String(payment[match].dropLast(2))
            guard payment.range(of: #"[0-9]"#, options: .regularExpression) == nil,
                  String(payment[match.upperBound...]).range(of: formal, options: .regularExpression) == nil,
                  prefix.range(of: #"(?:实付|交易金额|付款金额|收款金额|退款到账|退款金额|支付金额)\s*:?\s*$"#, options: .regularExpression) != nil,
                  value.range(of: #"^(?:[壹贰叁肆伍陆柒捌玖]?拾[壹贰叁肆伍陆柒捌玖]?|[壹贰叁肆伍陆柒捌玖])$"#, options: .regularExpression) != nil
            else { return (nil, false) }
            let digits = Array("零壹贰叁肆伍陆柒捌玖")
            let parts = value.split(separator: "拾", omittingEmptySubsequences: false)
            let ones = digits.firstIndex(of: parts.last?.first ?? "零") ?? 0
            let tens = parts.count == 2 ? digits.firstIndex(of: parts[0].first ?? "壹") ?? 0 : 0
            payment.replaceSubrange(match, with: "\(tens * 10 + ones)元")
        }
        let range = NSRange(payment.startIndex..., in: payment)
        let hasOriginal = text.range(of: #"原(?:订单|支付|交易|实付)|实付|支付成功|订单金额"#, options: .regularExpression) != nil
        let patterns = refund && hasOriginal ? amountPatterns.prefix(1) : amountPatterns.dropFirst(refund ? 0 : 1)
        for pattern in patterns {
            var amount: Int64?
            var hasPlus = false
            for match in pattern.matches(in: payment, range: range) {
                guard let digits = Range(match.range(at: 1), in: payment),
                      let full = Range(match.range, in: payment) else { continue }
                let clean = payment[digits].replacingOccurrences(of: ",", with: "")
                guard let cents = CalculatorEngine.cents(from: clean[...]), cents > 0,
                      amount == nil || amount == cents else { return (nil, false) }
                amount = cents
                hasPlus = hasPlus || payment[full.lowerBound..<digits.lowerBound].contains("+")
            }
            if let amount { return (amount, hasPlus) }
        }
        return (nil, false)
    }

    static func parseQuickLogText(_ raw: String) -> QuickLogParseResult {
        let text = raw.precomposedStringWithCompatibilityMapping.replacingOccurrences(of: "−", with: "-")
        let failed = #"(?:支付|付款|交易|订单|扣款|收款|退款|转账)(?:状态)?:?(?:已)?(?:失败|取消|关闭|撤销|处理中|待确认|未成功)|(?:已|状态:)(?:取消|关闭|撤销|失败)|待(?:支付|付款|收款|入账)|等待(?:支付|付款|收款)|未(?:支付|付款|到账)|退款中|申请退款|退款申请|审核中"#
        let otherCurrency = #"(?i)(?<![a-z])(?:USD|HKD|JPY|EUR|GBP|SGD|AUD|CAD|TWD|KRW|THB|MYR|INR|CHF|NZD|PHP|IDR|VND|MOP)(?![a-z])|[$€£₩₹฿]|美元|美金|港[元币]|日[元圆]|欧元|英镑|新台币|新加坡元|新币|新加坡币|韩元|泰铢|澳元|加元|马币|令吉"#
        let unsupported = text.filter { !$0.isWhitespace }.range(of: failed, options: .regularExpression) != nil
            || text.range(of: #"(?i)\b(?:failed|declined|cancelled|canceled|pending|reversed|unpaid|unsuccessful|processing)\b"#, options: .regularExpression) != nil
            || text.range(of: otherCurrency, options: .regularExpression) != nil
        let refund = text.range(of: "退款成功|已退款|退款到账|原路退回|退款金额", options: .regularExpression) != nil
        let amount = primaryAmount(in: text, refund: refund)
        let expense = debit + #"|扣费凭证|微信代扣|免密支付|实付|应付金额|扣费项目|支出金额|向.+付款"#
        let income = credit + #"|二维码收款|对方已转账|来自.+的转账|收款到账|到账通知|原路退回|收到红包|领取了.+红包|红包已存入|工资发放|薪资发放|代发工资|报销到账|奖金发放|分红到账|收益到账|收款金额|入账金额|到账金额|转入金额|收入金额"#
        let isIncome = refund || text.range(of: expense, options: .regularExpression) == nil
            && (amount.hasPlus || text.range(of: income, options: .regularExpression) != nil)
        let type: BuckMeTxType = isIncome ? .income : .expense

        let merchantLabel = #"(?i:收款商户|扣费商户|消费商户|扣费项目|商户(?!单号)(?:全称|名称|简称)?|商家(?:名称)?|服务商|门店(?:名称)?|收款[方人]|交易对方|对方名称|商品(?:名称|说明)?|merchant)"#
        let explicit = text.range(of: merchantLabel + #"\s*[:：]?\s*"#, options: .regularExpression)
            .map { String(text[$0.upperBound...].prefix(while: { !$0.isNewline })) }
        func candidates(in input: String) -> [String] {
            let separators = [
                #"(?i:微信支付分|微信支付|微信收款|支付宝(?:支付)?|apple\s*pay|wechat\s*pay|alipay|财付通|支付成功|付款成功|扣费成功|扣款成功|交易成功|交易详情|账单详情|扣费凭证|交易完成|已完成)"#,
                #"(?:支付方式|付款方式|扣费方式|付款账户|交易时间|支付时间|扣费时间|下单时间|商户单号|订单号|交易单号|订单编号|流水号|银行卡|付款卡号|卡号末四位|当前状态|余额|优惠)[^\r\n]*"#,
                paid, priceLabel, action, merchantLabel, #"交易说明"#,
                #"(?<![0-9])(?:[0-9]{4}[-/.年][0-9]{1,2}[-/.月][0-9]{1,2}日?|[0-9]{1,2}:[0-9]{2}(?::[0-9]{2})?)(?![0-9])"#,
                #"(?i:[-+]?\s*(?:CN¥|¥|￥|CNY|RMB|人民币)\s*[-+]?\s*[0-9][0-9.,]*|[-+]\s*[0-9][0-9.,]*|[0-9][0-9.,]*\s*元|[0-9]+\.[0-9]{1,2})"#
            ]
            let split = input.replacingOccurrences(of: separators.joined(separator: "|"), with: "\n",
                                                  options: .regularExpression)
            let edges = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ":：|·,，-"))
            return split.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: edges) }
                .filter { !$0.isEmpty && $0.rangeOfCharacter(from: .letters) != nil }
        }
        func categoryByRules(for candidate: String) -> String? {
            let lower = candidate.lowercased()
            if isIncome { return refund ? "refund" : incomeWords.first { $0.1.contains(where: lower.contains) }?.0 }
            // A specific service such as 京东快递 takes precedence over its marketplace.
            var best: (String, Int)?
            for (id, words) in categoryWords {
                for word in words where word.count > (best?.1 ?? 0) && lower.contains(word) {
                    if word == "tea", lower.range(of: #"(?<![a-z])tea(?![a-z])"#, options: .regularExpression) == nil { continue }
                    best = (id, word.count)
                }
            }
            return best?.0
        }
        let choices = candidates(in: text)
        let merchant = explicit.flatMap { candidates(in: $0).first }
            ?? choices.first(where: { MerchantCategoryMemory.lookup(merchant: $0, rawText: "", type: type) != nil })
            ?? choices.first(where: { categoryByRules(for: $0) != nil })
            ?? choices.first ?? ""
        let fallback = isIncome ? "other_income" : "other_expense"
        let byRules = isIncome ? categoryByRules(for: text) : (categoryByRules(for: merchant) ?? categoryByRules(for: text))
        let category = MerchantCategoryMemory.lookup(merchant: merchant, rawText: text, type: type) ?? byRules ?? fallback
        let uncertain = amount.cents == nil || category == "other_expense" || category == "other_income"
        let needsAI = !unsupported && uncertain && text.rangeOfCharacter(from: .alphanumerics) != nil
        return QuickLogParseResult(amountCents: unsupported ? nil : amount.cents, categoryId: category, merchant: merchant,
                                   type: type, needsAI: needsAI, unsupported: unsupported)
    }

    static func exportCSV(transactions: [BuckMeTransaction], categories: [BuckMeCategory]) -> String {
        let names = Dictionary(categories.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        var lines = ["id,type,amount_cents,category_id,category_name,note,source,occurred_at,updated_at,deleted_at"]
        for row in transactions where row.deletedAt == nil {
            let fields = [row.id, row.typeRaw, String(row.amountCents), row.categoryId, names[row.categoryId] ?? "",
                          row.note, row.sourceRaw, SyncWire.timestamp(row.occurredAt), SyncWire.timestamp(row.updatedAt),
                          row.deletedAt.map(SyncWire.timestamp) ?? ""]
            lines.append(fields.map { "\"" + LedgerCSVExporter.plainText($0).replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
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
                                    macFundCents: Int64, vaultGoalCents: Int64 = 2_500_000,
                                    vaultGoalName: String = "储备金库", cycleStartDay: Int = 1, mood: BuckMeMood) {
        let changed = BuckMeWidgetSnapshot(todayExpenseCents: todayExpenseCents, monthExpenseCents: monthExpenseCents,
                             budgetCents: budgetCents, macFundCents: macFundCents,
                             vaultGoalCents: vaultGoalCents, vaultGoalName: vaultGoalName,
                             cycleStartDay: cycleStartDay, moodRaw: mood.rawValue, updatedAt: .now).saveShared()
        if changed { WidgetCenter.shared.reloadAllTimelines() }
    }
}

enum LedgerCSVExporter {
    static func export(transactions: [BuckMeTransaction], categories: [BuckMeCategory],
                       timeZone: TimeZone = .current) -> String {
        let names = Dictionary(categories.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.timeZone = timeZone
        stamp.dateFormat = "yyyy-MM-dd','HH:mm:ss" // The comma separates the date and time columns.
        let rows = transactions.filter { $0.deletedAt == nil }.sorted {
            ($0.occurredAt, $0.id) > ($1.occurredAt, $1.id)
        }
        var lines = ["\u{FEFF}日期,时间,类型,分类,金额(元),备注,来源"]
        for row in rows {
            let label: String
            let sign: String
            switch BuckMeTxType(rawValue: row.typeRaw) {
            case .expense: (label, sign) = ("支出", "-")
            case .income: (label, sign) = ("收入", "+")
            case .vaultIn: (label, sign) = ("金库存入", "-")
            case .vaultOut: (label, sign) = ("金库取出", "+")
            case nil: (label, sign) = (row.typeRaw, row.amountCents < 0 ? "-" : "")
            }
            let cents = row.amountCents.magnitude
            let amount = sign + String(format: "%llu.%02llu", cents / 100, cents % 100)
            let fields = [plainText(label), plainText(names[row.categoryId] ?? row.categoryId), amount,
                          plainText(row.note), plainText(row.sourceRaw)]
            lines.append(stamp.string(from: row.occurredAt) + "," + fields.map(escape).joined(separator: ","))
        }
        return lines.joined(separator: "\r\n") + "\r\n"
    }

    static func plainText(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
        guard let first = trimmed.first, "=+-@＝＋－＠".contains(first) else { return value }
        return "'" + value
    }

    private static func escape(_ field: String) -> String {
        guard field.rangeOfCharacter(from: CharacterSet(charactersIn: ",\"\r\n")) != nil else { return field }
        return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
