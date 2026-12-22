/// Finds when the rest of today needs more time than it has, and suggests 1–3 ways out.
/// It only recommends: nothing moves until the user picks one.
public enum OverloadAdvisor {
    public struct Input: Sendable {
        public var today: Day
        public var now: Minute
        /// Kept between back-to-back flexible tasks.
        public var breakMinutes: Minute
        /// Tests, wake-up and other Critical or Alarm tasks: never offered, like Fixed ones.
        public var protectedIDs: Set<String>
        /// Tomorrow first, then the days after.
        public var laterDays: [Day]
        /// How often each task was already put off. Moving it again ranks lower.
        public var timesMoved: [String: Int]
        /// Days left until each task is due (0 = today). Moves never go past it.
        public var dueInDays: [String: Int]
        /// What the user picked before, as "category|kind" → count. Picked kinds rank higher.
        public var preference: [String: Int]
        /// Shortening never goes below this.
        public var minimumDuration: Minute

        public init(today: Day, now: Minute, breakMinutes: Minute = 10, protectedIDs: Set<String> = [],
                    laterDays: [Day] = [], timesMoved: [String: Int] = [:], dueInDays: [String: Int] = [:],
                    preference: [String: Int] = [:], minimumDuration: Minute = 15) {
            self.today = today
            self.now = now
            self.breakMinutes = breakMinutes
            self.protectedIDs = protectedIDs
            self.laterDays = laterDays
            self.timesMoved = timesMoved
            self.dueInDays = dueInDays
            self.preference = preference
            self.minimumDuration = minimumDuration
        }
    }

    public struct Option: Sendable, Hashable {
        public enum Kind: Sendable, Hashable {
            /// To `dayOffset` days from today (1 = tomorrow) at `start`.
            case move(dayOffset: Int, start: Minute)
            case shorten(to: Minute)
            case drop

            public var key: String {
                switch self {
                case .move: "move"
                case .shorten: "shorten"
                case .drop: "drop"
                }
            }
        }
        public var blockID: String
        public var title: String
        public var categoryID: String
        public var kind: Kind
        /// Minutes this gives back today.
        public var freed: Minute
    }

    public struct Report: Sendable, Hashable {
        /// Minutes more than the free time left before end of day.
        public var excess: Minute
        /// Best first. Empty when only Fixed or protected tasks are left.
        public var options: [Option]
    }

    /// Nil when the rest of today fits.
    public static func check(_ input: Input) -> Report? {
        let day = input.today
        let end = day.endOfDay
        let now = max(0, input.now)
        guard now < end else { return nil }

        // Time that's already spoken for: Fixed and protected tasks, and whatever has started.
        var busy: [Range<Minute>] = []
        var flexible: [(block: Block, remaining: Minute)] = []
        for block in day.blocks where block.end > now && block.start < end {
            let clipped = max(block.start, now)..<min(block.end, end)
            guard !clipped.isEmpty else { continue }
            if block.isHard || input.protectedIDs.contains(block.id) {
                if block.status == .planned || block.status == .started { busy.append(clipped) }
            } else if block.status == .started {
                busy.append(clipped)
            } else if block.status == .planned {
                flexible.append((block, clipped.count))
            }
        }
        let free = (end - now) - union(busy)
        let needed = flexible.reduce(0) { $0 + $1.remaining } + input.breakMinutes * max(0, flexible.count - 1)
        let excess = needed - free
        guard excess > 0 else { return nil }

        func score(_ block: Block) -> Int {
            block.priority * 10 + (input.timesMoved[block.id] ?? 0) * 8
        }
        let candidates = flexible.sorted { a, b in
            (score(a.block), -a.block.start, a.block.id) < (score(b.block), -b.block.start, b.block.id)
        }

        var options: [Option] = []
        // 1. Move the least important task to the next day with room, about the same time if possible.
        moveLoop: for (block, remaining) in candidates {
            let lastDay = min(input.laterDays.count, input.dueInDays[block.id] ?? input.laterDays.count)
            guard lastDay >= 1 else { continue }
            for offset in 1...lastDay {
                let target = input.laterDays[offset - 1]
                for from in [block.start, 8 * 60] {
                    var moving = block
                    moving.start = from
                    let fit = Fitter.fit([moving], into: target, window: from..<target.endOfDay)
                    if let placed = fit.placed.first {
                        options.append(Option(blockID: block.id, title: block.title, categoryID: block.categoryID,
                                              kind: .move(dayOffset: offset, start: placed.start),
                                              freed: remaining + input.breakMinutes))
                        break moveLoop
                    }
                }
            }
        }
        // 2. Shorten one task by just enough, preferring a different task from option 1.
        let shortenable = candidates.filter { $0.remaining - excess >= input.minimumDuration }
        if let pick = shortenable.first(where: { $0.block.id != options.first?.blockID }) ?? shortenable.first {
            let newLength = (pick.block.duration - excess) / 5 * 5
            if newLength >= input.minimumDuration {
                options.append(Option(blockID: pick.block.id, title: pick.block.title, categoryID: pick.block.categoryID,
                                      kind: .shorten(to: newLength), freed: pick.block.duration - newLength))
            }
        }
        // 3. Drop the least important task for today.
        if let (block, remaining) = candidates.first {
            options.append(Option(blockID: block.id, title: block.title, categoryID: block.categoryID,
                                  kind: .drop, freed: remaining + input.breakMinutes))
        }

        // What the user usually picks for that kind of task goes first; otherwise move, shorten, drop.
        let ranked = options.enumerated().sorted { a, b in
            let pa = input.preference["\(a.element.categoryID)|\(a.element.kind.key)"] ?? 0
            let pb = input.preference["\(b.element.categoryID)|\(b.element.kind.key)"] ?? 0
            return (-pa, a.offset) < (-pb, b.offset)
        }.map(\.element)
        return Report(excess: excess, options: Array(ranked.prefix(3)))
    }

    /// Total minutes covered by possibly overlapping ranges.
    static func union(_ ranges: [Range<Minute>]) -> Minute {
        var total = 0
        var current: Range<Minute>?
        for r in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let c = current, r.lowerBound <= c.upperBound {
                current = c.lowerBound..<max(c.upperBound, r.upperBound)
            } else {
                if let c = current { total += c.count }
                current = r
            }
        }
        if let c = current { total += c.count }
        return total
    }
}
