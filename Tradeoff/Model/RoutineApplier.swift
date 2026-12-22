import Foundation
import SwiftData

/// Turns routines into real tasks on real days.
///
/// A day gets its routine tasks the first time it is shown. After that the tasks belong to the day:
/// edit or move them freely (shifting schedule). Editing a routine updates today and future days,
/// except tasks you already changed, started or completed on that day.
@MainActor
enum RoutineApplier {
    static func ensureMaterialized(_ date: Date, in context: ModelContext) {
        let key = DayKey.key(for: date)
        let existing = FetchDescriptor<DayRecord>(predicate: #Predicate { $0.dayKey == key })
        if ((try? context.fetchCount(existing)) ?? 0) > 0 { return }

        let weekday = AppClock.calendar.component(.weekday, from: date)
        for routine in allRoutines(context) where routine.isActive && routine.weekdays.contains(weekday) {
            for block in routine.blocks {
                context.insert(TaskItem(dayKey: key, draft: block, routineID: routine.id))
            }
        }
        context.insert(DayRecord(dayKey: key))
    }

    /// Re-syncs a routine's tasks on today and every future day that was already created.
    static func reapply(_ routine: Routine, in context: ModelContext) {
        let today = DayKey.key(for: .now)
        let items = ((try? context.fetch(FetchDescriptor<TaskItem>())) ?? []).filter { $0.dayKey >= today }

        // Remove untouched tasks from this routine.
        var kept: [TaskItem] = []
        for item in items where item.routineID == routine.id {
            if !item.isCustomized && item.status == .planned {
                context.delete(item)
            } else {
                kept.append(item)
            }
        }

        // Re-create them from the routine's current blocks.
        guard routine.isActive else { return }
        let records = ((try? context.fetch(FetchDescriptor<DayRecord>())) ?? []).filter { $0.dayKey >= today }
        for record in records {
            guard let date = DayKey.date(from: record.dayKey),
                  routine.weekdays.contains(AppClock.calendar.component(.weekday, from: date)) else { continue }
            for block in routine.blocks {
                let alreadyThere = kept.contains { $0.dayKey == record.dayKey && $0.routineBlockID == block.id }
                if !alreadyThere {
                    context.insert(TaskItem(dayKey: record.dayKey, draft: block, routineID: routine.id))
                }
            }
        }
    }

    static func delete(_ routine: Routine, in context: ModelContext) {
        routine.isActive = false
        reapply(routine, in: context)
        context.delete(routine)
    }

    /// First launch: a simple everyday routine with a wake-up and a wind-down.
    static func seedIfNeeded(in context: ModelContext) {
        let key = "didSeedRoutines"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        guard allRoutines(context).isEmpty else { return }
        context.insert(Routine(name: "Every day", weekdays: Array(1...7), blocks: [
            TaskDraft(title: "Wake up", icon: "alarm.fill", colorName: TaskColor.coral.rawValue,
                      start: 7 * 60, duration: 15, categoryID: "other", isHard: true, priority: 6),
            TaskDraft(title: "Wind down", icon: "moon.fill", colorName: TaskColor.blue.rawValue,
                      start: 22 * 60 + 30, duration: 30, categoryID: "sleep", isHard: true, priority: 6),
        ]))
    }

    /// One-time update for data saved by earlier versions:
    /// gaming → free time, homework → study, and wake-up / wind-down become fixed (everything else is flexible).
    static func migrateIfNeeded(in context: ModelContext) {
        let key = "migration.v2.categories"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)

        let renamed = ["gaming": "free", "homework": "study"]
        let anchors: Set<String> = ["wake up", "wind down"]

        for item in (try? context.fetch(FetchDescriptor<TaskItem>())) ?? [] {
            if let new = renamed[item.categoryID] { item.categoryID = new }
            if anchors.contains(item.title.lowercased()) { item.isHard = true }
        }
        for routine in allRoutines(context) {
            routine.blocks = routine.blocks.map { block in
                var block = block
                if let new = renamed[block.categoryID] { block.categoryID = new }
                if anchors.contains(block.title.lowercased()) { block.isHard = true }
                return block
            }
        }
        try? context.save()
    }

    private static func allRoutines(_ context: ModelContext) -> [Routine] {
        (try? context.fetch(FetchDescriptor<Routine>(sortBy: [SortDescriptor(\.createdAt)]))) ?? []
    }
}
