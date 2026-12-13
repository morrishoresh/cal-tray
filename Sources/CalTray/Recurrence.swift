import EventKit

/// A reminder's repeat rule, copied out of EKRecurrenceRule, used to project the occurrences after the
/// current one: EventKit keeps a repeating reminder as one item with only its current due date.
struct Recurrence {
    enum Frequency { case daily, weekly, monthly, yearly }

    let frequency: Frequency
    let interval: Int
    /// Weekday (1 = Sunday … 7 = Saturday) and, for monthly and yearly rules, its week in the month
    /// (1…5 from the start, -1…-5 from the end, 0 for every week).
    let weekdays: [(weekday: Int, week: Int)]
    /// Days of the month, negative counting from the end.
    let monthDays: [Int]
    let months: [Int]
    let end: Date?

    init?(_ rule: EKRecurrenceRule) {
        switch rule.frequency {
        case .daily: frequency = .daily
        case .weekly: frequency = .weekly
        case .monthly: frequency = .monthly
        case .yearly: frequency = .yearly
        @unknown default: return nil
        }
        interval = max(rule.interval, 1)
        weekdays = (rule.daysOfTheWeek ?? []).map { ($0.dayOfTheWeek.rawValue, $0.weekNumber) }
        monthDays = (rule.daysOfTheMonth ?? []).map(\.intValue)
        months = (rule.monthsOfTheYear ?? []).map(\.intValue)
        // An occurrence count counts from the first occurrence, which EventKit no longer reports, so only
        // an end date limits the projection.
        end = rule.recurrenceEnd?.endDate
    }

    /// Whether the rule, anchored at the reminder's current due date, has an occurrence on `day`.
    func matches(_ day: Date, anchor: Date, calendar: Calendar = .current) -> Bool {
        let anchorDay = calendar.startOfDay(for: anchor)
        guard day >= anchorDay else { return false }
        if let end, day > end { return false }
        let weekday = calendar.component(.weekday, from: day)
        switch frequency {
        case .daily:
            let days = calendar.dateComponents([.day], from: anchorDay, to: day).day ?? 0
            return days % interval == 0 && (weekdays.isEmpty || weekdays.contains { $0.weekday == weekday })
        case .weekly:
            guard let anchorWeek = calendar.dateInterval(of: .weekOfYear, for: anchorDay)?.start,
                  let dayWeek = calendar.dateInterval(of: .weekOfYear, for: day)?.start else { return false }
            let weeks = (calendar.dateComponents([.day], from: anchorWeek, to: dayWeek).day ?? 0) / 7
            guard weeks % interval == 0 else { return false }
            return weekdays.isEmpty ? weekday == calendar.component(.weekday, from: anchorDay)
                : weekdays.contains { $0.weekday == weekday }
        case .monthly:
            guard monthsBetween(anchorDay, day, calendar) % interval == 0 else { return false }
            return matchesDayInMonth(day, anchorDay, calendar)
        case .yearly:
            let years = calendar.component(.year, from: day) - calendar.component(.year, from: anchorDay)
            guard years % interval == 0 else { return false }
            let month = calendar.component(.month, from: day)
            guard months.isEmpty ? month == calendar.component(.month, from: anchorDay) : months.contains(month) else { return false }
            return matchesDayInMonth(day, anchorDay, calendar)
        }
    }

    private func monthsBetween(_ from: Date, _ to: Date, _ calendar: Calendar) -> Int {
        let a = calendar.dateComponents([.year, .month], from: from)
        let b = calendar.dateComponents([.year, .month], from: to)
        return (b.year! - a.year!) * 12 + (b.month! - a.month!)
    }

    private func matchesDayInMonth(_ day: Date, _ anchorDay: Date, _ calendar: Calendar) -> Bool {
        let dayOfMonth = calendar.component(.day, from: day)
        let length = calendar.range(of: .day, in: .month, for: day)!.count
        if !monthDays.isEmpty {
            return monthDays.contains { $0 > 0 ? $0 == dayOfMonth : length + $0 + 1 == dayOfMonth }
        }
        if !weekdays.isEmpty {
            let weekday = calendar.component(.weekday, from: day)
            return weekdays.contains { rule in
                guard rule.weekday == weekday else { return false }
                if rule.week > 0 { return (dayOfMonth - 1) / 7 + 1 == rule.week }
                if rule.week < 0 { return (length - dayOfMonth) / 7 + 1 == -rule.week }
                return true
            }
        }
        return dayOfMonth == calendar.component(.day, from: anchorDay)
    }
}
