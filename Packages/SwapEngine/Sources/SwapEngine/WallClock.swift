import Foundation
import os

/// Turns a task's wall-clock time ("2027-03-26", 09:00, Asia/Jerusalem) into a real moment and back.
///
/// Tasks are stored as a day, minutes on that day's clock, and a time zone. Converting with calendar math,
/// never "midnight + N × 60 seconds", keeps 09:00 at 09:00 on the days the clocks change.
public enum WallClock {
    public static let defaultZoneID = "Asia/Jerusalem"

    /// Making a calendar and finding midnight are slow, and the same few are needed thousands of times.
    private struct Cache: Sendable {
        var calendars: [String: Calendar] = [:]
        var dayStarts: [String: [String: Date]] = [:]
    }
    private static let cache = OSAllocatedUnfairLock(initialState: Cache())

    public static func calendar(_ zoneID: String = defaultZoneID) -> Calendar {
        if let known = cache.withLock({ $0.calendars[zoneID] }) { return known }
        var calendar = Calendar(identifier: .gregorian)
        guard let zone = TimeZone(identifier: zoneID) else {
            calendar.timeZone = .current   // not kept: the iPhone's own zone can change
            return calendar
        }
        calendar.timeZone = zone
        cache.withLock { [calendar] in $0.calendars[zoneID] = calendar }
        return calendar
    }

    /// "yyyy-MM-dd" of the day `date` falls on, in that zone.
    public static func key(for date: Date, zoneID: String = defaultZoneID) -> String {
        let c = calendar(zoneID).dateComponents([.year, .month, .day], from: date)
        func padded(_ value: Int?, _ length: Int) -> String {
            let text = String(value ?? 0)
            return String(repeating: "0", count: max(0, length - text.count)) + text
        }
        return "\(padded(c.year, 4))-\(padded(c.month, 2))-\(padded(c.day, 2))"
    }

    /// Midnight at the start of that day, in that zone.
    public static func dayStart(_ key: String, zoneID: String = defaultZoneID) -> Date? {
        if let known = cache.withLock({ $0.dayStarts[zoneID]?[key] }) { return known }
        let parts = key.split(separator: "-").compactMap { Int($0) }
        let calendar = calendar(zoneID)
        guard parts.count == 3,
              let start = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) else { return nil }
        cache.withLock { cache in
            guard cache.calendars[zoneID] != nil else { return }
            if cache.dayStarts[zoneID, default: [:]].count > 2000 { cache.dayStarts[zoneID] = [:] }
            cache.dayStarts[zoneID, default: [:]][key] = start
        }
        return start
    }

    /// The moment the clock shows `minute` on that day. Minutes past midnight roll into the next day.
    /// A time that doesn't exist (skipped when clocks go forward) moves forward to the first real time after it.
    public static func date(dayKey: String, minute: Minute, zoneID: String = defaultZoneID) -> Date? {
        let cal = calendar(zoneID)
        guard let start = dayStart(dayKey, zoneID: zoneID) else { return nil }
        // Almost every day: the clock doesn't change between midnight and then, so it is midnight plus the minutes.
        let simple = start.addingTimeInterval(Double(minute) * 60)
        let offset = cal.timeZone.secondsFromGMT(for: start)
        if minute >= 0, cal.timeZone.secondsFromGMT(for: simple) == offset,
           (Int(start.timeIntervalSince1970) + offset) % 86_400 == 0 { return simple }   // the day really starts at 0:00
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
