import EventKit
import Foundation
import SwiftData
import SwapEngine

/// Ties a Tradeoff task to its event in the linked calendar, with what both looked like at the last sync.
@Model
final class SyncLink {
    var taskID: UUID = UUID()
    /// The event's identifier, plus "|occurrence" for one occurrence of a repeating event.
    var eventKey: String = ""
    /// Title, real times and notes, as Tradeoff had them.
    var localFingerprint: String = ""
    /// Level and Fixed, mirrored into the event's notes block.
    var mirror: String = ""
    /// Title, real times and notes, as the calendar had them.
    var remoteFingerprint: String = ""
    var lastSynced: Date = Date()

    init(taskID: UUID, eventKey: String) {
        self.taskID = taskID
        self.eventKey = eventKey
    }
}

/// Something sync won't do without a yes: deleting, overwriting a Fixed or Critical edit, or merging.
struct SyncReview: Codable, Hashable, Identifiable {
    enum Kind: String, Codable { case conflict, deleteInCalendar, deleteInTradeoff, duplicate }
    var kind: Kind
    var taskID: UUID?
    var eventKey: String?
    var title: String
    var id: String { "\(kind.rawValue)|\(taskID?.uuidString ?? "")|\(eventKey ?? "")" }

    var question: String {
        switch kind {
        case .conflict: "\(title) was changed in Tradeoff and in Google Calendar. Which version should stay?"
        case .deleteInCalendar: "\(title) was deleted in Tradeoff. Delete it from Google Calendar too?"
        case .deleteInTradeoff: "\(title) was deleted in Google Calendar. Remove it from Tradeoff too?"
        case .duplicate: "\(title) is in both, at about the same time. Are they the same event?"
        }
    }
}

/// Two-way sync with one calendar you confirm (the "Tradeoff" calendar in your Google account),
/// through the iPhone's own calendar store. No Google sign-in and no internet code in the app:
/// iOS sends changes to Google when it's online, and fetches Google's when it next checks.
///
/// Rules:
/// - Writes only to the confirmed calendar. Other calendars are never changed.
/// - Writes only what changed since the last sync, so its own writes coming back are ignored.
/// - Edited in both places: the newer wins and you're told. For Fixed or Critical tasks it asks.
/// - Deleting, in either direction, asks first. So does merging look-alikes.
/// - Routine tasks stay out unless you turn them on, so Google isn't flooded with daily "Wake up".
@MainActor
enum HubSync {
    static let calendarKey = "hub.calendarID"
    static let routinesKey = "hub.includeRoutines"
    private static let reviewsKey = "hub.reviews"
    private static let lastSyncKey = "hub.lastSync"
    private static let notDuplicatesKey = "hub.notDuplicates"
    static let store = EKEventStore()
    private static var running = false

    // MARK: Setup

    static var linkedCalendar: EKCalendar? {
        guard CalendarSync.isAuthorized, let id = UserDefaults.standard.string(forKey: calendarKey) else { return nil }
        return store.calendar(withIdentifier: id)
    }

    static var isLinked: Bool { linkedCalendar != nil }

    /// Calendars named "Tradeoff" that can be written to, Google ones first.
    static func candidates() -> [EKCalendar] {
        store.calendars(for: .event)
            .filter { $0.allowsContentModifications && $0.title.trimmingCharacters(in: .whitespaces).lowercased() == "tradeoff" }
            .sorted { isGoogle($0) && !isGoogle($1) }
    }

    static func isGoogle(_ calendar: EKCalendar) -> Bool {
        calendar.source.sourceType == .calDAV && calendar.source.title.lowercased().contains("gmail")
            || calendar.source.title.lowercased().contains("google")
    }

    static func link(_ calendar: EKCalendar) {
        UserDefaults.standard.set(calendar.calendarIdentifier, forKey: calendarKey)
    }

    static func unlink(in context: ModelContext) {
        UserDefaults.standard.removeObject(forKey: calendarKey)
        for link in (try? context.fetch(FetchDescriptor<SyncLink>())) ?? [] { context.delete(link) }
        reviews = []
        try? context.save()
    }

    static var lastSync: Date? { UserDefaults.standard.object(forKey: lastSyncKey) as? Date }

