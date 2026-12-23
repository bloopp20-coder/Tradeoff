import Foundation
import SwiftData
import SwapEngine

/// Connects the stored tasks to the swap engine: finds missed tasks, previews a swap,
/// writes the result back, and undoes it.
@MainActor
enum CheckInService {
    static let engine = SwapEngine(library: .app)

    private static var endOfDay: Int { UserDefaults.standard.object(forKey: "endOfDay") as? Int ?? 23 * 60 }
    private static var grace: Int { UserDefaults.standard.object(forKey: "graceMinutes") as? Int ?? 10 }

    static func items(on dayKey: String, in context: ModelContext) -> [TaskItem] {
        let descriptor = FetchDescriptor<TaskItem>(predicate: #Predicate { $0.dayKey == dayKey },
                                                   sortBy: [SortDescriptor(\.start)])
        return (try? context.fetch(descriptor)) ?? []
    }

    /// Today's tasks whose start passed more than the grace period ago, still running, not yet answered.
    static func missedTasks(in context: ModelContext, now: Date = .now) -> [TaskItem] {
        let todayItems = items(on: DayKey.key(for: now), in: context)
        let day = Day(blocks: todayItems.map(\.block), endOfDay: endOfDay)
        let missedIDs = Set(MissedDetector.missedBlocks(in: day, now: TimeFormat.minuteOfDay(now), grace: grace).map(\.id))
        return todayItems.filter {
            missedIDs.contains($0.id.uuidString) && $0.calendarEventID == nil && !AppState.shared.isSnoozed($0.id, now: now)
        }
    }

    /// What would happen, without changing anything.
    static func preview(_ item: TaskItem, answer: CheckInAnswer, in context: ModelContext,
                        now: Date = .now) throws(SwapError) -> SwapOutcome {
        let day = Day(blocks: items(on: item.dayKey, in: context).map(\.block), endOfDay: endOfDay)
        return try engine.checkIn(day: day, missedID: item.id.uuidString, answer: answer,
                                  now: TimeFormat.minuteOfDay(now))
    }

    /// Writes the outcome to the database and remembers how to undo it.
    @discardableResult
    static func apply(_ outcome: SwapOutcome, decisions: [String: OverflowDecision], dayKey: String,
                      in context: ModelContext) -> CheckInRecord {
        let final = engine.resolve(outcome, decisions: decisions)
        let summary = final.event?.summary ?? final.notes.first ?? "Updated your day."
        let missedID = final.event?.missedBlockID
        let activity = final.event.map { CategoryLibrary.app.name(of: $0.activityCategoryID).lowercased() }
        let missedTitle = final.event?.missedTitle ?? ""
        let newTomorrow = final.after.tomorrow.filter { b in !outcome.before.tomorrow.contains { $0.id == b.id } }

        var history: [HistoryNote] = []
        if case .markedStarted = final.kind {
            let wasStarted = Set(final.before.blocks.filter { $0.status == .started }.map(\.id))
            for block in final.after.blocks where block.status == .started && !wasStarted.contains(block.id) {
                history.append(HistoryNote(kind: .started, blockID: block.id, summary: "Started \(block.title)."))
            }
        } else if let event = final.event {
            history.append(HistoryNote(kind: .swapped, blockID: event.missedBlockID,
                                       summary: summary, other: event.activityCategoryID))
        }

        return commit(after: final.after.blocks, tomorrow: newTomorrow, dayKey: dayKey, summary: summary,
                      postponed: missedID.map { [$0] } ?? [], history: history, in: context) { block, wasMoved in
            if block.id == missedID, let activity {
                return "Moved to \(TimeFormat.time(block.start)) because you chose \(activity) instead."
            }
            if block.status == .started, case .markedStarted = final.kind { return "Started (check-in)." }
            return wasMoved ? "Moved to \(TimeFormat.time(block.start)) to make room for \(missedTitle)." : nil
        }
    }

