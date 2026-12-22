import Foundation

/// Turns a task's wall-clock time ("2027-03-26", 09:00, Asia/Jerusalem) into a real moment and back.
///
/// Tasks are stored as a day, minutes on that day's clock, and a time zone. Converting with calendar math,
/// never "midnight + N × 60 seconds", keeps 09:00 at 09:00 on the days the clocks change.
public enum WallClock {
    public static let defaultZoneID = "Asia/Jerusalem"

    public static func calendar(_ zoneID: String = defaultZoneID) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zoneID) ?? .current
        return calendar
    }

    /// "yyyy-MM-dd" of the day `date` falls on, in that zone.
    public static func key(for date: Date, zoneID: String = defaultZoneID) -> String {
        let c = calendar(zoneID).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// Midnight at the start of that day, in that zone.
    public static func dayStart(_ key: String, zoneID: String = defaultZoneID) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar(zoneID).date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    /// The moment the clock shows `minute` on that day. Minutes past midnight roll into the next day.
    /// A time that doesn't exist (skipped when clocks go forward) moves forward to the first real time after it.
    public static func date(dayKey: String, minute: Minute, zoneID: String = defaultZoneID) -> Date? {
        let cal = calendar(zoneID)
        guard let start = dayStart(dayKey, zoneID: zoneID) else { return nil }
        let dayOffset = Int((Double(minute) / 1440).rounded(.down))
        let inDay = minute - dayOffset * 1440
        guard let day = cal.date(byAdding: .day, value: dayOffset, to: start) else { return nil }
        var c = cal.dateComponents([.year, .month, .day], from: day)
        c.hour = inDay / 60
        c.minute = inDay % 60
        return cal.nextDate(after: day.addingTimeInterval(-1), matching: c, matchingPolicy: .nextTimePreservingSmallerComponents,
                            repeatedTimePolicy: .first, direction: .forward)
    }

    /// Minutes since midnight shown on the clock at `date`, in that zone.
    public static func minute(of date: Date, zoneID: String = defaultZoneID) -> Minute {
        let c = calendar(zoneID).dateComponents([.hour, .minute], from: date)
        return (c.hour ?? 0) * 60 + (c.minute ?? 0)
    }

    /// The day `days` after `key`.
    public static func key(_ key: String, plusDays days: Int, zoneID: String = defaultZoneID) -> String? {
        let cal = calendar(zoneID)
        guard let start = dayStart(key, zoneID: zoneID),
              let next = cal.date(byAdding: .day, value: days, to: start) else { return nil }
        return self.key(for: next, zoneID: zoneID)
    }
}
