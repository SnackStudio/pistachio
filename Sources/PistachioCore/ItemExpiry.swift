import Foundation

/// The day an item's value expires, entered by hand: the last day the issuing service accepts it, as `YYYY-MM-DD`.
/// A day with no time or zone, so it reads the same on every Mac the item syncs to. It belongs to the value: a new
/// value clears it, and restoring an earlier value brings that value's date back. It's information only: an item past
/// its date is still released like any other.
public enum ItemExpiry {
    /// The day as stored; an empty string (which clears it) stays empty. Nil when it isn't a real day.
    public static func normalize(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return "" }
        return date(t).map { string($0) }
    }

    public static func problem(_ text: String?) -> String? {
        guard let text, normalize(text) == nil else { return nil }
        return "the expiry date must be a day written YYYY-MM-DD, such as 2027-01-31 (\"\" clears it)"
    }

    /// Noon on that day in `zone`, for a date picker or a formatted date. Nil unless it's exactly `YYYY-MM-DD`, from 2000.
    public static func date(_ day: String, in zone: TimeZone = .current) -> Date? {
        let parts = day.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.map(\.count) == [4, 2, 2], parts.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]), y >= 2000 else { return nil }
        let calendar = calendar(zone)
        let c = DateComponents(calendar: calendar, timeZone: zone, year: y, month: m, day: d, hour: 12)
        return c.isValidDate(in: calendar) ? calendar.date(from: c) : nil
    }

    public static func string(_ date: Date, in zone: TimeZone = .current) -> String {
        let c = calendar(zone).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    /// Whole days from today to that day: 0 on the day itself, negative once it has passed.
    public static func daysLeft(_ day: String, now: Date = Date(), in zone: TimeZone = .current) -> Int? {
        guard let end = date(day, in: zone), let today = date(string(now, in: zone), in: zone) else { return nil }
        return calendar(zone).dateComponents([.day], from: today, to: end).day
    }

    /// "Expired yesterday", "Expires today", "Expires in 12 days".
    public static func summary(_ day: String, now: Date = Date(), in zone: TimeZone = .current) -> String? {
        guard let left = daysLeft(day, now: now, in: zone) else { return nil }
        switch left {
        case ..<(-1): return "Expired \(-left) days ago"
        case -1: return "Expired yesterday"
        case 0: return "Expires today"
        case 1: return "Expires tomorrow"
        default: return "Expires in \(left) days"
        }
    }

    /// Always Gregorian, whatever calendar the Mac is set to.
    private static func calendar(_ zone: TimeZone) -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = zone
        return c
    }
}
