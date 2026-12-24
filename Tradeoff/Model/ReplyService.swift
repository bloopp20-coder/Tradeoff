import EventKit
import Foundation
import SwiftData
import SwapEngine
import UIKit

/// What the Gmail task needs to know that only Tradeoff knows, and the replies it drafted.
///
/// Tradeoff keeps one "Tradeoff · Preferences" event (all day, 1 Jan 2030) in the Tradeoff calendar. Its notes
/// hold your waking hours, buffer and the free times for the next 7 days, worked out from everything in Tradeoff,
/// routines included (which aren't synced to Google). The task offers only those times.
@MainActor
enum ReplyService {
    static let preferencesTitle = PublishedWeek.title
    private static let warnedKey = "reply.warned"
    /// The time it was written stands inside the text, so on its own it isn't a reason to write again: every write
    /// goes to Google and comes back as a calendar change. Readers accept it for 2 days (`PublishedWeek.isStale`).
    private static let republishAfter: TimeInterval = 6 * 3600

    private static func isCurrent(_ published: String?, for json: String, now: Date) -> Bool {
        func content(_ text: String) -> [String] {
            text.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("\"updated\"") }
        }
        guard let published, let written = PublishedWeek(notes: published)?.updated else { return false }
        return now.timeIntervalSince(written) < republishAfter && content(published) == content(json)
    }

    private static var preferencesDate: Date {
        WallClock.date(dayKey: "2030-01-01", minute: 0, zoneID: AppClock.zoneID) ?? .distantFuture
    }

    // MARK: Preferences event

    static func publishPreferences(in context: ModelContext, calendar: EKCalendar, store: EKEventStore, now: Date = .now) {
        let json = preferencesJSON(in: context, now: now)
        let day = preferencesDate
        let existing = store.events(matching: store.predicateForEvents(withStart: day, end: day.addingTimeInterval(86_400),
                                                                     calendars: [calendar]))
            .first { $0.title == preferencesTitle }
        if isCurrent(existing?.notes, for: json, now: now) { return }
        let event = existing ?? EKEvent(eventStore: store)
        event.calendar = calendar
        event.title = preferencesTitle
        event.isAllDay = true
        event.startDate = day
        event.endDate = day.addingTimeInterval(86_400)
        event.notes = json
        event.alarms = nil
        try? store.save(event, span: .thisEvent, commit: true)
    }

    private static func preferencesJSON(in context: ModelContext, now: Date) -> String {
        let rules = self.rules(tasks: CheckInService.items(on: DayKey.key(for: now), in: context))
        let windows = freeWindows(in: context, now: now)

        let payload: [String: Any] = [
            "v": 1,
            "about": "Written by the Tradeoff app. Offer meeting times only from freeSlots (start and end inside one slot).",
            "timeZone": AppClock.zoneID,
            "updated": ISO8601DateFormatter().string(from: now),
            "wake": hm(rules.wake),
            "bed": hm(rules.bed),
            "offerHours": ["from": hm(rules.offerFrom), "to": hm(rules.offerTo)],
            "bufferMinutes": rules.buffer,
            "replyTone": "Match the original message's language and tone. Never name the event that conflicts.",
            "busy": busyWeek(in: context, now: now),
            "freeSlots": windows.map { ["date": $0.key, "from": hm($0.start), "to": hm($0.end)] },
        ]
        let data = (try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])) ?? Data()
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    /// When you're busy over the next 7 days, without saying with what, so the Mac app knows about routines and
    /// other calendars that aren't in the Tradeoff calendar.
    private static func busyWeek(in context: ModelContext, now: Date) -> [String: String] {
        let todayKey = DayKey.key(for: now)
        let keys = (0..<7).compactMap { WallClock.key(todayKey, plusDays: $0, zoneID: AppClock.zoneID) }
        let tasks = (try? context.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { keys.contains($0.dayKey) }))) ?? []
        return Dictionary(grouping: tasks, by: \.dayKey).mapValues { ReplyTimes.busyText(busy($0)) }.filter { !$0.value.isEmpty }
    }

    /// Free stretches over the next 7 days, around everything in Tradeoff.
    static func freeWindows(in context: ModelContext, now: Date = .now, meetingLength: Minute = 60) -> [ReplyTimes.Window] {
        let todayKey = DayKey.key(for: now)
        let keys = (0..<7).compactMap { WallClock.key(todayKey, plusDays: $0, zoneID: AppClock.zoneID) }
        // Days you haven't opened yet have no routine tasks: create them first, or a class would look like free time.
        for date in keys.compactMap(DayKey.date(from:)) { RoutineApplier.ensureMaterialized(date, in: context) }
        let tasks = (try? context.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { keys.contains($0.dayKey) }))) ?? []
        var rules = self.rules(tasks: tasks.filter { $0.dayKey == todayKey })
        rules.meetingLength = meetingLength
        return ReplyTimes.windows(days: keys.map { key in
            ReplyTimes.DayInput(key: key, busy: busy(tasks.filter { $0.dayKey == key }))
        }, now: TimeFormat.minuteOfDay(now), rules: rules)
    }

    /// "09:05": the 24-hour form the task reads and writes.
    static func hm(_ minute: Minute) -> String { String(format: "%02d:%02d", minute / 60, minute % 60) }

    /// Waking hours: from your Wake up task (7:00 if there's none) to the end of your day.
    static func rules(tasks: [TaskItem]) -> ReplyTimes.Rules {
        let wake = tasks.first { ImportanceRules.isWakeUp($0.title) }?.start ?? 7 * 60
        let bed = UserDefaults.standard.object(forKey: "endOfDay") as? Int ?? 23 * 60
        let buffer = UserDefaults.standard.object(forKey: "overload.breakMinutes") as? Int ?? 10
        return ReplyTimes.Rules(wake: wake, bed: bed, buffer: buffer)
    }

    /// Everything that takes time on a day, with the drive before places you go to.
    static func busy(_ tasks: [TaskItem]) -> [ReplyTimes.Busy] {
        tasks.filter { $0.status != .missed && $0.status != .swapped && !ImportanceRules.isWakeUp($0.title)
            && !$0.title.hasPrefix("Conflict: ") && !$0.title.hasPrefix("Cancelled? ") }
            .map { task in
                let drive = LeaveBy.busyBefore(driveMinutes: TravelService.drive(for: task)?.minutes,
                                               bufferMinutes: TravelService.bufferMinutes)
                return ReplyTimes.Busy(start: max(0, task.start - drive), end: task.end, isCritical: task.level >= .critical)
            }
    }

    // MARK: Replies the task drafted

    struct Draft: Hashable {
        var draftID: String
        var to: String
        var text: String
        var times: [(key: String, start: Minute)]
        var threadID: String?
        static func == (a: Draft, b: Draft) -> Bool { a.draftID == b.draftID }
        func hash(into hasher: inout Hasher) { hasher.combine(draftID) }
    }

    /// Reads the reply lines the task added: "reply: draft <id>", "reply-to:", "reply-times:", "reply-text:".
    static func draft(in parsed: SyncNotes.Parsed) -> Draft? {
        guard let reply = parsed.value("reply"), reply.lowercased().hasPrefix("draft") else { return nil }
        let id = reply.dropFirst(5).trimmingCharacters(in: .whitespaces)
        let times = (parsed.value("reply-times") ?? "").split(separator: ";").compactMap { part -> (key: String, start: Minute)? in
            let bits = part.trimmingCharacters(in: .whitespaces).split(separator: " ")
            guard bits.count == 2 else { return nil }
            let hm = bits[1].split(separator: ":").compactMap { Int($0) }
            guard hm.count == 2 else { return nil }
            return (String(bits[0]), hm[0] * 60 + hm[1])
        }
        return Draft(draftID: id, to: parsed.value("reply-to") ?? "", text: parsed.value("reply-text") ?? "",
                     times: times, threadID: parsed.value("thread"))
    }

    /// Offered times that something in Tradeoff now uses.
    static func takenTimes(_ draft: Draft, in context: ModelContext, excluding taskID: UUID?) -> [(key: String, start: Minute)] {
        let keys = Array(Set(draft.times.map(\.key)))
        let tasks = (try? context.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { keys.contains($0.dayKey) }))) ?? []
        let busy = Dictionary(grouping: tasks.filter { $0.id != taskID }, by: \.dayKey).mapValues(busy)
        return ReplyTimes.taken(draft.times, busy: busy)
    }

    /// Tells you once per draft when one of its times gets taken before you send it.
    static func warnIfTaken(_ draft: Draft, title: String, in context: ModelContext, excluding taskID: UUID?) {
        let taken = takenTimes(draft, in: context, excluding: taskID)
        var warned = Set(UserDefaults.standard.stringArray(forKey: warnedKey) ?? [])
        guard let first = taken.first, !warned.contains(draft.draftID) else { return }
        warned.insert(draft.draftID)
        UserDefaults.standard.set(Array(warned), forKey: warnedKey)
        NotificationScheduler.confirm("The reply about \(title) offers \(describe(first)), which is now taken. Change it in Gmail before sending.")
    }

    /// The same check for a reply written on this iPhone that you haven't sent.
    static func takenTimes(_ reply: PendingReply, in context: ModelContext) -> [(key: String, start: Minute)] {
        takenTimes(Draft(draftID: reply.id.uuidString, to: "", text: "", times: reply.times), in: context, excluding: nil)
    }

    static func warnAboutReplies(in context: ModelContext) {
        for reply in ReplyOutbox.shared.waiting where reply.state == .draft && reply.warnedTaken != true {
            guard let first = takenTimes(reply, in: context).first else { continue }
            ReplyOutbox.shared.update(reply.id) { $0.warnedTaken = true }
            NotificationScheduler.confirm("Your reply to \(reply.name) offers \(describe(first)), which is now taken. Change it before sending.")
        }
    }

    static func describe(_ time: (key: String, start: Minute)) -> String {
        let day = DayKey.date(from: time.key).map { $0.formatted(.dateTime.weekday(.abbreviated).day()) } ?? time.key
        return "\(day) \(TimeFormat.time(time.start))"
    }

    /// The Gmail app if it's installed (the draft is in Drafts and in the thread), otherwise Gmail on the web.
    static func openInGmail(_ draft: Draft) {
        if let app = URL(string: "googlegmail://"), UIApplication.shared.canOpenURL(app) {
            UIApplication.shared.open(app)
        } else if let web = URL(string: "https://mail.google.com/mail/u/0/#drafts") {
            UIApplication.shared.open(web)
        }
    }
}

