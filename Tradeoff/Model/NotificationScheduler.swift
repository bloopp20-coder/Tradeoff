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
    /// What iOS was last given, so the same reminders aren't taken away and handed over again.
    private static var scheduled: [UNNotificationRequest]?

    /// Hand everything over next time, even if it's the same: notifications may have been switched on meanwhile.
    static func startFresh() { scheduled = nil }

    static let snoozeAction = "SNOOZE"
    static let stopRemindingAction = "STOP_REMINDING"
    static let reminderCategory = "REMINDER"
    static let leaveCategory = "LEAVE_BY"
    static let startDriveAction = "START_DRIVE"
    static let arrivedCategory = "ARRIVED"
    static let arrivedAction = "IM_HERE"
    static let stillDrivingAction = "STILL_DRIVING"
    static let inviteCategory = "INVITE"
    static let acceptAction = "ACCEPT_INVITE"
    static let declineAction = ClashNotice.declineAction
    nonisolated static let eventKeyInfo = "eventKey"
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
        let drive = UNNotificationAction(identifier: startDriveAction, title: "Start drive", options: [.foreground],
                                         icon: UNNotificationActionIcon(systemImageName: "car.fill"))
        let leave = UNNotificationCategory(identifier: leaveCategory, actions: [drive, stop],
                                           intentIdentifiers: [], options: [])
        let here = UNNotificationAction(identifier: arrivedAction, title: "I'm here", options: [],
                                        icon: UNNotificationActionIcon(systemImageName: "mappin.circle.fill"))
        let driving = UNNotificationAction(identifier: stillDrivingAction, title: "Still driving", options: [],
                                           icon: UNNotificationActionIcon(systemImageName: "car.fill"))
        let arrived = UNNotificationCategory(identifier: arrivedCategory, actions: [here, driving],
                                             intentIdentifiers: [], options: [])
        // A reply goes to someone else, so the phone has to be unlocked.
        let accept = UNNotificationAction(identifier: acceptAction, title: "Accept", options: [.authenticationRequired],
                                          icon: UNNotificationActionIcon(systemImageName: "checkmark"))
        let decline = UNNotificationAction(identifier: declineAction, title: "Decline", options: [.authenticationRequired],
                                           icon: UNNotificationActionIcon(systemImageName: "xmark"))
        let invite = UNNotificationCategory(identifier: inviteCategory, actions: [accept, decline],
                                            intentIdentifiers: [], options: [])
        // Opened, a clash shows a switch for each free time (TradeoffNotify), and Send sends the ones you saw.
        let send = UNNotificationAction(identifier: ClashNotice.sendAction, title: "Send", options: [.authenticationRequired],
                                        icon: UNNotificationActionIcon(systemImageName: "paperplane"))
        let clash = UNNotificationCategory(identifier: ClashNotice.category, actions: [send, decline],
                                           intentIdentifiers: [], options: [])
        // They agreed to several of your times: each is a button, so every such invite needs a set of its own.
        let picks = HubSync.invites.compactMap { review -> UNNotificationCategory? in
            guard let choices = review.choices else { return nil }
            let times = choices.prefix(3).map { time in
                UNNotificationAction(identifier: pickPrefix + String(Int(time.timeIntervalSince1970)), title: when(time),
                                     options: [.authenticationRequired], icon: UNNotificationActionIcon(systemImageName: "checkmark"))
            }
            return UNNotificationCategory(identifier: pickPrefix + review.id, actions: times + [decline], intentIdentifiers: [], options: [])
        }
        center.setNotificationCategories(Set([checkIn, reminder, review, leave, arrived, invite, clash] + picks))
    }

    static let pickPrefix = "PICK|"

    private static func when(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
    }

    /// Someone emailed a time: asks with the answers on the notification, and says in it what they are, so you see them
    /// on the Lock Screen before opening anything. `at` is for when your Mac is already asking.
    static func invite(_ review: SyncReview, offer: ClashOffer?, at: Date? = nil) {
        guard let key = review.eventKey else { return }
        let content = UNMutableNotificationContent()
        let address = review.replyTo ?? (review.whatsApp == true ? "WhatsApp" : "an email")
        let name = address.prefix { $0 != "<" }.trimmingCharacters(in: .whitespaces)
        let sender = name.isEmpty ? address : name
        let start = review.start.map(when) ?? ""
        if let choices = review.choices {
            content.title = "\(review.title): which time?"
            content.body = "\(sender) can make \(choices.map(when).formatted(.list(type: .or)))."
            content.subtitle = "Hold to choose"
        } else if let offer {
            content.title = "\(review.title) clashes"
            let free = offer.times.compactMap { WallClock.date(dayKey: $0.key, minute: $0.start, zoneID: offer.zoneID) }.map(when)
            content.body = "\(start), from \(sender)." + (free.isEmpty ? "" : " Free instead: \(free.joined(separator: " · ")).")
            content.subtitle = "Hold to choose and send"
        } else {
            content.title = "Accept \(review.title)?"
            content.body = "\(start), from \(sender)."
            content.subtitle = "Hold to accept or decline"
        }
        content.sound = .default
        content.categoryIdentifier = review.choices != nil ? pickPrefix + review.id : offer != nil ? ClashNotice.category : inviteCategory
        content.userInfo = [eventKeyInfo: key]
        if let offer { content.userInfo[ClashNotice.offerInfo] = try? JSONEncoder().encode(offer) }
        center.add(UNNotificationRequest(identifier: "invite-\(key)", content: content,
                                         trigger: at.map { UNTimeIntervalNotificationTrigger(timeInterval: max(1, $0.timeIntervalSinceNow), repeats: false) }))
    }

    nonisolated static let replyInfo = "replyID"

    /// You answered from the notification. An app in the background can't open another one, so one tap on this does.
    static func replyReady(_ reply: PendingReply) {
        let content = UNMutableNotificationContent()
        content.title = "Send your reply to \(reply.name)"
        content.body = "“\(reply.text)” Tap to open WhatsApp with it."
        content.sound = .default
        content.userInfo = [replyInfo: reply.id.uuidString]
        center.add(UNNotificationRequest(identifier: "reply-\(reply.id.uuidString)", content: content, trigger: nil))
    }

    static func clearInvite(_ review: SyncReview) {
        center.removeDeliveredNotifications(withIdentifiers: ["invite-\(review.eventKey ?? "")"])
        center.removePendingNotificationRequests(withIdentifiers: ["invite-\(review.eventKey ?? "")"])
    }

    /// Asks once; iOS remembers the answer.
    static func requestPermission() async {
        let before = await center.notificationSettings().authorizationStatus
        _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
        if before != (await center.notificationSettings().authorizationStatus) { startFresh() }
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
        var spokenLines: Set<String> = []
        /// Questions held back during a class or test, said once it ends. One per task.
        var afterQuiet: [String: (Date, UNNotificationRequest)] = [:]

        /// Adds one notification: spoken if there's a line, silent (and repeated at the end) during a quiet event.
        func add(_ id: String, _ content: UNMutableNotificationContent, at fire: Date, for item: TaskItem,
                 level: ImportanceLevel, line: String?, latest: Date) {
            content.sound = .default
            content.interruptionLevel = level >= .critical ? .timeSensitive : .active
            if let line {
                spokenLines.insert(line)
                if let spoken = SpokenSounds.sound(for: line) { content.sound = spoken }
            }
            if let event = quietEvent(at: fire, excluding: item, in: items), let eventEnd = event.endDate {
                // In class or a test: arrive silently now, and ask out loud when it's over (if there's still time).
                let spokenSound = content.sound
                content.sound = nil
                content.interruptionLevel = .passive
                if line != nil, eventEnd > now, eventEnd <= latest, afterQuiet[item.id.uuidString] == nil {
                    let after = content.mutableCopy() as! UNMutableNotificationContent
                    after.sound = spokenSound
                    after.interruptionLevel = level >= .critical ? .timeSensitive : .active
                    after.subtitle = "\(event.title) is over"
                    afterQuiet[item.id.uuidString] = (eventEnd, request("after-\(item.id)", after, eventEnd))
                }
            }
            requests.append((fire, request(id, content, fire)))
        }

        for item in items where item.status == .planned && item.calendarEventID == nil {
            guard let start = item.startDate, let end = item.endDate else { continue }
            let range = TimeFormat.range(item.start, item.end)
            // An Alarm-level task rings as an alarm. If alarms are off, it's reminded like a Critical task.
            let level: ImportanceLevel = item.level == .alarm && !alarmsRing ? .critical : item.level
            // Important and above are said out loud; a Normal reminder is a plain sound.
            let speaks = level >= .important

            if remindersOn {
                for offset in level.leadMinutes {
                    let fire = start.addingTimeInterval(TimeInterval(-offset * 60))
                    guard fire > now else { continue }
                    let content = UNMutableNotificationContent()
                    content.title = offset == 0 ? "\(item.title) starts now"
                        : "\(item.title) in \(TimeFormat.duration(offset))"
                    content.body = range
                    content.categoryIdentifier = reminderCategory
                    content.userInfo = [taskIDKey: item.id.uuidString]
                    content.threadIdentifier = item.dayKey
                    let line = offset == 0 ? "\(item.title). Starting now." : "\(item.title), in \(offset) minutes."
                    add("remind-\(item.id)-\(offset)", content, at: fire, for: item, level: level,
                        line: speaks ? line : nil, latest: end)
                }
            }

            // Time to leave, for tasks with a place. Critical ones also get a heads-up 10 minutes earlier.
            if remindersOn, level >= .normal, TravelService.isOn, let drive = TravelService.drive(for: item, now: now) {
                for early in (level >= .critical ? [10, 0] : [0]) {
                    let fire = drive.leaveAt.addingTimeInterval(TimeInterval(-early * 60))
                    guard fire > now else { continue }
                    let content = UNMutableNotificationContent()
                    content.title = early == 0 ? "Leave for \(item.title) now" : "Leave for \(item.title) in 10 min"
                    content.body = "\(drive.isEstimate ? "About" : "") \(drive.minutes) min drive · starts \(TimeFormat.time(item.start))"
                        .trimmingCharacters(in: .whitespaces).capitalizedFirst
                    content.categoryIdentifier = leaveCategory
                    content.userInfo = [taskIDKey: item.id.uuidString]
                    content.threadIdentifier = item.dayKey
                    let line = early == 0 ? LeaveBy.line(title: item.title, driveMinutes: drive.minutes,
                                                         isEstimate: drive.isEstimate)
                                          : "\(item.title). Leave in 10 minutes."
                    add("leave-\(item.id)-\(early)", content, at: fire, for: item, level: level,
                        line: speaks ? line : nil, latest: start)
                }
            }

            // "Did you start?" follow-ups, as many as the level allows, while the task is still running.
            if checkInsOn && level.followUps > 0 {
                let times = nudgeTimes(for: item, start: start, grace: grace, count: level.followUps)
                for fire in times where fire > now {
                    let isLast = fire == times.last
                    let content = nudgeContent(for: item, at: fire, start: start, isLast: isLast)
                    content.categoryIdentifier = checkInCategory
                    content.userInfo = [taskIDKey: item.id.uuidString]
                    content.threadIdentifier = "nudge-\(item.id)"
                    let line = isLast && fire.timeIntervalSince(start) > 20 * 60
                        ? "\(item.title). Last call. Did you start?"
                        : "\(item.title). Did you start? Tap to answer."
                    let stamp = Int(fire.timeIntervalSince1970)
                    add("nudge-\(item.id)-\(stamp)", content, at: fire, for: item, level: level,
                        line: line, latest: end.addingTimeInterval(-5 * 60))
                }
            }
        }
        requests += afterQuiet.values

        AlarmScheduler.sync(in: context, now: now)

        for key in keys {
            if let review = EveningReview.request(dayKey: key, items: items.filter { $0.dayKey == key }, now: now) {
                requests.append(review)
            }
        }

        // Location is off, so ask when you get there. Silent while you drive.
        if let drive = DriveTracker.shared.active, let askAt = drive.askAt, askAt > now {
            let content = UNMutableNotificationContent()
            content.title = "Are you at \(drive.place.name) yet?"
            content.body = "Hold to answer once you've parked. It teaches Tradeoff how long this drive takes."
            content.categoryIdentifier = arrivedCategory
            requests.append((askAt, request("arrived", content, askAt)))
        }

        WidgetBridge.publish(items, now: now)

        let wanted = requests.sorted { ($0.0, $0.1.identifier) < ($1.0, $1.1.identifier) }.prefix(limit).map(\.1)
        if wanted != scheduled {
            scheduled = wanted
            center.removeAllPendingNotificationRequests()
            for request in wanted { center.add(request) }
            HubSync.ringInvites(in: context, now: now)   // the ones waiting for your Mac were cleared too
        }

        // Record any question not yet turned into sound, then schedule again so the notifications use it.
        SpokenSounds.finish(keeping: spokenLines) { reschedule(in: context) }
        // Titles the rules couldn't place: ask the on-device model once, then schedule again.
        ImportanceTieBreaker.fill { reschedule(in: context) }
    }

    /// A class, a meeting with other people, or a test happening at `date` (not the task itself).
    /// Questions during one arrive silently and are said when it ends.
    static func quietEvent(at date: Date, excluding item: TaskItem, in items: [TaskItem]) -> TaskItem? {
        items.first { other in
            guard other.id != item.id, other.status != .missed, other.status != .swapped,
                  let start = other.startDate, let end = other.endDate, start <= date, date < end else { return false }
            return isQuiet(other)
        }
    }

    static func isQuiet(_ event: TaskItem) -> Bool {
        event.categoryID == "class" || event.hasAttendees || event.level == .critical
    }

    /// When to nudge: after the grace period, then every 15 min (up to `count`), while at least 5 min of the task is left.
    /// A snooze replaces the nudges before it with one at the snooze time.
    /// A silent note that confirms what you just asked for from a notification (there's no screen to show it on).
    static func confirm(_ message: String) {
        let content = UNMutableNotificationContent()
        content.title = "Tradeoff"
        content.body = message
        content.interruptionLevel = .passive
        // At once: anything still pending is cleared by the next `reschedule`.
        let request = UNNotificationRequest(identifier: "confirm-\(UUID())", content: content, trigger: nil)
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
            let ids = delivered.map(\.request.identifier).filter { $0.hasPrefix("nudge-\(id)") || $0.hasPrefix("after-\(id)") }
            center.removeDeliveredNotifications(withIdentifiers: ids)
        }
    }

    private static func request(_ id: String, _ content: UNNotificationContent, _ date: Date) -> UNNotificationRequest {
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
        return UNNotificationRequest(identifier: id, content: content, trigger: trigger)
    }
}
