import Foundation

struct BuckMeWidgetSnapshot: Codable {
    var todayExpenseCents: Int64
    var monthExpenseCents: Int64
    var budgetCents: Int64
    var macFundCents: Int64
    var moodRaw: String
    var updatedAt: Date

    private static let suite = "group.com.ballking666.buckme"
    private static let key = "buckme.widget.snapshot"
    private static var defaults: UserDefaults {
        guard FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: suite) != nil,
              let shared = UserDefaults(suiteName: suite) else { return .standard }
        return shared
    }

    func saveShared() {
        if let data = try? JSONEncoder().encode(self) { Self.defaults.set(data, forKey: Self.key) }
    }

    static func loadShared() -> BuckMeWidgetSnapshot {
        if let data = defaults.data(forKey: key),
           let saved = try? JSONDecoder().decode(Self.self, from: data) { return saved }
        return Self(todayExpenseCents: 0, monthExpenseCents: 0, budgetCents: 300_000,
                    macFundCents: 0, moodRaw: "hopeful", updatedAt: .distantPast)
    }
}