    /// Moves today's unfinished tasks into the free time left. Anything that doesn't fit goes to tomorrow.
    @discardableResult
    /// - Parameter automatic: the app is doing this by itself for tasks whose time ran out without
    ///   being started. A task that's on right now is left alone so it can still be nudged.
    static func replan(dayKey: String, in context: ModelContext, now: Date = .now,
                       automatic: Bool = false) -> CheckInRecord? {
        let todayItems = items(on: dayKey, in: context)
        let day = Day(blocks: todayItems.map(\.block), endOfDay: endOfDay)
        let result = Replanner.replan(day: day, now: TimeFormat.minuteOfDay(now), grace: grace, onlyEnded: automatic)
        guard !result.moved.isEmpty || !result.overflow.isEmpty else { return nil }

        let summary: String
        if automatic, result.moved.count == 1, result.overflow.isEmpty,
           let block = result.after.block(id: result.moved[0].id) {
            summary = "\(block.title) didn't happen. Moved to \(TimeFormat.time(block.start))."
        } else {
            var parts: [String] = []
            if !result.moved.isEmpty {
                parts.append("\(automatic ? "Moved" : "Replanned") \(result.moved.count) missed task\(result.moved.count == 1 ? "" : "s")")
            }
            if !result.overflow.isEmpty { parts.append("\(result.overflow.count) to tomorrow") }
            summary = parts.joined(separator: ", ") + "."
        }
        let postponed = Set(result.moved.map(\.id) + result.overflow.map(\.id))
        let history = (result.moved + result.overflow).map { block in
            HistoryNote(kind: automatic ? .moved : .replanned, blockID: block.id,
                        summary: automatic ? "\(block.title) didn't start in time, so it was moved."
                                           : "\(block.title) was replanned.")
        }
        return commit(after: result.after.blocks, tomorrow: result.overflow, dayKey: dayKey,
                      summary: summary, postponed: postponed, history: history, in: context) { block, moved in
            guard postponed.contains(block.id), moved else { return nil }
            return automatic ? "Not started in time, so moved to \(TimeFormat.time(block.start))."
                             : "Replanned to \(TimeFormat.time(block.start))."
        }
    }

    /// "Start now": marks the task started (from the card or straight from the notification).
    static func start(_ item: TaskItem, in context: ModelContext) {
        DriveTracker.shared.taskStarted(item)
        guard let outcome = try? preview(item, answer: .doingIt, in: context) else { return }
        apply(outcome, decisions: [:], dayKey: item.dayKey, in: context)
        AppState.shared.snoozedUntil[item.id] = nil
        NotificationScheduler.clearDelivered(for: item.id)
    }

    struct HistoryNote {
        var kind: HistoryEvent.Kind
        var blockID: String
        var summary: String
        var other: String?
    }

