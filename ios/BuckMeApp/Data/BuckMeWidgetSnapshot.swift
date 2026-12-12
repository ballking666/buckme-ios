import Foundation

struct SafeToSpendSummary: Equatable {
    let remainingBudgetCents: Int64
    let daysRemaining: Int
    let totalDaysInCycle: Int
    let daysElapsed: Int
    let dailySafeCents: Int64
    let timeProgress: Double
    let budgetProgress: Double
    let pacingLabel: String
    let isAheadOfPace: Bool
}

// Both the app and the widget compile this file. App-only ledger operations extend this type.
enum BuckMeLedgerService {
    static func safeToSpend(monthExpenseCents: Int64, budgetCents: Int64, now: Date = .now,
                            cycleStartDay: Int = 1, calendar: Calendar = .current) -> SafeToSpendSummary {
        let cycle = BillingCycle.interval(containing: now, startDay: cycleStartDay, calendar: calendar)
        let days = BillingCycle.days(in: cycle, calendar: calendar)
        let total = max(1, days.count)
        let today = calendar.startOfDay(for: now)
        let elapsed = min(total, max(1, days.prefix { $0 <= today }.count))
        let remainingDays = max(1, total - elapsed + 1)
        let timeProgress = Double(elapsed) / Double(total)
        let remaining = budgetCents > 0 ? budgetCents - monthExpenseCents : 0
        let progress = budgetCents > 0 ? Double(max(0, monthExpenseCents)) / Double(budgetCents) : 0
        let ahead = remaining < 0 || progress > timeProgress + 0.12
        let label: String
        if budgetCents <= 0 { label = "未设预算" }
        else if remaining < 0 { label = "已超预算" }
        else if ahead { label = "花销偏快" }
        else { label = "节奏稳健" }
        return SafeToSpendSummary(remainingBudgetCents: remaining, daysRemaining: remainingDays,
                                  totalDaysInCycle: total, daysElapsed: elapsed,
                                  dailySafeCents: max(0, remaining) / Int64(remainingDays),
                                  timeProgress: timeProgress, budgetProgress: progress,
                                  pacingLabel: label, isAheadOfPace: ahead)
    }
}

struct BuckMeWidgetSnapshot: Codable, Equatable {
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
    private static let hiddenKey = "buckme.widget.hideAmounts"
    private static var defaults: UserDefaults? {
        guard FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: suite) != nil,
              let shared = UserDefaults(suiteName: suite) else { return nil }
        return shared
    }

    static var hasSharedContainer: Bool { defaults != nil }
    static var sharedPrivacy: Bool? { defaults?.object(forKey: hiddenKey) as? Bool }
    static var sharedIsPrivate: Bool { sharedPrivacy ?? true }

    @discardableResult
    static func setSharedPrivacy(_ hidden: Bool) -> Bool {
        guard let store = defaults else { return false }
        let changed = (store.object(forKey: hiddenKey) as? Bool) != hidden
        store.set(hidden, forKey: hiddenKey)
        if hidden { store.removeObject(forKey: key) }
        return changed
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
        monthExpense(on: date, calendar: .current)
    }

    private func monthExpense(on date: Date, calendar: Calendar) -> Int64 {
        let cycle = BillingCycle.interval(containing: date, startDay: cycleStartDay, calendar: calendar)
        return BillingCycle.contains(updatedAt, in: cycle) ? monthExpenseCents : 0
    }

    func safeToSpend(on date: Date, calendar: Calendar = .current) -> SafeToSpendSummary {
        BuckMeLedgerService.safeToSpend(monthExpenseCents: monthExpense(on: date, calendar: calendar),
                                        budgetCents: budgetCents, now: date,
                                        cycleStartDay: cycleStartDay, calendar: calendar)
    }

    func hasSameContent(as previous: Self, calendar: Calendar = .current) -> Bool {
        guard calendar.isDate(updatedAt, inSameDayAs: previous.updatedAt) else { return false }
        var copy = previous
        copy.updatedAt = updatedAt
        return self == copy
    }

    @discardableResult
    func saveShared() -> Bool {
        guard let store = Self.defaults, !Self.sharedIsPrivate, !hasSameContent(as: Self.loadShared()),
              let data = try? JSONEncoder().encode(self) else { return false }
        store.set(data, forKey: Self.key)
        return true
    }

    static func loadShared() -> BuckMeWidgetSnapshot {
        if !sharedIsPrivate, let data = defaults?.data(forKey: key),
           let saved = try? JSONDecoder().decode(Self.self, from: data) { return saved }
        return Self(todayExpenseCents: 0, monthExpenseCents: 0, budgetCents: 300_000,
                    macFundCents: 0, vaultGoalCents: 2_500_000, vaultGoalName: "储备金库",
                    moodRaw: "hopeful", updatedAt: .distantPast)
    }
}
