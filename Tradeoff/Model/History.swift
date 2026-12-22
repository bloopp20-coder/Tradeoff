import Foundation
import SwapEngine
import SwiftData

/// One thing that happened to a task, kept for the History screen and weekly stats.
@Model
final class HistoryEvent {
    enum Kind: String, CaseIterable {
        case started, completed, swapped, skipped, moved, replanned, snoozed

        /// Counts as missing the task.
        var isMiss: Bool { [.swapped, .skipped, .moved, .replanned].contains(self) }
        var isHit: Bool { self == .started || self == .completed }

        var icon: String {
            switch self {
            case .started: "play.circle.fill"
            case .completed: "checkmark.circle.fill"
            case .swapped: "arrow.left.arrow.right.circle.fill"
            case .skipped: "forward.circle.fill"
            case .moved: "arrow.uturn.forward.circle.fill"
            case .replanned: "arrow.clockwise.circle.fill"
            case .snoozed: "clock.fill"
            }
        }
    }

    var id: UUID = UUID()
    var date: Date = Date()
    var dayKey: String = ""
    var kindRaw: String = Kind.started.rawValue
    var taskID: UUID?
    var taskTitle: String = ""
    var categoryID: String = "other"
    /// What the user did instead (for swaps).
    var otherCategoryID: String?
    var summary: String = ""
    /// The undoable change this came from, so Undo can remove it too.
    var batchID: UUID?
    /// Where the task was planned (minute of the day) when this happened. For patterns.
    var plannedStart: Int?
    /// For a start: minutes after the planned time.
    var minutesLate: Int?

    init(kind: Kind, item: TaskItem, summary: String, other: String? = nil, batchID: UUID? = nil) {
        self.kindRaw = kind.rawValue
        self.dayKey = item.dayKey
        self.taskID = item.id
        self.taskTitle = item.title
        self.categoryID = item.categoryID
        self.otherCategoryID = other
        self.summary = summary
        self.batchID = batchID
        self.plannedStart = item.start
    }

    var kind: Kind { Kind(rawValue: kindRaw) ?? .started }
}

@MainActor
enum HistoryLog {
    /// - Parameter plannedStart: where the task was before this change moved it (defaults to where it is now).
    static func record(_ kind: HistoryEvent.Kind, _ item: TaskItem, summary: String, other: String? = nil,
                       batchID: UUID? = nil, plannedStart: Int? = nil, now: Date = .now, in context: ModelContext) {
        let event = HistoryEvent(kind: kind, item: item, summary: summary, other: other, batchID: batchID)
        if let plannedStart { event.plannedStart = plannedStart }
        if kind == .started, item.dayKey == DayKey.key(for: now), let planned = event.plannedStart {
            event.minutesLate = max(0, TimeFormat.minuteOfDay(now) - planned)
        }
        context.insert(event)
    }

    /// Removes what an undone change had recorded.
    static func remove(batch: UUID, in context: ModelContext) {
        let descriptor = FetchDescriptor<HistoryEvent>(predicate: #Predicate { $0.batchID == batch })
        for event in (try? context.fetch(descriptor)) ?? [] { context.delete(event) }
    }

    /// Unticking a task takes back its "done".
    static func removeCompleted(taskID: UUID, in context: ModelContext) {
        let done = HistoryEvent.Kind.completed.rawValue
        let descriptor = FetchDescriptor<HistoryEvent>(predicate: #Predicate {
            $0.taskID == taskID && $0.kindRaw == done
        })
        for event in (try? context.fetch(descriptor)) ?? [] { context.delete(event) }
    }
}

/// Made-up history for trying the Patterns cards (Settings › Developer). All of it shares one
/// batch id, so it can be removed again without touching real history.
@MainActor
enum SampleHistory {
    static let batch = UUID(uuidString: "5A3B1E00-0000-4000-8000-000000000001")!

    static func add(in context: ModelContext, now: Date = .now) {
        let calendar = AppClock.calendar
        func event(_ kind: HistoryEvent.Kind, _ title: String, _ category: String, daysAgo: Int, at start: Int,
                   late: Int? = nil, instead: String? = nil) {
            let day = calendar.date(byAdding: .day, value: -daysAgo, to: calendar.startOfDay(for: now))!
            let item = TaskItem(dayKey: DayKey.key(for: day),
                                draft: TaskDraft(title: title, start: start, categoryID: category))
            let e = HistoryEvent(kind: kind, item: item, summary: "\(title) (sample).", other: instead, batchID: batch)
            e.date = WallClock.date(dayKey: DayKey.key(for: day), minute: start + (late ?? 0),
                                    zoneID: AppClock.zoneID) ?? day
            e.plannedStart = start
            e.minutesLate = late
            context.insert(e)
        }
        // Exercise: missed in the evening, done in the morning.
        for d in [2, 5, 9, 12] { event(.moved, "Gym", "exercise", daysAgo: d, at: 20 * 60) }
        event(.completed, "Gym", "exercise", daysAgo: 16, at: 20 * 60)
        for d in [3, 7, 14] { event(.started, "Morning run", "exercise", daysAgo: d, at: 7 * 60 + 30, late: 2) }
        // Homework: started about 20 min late most days.
        for (d, late) in [(1, 22), (4, 18), (6, 25), (8, 15), (11, 20)] {
            event(.started, "Homework", "study", daysAgo: d, at: 16 * 60 + 30, late: late)
        }
        // Study swapped for free time.
        for d in [2, 6, 10, 13] { event(.swapped, "Study", "study", daysAgo: d, at: 18 * 60, instead: "free") }
        try? context.save()
    }

    static func exists(in context: ModelContext) -> Bool {
        let id = batch
        let descriptor = FetchDescriptor<HistoryEvent>(predicate: #Predicate { $0.batchID == id })
        return ((try? context.fetchCount(descriptor)) ?? 0) > 0
    }

    static func remove(in context: ModelContext) {
        HistoryLog.remove(batch: batch, in: context)
        try? context.save()
    }
}