    static var reviews: [SyncReview] {
        get {
            guard let data = UserDefaults.standard.data(forKey: reviewsKey) else { return [] }
            return (try? JSONDecoder().decode([SyncReview].self, from: data)) ?? []
        }
        set {
            UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: reviewsKey)
            AppState.shared.syncReviewCount = newValue.count
        }
    }

    private static func ask(_ review: SyncReview) {
        guard !reviews.contains(review) else { return }
        reviews.append(review)
        NotificationScheduler.confirm("\(review.question) Answer in Settings › Connections.")
    }

    private static func isPending(taskID: UUID? = nil, eventKey: String? = nil) -> Bool {
        reviews.contains { (taskID != nil && $0.taskID == taskID) || (eventKey != nil && $0.eventKey == eventKey) }
    }

    // MARK: Sync

    struct Summary { var pushed = 0, pulled = 0, created = 0, imported = 0 }

    /// Compares yesterday to 14 days ahead in both directions and repairs any difference.
    @discardableResult
    static func sync(in context: ModelContext, now: Date = .now) -> Summary {
        var summary = Summary()
        guard !running, let calendar = linkedCalendar else { return summary }
        running = true
        defer { running = false }

        let cal = AppClock.calendar
        let windowStart = cal.date(byAdding: .day, value: -1, to: cal.startOfDay(for: now)) ?? now
        let windowEnd = cal.date(byAdding: .day, value: 15, to: cal.startOfDay(for: now)) ?? now
        let events = store.events(matching: store.predicateForEvents(withStart: windowStart, end: windowEnd,
                                                                     calendars: [calendar]))
            .filter { !$0.isAllDay }
        var eventsByKey = Dictionary(events.map { (key(of: $0), $0) }, uniquingKeysWith: { a, _ in a })

        let links = (try? context.fetch(FetchDescriptor<SyncLink>())) ?? []
        let allTasks = (try? context.fetch(FetchDescriptor<TaskItem>())) ?? []
        let tasksByID = Dictionary(allTasks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var linkedTasks: Set<UUID> = []
        var linkedEvents: Set<String> = []
        var changed = false

        // 1. Pairs that were synced before.
        for link in links {
            let task = tasksByID[link.taskID]
            let event = eventsByKey[link.eventKey] ?? lookUp(link.eventKey, in: calendar)
            linkedTasks.insert(link.taskID)
            linkedEvents.insert(link.eventKey)
            switch (task, event) {
            case (nil, nil):
                context.delete(link); changed = true
            case (nil, let event?):
                if !isPending(eventKey: link.eventKey) {
                    ask(SyncReview(kind: .deleteInCalendar, taskID: link.taskID, eventKey: link.eventKey,
                                   title: event.title ?? "An event"))
                }
            case (let task?, nil):
                // Gone from the calendar, or just outside the window: only a missing event in the window counts.
                if let start = task.startDate, start >= windowStart, start < windowEnd, !isPending(taskID: task.id) {
                    ask(SyncReview(kind: .deleteInTradeoff, taskID: task.id, eventKey: link.eventKey, title: task.title))
                }
            case (let task?, let event?):
                if reconcile(task, event, link, summary: &summary) { changed = true }
            }
        }

        // 2. Events that aren't linked yet: made in Google, by the Gmail task, or links lost on reinstall.
        let notDuplicates = Set(UserDefaults.standard.stringArray(forKey: notDuplicatesKey) ?? [])
        let unlinkedTasks = allTasks.filter { eligible($0, windowStart: windowStart, windowEnd: windowEnd)
            && !linkedTasks.contains($0.id) }
        for (eventKey, event) in eventsByKey where !linkedEvents.contains(eventKey) {
            let parsed = SyncNotes.parse(event.notes)
            if let id = parsed.id, let task = tasksByID[id] {
                // Same task, link was lost: link it, and let the calendar's version count as changed.
                let link = SyncLink(taskID: task.id, eventKey: eventKey)
                link.localFingerprint = localFingerprint(task)
                link.mirror = mirror(task)
                context.insert(link)
                linkedTasks.insert(task.id)
                if reconcile(task, event, link, summary: &summary) { changed = true }
                changed = true
                continue
            }
            if !isPending(eventKey: eventKey), let start = event.startDate,
               let twin = unlinkedTasks.first(where: { t in
                   t.startDate.map { SyncRules.looksSame(t.title, $0, event.title ?? "", start) } ?? false
                       && !notDuplicates.contains("\(t.id.uuidString)|\(eventKey)") }) {
                ask(SyncReview(kind: .duplicate, taskID: twin.id, eventKey: eventKey, title: twin.title))
                continue
            }
            if isPending(eventKey: eventKey) { continue }
            if let task = importEvent(event, parsed: parsed, in: context) {
                let link = SyncLink(taskID: task.id, eventKey: key(of: event))
                writeBlock(task, to: event)
                record(link, task: task, event: event)
                context.insert(link)
                linkedTasks.insert(task.id)
                eventsByKey[link.eventKey] = event
                summary.imported += 1
                changed = true
            }
        }

        // 3. Tradeoff tasks not in the calendar yet.
        for task in unlinkedTasks where !linkedTasks.contains(task.id) && !isPending(taskID: task.id) {
            guard let event = createEvent(for: task, in: calendar) else { continue }
            let link = SyncLink(taskID: task.id, eventKey: key(of: event))
            record(link, task: task, event: event)
            context.insert(link)
            summary.created += 1
            changed = true
        }

        try? store.commit()
        if changed { try? context.save() }
        UserDefaults.standard.set(now, forKey: lastSyncKey)
        AppState.shared.syncReviewCount = reviews.count
        return summary
    }

    /// One linked pair. Returns whether anything was written.
    private static func reconcile(_ task: TaskItem, _ event: EKEvent, _ link: SyncLink, summary: inout Summary) -> Bool {
        let localNow = localFingerprint(task)
        let remoteNow = remoteFingerprint(event)
        let localChanged = localNow != link.localFingerprint
        let remoteChanged = remoteNow != link.remoteFingerprint
        let mirrorChanged = mirror(task) != link.mirror
        let action = SyncRules.decide(localChanged: localChanged, remoteChanged: remoteChanged,
                                      localModified: task.modifiedAt,
                                      remoteModified: event.lastModifiedDate ?? .distantPast,
                                      isProtected: task.isHard || task.level >= .critical)
        switch action {
        case .nothing:
            guard mirrorChanged else { return false }
            writeBlock(task, to: event)
        case .push, .pushNewer:
            write(task, to: event)
            summary.pushed += 1
            if action == .pushNewer {
                NotificationScheduler.confirm("\(task.title) was changed in both places. Kept Tradeoff's version, it was newer.")
            }
        case .pull, .pullNewer:
            pull(event, into: task)
            summary.pulled += 1
            if mirrorChanged { writeBlock(task, to: event) }
            if action == .pullNewer {
                NotificationScheduler.confirm("\(task.title) was changed in both places. Kept the Google Calendar version, it was newer.")
            }
        case .ask:
            if !isPending(taskID: task.id) {
                ask(SyncReview(kind: .conflict, taskID: task.id, eventKey: link.eventKey, title: task.title))
            }
            return false
        }
        record(link, task: task, event: event)
        return true
    }

    // MARK: Answers to reviews

    enum Answer { case yes, no }

    /// - conflict: yes = keep Tradeoff's, no = keep Google's
    /// - deleteInCalendar: yes = delete the event, no = keep it (it comes back into Tradeoff)
    /// - deleteInTradeoff: yes = delete the task, no = keep it (it goes back to Google)
    /// - duplicate: yes = same event (merge, keeping Tradeoff's details), no = keep both
    static func resolve(_ review: SyncReview, _ answer: Answer, in context: ModelContext) {
        reviews.removeAll { $0 == review }
        let link = review.taskID.flatMap { id in
            ((try? context.fetch(FetchDescriptor<SyncLink>(predicate: #Predicate { $0.taskID == id }))) ?? []).first
        }
        let task = review.taskID.flatMap { id in
            ((try? context.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { $0.id == id }))) ?? []).first
        }
        let event = review.eventKey.flatMap { key in linkedCalendar.flatMap { lookUp(key, in: $0) } }

        switch (review.kind, answer) {
        case (.conflict, .yes):
            if let task, let event, let link { write(task, to: event); record(link, task: task, event: event) }
        case (.conflict, .no):
            if let task, let event, let link { pull(event, into: task); record(link, task: task, event: event) }
        case (.deleteInCalendar, .yes):
            if let event { try? store.remove(event, span: .thisEvent, commit: false) }
            link.map(context.delete)
        case (.deleteInCalendar, .no), (.deleteInTradeoff, .no):
            link.map(context.delete)   // next sync brings it back on the side it's missing from
        case (.deleteInTradeoff, .yes):
            task.map(context.delete)
            link.map(context.delete)
        case (.duplicate, .yes):
            if let task, let event, let key = review.eventKey {
                let merged = SyncLink(taskID: task.id, eventKey: key)
                write(task, to: event)
                record(merged, task: task, event: event)
                context.insert(merged)
            }
        case (.duplicate, .no):
            if let id = review.taskID, let key = review.eventKey {
                var list = UserDefaults.standard.stringArray(forKey: notDuplicatesKey) ?? []
                list.append("\(id.uuidString)|\(key)")
                UserDefaults.standard.set(list, forKey: notDuplicatesKey)
            }
        }
        try? store.commit()
        try? context.save()
        sync(in: context)
    }

    // MARK: Pieces

    private static func eligible(_ task: TaskItem, windowStart: Date, windowEnd: Date) -> Bool {
        guard task.calendarEventID == nil, let start = task.startDate, let end = task.endDate else { return false }
        if task.routineID != nil && !UserDefaults.standard.bool(forKey: routinesKey) { return false }
        // Past days stay as they were; today and the next two weeks are synced.
        return end >= AppClock.calendar.startOfDay(for: .now) && start < windowEnd && start >= windowStart
    }

    static func key(of event: EKEvent) -> String {
        let id = event.calendarItemIdentifier
        guard event.hasRecurrenceRules, let occurrence = event.occurrenceDate else { return id }
        return "\(id)|\(Int(occurrence.timeIntervalSince1970))"
    }

    private static func lookUp(_ key: String, in calendar: EKCalendar) -> EKEvent? {
        let parts = key.split(separator: "|")
        guard let id = parts.first else { return nil }
        if parts.count == 2, let stamp = Double(parts[1]) {
            // One occurrence of a repeating event: find it near its original date.
            let date = Date(timeIntervalSince1970: stamp)
            let events = store.events(matching: store.predicateForEvents(
                withStart: date.addingTimeInterval(-86_400 * 30), end: date.addingTimeInterval(86_400 * 30),
                calendars: [calendar]))
            return events.first { $0.calendarItemIdentifier == id && $0.occurrenceDate == date }
        }
        guard let event = store.calendarItem(withIdentifier: String(id)) as? EKEvent,
              event.calendar.calendarIdentifier == calendar.calendarIdentifier else { return nil }
        return event
    }

    private static func localFingerprint(_ task: TaskItem) -> String {
        guard let start = task.startDate, let end = task.endDate else { return "" }
        return SyncFingerprint.event(title: task.title, start: start, end: end, userNotes: task.notes,
                                     location: locationText(task))
    }

    private static func remoteFingerprint(_ event: EKEvent) -> String {
        guard let start = event.startDate, let end = event.endDate else { return "" }
        return SyncFingerprint.event(title: event.title ?? "", start: start, end: end,
                                     userNotes: SyncNotes.parse(event.notes).userNotes, location: event.location ?? "")
    }

    private static func mirror(_ task: TaskItem) -> String { "\(task.level.rawValue)|\(task.isHard)" }

    private static func record(_ link: SyncLink, task: TaskItem, event: EKEvent) {
        link.localFingerprint = localFingerprint(task)
        link.remoteFingerprint = remoteFingerprint(event)
        link.mirror = mirror(task)
        link.lastSynced = .now
    }

    private static func createEvent(for task: TaskItem, in calendar: EKCalendar) -> EKEvent? {
        let event = EKEvent(eventStore: store)
        event.calendar = calendar
        write(task, to: event)
        return (try? store.save(event, span: .thisEvent, commit: true)) != nil ? event : nil
    }

    /// Tradeoff → calendar: title, real start and end in the task's zone, notes with the block.
    private static func write(_ task: TaskItem, to event: EKEvent) {
        guard let start = task.startDate, let end = task.endDate else { return }
        event.title = task.title
        event.startDate = start
        event.endDate = end
        event.timeZone = TimeZone(identifier: task.timeZoneID)
        // A real address, so Google (and Waze, if you ever let it read this calendar) know where it is.
        if let place = task.place {
            let structured = EKStructuredLocation(title: place.calendarText)
            structured.geoLocation = CLLocation(latitude: place.latitude, longitude: place.longitude)
            event.structuredLocation = structured
        } else {
            event.location = task.placeAddress
        }
        event.notes = SyncNotes.compose(userNotes: task.notes, id: task.id, level: task.level, fixed: task.isHard)
        try? store.save(event, span: .thisEvent, commit: false)
    }

    /// Only the notes block (level or Fixed changed, or a new id for an imported event).
    private static func writeBlock(_ task: TaskItem, to event: EKEvent) {
        let user = SyncNotes.parse(event.notes).userNotes
        event.notes = SyncNotes.compose(userNotes: user, id: task.id, level: task.level, fixed: task.isHard)
        try? store.save(event, span: .thisEvent, commit: false)
    }

    /// Calendar → Tradeoff. Level stays Tradeoff's; Fixed follows the block if someone changed it there.
    private static func pull(_ event: EKEvent, into task: TaskItem) {
        guard let start = event.startDate, let end = event.endDate else { return }
        let parsed = SyncNotes.parse(event.notes)
        let minute = WallClock.minute(of: start, zoneID: AppClock.zoneID)
        task.title = event.title?.isEmpty == false ? event.title! : task.title
        task.dayKey = WallClock.key(for: start, zoneID: AppClock.zoneID)
        task.start = minute
        task.duration = max(5, min(Int(end.timeIntervalSince(start) / 60), 24 * 60 - minute))
        task.timeZoneID = AppClock.zoneID
        task.notes = parsed.userNotes
        if let fixed = parsed.fixed, fixed != task.isHard { task.isHard = fixed }
        pullLocation(event, into: task)
        if task.routineID != nil { task.isCustomized = true }
        task.log("Updated from Google Calendar.")
    }

    /// What the calendar's location says for a task: its place, or text still waiting to be found on the map.
    private static func locationText(_ task: TaskItem) -> String {
        task.place?.calendarText ?? task.placeAddress ?? ""
    }

    /// The event's location, if it changed: coordinates when the calendar has them, otherwise text that
    /// `TravelService` looks up on the map.
    private static func pullLocation(_ event: EKEvent, into task: TaskItem) {
        let text = (event.location ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard text != locationText(task) else { return }
        if text.isEmpty {
            task.place = nil
            task.placeAddress = nil
        } else if let geo = event.structuredLocation?.geoLocation {
            let title = event.structuredLocation?.title ?? text
            let name = title.components(separatedBy: ",").first?.trimmingCharacters(in: .whitespaces) ?? title
            let address = title.count > name.count ? String(title.dropFirst(name.count + 1)).trimmingCharacters(in: .whitespaces) : ""
            task.place = Place(name: name, address: address, latitude: geo.coordinate.latitude,
                               longitude: geo.coordinate.longitude)
        } else {
            task.place = nil
            task.placeAddress = text
        }
    }

    /// A new event from the calendar becomes a task. A level in its block (from the Gmail task) is a starting point.
    private static func importEvent(_ event: EKEvent, parsed: SyncNotes.Parsed, in context: ModelContext) -> TaskItem? {
        guard let start = event.startDate else { return nil }
        let key = WallClock.key(for: start, zoneID: AppClock.zoneID)
        if let date = DayKey.date(from: key) { RoutineApplier.ensureMaterialized(date, in: context) }
        var draft = TaskDraft(id: parsed.id ?? UUID(), title: event.title ?? "Event", icon: "calendar",
                              colorName: TaskColor.blue.rawValue, start: 0, duration: 30,
                              isHard: parsed.fixed ?? false, notes: parsed.userNotes)
        // Notes are text anyone with the calendar can edit: a level there can raise reminders,
        // but never to a real alarm. Only you set alarms, in Tradeoff.
        if let level = parsed.level, level != .normal { draft.importanceOverride = min(level, .critical) }
        let task = TaskItem(dayKey: key, draft: draft)
        if let id = parsed.id { task.id = id }   // keeps the id the event already carries
        pull(event, into: task)
        task.log("Came from Google Calendar.")
        context.insert(task)
        return task
    }
}

// MARK: - When Tradeoff is closed

import AppIntents
import BackgroundTasks

extension HubSync {
    static let refreshTaskID = "com.tradeoff.planner.sync"

    /// Asks iOS for a background sync in about an hour. iOS decides when (or whether) it actually runs.
    static func scheduleBackgroundSync() {
        guard isLinked || TravelService.isOn else { return }
        let request = BGAppRefreshTaskRequest(identifier: refreshTaskID)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 60 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    /// The background run: sync, then refresh reminders so moved events ring at their new time.
    static func backgroundSync() async {
        let context = AppDelegate.container.mainContext
        sync(in: context)
        // Fresh drive times, so a leave-by alert moves earlier if the drive got longer.
        await withCheckedContinuation { continuation in
            TravelService.refresh(in: context) { continuation.resume() }
        }
        NotificationScheduler.reschedule(in: context)
        scheduleBackgroundSync()
    }
}

/// For a Shortcuts time-of-day automation ("Run Immediately"), which is steadier than background refresh.
struct SyncTradeoffIntent: AppIntent {
    static let title: LocalizedStringResource = "Sync Tradeoff"
    static let description = IntentDescription("Syncs Tradeoff with your Tradeoff calendar in Google, without opening the app.")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard HubSync.isLinked else { return .result(dialog: "Tradeoff isn't linked to a calendar yet.") }
        let context = AppDelegate.container.mainContext
        let summary = HubSync.sync(in: context)
        await withCheckedContinuation { continuation in
            TravelService.refresh(in: context) { continuation.resume() }
        }
        NotificationScheduler.reschedule(in: context)
        let count = summary.pushed + summary.pulled + summary.created + summary.imported
        return .result(dialog: count == 0 ? "Already in sync." : "Synced \(count) change\(count == 1 ? "" : "s").")
    }
}
