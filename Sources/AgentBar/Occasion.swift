import Foundation

/// What day it is, where that is worth something.
enum Occasion: CaseIterable {
    case christmas, newYear, halloween, monthBegins, weekend
    /// The evening before it.
    case weekendNears

    static func on(_ date: Date, _ c: Calendar = .current) -> Set<Occasion> {
        let d = c.dateComponents([.month, .day, .hour], from: date), m = d.month ?? 0, day = d.day ?? 0, h = d.hour ?? 0
        var out: Set<Occasion> = []
        if m == 12, (24 ... 26).contains(day) { out.insert(.christmas) }
        if (m == 12 && day == 31 && h >= 17) || (m == 1 && day == 1) { out.insert(.newYear) }
        if m == 10, day == 31 { out.insert(.halloween) }
        if day == 1 { out.insert(.monthBegins) }
        if c.isDateInWeekend(date) { out.insert(.weekend) }
        else if h >= 16, let next = c.date(byAdding: .day, value: 1, to: date), c.isDateInWeekend(next) { out.insert(.weekendNears) }
        return out
    }
}
