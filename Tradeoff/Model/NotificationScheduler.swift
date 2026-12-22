import Foundation
import SwiftData
import UserNotifications
import SwapEngine

/// Local notifications only. iOS keeps at most 64 pending per app, so we always rebuild the
/// near-future set from the database. How many reminders and follow-ups a task gets depends on its
/// level (`ImportanceService`): Quiet tasks get none, Critical ones get several and break through Focus.
@MainActor
enum NotificationScheduler {
    static let checkInCategory = "CHECK_IN"
    static let doingItAction = "DOING_IT"
    static let somethingElseAction = "SOMETHING_ELSE"
    static let taskIDKey = "taskID"

    private static let limit = 60
    private static let center = UNUserNotificationCenter.current()

    static let snoozeAction = "SNOOZE"
    static let stopRemindingAction = "STOP_REMINDING"
    static let reminderCategory = "REMINDER"
    static let autoMoveKey = "autoMoveMissed"
    /// Minutes after the grace period at which the nudges repeat if the task still hasn't started.
    static let nudgeSteps = [0, 15, 30]

    static func registerCategories() {
        let start = UNNotificationAction(identifier: doingItAction, title: "Yes, I started",
                                         options: [], icon: UNNotificationActionIcon(systemImageName: "play.fill"))
        let snooze = UNNotificationAction(identifier: snoozeAction, title: "Not yet · in 10 min",
                                          options: [], icon: UNNotificationActionIcon(systemImageName: "clock"))
        let other = UNNotificationAction(identifier: somethingElseAction, title: "Doing something else…",
                                         options: [.foreground],
                                         icon: UNNotificationActionIcon(systemImageName: "arrow.left.arrow.right"))
        let stop = UNNotificationAction(identifier: stopRemindingAction, title: "Stop reminding me about this",
                                        options: [.destructive],
                                        icon: UNNotificationActionIcon(systemImageName: "bell.slash"))
        let checkIn = UNNotificationCategory(identifier: checkInCategory, actions: [start, snooze, other, stop],
                                             intentIdentifiers: [], options: [])
        let reminder = UNNotificationCategory(identifier: reminderCategory, actions: [stop],
                                              intentIdentifiers: [], options: [])
        let review = UNNotificationCategory(identifier: EveningReview.category, actions: [],
                                            intentIdentifiers: [], options: [])
        center.setNotificationCategories([checkIn, reminder, review])
    }

    /// Asks once; iOS remembers the answer.
    static func requestPermission() async {
        _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
    }

    static func authorizationStatus() async -> UNAuthorizationStatus {
        await center.notificationSettings().authorizationStatus
    }

