/// Moves tasks you didn't get to into the free time left today ("Replan").
///
/// Overdue = planned or missed, not fixed, and either marked missed or past its start + `grace`.
/// Everything else stays exactly where it is. Overdue tasks are placed most important first,
/// each at the earliest free slot from `now`, without splitting. What doesn't fit before the
/// end of the day is returned as overflow (to move to tomorrow or drop).
public enum Replanner {
    public struct Result: Sendable, Hashable {
        public var after: Day
        public var moved: [Block]
        public var overflow: [Block]
    }

    /// - Parameter onlyEnded: move only tasks whose time is fully over, leaving one that's
    ///   running right now in place so the user can still be nudged to start it.
    public static func replan(day: Day, now: Minute, grace: Minute = 0, onlyEnded: Bool = false) -> Result {
        func isOverdue(_ block: Block) -> Bool {
            guard !block.isHard else { return false }
            if onlyEnded && block.end > now { return false }
            if block.status == .missed { return true }
            return block.status == .planned && now >= block.start + grace
        }
        let overdue = day.blocks.filter(isOverdue)
        let stay = day.blocks.filter { !isOverdue($0) }

        var placer = Placer(endOfDay: day.endOfDay)
        for block in stay where block.end > now { placer.occupy(block.start..<block.end) }

        // Round "now" up to the next 5 minutes so new times look tidy.
        let from = (now + 4) / 5 * 5
        var placed = stay
        var moved: [Block] = []
        var overflow: [Block] = []
        let order = overdue.sorted { a, b in
            if a.priority != b.priority { return a.priority > b.priority }
            if a.start != b.start { return a.start < b.start }
            return a.id < b.id
        }
        for var block in order {
            let start = placer.firstFit(from: from, duration: block.duration)
            if start + block.duration > day.endOfDay {
                overflow.append(block)
                continue
            }
            block.start = start
            block.status = .planned
            placer.occupy(start..<block.end)
            placed.append(block)
            moved.append(block)
        }
        return Result(after: Day(blocks: placed, endOfDay: day.endOfDay, tomorrow: day.tomorrow),
                      moved: moved, overflow: overflow)
    }
}
