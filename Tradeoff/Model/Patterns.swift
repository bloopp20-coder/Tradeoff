import Foundation
import SwiftData
import SwapEngine

/// Turns stored history into the engine's patterns, words them for the History screen,
/// and works out a one-tap fix where there's a clear one.
@MainActor
enum Patterns {
    /// Looks back this far.
    static let lookbackDays = 28

    struct Card: Identifiable {
        let id: String
        let icon: String
        let title: String
        let detail: String
        let fix: Fix?
    }

    struct Fix {
        let label: String
        let apply: (ModelContext) -> String
    }

    static func cards(events: [HistoryEvent], in context: ModelContext, now: Date = .now) -> [Card] {
        let since = AppClock.calendar.date(byAdding: .day, value: -lookbackDays, to: now) ?? now
        // Events from older versions don't say when the task was planned: ask the task.
        let unknown = events.filter { $0.plannedStart == nil }.compactMap(\.taskID)
        let tasks = unknown.isEmpty ? [] :
            (try? context.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { unknown.contains($0.id) }))) ?? []
        let starts = Dictionary(tasks.map { ($0.id, $0.start) }, uniquingKeysWith: { a, _ in a })
        let facts: [HistoryFact] = events.reversed().compactMap { event in
            guard event.date >= since, let taskID = event.taskID, event.kind.isHit || event.kind.isMiss else { return nil }
            return HistoryFact(taskKey: taskID.uuidString, title: event.taskTitle, categoryID: event.categoryID,
                               outcome: event.kind.isHit ? .hit : .miss,
                               plannedStart: event.plannedStart ?? starts[taskID],
                               minutesLate: event.minutesLate, insteadCategoryID: event.otherCategoryID)
        }
        return InsightFinder.find(facts).map { card(for: $0, now: now) }
    }

    private static func name(_ categoryID: String) -> String { CategoryLibrary.app.name(of: categoryID) }

    private static func card(for insight: Insight, now: Date) -> Card {
        switch insight {
        case let .timeOfDay(category, bad, badMisses, badTotal, good, goodMisses, goodTotal):
            return Card(id: "time-\(category)", icon: "sun.horizon",
                        title: "\(name(category)) works better \(phrase(good))",
                        detail: "You missed it \(badMisses) of \(badTotal) times \(phrase(bad)), but \(goodMisses) of \(goodTotal) \(phrase(good)).",
                        fix: moveFix(category: category, from: bad, to: good, now: now))
        case let .lateStart(title, minutes, count):
            return Card(id: "late-\(title.lowercased())", icon: "clock.badge.exclamationmark",
                        title: "You usually start \(title) \(minutes) min late",
                        detail: "That's the typical delay over your last \(count) starts. Planning it a bit later keeps the rest of your day on time.",
                        fix: shiftFix(title: title, minutes: minutes, now: now))
        case let .usualSwap(category, instead, count):
            return Card(id: "swap-\(category)", icon: "arrow.left.arrow.right",
                        title: "\(name(category)) usually loses to \(name(instead).lowercased())",
                        detail: "\(count) times you did \(name(instead).lowercased()) instead. Try planning a short \(name(instead).lowercased()) block right before \(name(category).lowercased()).",
                        fix: nil)
        }
    }

    private static func phrase(_ part: DayPart) -> String {
        switch part {
        case .morning: "in the morning"
        case .afternoon: "in the afternoon"
        case .evening: "in the evening"
        }
    }

    private static func tomorrowKey(_ now: Date) -> String {
        DayKey.key(for: AppClock.calendar.date(byAdding: .day, value: 1, to: now) ?? now)
    }

    /// "Plan tomorrow's Exercise in the morning": moves tomorrow's flexible tasks of that kind
    /// out of the part of the day where they keep getting missed.
    private static func moveFix(category: String, from bad: DayPart, to good: DayPart, now: Date) -> Fix? {
        let key = tomorrowKey(now)
        let context = AppDelegate.container.mainContext
        let tomorrow = CheckInService.items(on: key, in: context)
        let movable = tomorrow.filter {
            $0.categoryID == category && !$0.isHard && $0.calendarEventID == nil && !$0.isDone && DayPart.of($0.start) == bad
        }
        guard !movable.isEmpty else { return nil }
        let label = movable.count == 1 ? "Move tomorrow's \(movable[0].title) \(phrase(good))"
                                       : "Move tomorrow's \(movable.count) \(name(category).lowercased()) tasks \(phrase(good))"
        return Fix(label: label) { context in
            let day = Day(blocks: tomorrow.map(\.block))
            let from = good == .morning ? max(good.window.lowerBound, CheckInService.morningStart(of: tomorrow))
                                        : good.window.lowerBound
            let fit = Fitter.fit(movable.map(\.block), into: day, window: from..<good.window.upperBound)
            guard !fit.placed.isEmpty else { return "No free time \(phrase(good)) tomorrow. Make some room and try again." }
            CheckInService.rearrange(fit.placed, on: key, summary: "Planned \(name(category).lowercased()) \(phrase(good)) tomorrow.",
                                     reason: "you get it done more often \(phrase(good)).", in: context)
            let times = fit.placed.map { TimeFormat.time($0.start) }.joined(separator: ", ")
            return fit.unplaced.isEmpty ? "Done. Tomorrow at \(times)." : "Moved \(fit.placed.count); the rest didn't fit."
        }
    }

    /// "Start it 20 min later": shifts the task in its routine (so every future day changes),
    /// or tomorrow's copy if it isn't part of a routine.
    private static func shiftFix(title: String, minutes: Int, now: Date) -> Fix? {
        let context = AppDelegate.container.mainContext
        let lower = title.lowercased()
        let routines = (try? context.fetch(FetchDescriptor<Routine>())) ?? []
        let inRoutines = routines.filter { $0.isActive && $0.blocks.contains { $0.title.lowercased() == lower && !$0.isHard } }
        let key = tomorrowKey(now)
        let tomorrow = CheckInService.items(on: key, in: context).filter {
            $0.title.lowercased() == lower && !$0.isHard && $0.status == .planned
        }

        if !inRoutines.isEmpty {
            let label = inRoutines.count == 1 ? "Plan it \(minutes) min later in “\(inRoutines[0].name)”"
                                              : "Plan it \(minutes) min later in your routines"
            return Fix(label: label) { context in
                for routine in inRoutines {
                    routine.blocks = routine.blocks.map { draft in
                        guard draft.title.lowercased() == lower, !draft.isHard else { return draft }
                        var shifted = draft
                        shifted.start += minutes
                        return shifted
                    }
                }
                // Days already made from the routine follow along, unless you changed that day by hand.
                let upcoming = Set(inRoutines.map(\.id))
                let today = DayKey.key(for: now)
                for key in [today, key] {
                    for item in CheckInService.items(on: key, in: context)
                    where item.title.lowercased() == lower && item.status == .planned && !item.isCustomized
                        && item.routineID.map(upcoming.contains) == true
                        && (key != today || item.start > TimeFormat.minuteOfDay(now)) {
                        item.start += minutes
                        item.log("Planned \(minutes) min later: you usually start it late.")
                    }
                }
                try? context.save()
                return "Done. \(title) now starts \(minutes) min later."
            }
        }
        guard let item = tomorrow.first else { return nil }
        return Fix(label: "Plan tomorrow's \(title) \(minutes) min later") { context in
            var block = item.block
            block.start += minutes
            CheckInService.rearrange([block], on: key, summary: "\(title) moved \(minutes) min later tomorrow.",
                                     reason: "you usually start it late.", in: context)
            return "Done. Tomorrow at \(TimeFormat.time(block.start))."
        }
    }
}