// MARK: - WhatsApp

extension ReplyService {
    /// You answered an invite that came from WhatsApp: WhatsApp opens with the reply, and you send it. From a
    /// notification Tradeoff is in the background and can't open another app, so that asks for one tap.
    static func replyInWhatsApp(to review: SyncReview, text: String, offers: [PendingReply.Offer] = []) {
        guard review.whatsApp == true else { return }
        let outbox = ReplyOutbox.shared
        let contact = outbox.contact(named: review.replyTo)
        let reply = PendingReply(app: .whatsapp, contactID: contact?.id, name: contact?.name ?? review.replyTo ?? "WhatsApp chat",
                                 text: text, offers: offers, about: review.title)
        outbox.add(reply)
        if UIApplication.shared.applicationState == .active { openWhatsApp(reply.id) } else { NotificationScheduler.replyReady(reply) }
    }

    /// The person's own chat when you've picked them before; otherwise WhatsApp asks which chat.
    static func openWhatsApp(_ id: UUID) {
        let outbox = ReplyOutbox.shared
        guard let reply = outbox.reply(id), reply.state != .sent else { return }
        let phone = outbox.contact(reply.contactID)?.phone.flatMap { PhoneNumber.international($0) }
        guard let url = phone.flatMap({ ReplyLinks.whatsApp(phone: $0, text: reply.text) }) ?? ReplyLinks.whatsApp(text: reply.text) else { return }
        UIApplication.shared.open(url) { opened in
            if opened { Task { @MainActor in ReplyOutbox.shared.update(id) { $0.state = .opened } } }
        }
    }
}