    /// Shared write step: put each block where the plan says, create new pieces, drop the rest,
    /// count slips, write log lines, and keep an undo snapshot.
    private static func commit(after: [Block], tomorrow: [Block], dayKey: String, summary: String,
                               postponed: Set<String>, history: [HistoryNote] = [], in context: ModelContext,
                               note: (Block, Bool) -> String?) -> CheckInRecord {
        let tomorrowKey = DayKey.key(for: AppClock.calendar.date(byAdding: .day, value: 1,
                                                                 to: DayKey.date(from: dayKey) ?? .now)!)
        let todayItems = items(on: dayKey, in: context)
        let snapshot = (todayItems + items(on: tomorrowKey, in: context)).map(TaskSnapshot.init)
        let plannedStarts = Dictionary(uniqueKeysWithValues: todayItems.map { ($0.id.uuidString, $0.start) })
        var byID = Dictionary(uniqueKeysWithValues: todayItems.map { ($0.id.uuidString, $0) })
        var created: Set<UUID> = []

        func place(_ block: Block, on key: String, status: BlockStatus) {
            if let item = byID[block.id] {
                // Compared first, on their own: the right side of || is a closure, and Release builds reject
                // capturing a task in it.
                let newStart = item.start != block.start, newDay = item.dayKey != key
                let newLength = item.duration != block.duration
                let moved = newStart || newDay
                let changed = moved || newLength
                item.dayKey = key
                item.start = block.start
                item.duration = block.duration
                item.title = block.title
                item.status = status
                if changed, item.routineID != nil { item.isCustomized = true }
                if postponed.contains(block.id) { item.postponeCount += 1 }
                if key == tomorrowKey && moved {
                    item.log("Moved to tomorrow at \(TimeFormat.time(block.start)): no room left today.")
                } else if let line = note(block, moved) {
                    item.log(line)
                } else if item.duration != block.duration {
                    item.log("Shortened to \(TimeFormat.duration(block.duration)).")
                }
            } else {
                let item = TaskItem(dayKey: key, draft: draft(for: block, templates: byID))
                item.status = status
                item.log("Added by a check-in.")
                context.insert(item)
                created.insert(item.id)
                byID[block.id] = item
            }
        }

        for block in after { place(block, on: dayKey, status: block.status) }
        for block in tomorrow { place(block, on: tomorrowKey, status: .planned) }

        // Anything that is no longer on either day was dropped.
        let kept = Set(after.map(\.id)).union(tomorrow.map(\.id))
        for item in todayItems where !kept.contains(item.id.uuidString) {
            context.delete(item)
        }

        let record = CheckInRecord(summary: summary, dayKey: dayKey, snapshot: snapshot, createdIDs: created)
        for entry in history {
            guard let item = byID[entry.blockID] else { continue }
            HistoryLog.record(entry.kind, item, summary: entry.summary, other: entry.other,
                              batchID: record.id, plannedStart: plannedStarts[entry.blockID], in: context)
        }
        AppState.shared.lastCheckIn = record
        try? context.save()
        NotificationScheduler.reschedule(in: context)
        return record
    }

    /// Evening review: moves the chosen unfinished tasks into tomorrow's free time, from the morning on.
    /// Returns the change (undoable) and the tasks that didn't fit.
    static func moveToTomorrow(_ chosen: [TaskItem], from dayKey: String, in context: ModelContext)
        -> (record: CheckInRecord?, unplaced: [TaskItem]) {
        guard !chosen.isEmpty, let day = DayKey.date(from: dayKey),
              let next = AppClock.calendar.date(byAdding: .day, value: 1, to: day) else { return (nil, chosen) }
        // Make tomorrow's routine tasks (Wake up, …) first, so moved tasks fit around them.
        RoutineApplier.ensureMaterialized(next, in: context)
        let tomorrowItems = items(on: DayKey.key(for: next), in: context)
        let tomorrow = Day(blocks: tomorrowItems.map(\.block), endOfDay: endOfDay)
        let fit = Fitter.fit(chosen.map(\.block), into: tomorrow, window: morningStart(of: tomorrowItems)..<endOfDay)
        let unplaced = chosen.filter { item in fit.unplaced.contains { $0.id == item.id.uuidString } }
        guard !fit.placed.isEmpty else { return (nil, unplaced) }

        let moving = Set(fit.placed.map(\.id))
        let stay = items(on: dayKey, in: context).map(\.block).filter { !moving.contains($0.id) }
        let summary = "Moved \(fit.placed.count) task\(fit.placed.count == 1 ? "" : "s") to tomorrow."
        let history = fit.placed.map {
            HistoryNote(kind: .replanned, blockID: $0.id, summary: "\($0.title) didn't happen. Moved to tomorrow.")
        }
        let record = commit(after: stay, tomorrow: fit.placed, dayKey: dayKey, summary: summary,
                            postponed: moving, history: history, in: context) { _, _ in nil }
        return (record, unplaced)
    }

    /// Where a day's free time starts: after a fixed morning task like Wake up, otherwise 8:00.
    static func morningStart(of items: [TaskItem]) -> Int {
        items.filter { $0.isHard && $0.start < 12 * 60 }.map(\.end).min() ?? 8 * 60
    }

