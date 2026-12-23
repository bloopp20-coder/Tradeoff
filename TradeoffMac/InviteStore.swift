import AppKit
import EventKit
import SwapEngine

/// An emailed time waiting for your answer.
struct Invite: Identifiable, Equatable {
    let id: String
    var title: String
    var start: Date
    var end: Date
    var from: String
    var quote: String
    var acceptText: String?
    var declineText: String?
    var isClash: Bool
}

/// Watches the Tradeoff calendar for invitations. The iPhone watches the same one, so whichever answers first settles
/// it on both: the answer is a line in the event, and an event that already has one can't be answered again.
@MainActor @Observable
final class InviteStore {
    static let shared = InviteStore()

    private(set) var invites: [Invite] = []
    private(set) var status = "Starting…"
    @ObservationIgnored private let events = EKEventStore()
    @ObservationIgnored private var later: Set<String> = []
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private lazy var panel = InvitePanel(store: self)

    func start() {
        Task {
            guard (try? await events.requestFullAccessToEvents()) == true else {
                status = "Allow Calendars in System Settings › Privacy & Security"
                return
            }
            NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: events, queue: .main) { _ in
                MainActor.assumeIsolated { InviteStore.shared.read() }
            }
            // Asks macOS to fetch from Google. It decides how often that really happens.
            timer = .scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
                MainActor.assumeIsolated { InviteStore.shared.check() }
            }
            check()
        }
    }

    func check() {
        events.refreshSourcesIfNecessary()
        read()
    }

    func showAll() {
        later = []
        panel.update()
    }

    func remindLater(_ invite: Invite) {
        later.insert(invite.id)
        panel.update()
    }

    var shown: [Invite] { invites.filter { !later.contains($0.id) } }

    // MARK: Reading

    private var calendar: EKCalendar? {
        let named = events.calendars(for: .event).filter {
            $0.allowsContentModifications && $0.title.trimmingCharacters(in: .whitespaces).lowercased() == "tradeoff"
        }
        func isGoogle(_ calendar: EKCalendar) -> Bool {
            let source = calendar.source.title.lowercased()
            return source.contains("gmail") || source.contains("google")
        }
        return named.first(where: isGoogle) ?? named.first { $0.source.sourceType == .calDAV }
    }

    private func read() {
        guard let calendar else {
            invites = []
            status = "No Tradeoff calendar. Add your Google account in System Settings › Internet Accounts"
            panel.update()
            return
        }
        let now = Date.now
        let found = events.events(matching: events.predicateForEvents(withStart: now, end: now + 60 * 86_400, calendars: [calendar]))
            .filter { !$0.isAllDay && $0.startDate > now }
        let week = publishedWeek(in: calendar)
        invites = found.compactMap { event in
            let parsed = SyncNotes.parse(event.notes)
            guard parsed.isOpenInvite else { return nil }
            return Invite(id: event.calendarItemIdentifier, title: event.title ?? "An event", start: event.startDate, end: event.endDate,
                          from: parsed.value("from") ?? "an email", quote: parsed.userNotes,
                          acceptText: parsed.value("accept-text"), declineText: parsed.value("decline-text"),
                          isClash: week?.isBusy(from: event.startDate, to: event.endDate) == true
                            || overlaps(event, in: calendar))
        }
        later.formIntersection(invites.map(\.id))
        status = invites.isEmpty ? "No invitations waiting" : "\(invites.count) waiting for your answer"
        panel.update()
    }

    /// Something else in the Tradeoff calendar at that time. Routines and other calendars come from the published week.
    private func overlaps(_ event: EKEvent, in calendar: EKCalendar) -> Bool {
        events.events(matching: events.predicateForEvents(withStart: event.startDate, end: event.endDate, calendars: [calendar]))
            .contains { other in
                let parsed = SyncNotes.parse(other.notes)
                return !other.isAllDay && other.calendarItemIdentifier != event.calendarItemIdentifier
                    && other.startDate < event.endDate && event.startDate < other.endDate
                    && !parsed.isOpenInvite && !parsed.isDeclined && !ImportanceRules.isWakeUp(other.title ?? "")
                    && !["Cancelled? ", "Conflict: "].contains { (other.title ?? "").hasPrefix($0) }
            }
    }

    private func publishedWeek(in calendar: EKCalendar) -> PublishedWeek? {
        guard let day = WallClock.date(dayKey: "2030-01-01", minute: 0, zoneID: TimeZone.current.identifier) else { return nil }
        return events.events(matching: events.predicateForEvents(withStart: day - 86_400, end: day + 2 * 86_400, calendars: [calendar]))
            .first { $0.title == PublishedWeek.title }.flatMap { PublishedWeek(notes: $0.notes) }
    }

    /// Free times the iPhone published, if they're recent enough to trust.
    func offer(for invite: Invite) -> ClashOffer? {
        guard let calendar, let week = publishedWeek(in: calendar), !week.isStale(at: .now) else { return nil }
        return ClashOffer(windows: week.windows(now: .now), length: max(5, Int(invite.end.timeIntervalSince(invite.start) / 60)),
                          acceptText: invite.acceptText, zoneID: week.zoneID)
    }

    // MARK: Answering

    enum Failure: Error { case taken, notSaved }

    /// Writes your answer into the event. Google gets it from there, and the mail script sends the reply.
    func answer(_ invite: Invite, _ answer: SyncNotes.InviteAnswer) throws(Failure) {
        if case .times(let times) = answer {
            guard let now = offer(for: invite), times.allSatisfy({ ReplyTimes.isFree($0, length: now.length, in: now.windows) })
            else { throw .taken }
        }
        guard let event = events.calendarItem(withIdentifier: invite.id) as? EKEvent else { throw .notSaved }
        if SyncNotes.parse(event.notes).isOpenInvite {   // otherwise the iPhone was first
            event.notes = SyncNotes.answerInvite(event.notes, answer)
            if case .accept = answer {} else { event.title = "Declined: \(event.title ?? "")" }
            do { try events.save(event, span: .thisEvent, commit: true) } catch { events.reset(); throw .notSaved }
        }
        read()
    }
}
