import Foundation

struct BuckMeWidgetSnapshot: Codable {
    var todayExpenseCents: Int64
    var monthExpenseCents: Int64
    var budgetCents: Int64
    var macFundCents: Int64
    var vaultGoalCents: Int64 = 2_500_000
    var vaultGoalName: String = "储备金库"
    var cycleStartDay: Int = 1
    var moodRaw: String
    var updatedAt: Date

    private static let suite = "group.com.ballking666.buckme"
    private static let key = "buckme.widget.snapshot"
    private static var defaults: UserDefaults {
        guard FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: suite) != nil,
              let shared = UserDefaults(suiteName: suite) else { return .standard }
        return shared
    }

    init(todayExpenseCents: Int64, monthExpenseCents: Int64, budgetCents: Int64,
         macFundCents: Int64, vaultGoalCents: Int64 = 2_500_000, vaultGoalName: String = "储备金库",
         cycleStartDay: Int = 1, moodRaw: String, updatedAt: Date) {
        self.todayExpenseCents = todayExpenseCents
        self.monthExpenseCents = monthExpenseCents
        self.budgetCents = budgetCents
        self.macFundCents = macFundCents
        self.vaultGoalCents = max(10_000, vaultGoalCents)
        let trimmed = vaultGoalName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.vaultGoalName = trimmed.isEmpty ? "储备金库" : trimmed
        self.cycleStartDay = BillingCycle.clampedStartDay(cycleStartDay)
        self.moodRaw = moodRaw
        self.updatedAt = updatedAt
    }

    enum CodingKeys: String, CodingKey {
        case todayExpenseCents, monthExpenseCents, budgetCents, macFundCents
        case vaultGoalCents, vaultGoalName, cycleStartDay, moodRaw, updatedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        todayExpenseCents = try c.decode(Int64.self, forKey: .todayExpenseCents)
        monthExpenseCents = try c.decode(Int64.self, forKey: .monthExpenseCents)
        budgetCents = try c.decode(Int64.self, forKey: .budgetCents)
        macFundCents = try c.decode(Int64.self, forKey: .macFundCents)
        vaultGoalCents = max(10_000, (try? c.decodeIfPresent(Int64.self, forKey: .vaultGoalCents)) ?? 2_500_000)
        let decodedName = (try? c.decodeIfPresent(String.self, forKey: .vaultGoalName)) ?? "储备金库"
        let trimmed = decodedName.trimmingCharacters(in: .whitespacesAndNewlines)
        vaultGoalName = trimmed.isEmpty ? "储备金库" : trimmed
        cycleStartDay = BillingCycle.clampedStartDay(try c.decodeIfPresent(Int.self, forKey: .cycleStartDay) ?? 1)
        moodRaw = try c.decode(String.self, forKey: .moodRaw)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
    }

    func monthExpense(on date: Date) -> Int64 {
        let cycle = BillingCycle.interval(containing: date, startDay: cycleStartDay)
        return BillingCycle.contains(updatedAt, in: cycle) ? monthExpenseCents : 0
    }

    func saveShared() {
        if let data = try? JSONEncoder().encode(self) { Self.defaults.set(data, forKey: Self.key) }
    }

    static func loadShared() -> BuckMeWidgetSnapshot {
        if let data = defaults.data(forKey: key),
           let saved = try? JSONDecoder().decode(Self.self, from: data) { return saved }
        return Self(todayExpenseCents: 0, monthExpenseCents: 0, budgetCents: 300_000,
                    macFundCents: 0, vaultGoalCents: 2_500_000, vaultGoalName: "储备金库",
                    moodRaw: "hopeful", updatedAt: .distantPast)
    }
}
