import Foundation
import EventKit
import SwiftData

/// Shows events from the iPhone's Calendar app on the timeline as fixed tasks.
/// Read-only and on-device: the Calendar app stays the source of truth, and each sync
/// brings the copies in line with it.
@MainActor
enum CalendarSync {
    static let settingKey = "showCalendar"
    private static let store = EKEventStore()

    static var isOn: Bool { UserDefaults.standard.bool(forKey: settingKey) }

    static var isAuthorized: Bool {
        EKEventStore.authorizationStatus(for: .event) == .fullAccess
    }

    /// Asks for access the first time. Returns whether access is granted.
    static func requestAccess() async -> Bool {
        if isAuthorized { return true }
        return (try? await store.requestFullAccessToEvents()) ?? false
    }

    /// Brings calendar copies for `days` in line with the Calendar app. Removes them all when the setting is off.
    static func sync(days: [Date], in context: ModelContext) {
        let keys = days.map(DayKey.key(for:))
        let descriptor = FetchDescriptor<TaskItem>(predicate: #Predicate { keys.contains($0.dayKey) })
        let existing = ((try? context.fetch(descriptor)) ?? []).filter { $0.calendarEventID != nil }

        guard isOn, isAuthorized, let first = days.min(), let last = days.max() else {
            existing.forEach(context.delete)
            return
        }

        let calendar = AppClock.calendar
        let start = calendar.startOfDay(for: first)
        let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: last)) ?? last
        // The linked Tradeoff calendar is synced as real tasks (HubSync), so it isn't shown again here.
        let linked = UserDefaults.standard.string(forKey: HubSync.calendarKey)
        let others = store.calendars(for: .event).filter { $0.calendarIdentifier != linked }
        let events = others.isEmpty ? [] :
            store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: others))

        var byID = Dictionary(existing.map { ($0.calendarEventID!, $0) }, uniquingKeysWith: { a, _ in a })
        var seen: Set<String> = []

        for event in events where !event.isAllDay {
            guard let eventStart = event.startDate, let eventEnd = event.endDate else { continue }
            let id = "\(event.calendarItemIdentifier)|\(Int(eventStart.timeIntervalSince1970))"
            let dayKey = DayKey.key(for: eventStart)
            let startMinute = TimeFormat.minuteOfDay(eventStart)
            let minutes = max(5, min(Int(eventEnd.timeIntervalSince(eventStart) / 60), 24 * 60 - startMinute))
            seen.insert(id)

            let item: TaskItem
            if let found = byID[id] {
                item = found
            } else {
                item = TaskItem(dayKey: dayKey, draft: TaskDraft(icon: "calendar", colorName: TaskColor.gray.rawValue,
                                                                 categoryID: "other", isHard: true, alerts: []))
                item.calendarEventID = id
                context.insert(item)
                byID[id] = item
            }
            // Only what's different: an assignment counts as an edit, and gets saved, synced and rescheduled.
            func set<Value: Equatable>(_ path: ReferenceWritableKeyPath<TaskItem, Value>, _ value: Value) {
                if item[keyPath: path] != value { item[keyPath: path] = value }
            }
            set(\.title, event.title?.isEmpty == false ? event.title! : "Event")
            set(\.dayKey, dayKey)
            set(\.start, startMinute)
            set(\.duration, minutes)
            set(\.isHard, true)
            set(\.hasAttendees, event.hasAttendees)
            set(\.reminderOffsets, [])   // the Calendar app sends its own alerts
            if let notes = event.notes, item.notes.isEmpty { item.notes = notes }
        }

        for item in existing where !seen.contains(item.calendarEventID!) {
            context.delete(item)
        }
    }
}
