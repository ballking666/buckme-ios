import Foundation

enum BillingCycle {
    static func clampedStartDay(_ day: Int) -> Int { min(28, max(1, day)) }

    static func interval(containing date: Date, startDay: Int, calendar: Calendar = .current) -> DateInterval {
        let month = calendar.dateInterval(of: .month, for: date)!
        let day = clampedStartDay(startDay)
        guard day != 1 else { return month }

        func boundary(in monthStart: Date) -> Date {
            var parts = calendar.dateComponents([.era, .year, .month], from: monthStart)
            parts.day = day
            return calendar.startOfDay(for: calendar.date(from: parts)!)
        }
        let thisStart = boundary(in: month.start)
        if date >= thisStart {
            return DateInterval(start: thisStart, end: boundary(in: month.end))
        }
        let previousMonth = calendar.date(byAdding: .month, value: -1, to: month.start)!
        return DateInterval(start: boundary(in: previousMonth), end: thisStart)
    }

    static func shift(_ anchor: Date, byCycles delta: Int, startDay: Int, calendar: Calendar = .current) -> Date {
        let start = interval(containing: anchor, startDay: startDay, calendar: calendar).start
        return calendar.startOfDay(for: calendar.date(byAdding: .month, value: delta, to: start)!)
    }

    static func title(for interval: DateInterval, startDay: Int, calendar: Calendar = .current) -> String {
        let start = calendar.dateComponents([.year, .month, .day], from: interval.start)
        if clampedStartDay(startDay) == 1 { return "\(start.year!)年\(start.month!)月" }
        let last = calendar.date(byAdding: .day, value: -1, to: interval.end)!
        let end = calendar.dateComponents([.month, .day], from: last)
        return "\(start.month!)/\(start.day!) – \(end.month!)/\(end.day!)"
    }

    static func days(in interval: DateInterval, calendar: Calendar = .current) -> [Date] {
        var result: [Date] = []
        var day = calendar.startOfDay(for: interval.start)
        while day < interval.end {
            result.append(day)
            day = calendar.dateInterval(of: .day, for: day)!.end
        }
        return result
    }

    static func contains(_ date: Date, in interval: DateInterval) -> Bool {
        date >= interval.start && date < interval.end
    }
}
