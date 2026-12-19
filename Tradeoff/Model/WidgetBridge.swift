import Foundation
import WidgetKit
import ActivityKit
import SwiftData

/// Hands today's plan to the Home Screen widget and keeps the Live Activity in step with the block that's on now.
/// Runs whenever the app saves or comes to the front. iOS doesn't let the app run in the background,
/// so the widget gets a whole day of timeline entries and the Live Activity shows a live countdown.
@MainActor
enum WidgetBridge {
    static let liveActivityKey = "liveActivityOn"

    static func publish(_ items: [TaskItem], now: Date = .now) {
        let blocks = widgetBlocks(items)

        if let url = WidgetStore.fileURL, let data = try? JSONEncoder().encode(blocks) {
            try? data.write(to: url, options: .atomic)
            WidgetCenter.shared.reloadAllTimelines()
        }
        updateLiveActivity(items: items, blocks: blocks, now: now)
    }

    /// Activities aren't Sendable, so tasks get their ids and look them up again.
    private static func endActivities(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        Task {
            for activity in Activity<TaskActivityAttributes>.activities where ids.contains(activity.id) {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    private static func widgetBlocks(_ items: [TaskItem]) -> [WidgetBlock] {
        items.compactMap { item -> WidgetBlock? in
            guard let day = DayKey.date(from: item.dayKey) else { return nil }
            let start = day.addingTimeInterval(TimeInterval(item.start * 60))
            return WidgetBlock(id: item.id.uuidString, title: item.title, icon: item.icon, colorHex: item.color.hex,
                               start: start, end: start.addingTimeInterval(TimeInterval(item.duration * 60)),
                               started: item.status == .started, done: item.isDone)
        }
        .sorted { $0.start < $1.start }
    }

    /// While the app is open: start the Live Activity when a new task begins, even if nothing was saved.
    /// Doesn't touch the widget, which already has entries for every start and end.
    static func refreshLiveActivity(in context: ModelContext, now: Date = .now) {
        let key = DayKey.key(for: now)
        let items = (try? context.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { $0.dayKey == key }))) ?? []
        updateLiveActivity(items: items, blocks: widgetBlocks(items), now: now)
    }

    private static func updateLiveActivity(items: [TaskItem], blocks: [WidgetBlock], now: Date) {
        let on = UserDefaults.standard.object(forKey: liveActivityKey) as? Bool ?? true
        let running = Activity<TaskActivityAttributes>.activities
        let currentID = blocks.current(at: now)?.id
        let current = items.first { $0.id.uuidString == currentID }

        guard on, ActivityAuthorizationInfo().areActivitiesEnabled, let current,
              let day = DayKey.date(from: current.dayKey) else {
            endActivities(running.map(\.id))
            return
        }

        let start = day.addingTimeInterval(TimeInterval(current.start * 60))
        let end = start.addingTimeInterval(TimeInterval(current.duration * 60))
        let next = blocks.first { $0.start >= end && !$0.done }
        let state = TaskActivityAttributes.ContentState(
            title: current.title, icon: current.icon, colorHex: current.color.hex, start: start, end: end,
            started: current.status == .started, nextTitle: next?.title, nextStart: next?.start,
            remindAt: AppState.shared.snoozedUntil[current.id].flatMap { $0 > now ? $0 : nil })
        let content = ActivityContent(state: state, staleDate: end)
        let id = current.id.uuidString

        endActivities(running.filter { $0.attributes.taskID != id }.map(\.id))
        if let existing = running.first(where: { $0.attributes.taskID == id }) {
            if existing.content.state != state {
                let activityID = existing.id
                Task {
                    for activity in Activity<TaskActivityAttributes>.activities where activity.id == activityID {
                        await activity.update(content)
                    }
                }
            }
        } else {
            _ = try? Activity.request(attributes: TaskActivityAttributes(taskID: id), content: content)
        }
    }
}
