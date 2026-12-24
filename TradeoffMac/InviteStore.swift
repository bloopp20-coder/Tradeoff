import AppKit
import EventKit
import OSLog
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
    /// You send the reply yourself, in WhatsApp.
    var isWhatsApp = false
    /// They agreed to these times you offered, and you're free: you choose one.
    var choices: [Date] = []
    var turn: DeviceTurn?
    /// The same event can ask again later, with new times. This tells the two questions apart.
    var question: String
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
    /// The Mac's turn to show them: you're using it. See `DeviceTurn`.
    private var here: Set<String> = []
    @ObservationIgnored private var timers: [Timer] = []
    @ObservationIgnored private let log = Logger(subsystem: "com.tradeoff.planner.mac", category: "invites")
    /// What the mail script said last, and when. Newer than the calendar on this Mac.
    @ObservationIgnored private var fromScript: (invites: [ScriptLink.Found], at: Date)?
    @ObservationIgnored private var lastAsked = Date.distantPast
    @ObservationIgnored private var asked = 0
    @ObservationIgnored private var heard = 0
    @ObservationIgnored private var isAsking = false
    @ObservationIgnored private var lastFailed = false
    /// Answered, says the script. The calendar on this Mac can still show them as open for minutes.
    @ObservationIgnored private var settled: Set<String> = []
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
            // Asks macOS to fetch from Google. macOS really does it about every 5 minutes (seen in its log, 23 Dec 2026),
            // however often it's asked, or right after a change made on this Mac.
            timers = [.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
                MainActor.assumeIsolated { InviteStore.shared.check() }
            }, .scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
                MainActor.assumeIsolated { InviteStore.shared.tick() }
            }]
            // A little late is fine, and lets macOS do it together with other work instead of waking the Mac for it.
            timers[0].tolerance = 10
            timers[1].tolerance = 0.5
            log.info("Key fingerprint \(ScriptLink.fingerprint ?? "none", privacy: .public)")
            askScript()
            check()
        }
    }

    func check() {
        events.refreshSourcesIfNecessary()
        read()
    }

    private func tick() {
        // Every 15 seconds, only while you're using this Mac: otherwise the question is the iPhone's.
        if idle < DeviceTurn.away, Date.now.timeIntervalSince(lastAsked) > 15 { askScript() }
        followYou()
    }

    private var idle: TimeInterval {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }

    func askScript() {
        isAsking = true
        Task {
            try? await tell()
            isAsking = false
            followYou()
        }
    }

    private func tell(_ message: [String: String] = [:]) async throws {
        lastAsked = .now
        asked += 1
        let number = asked, start = Date.now
        do {
            let found = try await ScriptLink.ask(message)
            guard number > heard else { return }   // a newer question was answered first
            heard = number
            if fromScript == nil { log.info("The script answered in \(Date.now.timeIntervalSince(start), privacy: .public) s") }
            lastFailed = false
            settled.formUnion(invites.map(\.question))
            settled.subtract(found.map { Self.question($0, SyncNotes.parse($0.notes)) })
            fromScript = (found, .now)
            read()
        } catch {
            lastFailed = true
            log.error("The script didn't answer: \(String(describing: type(of: error)), privacy: .public)")
            throw error
        }
    }

    /// Reachable, so answers go straight to it. If not, they go through the calendar.
    private var hasScript: Bool { fromScript.map { Date.now.timeIntervalSince($0.at) < 60 } ?? false }

    func showAll() {
        later = []
        here = Set(invites.map(\.id))
        panel.update()
    }

    func remindLater(_ invite: Invite) {
        later.insert(invite.id)
        panel.update()
    }

    var shown: [Invite] { invites.filter { here.contains($0.id) && !later.contains($0.id) } }

    /// Shows invitations while you're using this Mac, and hands them to the iPhone when you leave it.
    private func followYou() {
        // Back at the Mac: the script says in a moment what's still open. Until then this could be an old question.
        guard !invites.isEmpty, hasScript || lastFailed || !isAsking else { return }
        let now = Date.now
        for invite in invites where !later.contains(invite.id) {
            let shows = DeviceTurn.showsOnMac(lastInput: now - idle, turn: invite.turn, now: now)
            guard shows != here.contains(invite.id) else { continue }
            if shows { here.insert(invite.id) } else { here.remove(invite.id) }
            hand(invite, to: shows ? .mac : .iphone)
            panel.update()
        }
    }

    /// Written into the event, where the iPhone sees it.
    private func hand(_ invite: Invite, to device: DeviceTurn.Device) {
        guard invite.turn?.device != device else { return }
        let turn = DeviceTurn(device, since: .now)
        if hasScript {
            if let index = invites.firstIndex(where: { $0.id == invite.id }) { invites[index].turn = turn }
            Task { try? await tell(["id": invite.id, "on": turn.text]) }
            return
        }
        guard let event = event(invite.id), let notes = SyncNotes.handing(event.notes, to: turn) else { return }
        event.notes = notes
        do { try events.save(event, span: .thisEvent, commit: true) } catch { events.reset() }
    }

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

    /// Google's id for the event, the same on every device and in the script.
    private func event(_ id: String) -> EKEvent? {
        events.calendarItems(withExternalIdentifier: id).lazy.compactMap { $0 as? EKEvent }.first { $0.calendar == calendar }
    }

    private static func question(_ event: ScriptLink.Found, _ parsed: SyncNotes.Parsed) -> String {
        "\(event.id) \(Int(event.start)) \(parsed.value("choices") ?? "")"
    }

    private func read() {
        guard let calendar else {
            if !invites.isEmpty { invites = [] }
            status = "No Tradeoff calendar. Add your Google account in System Settings › Internet Accounts"
            panel.update()
            return
        }
        let now = Date.now
        let found = hasScript ? fromScript!.invites
            : events.events(matching: events.predicateForEvents(withStart: now, end: now + 60 * 86_400, calendars: [calendar]))
                .filter { !$0.isAllDay }
                .map { ScriptLink.Found(id: $0.calendarItemExternalIdentifier, title: $0.title ?? "An event", start: $0.startDate.timeIntervalSince1970,
                                        end: $0.endDate.timeIntervalSince1970, notes: $0.notes ?? "") }
        lazy var week = publishedWeek(in: calendar)   // looked up only when there's a question
        let known = Set(invites.map(\.id))
        let open = found.compactMap { event -> Invite? in
            let parsed = SyncNotes.parse(event.notes)
            let start = Date(timeIntervalSince1970: event.start), end = Date(timeIntervalSince1970: event.end)
            let question = Self.question(event, parsed)
            guard parsed.isOpenInvite, start > now, hasScript || !settled.contains(question) else { return nil }
            let length = end.timeIntervalSince(start)
            let choices = parsed.choices.compactMap { WallClock.date(dayKey: $0.key, minute: $0.start, zoneID: week?.zoneID ?? TimeZone.current.identifier) }
                .filter { $0 > now && week?.isBusy(from: $0, to: $0 + length) != true && !overlaps(event.id, from: $0, to: $0 + length, in: calendar) }
            return Invite(id: event.id, title: event.title, start: start, end: end,
                          from: parsed.value("from") ?? (parsed.isFromWhatsApp ? "WhatsApp" : "an email"), quote: parsed.userNotes,
                          acceptText: parsed.value("accept-text"), declineText: parsed.value("decline-text"),
                          isClash: choices.isEmpty && (week?.isBusy(from: start, to: end) == true
                            || overlaps(event.id, from: start, to: end, in: calendar)),
                          isWhatsApp: parsed.isFromWhatsApp,
                          choices: choices, turn: parsed.turn, question: question)
        }
        // Only when something is different: setting these redraws the menu bar icon and the pop-up.
        let changed = open != invites
        if changed { invites = open }
        for invite in invites where !known.contains(invite.id) { log.info("New invitation at \(now.formatted(.iso8601), privacy: .public)") }
        later.formIntersection(invites.map(\.id))
        let still = here.intersection(invites.map(\.id))
        if still != here { here = still }
        followYou()
        let line = invites.isEmpty ? "No invitations waiting" : "\(invites.count) waiting for your answer"
        if line != status { status = line }
        if changed { panel.update() }
    }

    /// Something else in the Tradeoff calendar at that time. Routines and other calendars come from the published week.
    private func overlaps(_ id: String, from start: Date, to end: Date, in calendar: EKCalendar) -> Bool {
        events.events(matching: events.predicateForEvents(withStart: start, end: end, calendars: [calendar]))
            .contains { other in
                let parsed = SyncNotes.parse(other.notes)
                return !other.isAllDay && other.calendarItemExternalIdentifier != id
                    && other.startDate < end && start < other.endDate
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
                          acceptText: invite.acceptText, zoneID: week.zoneID, inWhatsApp: invite.isWhatsApp)
    }

    /// One of the times they agreed to.
    func pick(_ date: Date, for invite: Invite) async throws(Failure) {
        let zone = calendar.flatMap(publishedWeek)?.zoneID ?? TimeZone.current.identifier
        try await answer(invite, .pick(key: WallClock.key(for: date, zoneID: zone), start: WallClock.minute(of: date, zoneID: zone)))
    }

    // MARK: Answering

    enum Failure: Error { case taken, notSaved }

    /// Gives the mail script your answer, and it sends the reply. If it can't be reached, the answer is written into
    /// the event and the script finds it there.
    func answer(_ invite: Invite, _ answer: SyncNotes.InviteAnswer) async throws(Failure) {
        // Worked out first: once it's answered, the times may count as taken.
        let reply: String? = switch answer {
        case .accept: invite.acceptText
        case .decline: invite.declineText
        case .times(let times): offer(for: invite)?.message(for: times)
        case .pick: nil
        }
        guard try await save(answer, for: invite), invite.isWhatsApp, let reply, let url = ReplyLinks.whatsAppOnMac(text: reply) else { return }
        // Opens with the reply filled in. You choose the chat and press send.
        if !NSWorkspace.shared.open(url), let page = ReplyLinks.whatsApp(text: reply) { NSWorkspace.shared.open(page) }
    }

    /// False when the iPhone was first.
    private func save(_ answer: SyncNotes.InviteAnswer, for invite: Invite) async throws(Failure) -> Bool {
        if case .times(let times) = answer {
            guard let now = offer(for: invite), times.allSatisfy({ ReplyTimes.isFree($0, length: now.length, in: now.windows) })
            else { throw .taken }
        }
        if hasScript, (try? await tell(["id": invite.id, "answer": answer.text])) != nil { return true }
        guard let event = event(invite.id) else { throw .notSaved }
        let isOpen = SyncNotes.parse(event.notes).isOpenInvite
        if isOpen {   // otherwise the iPhone was first
            event.notes = SyncNotes.answerInvite(event.notes, answer)
            switch answer {
            case .accept: break
            case .pick(let key, let start):
                let zone = publishedWeek(in: event.calendar)?.zoneID ?? TimeZone.current.identifier
                guard let date = WallClock.date(dayKey: key, minute: start, zoneID: zone) else { throw .notSaved }
                let length = event.endDate.timeIntervalSince(event.startDate)
                event.startDate = date
                event.endDate = date + length
            case .decline, .times: event.title = "Declined: \(event.title ?? "")"
            }
            do { try events.save(event, span: .thisEvent, commit: true) } catch { events.reset(); throw .notSaved }
        }
        read()
        return isOpen
    }
}
