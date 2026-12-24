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
    enum Kind: String, Codable {
        case conflict, deleteInCalendar, deleteInTradeoff, duplicate
        /// From the Gmail task: an event with no clear time, a move it wasn't allowed to make, a possible cancellation.
        case needsTime, pendingMove, pendingCancel
        /// The Gmail task drafted a reply about a clash; or it couldn't tell which of two events matters more.
        case replyWaiting, conflictAsk
        /// Someone emailed a time and you're asked before it goes on your timeline. The answer is emailed to them.
        case invite
    }
    var kind: Kind
    var taskID: UUID?
    var eventKey: String?
    var title: String
    /// The `pending:` text, or the email's quote for "needs a time". Quoted text from an email: never acted on.
    var detail: String?
    /// For a reply waiting: who it goes to, its text, and the times it offers ("2026-12-24 18:00; …").
    var replyTo: String?
    var replyText: String?
    var replyTimes: String?
    /// For an invite: when it is, and what a no would say (`replyText` is the yes).
    var start: Date?
    var end: Date?
    var declineText: String?
    /// For an invite: you already have something then, so you're shown free times to offer.
    var clash: Bool?
    /// For an invite: they agreed to these times you offered, and you're free. You choose one.
    var choices: [Date]?
    /// For an invite: it came from WhatsApp, so you send the reply there yourself.
    var whatsApp: Bool?
    var id: String { "\(kind.rawValue)|\(taskID?.uuidString ?? "")|\(eventKey ?? "")" }

    var question: String {
        switch kind {
        case .conflict: "\(title) was changed in Tradeoff and in Google Calendar. Which version should stay?"
        case .deleteInCalendar: "\(title) was deleted in Tradeoff. Delete it from Google Calendar too?"
        case .deleteInTradeoff: "\(title) was deleted in Google Calendar. Remove it from Tradeoff too?"
        case .duplicate: "\(title) is in both, at about the same time. Are they the same event?"
        case .needsTime: "An email mentions \(title), but no clear time. When is it?"
        case .pendingMove: "An email asks to move \(title)\(HubSync.moveTarget(detail).map { " to \($0.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute()))" } ?? ""). Move it?"
        case .pendingCancel: "An email suggests \(title) is cancelled. Delete it?"
        case .replyWaiting: "A reply about \(title) is waiting in Gmail. Nothing is sent until you send it."
        case .conflictAsk: "\(title) clashes with something else. Keep it?"
        case .invite where choices != nil: "\(title): they can make these times. Which one?"
        case .invite: "\(title)\(start.map { ", \($0.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute()))" } ?? ""). \(clash == true ? "You're already booked then." : "Accept?")"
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

    /// Read many times in one sync, so it's kept in memory. Only this app writes it.
    private static var loadedReviews: [SyncReview]?

    static var reviews: [SyncReview] {
        get {
            if let loadedReviews { return loadedReviews }
            let saved = UserDefaults.standard.data(forKey: reviewsKey)
                .flatMap { try? JSONDecoder().decode([SyncReview].self, from: $0) } ?? []
            loadedReviews = saved
            return saved
        }
        set {
            guard newValue != reviews else { return }
            loadedReviews = newValue
            UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: reviewsKey)
            showReviewCount()
        }
    }

    /// Only when it's different: setting it redraws the screens that show it.
    private static func showReviewCount() {
        if AppState.shared.syncReviewCount != reviews.count { AppState.shared.syncReviewCount = reviews.count }
    }

    private static func ask(_ review: SyncReview, in context: ModelContext = AppDelegate.container.mainContext) {
        guard !reviews.contains(review) else { return }
        reviews.append(review)
        if review.kind == .invite { return }   // `ringInvites` notifies, on the device you're using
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
        let fetched = store.events(matching: store.predicateForEvents(withStart: windowStart, end: windowEnd,
                                                                      calendars: [calendar]))
        // Emailed invites can be further ahead than the two weeks that are synced: ask about those too.
        let later = store.events(matching: store.predicateForEvents(withStart: windowEnd, end: windowEnd.addingTimeInterval(86_400 * 45),
                                                                    calendars: [calendar]))
            .filter { let parsed = SyncNotes.parse($0.notes); return parsed.isOpenInvite || parsed.value("answer") != nil }
        let events = (fetched + later).filter { !$0.isAllDay }
        // "Needs a time: …" cards from the Gmail task are all-day placeholders: ask for the time, don't import them.
        for event in fetched where event.isAllDay {
            let parsed = SyncNotes.parse(event.notes)
            guard parsed.pending.contains(where: { $0.lowercased().hasPrefix("needs time") }) else { continue }
            let title = (event.title ?? "an event").replacingOccurrences(of: "Needs a time: ", with: "")
            let quote = parsed.userNotes.split(whereSeparator: \.isNewline).last
                .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"“”' ")) }
            ask(SyncReview(kind: .needsTime, taskID: nil, eventKey: key(of: event), title: title, detail: quote))
        }
        var eventsByKey = Dictionary(events.map { (key(of: $0), $0) }, uniquingKeysWith: { a, _ in a })

        let links = (try? context.fetch(FetchDescriptor<SyncLink>())) ?? []
        var liveDrafts: Set<String> = []
        // Only the days that are synced and the tasks an event or a link points to, not every task there ever was.
        // Two days wider than the window, for tasks made in another time zone.
        let days = (-3...17).compactMap { WallClock.key(DayKey.key(for: now), plusDays: $0, zoneID: AppClock.zoneID) }
        let pointedTo = Array(Set(links.map(\.taskID) + events.compactMap { SyncNotes.parse($0.notes).id }))
        // Without the tasks, every event would look like its task was deleted: better no sync than a wrong one.
        guard let allTasks = try? context.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate {
            days.contains($0.dayKey) || pointedTo.contains($0.id)
        })) else { return summary }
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
                askAboutPending(task, event, eventKey: link.eventKey)
                if let draft = askAboutReply(task, event, eventKey: link.eventKey) {
                    liveDrafts.insert(draft.draftID)
                    ReplyService.warnIfTaken(draft, title: task.title, in: context, excluding: task.id)
                }
            }
        }

        // 2. Events that aren't linked yet: made in Google, by the Gmail task, or links lost on reinstall.
        let notDuplicates = Set(UserDefaults.standard.stringArray(forKey: notDuplicatesKey) ?? [])
        let unlinkedTasks = allTasks.filter { eligible($0, windowStart: windowStart, windowEnd: windowEnd)
            && !linkedTasks.contains($0.id) }
        var openInvites: [(event: EKEvent, parsed: SyncNotes.Parsed, key: String)] = []
        for (eventKey, event) in eventsByKey where !linkedEvents.contains(eventKey) {
            let parsed = SyncNotes.parse(event.notes)
            if parsed.isOpenInvite {
                if let start = event.startDate, start > now { openInvites.append((event, parsed, eventKey)) }
                continue
            }
            if parsed.isDeclined { continue }   // the mail script removes it once your reply is sent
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

        // After the imports above, so an event that just arrived counts as a clash.
        let invites = openInvites.map { invite($0.event, $0.parsed, eventKey: $0.key, in: context) }
        // Gone, passed, or changed by the sender: the old question goes, the new one is asked.
        for review in reviews where review.kind == .invite && !invites.contains(review) {
            NotificationScheduler.clearInvite(review)   // or answered on the Mac
        }
        reviews.removeAll { $0.kind == .invite && !invites.contains($0) }
        for review in invites.sorted(by: { ($0.start ?? now) < ($1.start ?? now) }) { ask(review, in: context) }
        if !openInvites.isEmpty { NotificationScheduler.registerCategories() }   // the times are buttons
        ringInvites(turns: Dictionary(openInvites.compactMap { open in open.parsed.turn.map { (open.key, $0) } },
                                      uniquingKeysWith: { a, _ in a }), in: context, now: now)

        // 3. Tradeoff tasks not in the calendar yet.
        for task in unlinkedTasks where !linkedTasks.contains(task.id) && !isPending(taskID: task.id) {
            guard let event = createEvent(for: task, in: calendar) else { continue }
            let link = SyncLink(taskID: task.id, eventKey: key(of: event))
            record(link, task: task, event: event)
            context.insert(link)
            summary.created += 1
            changed = true
        }

        if changed {
            try? store.commit()
            try? context.save()
        }
        // A reply that was sent (the task marks it "reply: sent") or removed stops waiting.
        reviews.removeAll { $0.kind == .replyWaiting && !liveDrafts.contains($0.detail ?? "") }
        ReplyService.publishPreferences(in: context, calendar: calendar, store: store, now: now)
        UserDefaults.standard.set(now, forKey: lastSyncKey)
        showReviewCount()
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
        case (.pendingMove, .yes):
            if let task, let event, let link, let target = moveTarget(review.detail) {
                let minute = WallClock.minute(of: target, zoneID: AppClock.zoneID)
                task.dayKey = WallClock.key(for: target, zoneID: AppClock.zoneID)
                task.start = minute
                task.duration = min(task.duration, 24 * 60 - minute)
                task.log("Moved to \(TimeFormat.time(minute)), as an email asked and you agreed.")
                clearPending(review.detail ?? "", on: event)
                write(task, to: event)
                record(link, task: task, event: event)
            }
        case (.pendingMove, .no):
            if let event { clearPending(review.detail ?? "", on: event); try? store.save(event, span: .thisEvent, commit: false) }
        case (.pendingCancel, .yes):
            if let event { try? store.remove(event, span: .thisEvent, commit: false) }
            task.map(context.delete)
            link.map(context.delete)
        case (.pendingCancel, .no):
            let clean = { (title: String) in title.replacingOccurrences(of: "Cancelled? ", with: "") }
            if let task { task.title = clean(task.title) }
            if let event, let task, let link {
                clearPending(review.detail ?? "", on: event)
                write(task, to: event)
                record(link, task: task, event: event)
            }
        case (.needsTime, _):
            break   // answered with a time: see `setTime`
        case (.replyWaiting, _):
            var done = UserDefaults.standard.stringArray(forKey: doneDraftsKey) ?? []
            if let id = review.detail { done.append(id) }
            UserDefaults.standard.set(done, forKey: doneDraftsKey)
        case (.invite, _):
            // Your answer travels in the event: iOS syncs it to Google, and the mail script there sends the reply.
            if let event, answerInvite(event, answer == .yes ? .accept : .decline), let text = answer == .yes ? review.replyText : review.declineText {
                ReplyService.replyInWhatsApp(to: review, text: text)
            }
            NotificationScheduler.clearInvite(review)
        case (.conflictAsk, .yes):
            if let event { clearPending(review.detail ?? "", on: event); try? store.save(event, span: .thisEvent, commit: false) }
        case (.conflictAsk, .no):
            if let event { try? store.remove(event, span: .thisEvent, commit: false) }
            task.map(context.delete)
            link.map(context.delete)
        }
        try? store.commit()
        try? context.save()
        sync(in: context)
    }

    /// "When is it?" answered: the placeholder becomes a real event at that time, and comes into Tradeoff.
    static func setTime(_ review: SyncReview, start: Date, minutes: Int = 60, in context: ModelContext) {
        reviews.removeAll { $0 == review }
        guard let key = review.eventKey, let calendar = linkedCalendar, let event = lookUp(key, in: calendar)
                ?? store.events(matching: store.predicateForEvents(withStart: start.addingTimeInterval(-86_400 * 60),
                                                                    end: start.addingTimeInterval(86_400 * 60),
                                                                    calendars: [calendar]))
                    .first(where: { $0.calendarItemIdentifier == key.split(separator: "|").first.map(String.init) })
        else { return }
        clearPending("needs time", on: event)
        event.title = review.title
        event.isAllDay = false
        event.startDate = start
        event.endDate = start.addingTimeInterval(Double(minutes) * 60)
        event.timeZone = TimeZone(identifier: AppClock.zoneID)
        try? store.save(event, span: .thisEvent, commit: true)
        sync(in: context)
    }

    // MARK: Emailed invites

    static var invites: [SyncReview] { reviews.filter { $0.kind == .invite } }

    private static let ringsKey = "hub.inviteRings"

    /// Notifies about each open invite once: now, or a few minutes from now if your Mac is showing it. When the Mac
    /// hands it over (you left it), the wait ends.
    static func ringInvites(turns: [String: DeviceTurn]? = nil, in context: ModelContext, now: Date = .now) {
        var rings = UserDefaults.standard.dictionary(forKey: ringsKey) as? [String: Date] ?? [:]
        let open = invites
        rings = rings.filter { id, _ in open.contains { ringID($0) == id } }
        for review in open {
            let id = ringID(review), planned = rings[id]
            if let planned, planned <= now { continue }   // already rang
            // Called without `turns`, it only puts back what is still waiting.
            guard let at = turns.map({ DeviceTurn.iPhoneRings(turn: $0[review.eventKey ?? ""], now: now) }) ?? planned else { continue }
            rings[id] = at
            NotificationScheduler.invite(review, offer: review.clash == true ? clashOffer(for: review, in: context) : nil,
                                         at: at > now ? at : nil)
        }
        UserDefaults.standard.set(rings, forKey: ringsKey)
    }

    /// A changed question (another time, or now a clash) rings again.
    private static func ringID(_ review: SyncReview) -> String {
        "\(review.id)|\(review.start?.timeIntervalSince1970 ?? 0)|\(review.clash == true)|\(review.choices?.count ?? 0)"
    }

    /// Tradeoff is open on this iPhone and showing the question, so the Mac doesn't also pop up.
    static func showingHere(_ review: SyncReview) {
        guard let key = review.eventKey, let calendar = linkedCalendar, let event = lookUp(key, in: calendar),
              let notes = SyncNotes.handing(event.notes, to: DeviceTurn(.iphone, since: .now)) else { return }
        event.notes = notes
        try? store.save(event, span: .thisEvent, commit: true)
    }

    /// One of the times they agreed to. The event moves there and your yes is emailed.
    static func pick(_ start: Date, for review: SyncReview, in context: ModelContext) {
        reviews.removeAll { $0 == review }
        if let key = review.eventKey, let calendar = linkedCalendar, let event = lookUp(key, in: calendar),
           SyncNotes.parse(event.notes).isOpenInvite {
            let length = event.endDate.timeIntervalSince(event.startDate)
            event.startDate = start
            event.endDate = start + length
            answerInvite(event, .pick(key: WallClock.key(for: start, zoneID: AppClock.zoneID),
                                      start: WallClock.minute(of: start, zoneID: AppClock.zoneID)))
            try? store.commit()
        }
        NotificationScheduler.clearInvite(review)
        sync(in: context)
    }

    @discardableResult
    private static func answerInvite(_ event: EKEvent, _ answer: SyncNotes.InviteAnswer) -> Bool {
        guard SyncNotes.parse(event.notes).isOpenInvite else { return false }   // already answered on the Mac: the first answer counts
        event.notes = SyncNotes.answerInvite(event.notes, answer)
        switch answer {
        case .accept, .pick: break
        case .decline, .times: event.title = "Declined: \(event.title ?? "")"
        }
        return (try? store.save(event, span: .thisEvent, commit: false)) != nil
    }

    /// "I'm booked then, how about …": sends only the times you approved. They're checked once more first:
    /// false means one was just taken, and nothing was sent.
    static func offer(_ times: [(key: String, start: Minute)], for review: SyncReview, in context: ModelContext) -> Bool {
        let now = clashOffer(for: review, in: context)
        guard times.allSatisfy({ ReplyTimes.isFree($0, length: now.length, in: now.windows) }) else { return false }
        reviews.removeAll { $0 == review }
        if let key = review.eventKey, let calendar = linkedCalendar, let event = lookUp(key, in: calendar) {
            if answerInvite(event, .times(times)) {
                let offers = times.map { PendingReply.Offer(key: $0.key, start: $0.start) }
                ReplyService.replyInWhatsApp(to: review, text: now.message(for: times), offers: offers)
            }
            try? store.commit()
        }
        NotificationScheduler.clearInvite(review)
        sync(in: context)
        return true
    }

    private static func invite(_ event: EKEvent, _ parsed: SyncNotes.Parsed, eventKey: String,
                               in context: ModelContext) -> SyncReview {
        var review = SyncReview(kind: .invite, eventKey: eventKey, title: event.title ?? "An event", detail: parsed.userNotes,
                   replyTo: parsed.value("from"), replyText: parsed.value("accept-text"),
                   start: event.startDate, end: event.endDate, declineText: parsed.value("decline-text"))
        let choices = parsed.choices.compactMap { WallClock.date(dayKey: $0.key, minute: $0.start, zoneID: AppClock.zoneID) }
        let length = event.endDate.timeIntervalSince(event.startDate)
        // Your day may have filled up since you offered them.
        let free = choices.filter { start in
            var one = review
            one.start = start
            one.end = start + length
            return start > .now && clashes(with: one, in: context).isEmpty
        }
        if parsed.isFromWhatsApp { review.whatsApp = true }
        if !free.isEmpty { review.choices = free }
        review.clash = free.isEmpty && !clashes(with: review, in: context).isEmpty
        return review
    }

    /// What you already have at that time.
    static func clashes(with review: SyncReview, in context: ModelContext) -> [String] {
        guard let start = review.start, let end = review.end else { return [] }
        let key = WallClock.key(for: start, zoneID: AppClock.zoneID)
        let tasks = (try? context.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { $0.dayKey == key }))) ?? []
        return Set(tasks.filter { task in
            guard !ReplyService.busy([task]).isEmpty, let from = task.startDate, let to = task.endDate else { return false }
            return from < end && start < to
        }.map(\.title)).sorted()
    }

    /// Free times to offer instead of a clashing invite, worked out from your day as it is now.
    static func clashOffer(for review: SyncReview, in context: ModelContext) -> ClashOffer {
        let length = review.start.flatMap { start in review.end.map { max(5, Int($0.timeIntervalSince(start) / 60)) } } ?? 60
        return ClashOffer(windows: ReplyService.freeWindows(in: context, meetingLength: length), length: length,
                          acceptText: review.replyText, zoneID: AppClock.zoneID, inWhatsApp: review.whatsApp == true)
    }

    /// Asks iOS to fetch from Google now. It decides whether it's time; new events then arrive by themselves.
    static func fetch() {
        if isLinked { store.refreshSourcesIfNecessary() }
    }

    /// The same, and waits for the answer. Without waiting, a sync while Tradeoff is closed reads the calendar before
    /// the news is in it, and iOS suspends the app right after.
    static func fetchAndWait(_ limit: Duration = .seconds(15)) async {
        guard isLinked else { return }
        let (news, arrived) = AsyncStream<Void>.makeStream()
        let watching = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: nil, queue: nil) { _ in arrived.yield() }
        let timeout = Task { try? await Task.sleep(for: limit); arrived.finish() }
        fetch()
        for await _ in news { break }
        timeout.cancel()
        NotificationCenter.default.removeObserver(watching)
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
        event.notes = SyncNotes.compose(userNotes: task.notes, id: task.id, level: task.level, fixed: task.isHard,
                                        extra: extraLines(for: event, task: task))
        try? store.save(event, span: .thisEvent, commit: false)
    }

    /// Only the notes block (level or Fixed changed, or a new id for an imported event).
    private static func writeBlock(_ task: TaskItem, to event: EKEvent) {
        let user = SyncNotes.parse(event.notes).userNotes
        event.notes = SyncNotes.compose(userNotes: user, id: task.id, level: task.level, fixed: task.isHard,
                                        extra: extraLines(for: event, task: task))
        try? store.save(event, span: .thisEvent, commit: false)
    }

    /// The lines other tools wrote into the block, kept as they are. When Tradeoff takes over an event the Gmail task
    /// added, it removes that event's calendar alerts (Tradeoff reminds you itself) and notes "alerts: tradeoff",
    /// so the task doesn't add them back. One reminder, not two.
    private static func extraLines(for event: EKEvent, task: TaskItem) -> [String] {
        var extra = SyncNotes.parse(event.notes).extra
        let fromTask = extra.contains { $0.lowercased().hasPrefix("added-by:") }
        if fromTask && !extra.contains(where: { $0.lowercased() == "alerts: tradeoff" }) {
            event.alarms = nil
            extra.append("alerts: tradeoff")
        }
        // A task from a shared message says which app and who, like the Gmail task's events. Never the message itself.
        if let source = task.sourceApp, source != "other", !extra.contains("source: \(source)") {
            extra.append("source: \(source)")
            if let id = task.sourceMessageID { extra.append("message: \(id)") }
            if let from = task.sourceSender { extra.append("from: \(from.replacingOccurrences(of: "\n", with: " "))") }
        }
        return extra
    }

    /// Removes one `pending:` line from an event's block, once you've answered it.
    private static func clearPending(_ text: String, on event: EKEvent) {
        let parsed = SyncNotes.parse(event.notes)
        guard let id = parsed.id else {
            // Not ours yet (a "needs a time" card): rewrite without the line, keeping everything else.
            let lines = (event.notes ?? "").components(separatedBy: "\n")
                .filter { $0.trimmingCharacters(in: .whitespaces).lowercased() != "pending: \(text)".lowercased() }
            event.notes = lines.joined(separator: "\n")
            return
        }
        let extra = parsed.extra.filter { $0.trimmingCharacters(in: .whitespaces).lowercased() != "pending: \(text)".lowercased() }
        event.notes = SyncNotes.compose(userNotes: parsed.userNotes, id: id, level: parsed.level ?? .normal,
                                        fixed: parsed.fixed ?? false, extra: extra)
    }

    /// `pending:` lines the Gmail task left: moves it wasn't allowed to make and possible cancellations.
    private static func askAboutPending(_ task: TaskItem, _ event: EKEvent, eventKey: String) {
        for line in SyncNotes.parse(event.notes).pending {
            let lower = line.lowercased()
            let kind: SyncReview.Kind? = lower.hasPrefix("move to") ? .pendingMove : lower.hasPrefix("cancel") ? .pendingCancel
                : lower.hasPrefix("conflict - ask") ? .conflictAsk : nil
            guard let kind else { continue }
            let title = task.title.replacingOccurrences(of: "Cancelled? ", with: "")
            ask(SyncReview(kind: kind, taskID: task.id, eventKey: eventKey, title: title, detail: line))
        }
    }

    private static let doneDraftsKey = "hub.doneDrafts"

    /// A reply the task drafted, shown until it's sent or you tap Done.
    private static func askAboutReply(_ task: TaskItem, _ event: EKEvent, eventKey: String) -> ReplyService.Draft? {
        let parsed = SyncNotes.parse(event.notes)
        guard let draft = ReplyService.draft(in: parsed) else { return nil }
        let done = Set(UserDefaults.standard.stringArray(forKey: doneDraftsKey) ?? [])
        if !done.contains(draft.draftID), !reviews.contains(where: { $0.kind == .replyWaiting && $0.detail == draft.draftID }) {
            ask(SyncReview(kind: .replyWaiting, taskID: task.id, eventKey: eventKey,
                           title: task.title.replacingOccurrences(of: "Conflict: ", with: ""), detail: draft.draftID,
                           replyTo: draft.to, replyText: draft.text, replyTimes: parsed.value("reply-times")))
        }
        return draft
    }

    /// "move to 2027-01-12 15:00 (from 18c31)" → that moment, in your zone.
    nonisolated static func moveTarget(_ text: String?) -> Date? {
        guard let text, let range = text.range(of: #"\d{4}-\d{2}-\d{2}[ T]\d{1,2}:\d{2}"#, options: .regularExpression)
        else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: AppClock.zoneID)
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.date(from: text[range].replacingOccurrences(of: "T", with: " "))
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
        task.sourceApp = parsed.value("source")
        task.sourceSender = parsed.value("from")
        task.sourceMessageID = parsed.value("message")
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

    /// Asks iOS for a background sync from 15 minutes on. iOS decides when (or whether) it actually runs.
    static func scheduleBackgroundSync() {
        guard isLinked || TravelService.isOn else { return }
        let request = BGAppRefreshTaskRequest(identifier: refreshTaskID)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    /// The background run: sync, then refresh reminders so moved events ring at their new time.
    static func backgroundSync() async {
        let context = AppDelegate.container.mainContext
        scheduleBackgroundSync()   // first, so there's a next time even if iOS ends this one early
        await fetchAndWait()
        sync(in: context)
        // Fresh drive times, so a leave-by alert moves earlier if the drive got longer.
        await withCheckedContinuation { continuation in
            TravelService.refresh(in: context) { continuation.resume() }
        }
        NotificationScheduler.reschedule(in: context)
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
        await HubSync.fetchAndWait()
        let summary = HubSync.sync(in: context)
        await withCheckedContinuation { continuation in
            TravelService.refresh(in: context) { continuation.resume() }
        }
        NotificationScheduler.reschedule(in: context)
        let count = summary.pushed + summary.pulled + summary.created + summary.imported
        return .result(dialog: count == 0 ? "Already in sync." : "Synced \(count) change\(count == 1 ? "" : "s").")
    }
}

// MARK: - Developer: events shaped like the Gmail task's

extension HubSync {
    /// Writes three events into the linked calendar exactly as the Gmail task would: a clear one, one with no time,
    /// and a cancellation of the clear one's twin. For testing without waiting for real mail.
    private static func sampleFreeTimes() -> String {
        guard let calendar = linkedCalendar else { return "" }
        let day = WallClock.date(dayKey: "2030-01-01", minute: 0, zoneID: AppClock.zoneID) ?? .distantFuture
        let notes = store.events(matching: store.predicateForEvents(withStart: day, end: day.addingTimeInterval(86_400),
                                                                   calendars: [calendar]))
            .first { $0.title == ReplyService.preferencesTitle }?.notes ?? ""
        guard let data = notes.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let slots = object["freeSlots"] as? [[String: String]] else { return "" }
        var seen: [String] = []
        var picks: [String] = []
        for slot in slots where !seen.contains(slot["date"] ?? "") && picks.count < 3 {
            seen.append(slot["date"] ?? ""); picks.append("\(slot["date"] ?? "") \(slot["from"] ?? "")")
        }
        return picks.joined(separator: "; ")
    }

    static func addSampleGmailEvents() {
        guard let calendar = linkedCalendar else { return }
        let cal = AppClock.calendar
        let tomorrow = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: .now)) ?? .now
        func block(_ thread: String, _ hint: String, _ extra: [String] = []) -> String {
            (["— tradeoff —", "v: 1", "source: gmail", "thread: \(thread)", "message: \(thread)-m1",
              "from: Dana Levi <dana@example.com>", "conversation: Project sync", "importance-hint: \(hint)",
              "added-by: claude-task", "added-at: \(ISO8601DateFormatter().string(from: .now))"] + extra)
                .joined(separator: "\n")
        }
        func event(_ title: String, start: Date, minutes: Int, allDay: Bool = false, notes: String) {
            let event = EKEvent(eventStore: store)
            event.calendar = calendar
            event.title = title
            event.isAllDay = allDay
            event.startDate = start
            event.endDate = start.addingTimeInterval(Double(minutes) * 60)
            event.notes = notes
            event.addAlarm(EKAlarm(relativeOffset: -30 * 60))
            event.addAlarm(EKAlarm(relativeOffset: -10 * 60))
            try? store.save(event, span: .thisEvent, commit: false)
        }
        event("Project sync with Dana", start: tomorrow.addingTimeInterval(11 * 3600), minutes: 60,
              notes: "Dana wants to go over the timeline.\n\n" + block("sample-a", "meeting"))
        event("Needs a time: Coffee with Noa", start: cal.startOfDay(for: .now), minutes: 24 * 60, allDay: true,
              notes: "Noa suggests coffee next week.\n\"let's grab coffee sometime next week\"\n\n"
                + block("sample-b", "social", ["pending: needs time"]))
        event("Cancelled? Guitar lesson", start: tomorrow.addingTimeInterval(17 * 3600), minutes: 45,
              notes: "Teacher is sick.\n\n" + block("sample-c", "appointment", ["pending: cancel (from sample-c-m2)"]))
        event("Coffee with Dana Levi", start: tomorrow.addingTimeInterval(11.5 * 3600), minutes: 60,
              notes: "Want to get coffee tomorrow at 11:30?\n\n" + block("sample-e", "social", [
                "pending: accept", "accept-text: Works for me, see you tomorrow at 11:30.",
                "decline-text: Thanks for asking, but I can't make it."]))
        // Forwarded from WhatsApp through Muse: one you're free for, one that clashes with Project sync.
        for (title, name, hour) in [("Dinner with Noa", "Noa", 20.0), ("Meeting with Amit", "Amit", 11.0)] {
            event(title, start: tomorrow.addingTimeInterval(hour * 3600), minutes: 60, notes: "Are you free tomorrow at \(Int(hour)):00?\n\n"
                + ["— tradeoff —", "v: 1", "source: whatsapp", "from: \(name)", "added-by: tradeoff-muse", "pending: accept",
                   "accept-text: Works for me, see you tomorrow at \(Int(hour)):00.", "decline-text: Thanks for asking, but I can't make it."].joined(separator: "\n"))
        }
        // They agreed to three of your times: you choose one.
        let agreed = [2, 3, 4].compactMap { cal.date(byAdding: .day, value: $0, to: tomorrow)?.addingTimeInterval(9 * 3600) }
        event("Lunch with Yoni", start: agreed[0], minutes: 60,
              notes: "Either day is fine.\n\n" + block("sample-f", "social", [
                "pending: accept", "accept-text: Great, see you then.", "decline-text: Thanks for asking, but I can't make it.",
                "choices: " + agreed.map { "\(WallClock.key(for: $0, zoneID: AppClock.zoneID)) 09:00" }.joined(separator: "; ")]))
        // A clash the task answered with a draft (Phase 7). Two of the offered times are the earliest free slots.
        let free = sampleFreeTimes()
        event("Conflict: Party at Yoni's", start: tomorrow.addingTimeInterval(11 * 3600), minutes: 60,
              notes: "Yoni invites you to a party.\n\n" + block("sample-d", "social", [
                "reply: draft sample-draft-d", "reply-to: yoni@example.com", "reply-times: " + free,
                "reply-text: Thanks for the invite! I'm already booked then. Could we do one of these instead? " + free]))
        try? store.commit()
    }
}
