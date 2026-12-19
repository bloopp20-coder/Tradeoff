/// Patterns in what you did and didn't do, for the History screen.
/// Pure and deterministic: the app turns stored history into `HistoryFact`s and shows what comes back.

/// One thing that happened to one task.
public struct HistoryFact: Sendable, Hashable {
    public enum Outcome: Sendable, Hashable { case hit, miss }

    /// Same value for every fact about the same task, so a task counts once.
    public var taskKey: String
    public var title: String
    public var categoryID: String
    public var outcome: Outcome
    /// Where the task was planned when this happened.
    public var plannedStart: Minute?
    /// For a start: how many minutes after the planned start it began.
    public var minutesLate: Minute?
    /// For a swap: what was done instead.
    public var insteadCategoryID: String?

    public init(taskKey: String, title: String, categoryID: String, outcome: Outcome,
                plannedStart: Minute? = nil, minutesLate: Minute? = nil, insteadCategoryID: String? = nil) {
        self.taskKey = taskKey
        self.title = title
        self.categoryID = categoryID
        self.outcome = outcome
        self.plannedStart = plannedStart
        self.minutesLate = minutesLate
        self.insteadCategoryID = insteadCategoryID
    }
}

public enum DayPart: String, Sendable, Hashable, CaseIterable {
    case morning, afternoon, evening

    public static func of(_ minute: Minute) -> DayPart {
        switch minute {
        case ..<(12 * 60): .morning
        case ..<(17 * 60): .afternoon
        default: .evening
        }
    }

    /// Where to plan a task to put it in this part of the day.
    public var window: Range<Minute> {
        switch self {
        case .morning: (6 * 60)..<(12 * 60)
        case .afternoon: (12 * 60)..<(17 * 60)
        case .evening: (17 * 60)..<(24 * 60)
        }
    }
}

public enum Insight: Sendable, Hashable {
    /// A category is missed much more often in one part of the day than another.
    case timeOfDay(categoryID: String, bad: DayPart, badMisses: Int, badTotal: Int,
                   good: DayPart, goodMisses: Int, goodTotal: Int)
    /// A task usually starts this many minutes after its planned time.
    case lateStart(title: String, typicalMinutes: Minute, count: Int)
    /// When a category is skipped, it's usually for the same other thing.
    case usualSwap(categoryID: String, insteadID: String, count: Int)
}

public enum InsightFinder {
    /// - Parameter minSamples: tasks needed in a group before it says anything.
    public static func find(_ facts: [HistoryFact], minSamples: Int = 3, limit: Int = 4) -> [Insight] {
        let all = timeOfDay(facts, minSamples: minSamples)
            + lateStarts(facts, minSamples: minSamples)
            + usualSwaps(facts, minSamples: minSamples)
        return Array(all.prefix(limit))
    }

    private struct TaskSummary {
        var categoryID: String
        var hit: Bool
        var plannedStart: Minute?
    }

    /// One entry per task: a hit if it ever got done or started, planned where it first was.
    private static func perTask(_ facts: [HistoryFact]) -> [String: TaskSummary] {
        var out: [String: TaskSummary] = [:]
        for fact in facts {
            if var summary = out[fact.taskKey] {
                summary.hit = summary.hit || fact.outcome == .hit
                summary.plannedStart = summary.plannedStart ?? fact.plannedStart
                out[fact.taskKey] = summary
            } else {
                out[fact.taskKey] = TaskSummary(categoryID: fact.categoryID, hit: fact.outcome == .hit,
                                                plannedStart: fact.plannedStart)
            }
        }
        return out
    }

    static func timeOfDay(_ facts: [HistoryFact], minSamples: Int) -> [Insight] {
        struct Tally { var misses = 0, total = 0; var rate: Double { Double(misses) / Double(total) } }
        var byCategory: [String: [DayPart: Tally]] = [:]
        for summary in perTask(facts).values {
            guard let start = summary.plannedStart else { continue }
            let part = DayPart.of(start)
            byCategory[summary.categoryID, default: [:]][part, default: Tally()].total += 1
            if !summary.hit { byCategory[summary.categoryID]![part]!.misses += 1 }
        }
        var out: [(Double, Insight)] = []
        for (category, parts) in byCategory {
            let enough = parts.filter { $0.value.total >= minSamples }
            let order = DayPart.allCases
            guard let bad = enough.max(by: { ($0.value.rate, order.firstIndex(of: $1.key)!) < ($1.value.rate, order.firstIndex(of: $0.key)!) }),
                  let good = enough.min(by: { ($0.value.rate, order.firstIndex(of: $0.key)!) < ($1.value.rate, order.firstIndex(of: $1.key)!) }),
                  bad.key != good.key, bad.value.rate >= 0.5, bad.value.rate - good.value.rate >= 0.3 else { continue }
            out.append((bad.value.rate - good.value.rate,
                        .timeOfDay(categoryID: category, bad: bad.key, badMisses: bad.value.misses,
                                   badTotal: bad.value.total, good: good.key, goodMisses: good.value.misses,
                                   goodTotal: good.value.total)))
        }
        return out.sorted { $0.0 != $1.0 ? $0.0 > $1.0 : "\($0.1)" < "\($1.1)" }.map(\.1)
    }

    static func lateStarts(_ facts: [HistoryFact], minSamples: Int) -> [Insight] {
        var byTitle: [String: (title: String, lates: [Minute])] = [:]
        var seen: Set<String> = []
        for fact in facts where fact.outcome == .hit {
            guard let late = fact.minutesLate, seen.insert(fact.taskKey).inserted else { continue }
            let key = fact.title.lowercased()
            byTitle[key, default: (fact.title, [])].lates.append(max(0, late))
        }
        var out: [Insight] = []
        for (_, group) in byTitle where group.lates.count >= minSamples {
            let sorted = group.lates.sorted()
            let median = sorted[sorted.count / 2]
            guard median >= 10 else { continue }
            out.append(.lateStart(title: group.title, typicalMinutes: (median + 2) / 5 * 5, count: sorted.count))
        }
        return out.sorted {
            guard case .lateStart(let a, let ma, _) = $0, case .lateStart(let b, let mb, _) = $1 else { return false }
            return ma != mb ? ma > mb : a < b
        }
    }

    static func usualSwaps(_ facts: [HistoryFact], minSamples: Int) -> [Insight] {
        var counts: [String: [String: Int]] = [:]
        for fact in facts where fact.outcome == .miss {
            guard let instead = fact.insteadCategoryID, instead != fact.categoryID else { continue }
            counts[fact.categoryID, default: [:]][instead, default: 0] += 1
        }
        var out: [Insight] = []
        for (category, insteads) in counts.sorted(by: { $0.key < $1.key }) {
            let total = insteads.values.reduce(0, +)
            guard let top = insteads.max(by: { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key }),
                  top.value >= minSamples, Double(top.value) / Double(total) >= 0.5 else { continue }
            out.append(.usualSwap(categoryID: category, insteadID: top.key, count: top.value))
        }
        return out
    }
}
