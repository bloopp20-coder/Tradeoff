import Foundation

/// Times Tradeoff can offer in a reply ("I'm booked then, how about …?").
///
/// Rules: inside your waking hours but not within 2 hours of sleep, with your buffer around everything busy,
/// not right next to a Critical event, not in the next 2 hours, and within the next 7 days.
public enum ReplyTimes {
    public struct Busy: Sendable, Hashable {
        public var start: Minute
        public var end: Minute
        public var isCritical: Bool
        public init(start: Minute, end: Minute, isCritical: Bool = false) {
            self.start = start; self.end = end; self.isCritical = isCritical
        }
    }

    public struct DayInput: Sendable {
        /// "yyyy-MM-dd".
        public var key: String
        public var busy: [Busy]
        public init(key: String, busy: [Busy]) { self.key = key; self.busy = busy }
    }

    /// A free stretch on one day where a meeting can start and end.
    public struct Window: Sendable, Hashable, Codable {
        public var key: String
        public var start: Minute
        public var end: Minute
        public init(key: String, start: Minute, end: Minute) { self.key = key; self.start = start; self.end = end }
    }

    public struct Rules: Sendable {
        public var wake: Minute
        public var bed: Minute
        public var sleepMargin: Minute = 120
        public var buffer: Minute = 10
        public var criticalMargin: Minute = 60
        public var meetingLength: Minute = 60
        public init(wake: Minute, bed: Minute, buffer: Minute = 10, meetingLength: Minute = 60) {
            self.wake = wake; self.bed = bed; self.buffer = buffer; self.meetingLength = meetingLength
        }
        /// Earliest and latest minute a meeting may use.
        public var offerFrom: Minute { wake + sleepMargin }
        public var offerTo: Minute { bed - sleepMargin }
    }

    /// Free windows long enough for a meeting. `days[0]` is today; `now` is today's minute.
    public static func windows(days: [DayInput], now: Minute, rules: Rules) -> [Window] {
        var result: [Window] = []
        for (index, day) in days.prefix(7).enumerated() {
            var from = rules.offerFrom
            if index == 0 { from = max(from, roundUp(now + 120)) }
            let to = rules.offerTo
            guard to - from >= rules.meetingLength else { continue }
            // Everything busy, widened by the buffer (or an hour around Critical events).
            let blocked = day.busy.map { busy -> (Minute, Minute) in
                let pad = busy.isCritical ? rules.criticalMargin : rules.buffer
                return (busy.start - pad, busy.end + pad)
            }.sorted { $0.0 < $1.0 }
            var cursor = from
            for (start, end) in blocked {
                if start > cursor {
                    let windowEnd = min(start, to)
                    if windowEnd - cursor >= rules.meetingLength {
                        result.append(Window(key: day.key, start: cursor, end: windowEnd))
                    }
                }
                cursor = max(cursor, roundUp(end))
                if cursor >= to { break }
            }
            if to - cursor >= rules.meetingLength { result.append(Window(key: day.key, start: cursor, end: to)) }
        }
        return result
    }

    /// Three start times, spread over at least two days when possible: the first free slot of each day,
    /// earliest days first, then more slots from the same days.
    public static func pickThree(_ windows: [Window], length: Minute = 60) -> [(key: String, start: Minute)] {
        var picks: [(key: String, start: Minute)] = []
        var seenDays: [String] = []
        for window in windows where !seenDays.contains(window.key) {
            seenDays.append(window.key)
            picks.append((window.key, window.start))
            if picks.count == 3 { return picks }
        }
        for window in windows {
            var start = window.start + max(length, 120)   // a clearly different time the same day
            while start + length <= window.end && picks.count < 3 {
                if !picks.contains(where: { $0.key == window.key && abs($0.start - start) < length }) {
                    picks.append((window.key, start))
                }
                start += max(length, 120)
            }
            if picks.count == 3 { break }
        }
        return picks.sorted { ($0.key, $0.start) < ($1.key, $1.start) }
    }

    /// Which offered times now clash with something busy (so the reply should change before it's sent).
    public static func taken(_ offered: [(key: String, start: Minute)], length: Minute = 60,
                             busy: [String: [Busy]]) -> [(key: String, start: Minute)] {
        offered.filter { offer in
            (busy[offer.key] ?? []).contains { $0.start < offer.start + length && offer.start < $0.end }
        }
    }

    /// Whether a time still fits inside one free window.
    public static func isFree(_ time: (key: String, start: Minute), length: Minute, in windows: [Window]) -> Bool {
        windows.contains { $0.key == time.key && $0.start <= time.start && time.start + length <= $0.end }
    }

    /// Busy times as "16:00-17:00,22:30-23:30", with touching ones joined. Times only, never what they are.
    public static func busyText(_ busy: [Busy]) -> String {
        var joined: [(start: Minute, end: Minute)] = []
        for item in busy.sorted(by: { $0.start < $1.start }) where item.end > item.start {
            if let last = joined.last, item.start <= last.end {
                joined[joined.count - 1].end = max(last.end, item.end)
            } else {
                joined.append((item.start, item.end))
            }
        }
        func clock(_ m: Minute) -> String { String(format: "%02d:%02d", m / 60, m % 60) }
        return joined.map { "\(clock($0.start))-\(clock($0.end))" }.joined(separator: ",")
    }

    private static func roundUp(_ minute: Minute) -> Minute { (minute + 29) / 30 * 30 }
}
