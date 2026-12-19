public enum MissedDetector {
    /// Planned blocks whose start passed more than `grace` minutes ago and that are still running.
    public static func missedBlocks(in day: Day, now: Minute, grace: Minute) -> [Block] {
        day.blocks.filter { $0.status == .planned && now >= $0.start + grace && now < $0.end }
    }
}

/// A reusable day layout (fixed-schedule mode), applied on chosen weekdays.
public struct RoutineTemplate: Sendable, Hashable, Codable, Identifiable {
    public var id: String
    public var name: String
    /// 1 = Sunday … 7 = Saturday (same as Calendar.component(.weekday)).
    public var weekdays: Set<Int>
    public var blocks: [Block]
    public var endOfDay: Minute

    public init(id: String, name: String, weekdays: Set<Int>, blocks: [Block], endOfDay: Minute = 23 * 60) {
        self.id = id
        self.name = name
        self.weekdays = weekdays
        self.blocks = blocks
        self.endOfDay = endOfDay
    }

    /// A fresh day from this template. Block ids are prefixed with `dateKey` so each day's blocks are distinct.
    public func makeDay(dateKey: String) -> Day {
        let blocks = blocks.map { template -> Block in
            var block = template
            block.id = "\(dateKey)/\(template.id)"
            block.status = .planned
            return block
        }
        return Day(blocks: blocks, endOfDay: endOfDay)
    }
}

public enum DayPlanner {
    /// Shifting schedule: a one-off day for this date wins. Fixed schedule: otherwise the first routine
    /// for this weekday is used. Returns nil if neither exists.
    public static func day(weekday: Int, dateKey: String, routines: [RoutineTemplate], oneOff: Day?) -> Day? {
        if let oneOff { return oneOff }
        let routine = routines.sorted { $0.id < $1.id }.first { $0.weekdays.contains(weekday) }
        return routine?.makeDay(dateKey: dateKey)
    }
}

public enum TimelineText {
    /// Plain-text timeline for the debug screen. Blocks in `highlight` get a ▸ marker.
    public static func render(_ day: Day, library: CategoryLibrary = .standard, highlight: Set<String> = []) -> String {
        var lines: [String] = []
        for block in day.blocks {
            let mark = highlight.contains(block.id) ? "▸" : " "
            let time = pad(Clock.format(block.start), 8) + "–" + pad(Clock.format(block.end), 8)
            var tags: [String] = []
            if block.isHard { tags.append("HARD") }
            if block.status != .planned { tags.append(block.status.rawValue) }
            let tagText = tags.isEmpty ? "" : " [" + tags.joined(separator: ", ") + "]"
            lines.append("\(mark)\(time) \(block.title)\(tagText)")
        }
        if !day.tomorrow.isEmpty {
            lines.append("Tomorrow: " + day.tomorrow.map { "\($0.title) (\($0.duration)m)" }.joined(separator: ", "))
        }
        return lines.joined(separator: "\n")
    }

    static func pad(_ text: String, _ width: Int) -> String {
        text.count >= width ? text : String(repeating: " ", count: width - text.count) + text
    }
}
