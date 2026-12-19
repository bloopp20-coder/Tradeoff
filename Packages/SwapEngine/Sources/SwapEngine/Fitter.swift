/// Puts tasks into another day's free time ("Move to tomorrow", "Plan it in the morning").
///
/// Blocks already on the day stay where they are. The new blocks go most important first,
/// each at the earliest free slot inside `window`, without splitting. What doesn't fit is returned.
public enum Fitter {
    public struct Result: Sendable, Hashable {
        public var placed: [Block]
        public var unplaced: [Block]
    }

    public static func fit(_ blocks: [Block], into day: Day, window: Range<Minute>) -> Result {
        let incoming = Set(blocks.map(\.id))
        let end = min(window.upperBound, day.endOfDay)
        var placer = Placer(endOfDay: end)
        for block in day.blocks where !incoming.contains(block.id) {
            placer.occupy(block.start..<block.end)
        }
        let order = blocks.sorted { a, b in
            if a.priority != b.priority { return a.priority > b.priority }
            if a.start != b.start { return a.start < b.start }
            return a.id < b.id
        }
        var result = Result(placed: [], unplaced: [])
        for var block in order {
            let start = placer.firstFit(from: window.lowerBound, duration: block.duration)
            guard start + block.duration <= end else {
                result.unplaced.append(block)
                continue
            }
            block.start = start
            block.status = .planned
            placer.occupy(start..<block.end)
            result.placed.append(block)
        }
        return result
    }
}
