import Foundation
import SwapEngine
import SwiftData
import UserNotifications

/// The one-minute look back at the end of the day: what got done, and moving the rest to tomorrow.
@MainActor
enum EveningReview {
    static let settingKey = "eveningReview"
    static let reviewedKey = "reviewedDay"
    nonisolated static let category = "REVIEW"
    nonisolated static let dayKeyInfo = "reviewDay"

    static var isOn: Bool { UserDefaults.standard.object(forKey: settingKey) as? Bool ?? true }

    static func isReviewed(_ dayKey: String) -> Bool {
        UserDefaults.standard.string(forKey: reviewedKey) == dayKey
    }

    static func markReviewed(_ dayKey: String) {
        UserDefaults.standard.set(dayKey, forKey: reviewedKey)
    }

    /// When Wind down (the day's last fixed Sleep task) starts, or 30 min before the end of the day.
    static func minute(for items: [TaskItem]) -> Int {
        let endOfDay = UserDefaults.standard.object(forKey: "endOfDay") as? Int ?? 23 * 60
        let windDown = items.filter { $0.isHard && $0.categoryID == "sleep" && $0.start >= 17 * 60 }.map(\.start).max()
        return windDown ?? endOfDay - 30
    }

    /// Show the "Review your day" card on today's timeline.
    static func isDue(_ items: [TaskItem], dayKey: String, now: Int) -> Bool {
        isOn && !isReviewed(dayKey) && now >= minute(for: items) && items.contains { !$0.isHard }
    }

    /// What didn't happen: flexible tasks that were neither started nor finished.
    static func unfinished(_ items: [TaskItem]) -> [TaskItem] {
        items.filter { !$0.isHard && $0.calendarEventID == nil && !$0.isDone && $0.status != .started }
    }

    static func finished(_ items: [TaskItem]) -> [TaskItem] {
        items.filter { !$0.isHard && $0.calendarEventID == nil && ($0.isDone || $0.status == .started) }
    }

    /// The notification at Wind down. Tapping it opens the review.
    static func request(dayKey: String, items: [TaskItem], now: Date) -> (Date, UNNotificationRequest)? {
        guard isOn, !isReviewed(dayKey), items.contains(where: { !$0.isHard }),
              let fire = WallClock.date(dayKey: dayKey, minute: minute(for: items), zoneID: AppClock.zoneID)
        else { return nil }
        guard fire > now else { return nil }
        let content = UNMutableNotificationContent()
        content.title = "How did today go?"
        content.body = "See what got done and move the rest to tomorrow. Takes a minute."
        content.sound = .default
        content.categoryIdentifier = category
        content.userInfo = [dayKeyInfo: dayKey]
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: fire)
        let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
        return (fire, UNNotificationRequest(identifier: "review-\(dayKey)", content: content, trigger: trigger))
    }
}
