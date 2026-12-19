import Foundation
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

    init(kind: Kind, item: TaskItem, summary: String, other: String? = nil, batchID: UUID? = nil) {
        self.kindRaw = kind.rawValue
        self.dayKey = item.dayKey
        self.taskID = item.id
        self.taskTitle = item.title
        self.categoryID = item.categoryID
        self.otherCategoryID = other
        self.summary = summary
        self.batchID = batchID
    }

    var kind: Kind { Kind(rawValue: kindRaw) ?? .started }
}

@MainActor
enum HistoryLog {
    static func record(_ kind: HistoryEvent.Kind, _ item: TaskItem, summary: String, other: String? = nil,
                       batchID: UUID? = nil, in context: ModelContext) {
        context.insert(HistoryEvent(kind: kind, item: item, summary: summary, other: other, batchID: batchID))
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
