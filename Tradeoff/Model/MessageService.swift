import Foundation
import SwapEngine
import SwiftData
import UIKit
import Vision

/// Turns a shared message into a suggestion you can add, and finds what it clashes with.
/// Everything here runs on this iPhone. The words in a message are only ever shown and searched for a date.
@MainActor
enum MessageService {
    static let lastAppKey = "messages.lastApp"

    /// The app you last said a message came from: usually the same one again.
    static var lastApp: MessageApp {
        get { UserDefaults.standard.string(forKey: lastAppKey).flatMap(MessageApp.init(rawValue:)) ?? .whatsapp }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: lastAppKey) }
    }

    // MARK: Reading

    static func text(of message: SharedMessage) async -> String {
        if let text = message.text { return text }
        guard let data = SharedInbox.image(of: message) else { return "" }
        return await recognize(data)
    }

    /// Hebrew is only read when this version of iOS supports it.
    static var readsHebrewPictures: Bool {
        ((try? VNRecognizeTextRequest().supportedRecognitionLanguages()) ?? []).contains { $0.hasPrefix("he") }
    }

    private nonisolated static func recognize(_ data: Data) async -> String {
        await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            let hebrew = ((try? request.supportedRecognitionLanguages()) ?? []).filter { $0.hasPrefix("he") }
            request.recognitionLanguages = ["en-US"] + hebrew
            try? VNImageRequestHandler(data: data).perform([request])
            return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
        }.value
    }

    static func parse(_ text: String, received: Date) -> MessageEvent {
        MessageParser(sentKey: DayKey.key(for: received), zoneID: AppClock.zoneID).parse(text)
    }

    // MARK: Looking at your plan

    /// Makes sure the day is complete (routines and other calendars) before judging whether you're free.
    static func prepare(_ day: Date, in context: ModelContext) {
        RoutineApplier.ensureMaterialized(day, in: context)
        CalendarSync.sync(days: [day], in: context)
    }

    static func tasks(on key: String, in context: ModelContext) -> [TaskItem] {
        CheckInService.items(on: key, in: context)
            .filter { !$0.isDone && $0.status != .missed && $0.status != .swapped && !ImportanceRules.isWakeUp($0.title) }
    }

    /// What the new event would overlap.
    static func conflicts(key: String, start: Minute, duration: Minute, in context: ModelContext) -> [TaskItem] {
        tasks(on: key, in: context).filter { $0.start < start + duration && start < $0.end }
            .sorted { ($0.level, $0.isHard ? 1 : 0) > ($1.level, $1.isHard ? 1 : 0) }
    }

    /// The same message was added before, or the same event is already there.
    static func existing(_ event: MessageEvent, title: String, date: Date, in context: ModelContext) -> TaskItem? {
        let id = event.messageID
        if let same = try? context.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { $0.sourceMessageID == id })).first {
            return same
        }
        return tasks(on: DayKey.key(for: date), in: context).first { task in
            task.startDate.map { SyncRules.looksSame(task.title, $0, title, date) } ?? false
        }
    }

    /// Upcoming events a cancellation or a move might be about, likeliest first: same person, same kind, same day.
    static func candidates(for event: MessageEvent, contact: ReplyContact?, in context: ModelContext, now: Date = .now) -> [TaskItem] {
        let names = [event.sender, contact?.name].compactMap { $0?.lowercased() }
        let topic = event.title.lowercased().components(separatedBy: " ").first ?? ""
        func score(_ task: TaskItem) -> Int {
            let title = task.title.lowercased()
            var total = 0
            if names.contains(where: { title.contains($0) || task.sourceSender?.lowercased() == $0 }) { total += 4 }
            if topic.count > 1, title.contains(topic) { total += 2 }
            if event.kind == .cancel, let key = event.dayKey, key == task.dayKey { total += 1 }
            return total
        }
        return CommandService.items(fromDay: 0, days: 30, in: context, now: now)
            .filter { !$0.isDone && $0.calendarEventID == nil && $0.routineID == nil && ($0.endDate ?? .distantPast) > now && score($0) > 0 }
            .sorted { score($0) > score($1) }
    }

    /// Three times you could offer instead.
    static func offers(length: Minute, in context: ModelContext, now: Date = .now) -> [PendingReply.Offer] {
        let today = AppClock.calendar.startOfDay(for: now)
        for offset in 0..<7 {
            if let day = AppClock.calendar.date(byAdding: .day, value: offset, to: today) { prepare(day, in: context) }
        }
        let windows = ReplyService.freeWindows(in: context, now: now, meetingLength: length)
        return ReplyTimes.pickThree(windows, length: length).map { PendingReply.Offer(key: $0.key, start: $0.start) }
    }

    // MARK: Adding

    @discardableResult
    static func add(title: String, date: Date, duration: Minute, event: MessageEvent, app: MessageApp,
                    contact: ReplyContact?, in context: ModelContext) -> TaskItem {
        RoutineApplier.ensureMaterialized(date, in: context)
        let start = TimeFormat.minuteOfDay(date)
        let category: String
        switch IntentMatcher(library: .app).interpret(title, missedCategoryID: nil) {
        case .doingSomethingElse(let id): category = id
        default: category = "other"
        }
        let draft = TaskDraft(title: title, icon: category == "other" ? "person.2.fill" : CategoryStyle.icon(for: category),
                              colorName: CategoryStyle.color(for: category).rawValue, start: start,
                              duration: min(duration, 24 * 60 - start), categoryID: category,
                              isHard: ImportanceRules.suggestsFixed(title: title, categoryID: category))
        let task = TaskItem(dayKey: DayKey.key(for: date), draft: draft)
        // Someone is waiting for you there, so it counts as Important.
        task.hasAttendees = true
        setSource(task, event: event, app: app, contact: contact)
        task.log("Added from a \(app == .other ? "shared" : app.name) message.")
        context.insert(task)
        try? context.save()
        return task
    }

    /// Where it came from, so a later reply goes to the same app and person.
    static func setSource(_ task: TaskItem, event: MessageEvent, app: MessageApp, contact: ReplyContact?) {
        task.sourceApp = app.rawValue
        task.sourceSender = contact?.name ?? event.sender
        task.sourceMessageID = event.messageID
        task.sourceContactID = contact?.id
    }
}