    /// Replaces every pending notification with a fresh set for today and tomorrow.
    static func reschedule(in context: ModelContext) {
        let defaults = UserDefaults.standard
        let remindersOn = defaults.object(forKey: "remindersOn") as? Bool ?? true
        let checkInsOn = defaults.object(forKey: "checkInsOn") as? Bool ?? true
        let grace = defaults.object(forKey: "graceMinutes") as? Int ?? 10

        let now = Date.now
        let todayKey = DayKey.key(for: now)
        let keys = [todayKey, WallClock.key(todayKey, plusDays: 1, zoneID: AppClock.zoneID) ?? todayKey]

        // Levels for the coming week (the alarms look 7 days ahead), written before anything is scheduled.
        let week = (0..<7).compactMap { WallClock.key(todayKey, plusDays: $0, zoneID: AppClock.zoneID) }
        let weekItems = (try? context.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { week.contains($0.dayKey) }))) ?? []
        ImportanceService.refresh(weekItems, in: context, now: now)
        let items = weekItems.filter { keys.contains($0.dayKey) }
        let alarmsRing = AlarmScheduler.isActive

        var requests: [(Date, UNNotificationRequest)] = []
        for item in items where item.status == .planned && item.calendarEventID == nil {
            guard let start = item.startDate else { continue }
            let range = TimeFormat.range(item.start, item.end)
            // An Alarm-level task rings as an alarm. If alarms are off, it's reminded like a Critical task.
            let level: ImportanceLevel = item.level == .alarm && !alarmsRing ? .critical : item.level

            if remindersOn {
                for offset in level.leadMinutes {
                    let fire = start.addingTimeInterval(TimeInterval(-offset * 60))
                    guard fire > now else { continue }
                    let content = UNMutableNotificationContent()
                    content.title = offset == 0 ? "\(item.title) starts now"
                        : "\(item.title) in \(TimeFormat.duration(offset))"
                    content.body = range
                    content.sound = .default
                    content.categoryIdentifier = reminderCategory
                    content.userInfo = [taskIDKey: item.id.uuidString]
                    content.threadIdentifier = item.dayKey
                    content.interruptionLevel = level >= .critical ? .timeSensitive : .active
                    requests.append((fire, request("remind-\(item.id)-\(offset)", content, fire)))
                }
            }

            // "Did you start?" follow-ups, as many as the level allows, while the task is still running.
            if checkInsOn && level.followUps > 0 {
                let times = nudgeTimes(for: item, start: start, grace: grace, count: level.followUps)
                for fire in times where fire > now {
                    let content = nudgeContent(for: item, at: fire, start: start, isLast: fire == times.last)
                    content.categoryIdentifier = checkInCategory
                    content.userInfo = [taskIDKey: item.id.uuidString]
                    content.threadIdentifier = "nudge-\(item.id)"
                    content.interruptionLevel = level >= .critical ? .timeSensitive : .active
                    let stamp = Int(fire.timeIntervalSince1970)
                    requests.append((fire, request("nudge-\(item.id)-\(stamp)", content, fire)))
                }
            }
        }

        AlarmScheduler.sync(in: context, now: now)

        for key in keys {
            if let review = EveningReview.request(dayKey: key, items: items.filter { $0.dayKey == key }, now: now) {
                requests.append(review)
            }
        }

        WidgetBridge.publish(items, now: now)

        center.removeAllPendingNotificationRequests()
        for (_, request) in requests.sorted(by: { $0.0 < $1.0 }).prefix(limit) {
            center.add(request)
        }
    }

    /// When to nudge: after the grace period, then every 15 min (up to `count`), while at least 5 min of the task is left.
    /// A snooze replaces the nudges before it with one at the snooze time.
    /// A silent note that confirms what you just asked for from a notification (there's no screen to show it on).
    static func confirm(_ message: String) {
        let content = UNMutableNotificationContent()
        content.title = "Tradeoff"
        content.body = message
        content.interruptionLevel = .passive
        let request = UNNotificationRequest(identifier: "confirm-\(UUID())", content: content,
                                            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false))
        UNUserNotificationCenter.current().add(request)
    }

    private static func nudgeTimes(for item: TaskItem, start: Date, grace: Int, count: Int) -> [Date] {
        let end = start.addingTimeInterval(TimeInterval(item.duration * 60))
        var times = nudgeSteps.prefix(count).map { start.addingTimeInterval(TimeInterval((grace + $0) * 60)) }
        if let until = AppState.shared.snoozedUntil[item.id] {
            times = times.filter { $0 > until } + [until]
        }
        return times.filter { end.timeIntervalSince($0) >= 5 * 60 }.sorted()
    }

    /// Short, encouraging, and specific about how much time is still left.
    private static func nudgeContent(for item: TaskItem, at fire: Date, start: Date, isLast: Bool)
        -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        let end = start.addingTimeInterval(TimeInterval(item.duration * 60))
        let left = max(5, Int(end.timeIntervalSince(fire) / 60))
        let late = Int(fire.timeIntervalSince(start) / 60)
        let autoMove = UserDefaults.standard.object(forKey: autoMoveKey) as? Bool ?? true
        if isLast && late > 20 {
            content.title = "Last call: did you start \(item.title)?"
            content.body = autoMove
                ? "\(TimeFormat.duration(left)) left. Start now, or Tradeoff moves it to your next free slot."
                : "\(TimeFormat.duration(left)) left. Start now and still get it done."
        } else if late > 20 {
            content.title = "Still not started: \(item.title)?"
            content.body = "\(TimeFormat.duration(left)) left. Even 10 minutes counts."
        } else {
            content.title = "Did you start \(item.title)?"
            content.body = "\(TimeFormat.duration(left)) left, until \(TimeFormat.time(item.end)). Hold to answer."
        }
        content.sound = .default
        return content
    }

    /// Clears delivered nudges about a task once it has been dealt with.
    static func clearDelivered(for id: UUID) {
        Task {
            let delivered = await center.deliveredNotifications()
            let ids = delivered.map(\.request.identifier).filter { $0.hasPrefix("nudge-\(id)") }
            center.removeDeliveredNotifications(withIdentifiers: ids)
        }
    }

    private static func request(_ id: String, _ content: UNNotificationContent, _ date: Date) -> UNNotificationRequest {
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
        return UNNotificationRequest(identifier: id, content: content, trigger: trigger)
    }
}