    /// Puts some of one day's tasks at new times (from a pattern fix). Undoable like a check-in.
    @discardableResult
    static func rearrange(_ moved: [Block], on dayKey: String, summary: String, reason: String,
                          in context: ModelContext) -> CheckInRecord? {
        guard !moved.isEmpty else { return nil }
        let byID = Dictionary(uniqueKeysWithValues: moved.map { ($0.id, $0) })
        let after = items(on: dayKey, in: context).map { byID[$0.id.uuidString] ?? $0.block }
        return commit(after: after, tomorrow: [], dayKey: dayKey, summary: summary, postponed: [],
                      in: context) { block, wasMoved in
            wasMoved && byID[block.id] != nil ? "Moved to \(TimeFormat.time(block.start)): \(reason)" : nil
        }
    }

    /// Today's tasks that Replan would move.
    static func overdueCount(dayKey: String, in context: ModelContext, now: Date = .now) -> Int {
        let minute = TimeFormat.minuteOfDay(now)
        return items(on: dayKey, in: context).filter { item in
            !item.isHard && item.calendarEventID == nil
                && (item.status == .missed || (item.status == .planned && minute >= item.start + grace))
        }.count
    }

    /// "Not now": ask again later.
    static func snooze(_ item: TaskItem, minutes: Int = 10) {
        AppState.shared.snoozedUntil[item.id] = .now.addingTimeInterval(TimeInterval(minutes * 60))
        if let context = item.modelContext {
            HistoryLog.record(.snoozed, item, summary: "Not yet: asked again in \(minutes) min.", in: context)
            try? context.save()
        }
    }

    /// "Skip it": leave the task where it is, marked as missed, and stop asking.
    static func skip(_ item: TaskItem, in context: ModelContext) {
        item.status = .missed
        item.postponeCount += 1
        item.log("Skipped at check-in.")
        HistoryLog.record(.skipped, item, summary: "Skipped \(item.title).", in: context)
        try? context.save()
        NotificationScheduler.reschedule(in: context)
    }

    static func undo(_ record: CheckInRecord, in context: ModelContext) {
        HistoryLog.remove(batch: record.id, in: context)
        let keys = Set(record.snapshot.map(\.dayKey)).union([record.dayKey])
        let descriptor = FetchDescriptor<TaskItem>(predicate: #Predicate { keys.contains($0.dayKey) })
        let current = (try? context.fetch(descriptor)) ?? []
        var byID = Dictionary(uniqueKeysWithValues: current.map { ($0.id, $0) })

        for id in record.createdIDs {
            if let item = byID.removeValue(forKey: id) { context.delete(item) }
        }
        for snap in record.snapshot {
            if let item = byID[snap.id] {
                snap.restore(into: item)
            } else {
                // Was deleted by the swap: bring it back with the same identity.
                let item = TaskItem(dayKey: snap.dayKey, draft: snap.draft)
                item.id = snap.id
                snap.restore(into: item)
                context.insert(item)
            }
        }
        if AppState.shared.lastCheckIn?.id == record.id { AppState.shared.lastCheckIn = nil }
        try? context.save()
        NotificationScheduler.reschedule(in: context)
    }

    /// Look for a block the engine created: "<id>~<category>" is the new activity,
    /// "<id>#2" is a continuation piece of a split task.
    private static func draft(for block: Block, templates: [String: TaskItem]) -> TaskDraft {
        let baseID = String(block.id.prefix { $0 != "~" && $0 != "#" })
        var draft = TaskDraft()
        if block.id.contains("~") {
            draft.icon = CategoryStyle.icon(for: block.categoryID)
            draft.colorName = CategoryStyle.color(for: block.categoryID).rawValue
        } else if let template = templates[baseID] {
            draft = template.draft
            draft.id = UUID()
        }
        draft.title = block.title
        draft.categoryID = block.categoryID
        draft.start = block.start
        draft.duration = block.duration
        draft.isHard = block.isHard
        draft.priority = block.priority
        return draft
    }
}
