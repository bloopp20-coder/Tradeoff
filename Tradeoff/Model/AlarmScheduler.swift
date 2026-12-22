import AlarmKit
import CryptoKit
import Foundation
import SwiftData
import SwiftUI
import SwapEngine

/// Real alarms (AlarmKit) for tasks at the Alarm level, like Wake up.
/// They ring in silent mode and through Focus, like the Clock app.
///
/// iOS can't wake the app to set tomorrow's alarm, so every sync sets alarms for the next 7 days,
/// using the day's tasks where they exist and your routines for the days after.
@MainActor
enum AlarmScheduler {
    static let settingKey = "wakeAlarmOn"
    private nonisolated static let scheduledKey = "wakeAlarm.scheduled"
    private nonisolated static let snoozeMinutes = 9
    private static var running: Task<Void, Never>?

    static var isOn: Bool { UserDefaults.standard.bool(forKey: settingKey) }
    static var isAuthorized: Bool { AlarmManager.shared.authorizationState == .authorized }
    static var isDenied: Bool { AlarmManager.shared.authorizationState == .denied }
    /// Alarms will actually ring. When false, Alarm-level tasks get Critical notifications instead.
    static var isActive: Bool { isOn && isAuthorized }

    /// Asks the first time. Returns whether alarms are allowed.
    static func requestAccess() async -> Bool {
        if isAuthorized { return true }
        return (try? await AlarmManager.shared.requestAuthorization()) == .authorized
    }

    nonisolated struct Wanted: Equatable, Sendable {
        var id: UUID
        var date: Date
        var title: String
    }

    /// Alarm-level tasks in the next 7 days that haven't happened yet.
    static func wanted(in context: ModelContext, now: Date = .now) -> [Wanted] {
        let rules = ImportanceService.rules(in: context)
        let today = DayKey.key(for: now)
        let keys = (0..<7).compactMap { WallClock.key(today, plusDays: $0, zoneID: AppClock.zoneID) }
        let items = (try? context.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { keys.contains($0.dayKey) }))) ?? []
        let made = Set(((try? context.fetch(FetchDescriptor<DayRecord>())) ?? []).map(\.dayKey))
        let routines = ((try? context.fetch(FetchDescriptor<Routine>())) ?? []).filter(\.isActive)

        var result: [Wanted] = []
        for key in keys {
            if made.contains(key) {
                for item in items where item.dayKey == key && item.status == .planned && item.calendarEventID == nil {
                    guard ImportanceService.decide(for: item, rules: rules, now: now).level == .alarm,
                          let date = item.startDate, date > now else { continue }
                    result.append(Wanted(id: id(key, item.routineBlockID ?? item.id), date: date, title: item.title))
                }
            } else {
                guard let day = DayKey.date(from: key) else { continue }
                let weekday = AppClock.calendar.component(.weekday, from: day)
                for routine in routines where routine.weekdays.contains(weekday) {
                    for block in routine.blocks {
                        let d = ImportanceService.decide(title: block.title, categoryID: block.categoryID,
                                                         isFixed: block.isHard, dueDate: nil, postponed: 0,
                                                         override: block.importanceOverride, routineBlockID: block.id,
                                                         rules: rules, now: now)
                        guard d.level == .alarm,
                              let date = WallClock.date(dayKey: key, minute: block.start, zoneID: AppClock.zoneID),
                              date > now else { continue }
                        result.append(Wanted(id: id(key, block.id), date: date, title: block.title))
                    }
                }
            }
        }
        return result
    }

    /// Brings the system's alarms in line with the tasks. Only touches alarms Tradeoff made.
    static func sync(in context: ModelContext, now: Date = .now) {
        let desired = isActive ? wanted(in: context, now: now) : []
        let previous = running
        running = Task { @MainActor in
            await previous?.value
            await apply(desired)
        }
    }

    private nonisolated static func apply(_ desired: [Wanted]) async {
        let manager = AlarmManager.shared
        var scheduled = UserDefaults.standard.dictionary(forKey: scheduledKey) as? [String: Double] ?? [:]
        let existing = Set(((try? manager.alarms) ?? []).map(\.id))
        let desiredIDs = Set(desired.map(\.id))

        for id in existing where !desiredIDs.contains(id) {
            try? manager.cancel(id: id)
            scheduled[id.uuidString] = nil
        }
        for key in scheduled.keys where !desiredIDs.contains(where: { $0.uuidString == key }) {
            scheduled[key] = nil
        }
        for alarm in desired {
            let stamp = alarm.date.timeIntervalSince1970
            if existing.contains(alarm.id), scheduled[alarm.id.uuidString] == stamp { continue }
            if existing.contains(alarm.id) { try? manager.cancel(id: alarm.id) }
            do {
                _ = try await manager.schedule(id: alarm.id, configuration: configuration(for: alarm))
                scheduled[alarm.id.uuidString] = stamp
            } catch {
                scheduled[alarm.id.uuidString] = nil
            }
        }
        UserDefaults.standard.set(scheduled, forKey: scheduledKey)
    }

    private nonisolated static func configuration(for alarm: Wanted) -> AlarmManager.AlarmConfiguration<WakeAlarmData> {
        let snooze = AlarmButton(text: "Snooze", textColor: .white, systemImageName: "zzz")
        let alert: AlarmPresentation.Alert
        if #available(iOS 26.1, *) {
            alert = AlarmPresentation.Alert(title: "\(alarm.title)", secondaryButton: snooze,
                                            secondaryButtonBehavior: .countdown)
        } else {
            let stop = AlarmButton(text: "Stop", textColor: .white, systemImageName: "stop.circle")
            alert = AlarmPresentation.Alert(title: "\(alarm.title)", stopButton: stop, secondaryButton: snooze,
                                            secondaryButtonBehavior: .countdown)
        }
        let presentation = AlarmPresentation(alert: alert, countdown: AlarmPresentation.Countdown(title: "Snoozing"))
        let attributes = AlarmAttributes(presentation: presentation, metadata: WakeAlarmData(title: alarm.title),
                                         tintColor: Color.brand)
        return AlarmManager.AlarmConfiguration(
            countdownDuration: Alarm.CountdownDuration(preAlert: nil, postAlert: TimeInterval(snoozeMinutes * 60)),
            schedule: .fixed(alarm.date), attributes: attributes)
    }

    /// The same task slot on the same day always gets the same alarm ID, even after the day's tasks are created.
    static func id(_ dayKey: String, _ slot: UUID) -> UUID {
        let digest = Insecure.MD5.hash(data: Data("tradeoff-alarm|\(dayKey)|\(slot.uuidString)".utf8))
        let b = Array(digest)
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7],
                           b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }
}
