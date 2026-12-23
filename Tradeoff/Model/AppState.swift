import Foundation
import Observation
import SwapEngine

/// App-wide state shared between the notification delegate and the UI.
@MainActor @Observable
final class AppState {
    static let shared = AppState()

    /// Task the user should be asked about now (from a tapped notification or the in-app missed check).
    var checkInTaskID: UUID?

    /// Tasks the user said "not now" to, and when to nudge again. Saved, so it survives a restart.
    var snoozedUntil: [UUID: Date] = AppState.loadSnoozes() {
        didSet { AppState.saveSnoozes(snoozedUntil) }
    }

    /// The user already said they're doing something else (⇄ or the notification button): skip "Did you start?".
    var checkInSkipsQuestion = false

    /// The check-in was opened by tapping a notification that already asked the question out loud,
    /// so the sheet starts listening straight away instead of asking again.
    var checkInListensAtOnce = false

    /// The day whose evening review is open.
    var reviewDayKey: String?

    /// The command sheet ("move gym to tomorrow at 6"). `commandListens` starts the mic at once.
    var showCommands = false
    var commandListens = false

    /// Today no longer fits: the "what should give?" sheet is open with this report.
    var overload: OverloadAdvisor.Report?
    /// Calendar changes waiting for a yes (deletes, conflicts on Fixed or Critical tasks, look-alikes).
    var syncReviewCount = 0

    /// A message you shared, open in its sheet.
    var sharedMessage: SharedMessage?
    /// A reply to show because Shortcuts reported back about it.
    var openReply: UUID?

    /// An emailed invite, open in its sheet, and the ones you said "Later" to since opening the app.
    var openInvite: SyncReview?
    var laterInvites: Set<String> = []

    /// Days that don't fit and are waiting for an answer. Shown as a badge.
    var overloadedDays: Set<String> = []

    /// Bumped to bring the timeline tab to the front.
    var showTimeline = 0

    /// The last applied check-in, so it can be undone.
    var lastCheckIn: CheckInRecord?

    private init() {}

    private static let snoozeKey = "snoozedUntil"

    private static func loadSnoozes() -> [UUID: Date] {
        let raw = UserDefaults.standard.dictionary(forKey: snoozeKey) as? [String: Double] ?? [:]
        var out: [UUID: Date] = [:]
        for (key, time) in raw where time > Date.now.timeIntervalSince1970 - 86_400 {
            if let id = UUID(uuidString: key) { out[id] = Date(timeIntervalSince1970: time) }
        }
        return out
    }

    private static func saveSnoozes(_ snoozes: [UUID: Date]) {
        let raw = Dictionary(uniqueKeysWithValues: snoozes.map { ($0.key.uuidString, $0.value.timeIntervalSince1970) })
        UserDefaults.standard.set(raw, forKey: snoozeKey)
    }

    func isSnoozed(_ id: UUID, now: Date = .now) -> Bool {
        guard let until = snoozedUntil[id] else { return false }
        return until > now
    }
}

/// Everything needed to put a day back the way it was before a check-in.
struct CheckInRecord: Identifiable {
    let id = UUID()
    let summary: String
    let dayKey: String
    /// Every task on the affected days before the change.
    let snapshot: [TaskSnapshot]
    /// Tasks created by the change (removed again on undo).
    let createdIDs: Set<UUID>
}

/// A full copy of one task's stored fields.
struct TaskSnapshot {
    let id: UUID
    let dayKey: String
    let draft: TaskDraft
    let statusRaw: String
    let routineID: UUID?
    let routineBlockID: UUID?
    let isCustomized: Bool
    let createdAt: Date
    let postponeCount: Int
    let activityLog: [String]
    let calendarEventID: String?

    init(_ item: TaskItem) {
        id = item.id
        dayKey = item.dayKey
        draft = item.draft
        statusRaw = item.statusRaw
        routineID = item.routineID
        routineBlockID = item.routineBlockID
        isCustomized = item.isCustomized
        createdAt = item.createdAt
        postponeCount = item.postponeCount
        activityLog = item.activityLog
        calendarEventID = item.calendarEventID
    }

    func restore(into item: TaskItem) {
        item.dayKey = dayKey
        item.apply(draft)
        item.statusRaw = statusRaw
        item.routineID = routineID
        item.routineBlockID = routineBlockID
        item.isCustomized = isCustomized
        item.createdAt = createdAt
        item.postponeCount = postponeCount
        item.activityLog = activityLog
        item.calendarEventID = calendarEventID
    }
}
