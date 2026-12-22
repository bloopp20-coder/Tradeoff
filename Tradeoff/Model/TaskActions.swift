import Foundation
import SwiftData
import AppIntents

/// What the Lock Screen buttons, widget buttons and Siri commands do. Runs inside the app,
/// often without its window showing, so it works straight on the stored tasks.
@MainActor
enum TaskActions {
    private static var context: ModelContext { AppDelegate.container.mainContext }

    private static func item(_ id: String) -> TaskItem? {
        guard let uuid = UUID(uuidString: id) else { return nil }
        return try? context.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { $0.id == uuid })).first
    }

    /// The task whose time is now: the one Siri means by "my task".
    static func current(now: Date = .now) -> TaskItem? {
        let minute = TimeFormat.minuteOfDay(now)
        return CheckInService.items(on: DayKey.key(for: now), in: context)
            .filter { !$0.isDone && $0.calendarEventID == nil && $0.start <= minute && minute < $0.end }
            .sorted { ($0.status == .started ? 1 : 0, -$0.start) < ($1.status == .started ? 1 : 0, -$1.start) }
            .first
    }

    static func next(after now: Date = .now) -> TaskItem? {
        let minute = TimeFormat.minuteOfDay(now)
        return CheckInService.items(on: DayKey.key(for: now), in: context)
            .first { !$0.isDone && $0.start > minute }
    }

    @discardableResult
    static func start(taskID: String) -> String {
        guard let item = item(taskID) else { return "That task isn't on your plan anymore." }
        return start(item)
    }

    private static func start(_ item: TaskItem) -> String {
        if item.status == .started { return "\(item.title) is already started." }
        CheckInService.start(item, in: context)
        return "\(item.title) is started. You've got until \(TimeFormat.time(item.end))."
    }

    @discardableResult
    static func snooze(taskID: String) -> String {
        guard let item = item(taskID) else { return "That task isn't on your plan anymore." }
        return snooze(item)
    }

    private static func snooze(_ item: TaskItem) -> String {
        CheckInService.snooze(item)
        NotificationScheduler.reschedule(in: context)
        let at = Date.now.addingTimeInterval(600).formatted(date: .omitted, time: .shortened)
        return "Okay. I'll ask about \(item.title) again at \(at)."
    }

    @discardableResult
    static func complete(taskID: String) -> String {
        guard let item = item(taskID) else { return "That task isn't on your plan anymore." }
        guard !item.isDone else { return "\(item.title) is already done." }
        item.status = .completed
        item.log("Marked done from the Lock Screen.")
        HistoryLog.record(.completed, item, summary: "Finished \(item.title).", in: context)
        try? context.save()
        NotificationScheduler.clearDelivered(for: item.id)
        NotificationScheduler.reschedule(in: context)
        return "Nice. \(item.title) is done."
    }

    static func startCurrent() -> String {
        guard let item = current() else {
            if let next = next() { return "Nothing is planned right now. Next is \(next.title) at \(TimeFormat.time(next.start))." }
            return "Nothing is planned right now."
        }
        return start(item)
    }

    static func snoozeCurrent() -> String {
        guard let item = current(), item.status != .started else {
            return current() == nil ? "Nothing is planned right now." : "That task is already started."
        }
        return snooze(item)
    }

    static func whatsNext() -> String {
        var parts: [String] = []
        if let item = current() {
            parts.append("Now: \(item.title), until \(TimeFormat.time(item.end))\(item.status == .started ? "" : ", not started yet").")
        }
        if let next = next() {
            parts.append("Next: \(next.title) at \(TimeFormat.time(next.start)).")
        }
        return parts.isEmpty ? "Nothing else is planned today." : parts.joined(separator: " ")
    }

    /// "I'm doing something else": opens the app at "What are you doing instead?".
    static func somethingElse() -> String? {
        guard let item = current(), item.status != .started else { return nil }
        AppState.shared.checkInSkipsQuestion = true
        AppState.shared.checkInTaskID = item.id
        return item.title
    }
}

// MARK: - Siri and Shortcuts only

struct WhatsNextIntent: AppIntent {
    static let title: LocalizedStringResource = "What's next"
    static let description = IntentDescription("Tells you the task that's on now and the one after it.")

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = await TaskActions.whatsNext()
        return .result(dialog: "\(message)")
    }
}

struct SomethingElseIntent: AppIntent {
    static let title: LocalizedStringResource = "I'm doing something else"
    static let description = IntentDescription("Opens Tradeoff to swap the task that's on now for what you're doing.")
    static let openAppWhenRun = true

    func perform() async throws -> some IntentResult & ProvidesDialog {
        if let title = await TaskActions.somethingElse() {
            return .result(dialog: "What are you doing instead of \(title)?")
        }
        return .result(dialog: "There's no task waiting to start right now.")
    }
}

struct TradeoffShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: StartCurrentTaskIntent(),
                    phrases: ["I started in \(.applicationName)",
                              "Start my task in \(.applicationName)",
                              "I'm on it in \(.applicationName)"],
                    shortTitle: "I started", systemImageName: "play.fill")
        AppShortcut(intent: SnoozeCurrentTaskIntent(),
                    phrases: ["Not yet in \(.applicationName)",
                              "Ask me later in \(.applicationName)"],
                    shortTitle: "Not yet", systemImageName: "clock")
        AppShortcut(intent: WhatsNextIntent(),
                    phrases: ["What's next in \(.applicationName)",
                              "What should I do now in \(.applicationName)"],
                    shortTitle: "What's next", systemImageName: "list.bullet")
        AppShortcut(intent: SomethingElseIntent(),
                    phrases: ["I'm doing something else in \(.applicationName)"],
                    shortTitle: "Doing something else", systemImageName: "arrow.left.arrow.right")
        AppShortcut(intent: SyncTradeoffIntent(),
                    phrases: ["Sync \(.applicationName)"],
                    shortTitle: "Sync Tradeoff", systemImageName: "arrow.triangle.2.circlepath")
    }

    static let shortcutTileColor: ShortcutTileColor = .purple
}
