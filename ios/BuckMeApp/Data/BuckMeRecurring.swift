import Combine
import Foundation
import SwiftData

enum RecurringCadence: Codable, Equatable, Hashable {
    case monthly(day: Int)
    case weekly(weekday: Int)

    var clamped: Self {
        switch self {
        case .monthly(let day): return .monthly(day: min(31, max(1, day)))
        case .weekly(let weekday): return .weekly(weekday: min(7, max(1, weekday)))
        }
    }
}

struct RecurringRule: Codable, Identifiable, Equatable {
    var id = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16))
    var title: String
    var typeRaw: String
    var amountCents: Int64
    var categoryId: String
    var cadence: RecurringCadence
    var startDate: Date
    var isEnabled = true
    var lastAppliedKey: String?
}

enum RecurringEngine {
    static func skipPastOccurrences(_ rule: inout RecurringRule, now: Date, calendar: Calendar) {
        let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: now))!
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let parts = gregorian.dateComponents([.year, .month, .day], from: yesterday)
        let key = String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
        rule.lastAppliedKey = max(key, rule.lastAppliedKey ?? "")
    }

    static func dueOccurrences(for rule: RecurringRule, upTo now: Date,
                               calendar: Calendar = .current) -> [(key: String, date: Date)] {
        guard rule.isEnabled else { return [] }
        let today = calendar.startOfDay(for: now)
        let oldest = calendar.date(byAdding: .day, value: -89, to: today)!
        var day = max(calendar.startOfDay(for: oldest), calendar.startOfDay(for: rule.startDate))
        let cadence = rule.cadence.clamped
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        var occurrences: [(key: String, date: Date)] = []
        while day <= today {
            let due: Bool
            switch cadence {
            case .monthly(let target):
                let lastDay = calendar.range(of: .day, in: .month, for: day)!.upperBound - 1
                due = calendar.component(.day, from: day) == min(target, lastDay)
            case .weekly(let weekday):
                due = calendar.component(.weekday, from: day) == weekday
            }
            if due {
                let parts = gregorian.dateComponents([.year, .month, .day], from: day)
                let key = String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
                if key > (rule.lastAppliedKey ?? "") { occurrences.append((key, day)) }
            }
            day = calendar.dateInterval(of: .day, for: day)!.end
        }
        return occurrences
    }

    static func transactionID(ruleID: String, dateKey: String) -> String { "rec-\(ruleID)-\(dateKey)" }

    @MainActor
    static func applyDueRules(rules: inout [RecurringRule], in context: ModelContext, now: Date = .now,
                              calendar: Calendar = .current, onFailure: ((Error) -> Void)? = nil) -> Int {
        let due = rules.map { dueOccurrences(for: $0, upTo: now, calendar: calendar) }
        guard due.contains(where: { !$0.isEmpty }) else { return 0 }
        let rows: [BuckMeTransaction]
        do {
            let pending = zip(rules, due).flatMap { rule, dates in
                dates.map { transactionID(ruleID: rule.id, dateKey: $0.key) }
            }
            rows = try context.fetch(FetchDescriptor<BuckMeTransaction>(predicate: #Predicate { pending.contains($0.id) }))
        } catch { onFailure?(error); return 0 }
        // Tombstones reserve their IDs just like live entries.
        var ids = Set(rows.map(\.id))
        var count = 0
        for (index, occurrences) in due.enumerated() {
            let rule = rules[index]
            for occurrence in occurrences {
                let id = transactionID(ruleID: rule.id, dateKey: occurrence.key)
                guard ids.insert(id).inserted else { continue }
                let row = BuckMeTransaction(id: id, typeRaw: rule.typeRaw, amountCents: rule.amountCents,
                                            categoryId: rule.categoryId, note: rule.title, sourceRaw: "manual",
                                            occurredAt: occurrence.date, updatedAt: occurrence.date)
                context.insert(row)
                count += 1
            }
        }
        if count > 0 {
            do { try LedgerBook.save(context) } catch { onFailure?(error); return 0 }
        }
        for (index, occurrences) in due.enumerated() {
            if let last = occurrences.last { rules[index].lastAppliedKey = last.key }
        }
        return count
    }
}

@MainActor
final class RecurringStore: ObservableObject {
    static let shared = RecurringStore()
    private static let key = "buckme.recurring.rules.v1"
    @Published private(set) var lastError: String?
    @Published private(set) var rules: [RecurringRule] {
        didSet {
            if let data = try? JSONEncoder().encode(rules) { defaults.set(data, forKey: Self.key) }
        }
    }
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        rules = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([RecurringRule].self, from: $0) } ?? []
    }

    func add(_ rule: RecurringRule) {
        guard !rules.contains(where: { $0.id == rule.id }) else { return }
        var newRule = rule
        newRule.cadence = rule.cadence.clamped
        rules.append(newRule)
    }

    func update(_ rule: RecurringRule, now: Date = .now, calendar: Calendar = .current) {
        guard let index = rules.firstIndex(where: { $0.id == rule.id }) else { return }
        var edited = rule
        edited.cadence = rule.cadence.clamped
        edited.lastAppliedKey = rules[index].lastAppliedKey
        let old = rules[index]
        if old.amountCents != edited.amountCents || old.cadence != edited.cadence
            || old.typeRaw != edited.typeRaw || old.startDate != edited.startDate || old.categoryId != edited.categoryId {
            RecurringEngine.skipPastOccurrences(&edited, now: now, calendar: calendar)
        }
        rules[index] = edited
    }

    func toggle(_ id: String, includeMissed: Bool = false, now: Date = .now, calendar: Calendar = .current) {
        guard let index = rules.firstIndex(where: { $0.id == id }) else { return }
        var updated = rules[index]
        updated.isEnabled.toggle()
        if updated.isEnabled && !includeMissed {
            RecurringEngine.skipPastOccurrences(&updated, now: now, calendar: calendar)
        }
        rules[index] = updated
    }

    func restore(_ restored: [RecurringRule]) { rules = restored }

    func delete(_ id: String) { rules.removeAll { $0.id == id } }

    func applyDue(in context: ModelContext) -> Int {
        var updated = rules
        lastError = nil
        let count = RecurringEngine.applyDueRules(rules: &updated, in: context) { _ in
            self.lastError = "固定账未能保存，下次打开时将重试。"
        }
        if rules != updated { rules = updated }
        return count
    }
}
